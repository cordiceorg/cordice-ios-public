import AVFoundation
import CordiceKit
import Observation
import SwiftUI
import UIKit

// The one player of the app for voice messages and video messages («кружки»), Android
// `ui/media/Player.kt`: it keeps playing while the chat scrolls and on other screens; the bar (the
// dock's accessory / under the chat header / a pill elsewhere) shows and controls it; the next voice
// or video message of the chat follows («Подряд»); a video message draws into its bubble while that
// is on screen and into the floating mini circle otherwise (one `AVPlayer`, its `AVPlayerLayer`
// moves between the views that offer one).

/// What the player plays.
enum PlayerTrackKind: Equatable {
    case voice
    case round
}

struct PlayerTrack: Equatable {
    /// The file id (or the message id while it is being sent).
    var key: Int64
    var kind: PlayerTrackKind
    var conversationID: Int64
    var messageID: Int64
    var authorID: Int64?
    var media: MediaRef
    /// When the message was sent (the bar's subtitle).
    var sentAt: Date

    /// A voice / audio / video message of a chat (nil for anything else).
    init?(_ m: ChatMessage) {
        guard let media = m.media else { return nil }
        switch media.kind {
        case .voice, .audio: kind = .voice
        case .round: kind = .round
        default: return nil
        }
        key = media.fileID != 0 ? media.fileID : m.id
        conversationID = m.conversationID
        messageID = m.id
        authorID = m.authorID
        self.media = media
        sentAt = m.createdAt
    }

    /// Voice and video messages (not music files): speed, «поднести к уху», the unplayed dot.
    var isMessageAudio: Bool { media.kind != .audio }
}

/// «Открыть» from the player bar / the mini circle: that chat, that message (the chat picks it up).
struct PlayerJump: Equatable {
    let conversationID: Int64
    let messageID: Int64
    let id = UUID()
}

/// «Я → Голосовые и кружки» (UserDefaults), Android `PlayerPrefs`.
@MainActor
@Observable
final class PlayerPrefs {
    /// When one ends, the next voice / video message of the chat plays.
    var autoplayNext: Bool { didSet { Self.store(autoplayNext, "autoplayNext") } }
    /// Video messages play silently in a loop while on screen.
    var roundsAutoplay: Bool { didSet { Self.store(roundsAutoplay, "roundsAutoplay") } }
    /// A video message that scrolls away (or a chat left) keeps playing in a small circle over the app.
    var roundPip: Bool { didSet { Self.store(roundPip, "roundPip") } }
    /// Leaving the chat keeps the voice / video message playing (the bar stays on other screens).
    var keepPlaying: Bool { didSet { Self.store(keepPlaying, "keepPlaying") } }
    /// The player bar also on settings screens (Telegram hides it there).
    var inSettings: Bool { didSet { Self.store(inSettings, "inSettings") } }
    /// Raised to the ear (the proximity sensor), a voice / video message plays from the earpiece;
    /// lowered, it pauses (Telegram).
    var raiseToEar: Bool { didSet { Self.store(raiseToEar, "raiseToEar") } }
    /// 1 · 1,5 · 2.
    var speed: Float { didSet { UserDefaults.standard.set(speed, forKey: Self.prefix + "speed") } }

    private static let prefix = "cordice.player."

    init() {
        let d = UserDefaults.standard
        func flag(_ key: String, _ def: Bool) -> Bool { d.object(forKey: Self.prefix + key) as? Bool ?? def }
        autoplayNext = flag("autoplayNext", true)
        roundsAutoplay = flag("roundsAutoplay", true)
        roundPip = flag("roundPip", true)
        keepPlaying = flag("keepPlaying", true)
        inSettings = flag("inSettings", false)
        raiseToEar = flag("raiseToEar", true)
        let s = d.float(forKey: Self.prefix + "speed")
        speed = [1, 1.5, 2].contains(s) ? s : 1
    }

    private static func store(_ v: Bool, _ key: String) {
        UserDefaults.standard.set(v, forKey: prefix + key)
    }

    /// «1×», «1,5×», «2×».
    static func speedText(_ s: Float) -> String {
        (s == 1.5 ? "1,5" : (s == 2 ? "2" : "1")) + "×"
    }
}

@MainActor
@Observable
final class MediaPlayer {
    static let shared = MediaPlayer()

    let prefs = PlayerPrefs()

    private(set) var track: PlayerTrack?
    private(set) var playing = false {
        didSet { if playing != oldValue { updateProximity() } }
    }
    private(set) var loading = false
    /// Seconds (written ~10 times a second while playing: only views that show the progress read it).
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    /// Video message bubbles on screen (their keys): the mini circle shows when the playing one isn't.
    private(set) var visible: Set<Int64> = []
    /// Set by the bar / the mini circle; the chat of that conversation scrolls to the message.
    var jump: PlayerJump?
    /// Voice / video messages I have started at least once («conversation:message»), kept on the
    /// device: the others get the unplayed dot (the server has no «listened» mark yet).
    private(set) var played: Set<String> = []
    /// Raised to the ear: the sound goes to the earpiece.
    private(set) var earpiece = false

    /// The one `AVPlayer` (its layer moves between the bubble and the mini circle).
    let player = AVPlayer()

    /// The current RPC client (set by `AppModel`; it changes with the account / server).
    @ObservationIgnored var clientProvider: (() -> RpcClient)?
    /// The messages of an open chat (set by `AppModel`), for «Подряд».
    @ObservationIgnored var messagesProvider: ((Int64) -> [ChatMessage])?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pendingStart: Double?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    /// The chat's messages when the track started (the chat may be gone when it ends).
    @ObservationIgnored private var queueSnapshot: [ChatMessage] = []
    @ObservationIgnored private var surfaces: [String: WeakPlayerLayer] = [:]
    @ObservationIgnored private var visibleCounts: [Int64: Int] = [:]
    /// `played` in the order it grew (the oldest are dropped past `playedLimit`).
    @ObservationIgnored private var playedOrder: [String] = []
    /// The player turned the proximity sensor on (and so turns it off).
    @ObservationIgnored private var proximityOn = false
    private static let playedKey = "cordice.player.played"
    private static let playedLimit = 3000

    private init() {
        playedOrder = UserDefaults.standard.stringArray(forKey: Self.playedKey) ?? []
        played = Set(playedOrder)
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        let center = NotificationCenter.default
        // A call, Siri, an alarm took the sound: pause (Telegram doesn't resume by itself).
        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began else { return }
            MainActor.assumeIsolated { MediaPlayer.shared.pause() }
        }
        // Headphones pulled out: pause instead of playing out loud.
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { MediaPlayer.shared.pause() }
        }
        // Raise to ear: near — the earpiece; taken away from the ear — back to the speaker, paused.
        _ = center.addObserver(forName: UIDevice.proximityStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MediaPlayer.shared.proximityChanged() }
        }
    }

    // MARK: Queries

    func isCurrent(_ key: Int64) -> Bool { track?.key == key }

    /// This voice / video message was started on this device.
    func isPlayed(_ m: ChatMessage) -> Bool {
        played.contains(Self.playedID(m.conversationID, m.id))
    }

    private static func playedID(_ conversationID: Int64, _ messageID: Int64) -> String {
        "\(conversationID):\(messageID)"
    }

    private func markPlayed(_ t: PlayerTrack) {
        guard t.messageID > 0 else { return }
        let id = Self.playedID(t.conversationID, t.messageID)
        guard !played.contains(id) else { return }
        played.insert(id)
        playedOrder.append(id)
        if playedOrder.count > Self.playedLimit {
            let drop = playedOrder.prefix(playedOrder.count - Self.playedLimit)
            for old in drop { played.remove(old) }
            playedOrder.removeFirst(drop.count)
        }
        UserDefaults.standard.set(playedOrder, forKey: Self.playedKey)
    }

    var shareDone: Double {
        let total = duration > 0 ? duration : Double(track?.media.durationMs ?? 0) / 1000
        return total > 0 ? max(0, min(1, position / total)) : 0
    }

    // MARK: Control

    /// Play / pause this message; another one starts it (from `startAt`, a share of its length).
    func toggle(_ t: PlayerTrack, startAt: Double = 0) {
        if isCurrent(t.key), !loading, player.currentItem != nil {
            if playing { pause() } else { resume() }
            return
        }
        if isCurrent(t.key), loading { return }
        play(t, startAt: startAt)
    }

    func play(_ t: PlayerTrack, startAt: Double = 0) {
        release()
        generation += 1
        let gen = generation
        pendingStart = nil
        track = t
        loading = true
        playing = false
        position = 0
        duration = Double(t.media.durationMs) / 1000
        // The chat may be closed (the provider gives nothing then): keep what was known of it.
        let fresh = messagesProvider?(t.conversationID) ?? []
        queueSnapshot = fresh.isEmpty ? queueSnapshot.filter { $0.conversationID == t.conversationID } : fresh
        markPlayed(t)
        routeVideo()
        Task {
            let url: URL?
            if let local = t.media.localFile, FileManager.default.fileExists(atPath: local.path) {
                url = local
            } else if t.media.fileID != 0, let client = clientProvider?() {
                url = try? await MediaCache.shared.file(t.media, client: client)
            } else {
                url = nil
            }
            guard gen == generation else { return }
            guard let url else {
                stop()
                return
            }
            await start(url, track: t, startAt: startAt, gen: gen)
        }
    }

    private func start(_ url: URL, track t: PlayerTrack, startAt: Double, gen: Int) async {
        let asset = AVURLAsset(url: url)
        let length = (try? await asset.load(.duration))?.seconds ?? 0
        guard gen == generation else { return }
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.isMuted = false
        if length.isFinite && length > 0 { duration = length }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { _ in
            MainActor.assumeIsolated { MediaPlayer.shared.ended(gen) }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if MediaPlayer.shared.generation == gen { MediaPlayer.shared.stop() }
            }
        }
        let share = min(0.99, max(0, pendingStart ?? startAt))
        pendingStart = nil
        let from = share * duration
        if from > 0 {
            _ = await player.seek(to: CMTime(seconds: from, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            guard gen == generation else { return }
        }
        position = from
        loading = false
        routeVideo()
        resume()
    }

    func pause() {
        guard track != nil else { return }
        player.pause()
        playing = false
    }

    func resume() {
        guard let t = track, !loading, player.currentItem != nil else { return }
        activateSession(for: t.kind)
        player.playImmediately(atRate: prefs.speed)
        playing = true
        startTicker()
    }

    /// Seek in the playing message (a share of its length).
    func seek(_ share: Double) {
        guard track != nil, duration > 0 else { return }
        if loading {
            pendingStart = share
            return
        }
        let target = max(0, min(1, share)) * duration
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        position = target
    }

    /// Seek this message: the playing one moves, another one starts from there.
    func seekOrPlay(_ t: PlayerTrack, share: Double) {
        if !isCurrent(t.key) {
            play(t, startAt: share)
        } else if loading {
            pendingStart = share
        } else {
            seek(share)
        }
    }

    /// 1 → 1,5 → 2 → 1 (remembered).
    func cycleSpeed() {
        setSpeed(prefs.speed == 1 ? 1.5 : (prefs.speed == 1.5 ? 2 : 1))
    }

    func setSpeed(_ s: Float) {
        prefs.speed = s
        if playing { player.rate = s }
    }

    /// The bar's ‹‹ / ››: the previous / next voice or video message of the chat (music: the
    /// previous / next file). ‹‹ more than 3 s in starts this one again (Telegram).
    func skip(forward: Bool) {
        guard let t = track else { return }
        if !forward, position > 3 || neighbour(of: t, forward: false) == nil {
            seek(0)
            if !playing { resume() }
            return
        }
        if let n = neighbour(of: t, forward: forward) { play(n) }
    }

    /// The previous / next playable message of the same chat and family (voice + video messages,
    /// or music files), in message order.
    func neighbour(of t: PlayerTrack, forward: Bool) -> PlayerTrack? {
        let live = messagesProvider?(t.conversationID) ?? []
        let list = live.isEmpty ? queueSnapshot : live
        let music = t.media.kind == .audio
        var best: ChatMessage?
        for m in list {
            guard m.conversationID == t.conversationID, !m.isLocal, let kind = m.media?.kind else { continue }
            let family = music ? kind == .audio : (kind == .voice || kind == .round)
            guard family, forward ? m.id > t.messageID : m.id < t.messageID else { continue }
            if let b = best {
                if forward ? m.id < b.id : m.id > b.id { best = m }
            } else {
                best = m
            }
        }
        return best.flatMap { PlayerTrack($0) }
    }

    func stop() {
        release()
        generation += 1
        track = nil
        playing = false
        loading = false
        position = 0
        duration = 0
        queueSnapshot = []
        routeVideo()
    }

    /// A chat was closed for good: its track stops unless «Продолжать при выходе из чата» is on.
    func chatClosed(_ conversationID: Int64) {
        guard !prefs.keepPlaying, track?.conversationID == conversationID else { return }
        stop()
    }

    private func release() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        endObserver = nil
        failObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func ended(_ gen: Int) {
        guard gen == generation, let t = track else { return }
        if prefs.autoplayNext, let next = neighbour(of: t, forward: true) {
            play(next)
        } else {
            stop()
        }
    }

    private func startTicker() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { time in
            MainActor.assumeIsolated { MediaPlayer.shared.tick(time) }
        }
    }

    private func tick(_ time: CMTime) {
        guard track != nil, !loading else { return }
        let s = time.seconds
        if s.isFinite, abs(s - position) > 0.04 { position = max(0, s) }
        if let d = player.currentItem?.duration, d.isNumeric, d.seconds.isFinite, d.seconds > 0, abs(d.seconds - duration) > 0.05 {
            duration = d.seconds
        }
        // Paused from outside (a route change, the system): keep the state honest.
        if playing, player.timeControlStatus == .paused, player.rate == 0, player.currentItem != nil {
            playing = false
        }
    }

    /// Calls own the session while they run (`.playAndRecord`): leave it alone then (raised to the
    /// ear the player itself holds `.playAndRecord` — the earpiece stays).
    private func activateSession(for kind: PlayerTrackKind) {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playback, mode: kind == .round ? .moviePlayback : .spokenAudio)
        }
        try? session.setActive(true)
    }

    // MARK: Raise to ear

    /// Headphones, a speaker, a car: the sound is not on the phone, the sensor has nothing to do.
    private var externalOutput: Bool {
        let external: [AVAudioSession.Port] = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay, .carAudio, .usbAudio, .HDMI]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { external.contains($0.portType) }
    }

    /// The proximity sensor is on only while a voice / video message plays from the phone's speaker
    /// (and never while a call or a recording holds the session).
    private func updateProximity() {
        let device = UIDevice.current
        let busy = !earpiece && AVAudioSession.sharedInstance().category == .playAndRecord
        let want = playing && prefs.raiseToEar && (track?.isMessageAudio ?? false) && !busy && !externalOutput
        if want {
            if !proximityOn {
                device.isProximityMonitoringEnabled = true
                proximityOn = device.isProximityMonitoringEnabled
            }
        } else {
            if earpiece { setEarpiece(false) }
            // Only switched off when the player switched it on (a call keeps its own).
            if proximityOn {
                proximityOn = false
                device.isProximityMonitoringEnabled = false
            }
        }
    }

    /// «Поднести к уху» was switched in the settings.
    func raiseToEarChanged() {
        updateProximity()
    }

    fileprivate func proximityChanged() {
        guard proximityOn else { return }
        if UIDevice.current.proximityState {
            guard playing, !earpiece else { return }
            setEarpiece(true)
        } else if earpiece {
            setEarpiece(false)
            pause()
        }
    }

    /// The earpiece (`.playAndRecord` without «speaker») ⇄ the usual playback session.
    private func setEarpiece(_ on: Bool) {
        let session = AVAudioSession.sharedInstance()
        if on {
            guard (try? session.setCategory(.playAndRecord, mode: .default, options: [])) != nil else { return }
            try? session.overrideOutputAudioPort(.none)
            try? session.setActive(true)
            earpiece = true
        } else {
            earpiece = false
            try? session.setCategory(.playback, mode: track?.kind == .round ? .moviePlayback : .spokenAudio)
            if playing { try? session.setActive(true) }
        }
    }

    // MARK: Video surface

    /// A round bubble on screen (counted: the same message may be drawn twice for a moment).
    func setVisible(_ key: Int64, _ on: Bool) {
        let n = max(0, (visibleCounts[key] ?? 0) + (on ? 1 : -1))
        visibleCounts[key] = n == 0 ? nil : n
        let now = n > 0
        if now != visible.contains(key) {
            if now { visible.insert(key) } else { visible.remove(key) }
        }
    }

    /// A view that can show the video ("bubble:<key>" / "mini") offers or withdraws its layer.
    func attach(_ owner: String, layer: AVPlayerLayer?) {
        if let layer {
            surfaces[owner] = WeakPlayerLayer(layer)
        } else {
            surfaces[owner] = nil
        }
        routeVideo()
    }

    /// Withdraws only if that owner is still this layer (a newer view may have taken the name).
    func detach(_ owner: String, layer: AVPlayerLayer) {
        if surfaces[owner]?.layer === layer {
            surfaces[owner] = nil
            layer.player = nil
            routeVideo()
        }
    }

    /// The bubble's layer wins over the mini circle's; the others draw nothing.
    private func routeVideo() {
        surfaces = surfaces.filter { $0.value.layer != nil }
        var chosen: String?
        if let t = track, t.kind == .round {
            if surfaces["bubble:\(t.key)"] != nil { chosen = "bubble:\(t.key)" } else if surfaces["mini"] != nil { chosen = "mini" }
        }
        for (owner, box) in surfaces {
            let want: AVPlayer? = owner == chosen ? player : nil
            if box.layer?.player !== want { box.layer?.player = want }
        }
    }
}

private final class WeakPlayerLayer {
    weak var layer: AVPlayerLayer?
    init(_ layer: AVPlayerLayer) { self.layer = layer }
}

/// Where the player draws the playing video message ("mini" or "bubble:<key>"): an `AVPlayerLayer`
/// that offers itself while it is in a window.
struct PlayerVideoView: UIViewRepresentable {
    let owner: String

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        view.owner = owner
        view.playerLayer.videoGravity = .resizeAspectFill
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: SurfaceView, context: Context) {
        if view.owner != owner {
            MediaPlayer.shared.detach(view.owner, layer: view.playerLayer)
            view.owner = owner
            if view.window != nil { MediaPlayer.shared.attach(owner, layer: view.playerLayer) }
        }
    }

    static func dismantleUIView(_ view: SurfaceView, coordinator: ()) {
        MediaPlayer.shared.detach(view.owner, layer: view.playerLayer)
    }

    final class SurfaceView: UIView {
        var owner = ""
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                MediaPlayer.shared.attach(owner, layer: playerLayer)
            } else {
                MediaPlayer.shared.detach(owner, layer: playerLayer)
            }
        }
    }
}
