import AVFoundation
import CordiceKit
import CoreTransferable
import Observation
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Media inside messages (board MF-Chat «Медиа»): photo / video tiles with the upload ring,
// voice messages with their outline (played by `MediaPlayer`), files. Plus the voice recorder (same
// format as Android `Voice.kt`: AAC in MPEG-4, 48 kHz mono, 64 kbit/s, a 100-value outline 0…255).

/// A photo (or a video's first frame) with the upload ring while sending. Its size is final before
/// anything loads (Telegram): from the message's `w/h`, or a fixed square when they are unknown.
struct ChatVisualMedia: View {
    let message: ChatMessage
    let media: MediaRef
    var radius: CGFloat
    /// The box it is fitted into (`ChatBubbleMetrics.mediaBox`).
    var box: CGSize = ChatVisualMedia.defaultBox

    /// A phone's box: Telegram's 300 × 380, narrower when the bubble's maximum is.
    @MainActor static var defaultBox: CGSize {
        let list = ChatScreenInsets.width
        return ChatBubbleMetrics.mediaBox(list: list, bubbleMax: ChatBubbleMetrics.maxWidth(list: list, avatar: false))
    }

    /// The widest a picture gets on this screen (an album's width).
    @MainActor static var maxWidth: CGFloat { defaultBox.width }

    /// Telegram's least picture (a sliver of a panorama is cropped to it).
    static let minSize = CGSize(width: 170, height: 74)
    /// The square of a picture whose size is unknown (an old message): the same before and after
    /// it loads; the picture is fitted inside it.
    static let unknownSide: CGFloat = 170

    /// Aspect-fit inside `box` (scaled up or down), then at least `minSize` (cropping a little).
    static func fittedSize(_ media: MediaRef, box: CGSize) -> CGSize? {
        guard media.width > 0, media.height > 0 else { return nil }
        let w = CGFloat(media.width)
        let h = CGFloat(media.height)
        let scale = min(box.width / w, box.height / h)
        let fw = min(box.width, max(min(minSize.width, box.width), (w * scale).rounded()))
        let fh = min(box.height, max(minSize.height, (h * scale).rounded()))
        return CGSize(width: fw, height: fh)
    }

    /// The size it is drawn at, known or not.
    static func displaySize(_ media: MediaRef, box: CGSize) -> CGSize {
        fittedSize(media, box: box) ?? CGSize(width: min(unknownSide, box.width), height: min(unknownSide, box.width))
    }

    var body: some View {
        let size = Self.displaySize(media, box: box)
        // Size unknown: the photo is fitted inside the square (with margins), never resizing it.
        let fitUnknown = Self.fittedSize(media, box: box) == nil && !media.isMovie
        ZStack {
            if fitUnknown { Rectangle().fill(Cd.n4) }
            if media.isMovie {
                ChatVideoThumbnail(media: media)
            } else {
                MediaImage(media: media, contentMode: fitUnknown ? .fit : .fill, auto: true)
            }
            if media.isMovie {
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Color.black.opacity(0.5), in: Circle())
            }
            if message.delivery == .sending, let p = message.progress {
                ChatUploadRing(progress: p, tint: .white)
                    .frame(width: 44, height: 44)
                    .padding(4)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
        }
        .frame(width: size.width, height: size.height)
        // A filled picture is wider / taller than its frame: only the frame is drawn and laid out.
        .clipped()
        .overlay(alignment: .topLeading) {
            if media.isMovie && media.durationMs > 0 {
                Text(ChatFormat.duration(ms: media.durationMs))
                    .font(.onest(11, .semibold, relativeTo: .caption2))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityLabel(media.isMovie ? "Видео" : "Фото")
        .accessibilityAddTraits(.isButton)
    }
}

/// A video's poster. Layer 22: the server's "m" (`Document.thumbs`, from the sender's thumb or a
/// frame the server took); without one — the first frame, from the local file or read from the
/// file's (short-lived) URL (AVFoundation fetches only the bytes it needs).
struct ChatVideoThumbnail: View {
    @Environment(AppModel.self) private var app
    let media: MediaRef
    @State private var image: UIImage?

    private static let cache = NSCache<NSNumber, UIImage>()

    var body: some View {
        ZStack {
            Rectangle().fill(Cd.n4)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        // `posterType` is in the id: an `UpdateFileVariants` that brings the poster redraws it.
        .task(id: media.fileID == 0 ? media.localFile?.path ?? "" : "\(media.fileID)/\(media.posterType ?? "")") {
            if media.fileID != 0, let poster = media.posterType {
                if let cached = MediaCache.shared.cachedImage(media.fileID, variant: poster) {
                    image = cached
                    return
                }
                if let img = try? await MediaCache.shared.image(media, variant: poster, client: app.connection.client) {
                    image = img
                    return
                }
            }
            if media.fileID != 0, let cached = Self.cache.object(forKey: NSNumber(value: media.fileID)) {
                image = cached
                return
            }
            let url: URL?
            if let local = media.localFile {
                url = local
            } else {
                url = try? await app.connection.client.fileURL(fileID: media.fileID, reference: media.reference)
            }
            guard let url, let frame = await Self.frame(url) else { return }
            if media.fileID != 0 { Self.cache.setObject(frame, forKey: NSNumber(value: media.fileID)) }
            image = frame
        }
    }

    static func frame(_ url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        guard let result = try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)) else { return nil }
        return UIImage(cgImage: result.image)
    }
}

/// A determinate ring (iOS's circular ProgressView only spins).
struct ChatUploadRing: View {
    var progress: Double
    var tint: Color

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0.04, min(1, progress)))
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.2), value: progress)
        }
        .accessibilityLabel("Загрузка \(Int(progress * 100))%")
    }
}

// MARK: - Voice

/// A voice message (`.pbig` + `.wv`): play / pause in the app's player; tap or drag the outline to
/// seek (not playing yet — it starts from that point, Telegram). Under it: the time (elapsed while
/// playing), the dot of an incoming one I have not played yet, and the speed while it plays.
struct ChatVoiceContent: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let media: MediaRef
    var onAccent: Bool
    /// Layer 17: «→A», not where the text can't be opened (the chat list's preview).
    var openText: ((ChatMessage) -> Void)? = nil

    var body: some View {
        let player = MediaPlayer.shared
        let track = PlayerTrack(message)
        let key = track?.key ?? message.id
        // Only the playing one reads the position: the others don't redraw on its ticks.
        let current = player.track?.key == key
        let total = current && player.duration > 0 ? player.duration : Double(media.durationMs) / 1000
        let share = current && total > 0 ? player.position / total : 0
        let buttonBG: Color = onAccent ? .white : Cd.accent
        let buttonFG: Color = onAccent ? Cd.accent : .white
        let canPlay = track != nil && (message.delivery != .sending || media.localFile != nil)
        // Incoming voice I have not started yet (kept on this device).
        let unplayed = media.kind == .voice && !message.isLocal && !current
            && message.authorID != nil && message.authorID != app.connection.myUserID
            && !player.isPlayed(message)
        HStack(spacing: 10) {
            Button {
                if let track { player.toggle(track) }
            } label: {
                ZStack {
                    Circle().fill(buttonBG)
                    if message.delivery == .sending, let p = message.progress {
                        ChatUploadRing(progress: p, tint: buttonFG).padding(8)
                    } else if current && player.loading {
                        ProgressView().tint(buttonFG)
                    } else {
                        Image(systemName: current && player.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(buttonFG)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .accessibilityLabel(current && player.playing ? "Пауза" : "Слушать голосовое")
            .accessibilityValue(ChatFormat.duration(ms: Int(total * 1000)))

            VStack(alignment: .leading, spacing: 3) {
                ChatWaveform(waveform: media.waveform, share: share, onAccent: onAccent) { at in
                    if canPlay, let track { player.seekOrPlay(track, share: at) }
                }
                .frame(height: 28)
                HStack(spacing: 5) {
                    Text(ChatFormat.duration(ms: Int((current && player.position > 0 ? player.position : total) * 1000)))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(onAccent ? Color.white.opacity(0.8) : Cd.inkFaint)
                    if unplayed {
                        Circle()
                            .fill(onAccent ? Color.white : Cd.accent)
                            .frame(width: 6, height: 6)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityLabel("Не прослушано")
                    }
                    Spacer(minLength: 0)
                    if current && !player.loading {
                        let s = player.prefs.speed
                        Button {
                            player.cycleSpeed()
                        } label: {
                            Text(PlayerPrefs.speedText(s))
                                .font(.onest(11, .bold, relativeTo: .caption2))
                                .monospacedDigit()
                                .foregroundStyle(onAccent ? Color.white : Cd.accentInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(onAccent ? Color.white.opacity(0.22) : Cd.accentSoft, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity)
                        .accessibilityLabel("Скорость \(PlayerPrefs.speedText(s))")
                    }
                }
                .animation(Cd.Motion.base, value: unplayed)
                .animation(Cd.Motion.base, value: current)
            }
            .frame(width: 170)
            if let openText, !message.isLocal {
                ChatVoiceTextButton(onAccent: onAccent) { openText(message) }
            }
        }
        .padding(.vertical, 4)
        .padding(.trailing, 6)
    }
}

/// 44 bars from the message's outline; the played share is drawn in full colour. Tap or drag
/// sideways to seek (a vertical drag is left to the chat's scrolling).
struct ChatWaveform: View {
    var waveform: Data?
    var share: Double
    var onAccent: Bool
    var seek: (Double) -> Void = { _ in }
    @State private var drag: Double?

    var body: some View {
        let on: Color = onAccent ? .white : Cd.accentInk
        let off: Color = onAccent ? Color.white.opacity(0.4) : Cd.inkFaint.opacity(0.55)
        let bytes = waveform.map { [UInt8]($0) } ?? []
        let shown = drag ?? share
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            Canvas { ctx, size in
                let n = 44
                let gap: CGFloat = 2
                let w = max(1.5, (size.width - gap * CGFloat(n - 1)) / CGFloat(n))
                for i in 0..<n {
                    let v: CGFloat = bytes.isEmpty ? 0.3 : CGFloat(bytes[i * bytes.count / n]) / 255
                    let h = max(3, size.height * (0.15 + 0.85 * v))
                    let rect = CGRect(x: CGFloat(i) * (w + gap), y: (size.height - h) / 2, width: w, height: h)
                    let played = (Double(i) + 0.5) / Double(n) <= shown
                    ctx.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(played ? on : off))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                seek(max(0, min(1, location.x / width)))
            }
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { v in
                        guard drag != nil || abs(v.translation.width) > abs(v.translation.height) else { return }
                        drag = max(0, min(1, v.location.x / width))
                    }
                    .onEnded { v in
                        if drag != nil { seek(max(0, min(1, v.location.x / width))) }
                        drag = nil
                    }
            )
        }
        .accessibilityHidden(true)
    }
}

/// Where a voice recording is: holding / locked and recording, or paused (listen, trim, resume).
enum ChatRecState: Equatable {
    case idle
    case recording
    case paused
}

/// A voice recording in progress, Telegram-style (Android `VoiceRecorder`): record → pause (listen
/// to it, cut the start / the end) → resume → send. Every stretch between pauses is its own finished
/// AAC m4a (AVAudioRecorder can pause, but only a finished file can be listened to and cut); pausing
/// joins them into one file and a cut keeps a part of it (`AVMutableComposition` +
/// `AVAssetExportSession`, Apple M4A). The live loudness (0…1) is sampled once per 60 ms of recorded
/// audio, and those levels are cut together with the audio, so the outline matches what is sent.
@MainActor
@Observable
final class ChatVoiceRecorder {
    /// While paused: the whole recording joined into one file, its length and its loudness.
    struct Preview: Equatable {
        var url: URL
        var durationMs: Int
        var levels: [Double]
    }

    static let stepMs = 60

    private(set) var state: ChatRecState = .idle
    private(set) var level: Double = 0
    /// Seconds recorded (pauses are not counted).
    private(set) var elapsed: TimeInterval = 0
    /// The latest levels for the live bars.
    private(set) var recent: [Double] = []
    private(set) var preview: Preview?
    /// Joining / cutting the file (the buttons wait).
    private(set) var busy = false

    /// Recording or paused: the composer shows the recording bar.
    var isRecording: Bool { state != .idle }

    @ObservationIgnored private var recorder: AVAudioRecorder?
    /// Finished stretches (the one being recorded is `current`).
    @ObservationIgnored private var segments: [URL] = []
    @ObservationIgnored private var current: URL?
    /// Recorded milliseconds before the current stretch.
    @ObservationIgnored private var doneMs = 0
    @ObservationIgnored private var levels: [Double] = []
    @ObservationIgnored private var sampler: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    /// Bumped by cancel / a new start: a join that finds another number throws its result away.
    @ObservationIgnored private var generation = 0
    /// Uploads the recording while it is made (set by the chat). Only a recording sent as it was
    /// recorded keeps it: a pause joins the stretches into a new file, so the stream is dropped then.
    @ObservationIgnored var streaming: ((URL) -> StreamingUpload)?
    @ObservationIgnored private var stream: StreamingUpload?
    @ObservationIgnored private var streamFile: URL?
    /// The upload that ran while the file `finish` returned was recorded (taken by the send).
    @ObservationIgnored private var finished: StreamingUpload?

    static var permission: AVAudioApplication.recordPermission {
        AVAudioApplication.shared.recordPermission
    }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() -> Bool {
        cancel()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            return false
        }
        recent = []
        guard startStretch() else { return false }
        streamFile = current
        stream = current.flatMap { streaming?($0) }
        return true
    }

    /// The upload that ran while the last finished recording was made (nil: upload it as usual).
    func takeStream() -> StreamingUpload? {
        defer { finished = nil }
        return finished
    }

    private func dropStream() {
        stream?.cancel()
        stream = nil
        streamFile = nil
    }

    private func startStretch() -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        guard let r = try? AVAudioRecorder(url: url, settings: settings) else { return false }
        r.isMeteringEnabled = true
        guard r.record() else {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        recorder = r
        current = url
        startedAt = Date()
        level = 0
        preview = nil
        state = .recording
        let begin = startedAt
        sampler = Task { [weak self] in
            var next = begin
            while !Task.isCancelled {
                guard let self else { return }
                next = self.sample(next: next)
                try? await Task.sleep(nanoseconds: UInt64(Self.stepMs) * 1_000_000)
            }
        }
        return true
    }

    /// One level per 60 ms of recorded time (time-based, so a late tick does not shorten the outline).
    private func sample(next: Date) -> Date {
        guard let recorder else { return next }
        recorder.updateMeters()
        let db = Double(recorder.peakPower(forChannel: 0))
        // A soft curve: speech sits in the middle, shouting does not flatten everything.
        let v = max(0, min(1, sqrt(pow(10, db / 20))))
        let now = Date()
        var at = next
        while at <= now {
            levels.append(v)
            at = at.addingTimeInterval(Double(Self.stepMs) / 1000)
        }
        level = v
        elapsed = Double(doneMs) / 1000 + now.timeIntervalSince(startedAt)
        recent.append(v)
        if recent.count > 26 { recent.removeFirst(recent.count - 26) }
        return at
    }

    /// Ends the stretch being recorded; false if it was too short to keep.
    @discardableResult
    private func endStretch() -> Bool {
        sampler?.cancel()
        sampler = nil
        guard let r = recorder else { return false }
        recorder = nil
        level = 0
        let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
        r.stop()
        let url = current
        current = nil
        guard let url, ms >= 150 else {
            if let url { try? FileManager.default.removeItem(at: url) }
            let keep = doneMs / Self.stepMs
            if levels.count > keep { levels.removeLast(levels.count - keep) }
            return false
        }
        segments.append(url)
        doneMs += ms
        elapsed = Double(doneMs) / 1000
        return true
    }

    /// Pause: the recording so far becomes one file to listen to and trim.
    func pause() async {
        guard state == .recording else { return }
        dropStream()
        endStretch()
        state = .paused
        let gen = generation
        busy = true
        defer { busy = false }
        let parts = segments
        guard !parts.isEmpty, let joined = try? await Self.join(parts, from: 0, to: nil), gen == generation else {
            preview = nil
            return
        }
        // The joined file is the truth: it replaces the stretches (later stretches append to it).
        for u in parts where u != joined.url { try? FileManager.default.removeItem(at: u) }
        segments = [joined.url]
        doneMs = joined.ms
        trimLevels(fromMs: 0, toMs: doneMs)
        elapsed = Double(doneMs) / 1000
        preview = Preview(url: joined.url, durationMs: doneMs, levels: levels)
    }

    /// While paused: keeps [fromMs, toMs) of the recording.
    func trim(fromMs: Int, toMs: Int) async {
        guard state == .paused, let p = preview, fromMs > 0 || toMs < p.durationMs else { return }
        let gen = generation
        busy = true
        defer { busy = false }
        guard let out = try? await Self.join([p.url], from: fromMs, to: toMs), gen == generation else { return }
        try? FileManager.default.removeItem(at: p.url)
        segments = [out.url]
        doneMs = out.ms
        trimLevels(fromMs: fromMs, toMs: toMs)
        elapsed = Double(doneMs) / 1000
        preview = Preview(url: out.url, durationMs: doneMs, levels: levels)
    }

    /// Goes on recording after a pause (a cut made meanwhile stays).
    @discardableResult
    func resume() -> Bool {
        guard state == .paused, !busy else { return false }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? session.setActive(true)
        return startStretch()
    }

    /// Stops; returns the voice file (≤ 100-value outline), or nil when shorter than 0.7 s.
    func finish() async -> ChatOutgoingFile? {
        if state == .recording { endStretch() }
        let gen = generation
        let parts = segments
        let ms = doneMs
        let outline = Self.outline(levels, 100)
        segments = []
        state = .idle
        preview = nil
        releaseSession()
        guard !parts.isEmpty, ms >= 700 else {
            dropStream()
            for u in parts { try? FileManager.default.removeItem(at: u) }
            resetCounters()
            return nil
        }
        var url = parts[0]
        var total = ms
        if parts.count > 1 {
            busy = true
            let joined = try? await Self.join(parts, from: 0, to: nil)
            busy = false
            for u in parts where u != joined?.url { try? FileManager.default.removeItem(at: u) }
            guard let joined, gen == generation else {
                if let joined { try? FileManager.default.removeItem(at: joined.url) }
                dropStream()
                resetCounters()
                return nil
            }
            url = joined.url
            total = joined.ms
        }
        resetCounters()
        // The stream describes the first stretch's file: only that very file may use it.
        if let s = stream, streamFile == url { finished = s } else { stream?.cancel() }
        stream = nil
        streamFile = nil
        return ChatOutgoingFile(
            url: url, contentType: "audio/mp4", kind: .voice, filename: "voice.m4a",
            durationMs: total, waveform: outline
        )
    }

    func cancel() {
        dropStream()
        finished?.cancel()
        finished = nil
        generation += 1
        sampler?.cancel()
        sampler = nil
        recorder?.stop()
        recorder = nil
        if let current { try? FileManager.default.removeItem(at: current) }
        current = nil
        for u in segments { try? FileManager.default.removeItem(at: u) }
        segments = []
        if let p = preview { try? FileManager.default.removeItem(at: p.url) }
        preview = nil
        busy = false
        let wasActive = state != .idle
        state = .idle
        resetCounters()
        if wasActive { releaseSession() }
    }

    private func resetCounters() {
        levels = []
        doneMs = 0
        level = 0
        elapsed = 0
    }

    private func releaseSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func trimLevels(fromMs: Int, toMs: Int) {
        let a = max(0, min(levels.count, fromMs / Self.stepMs))
        let b = max(a, min(levels.count, (toMs + Self.stepMs - 1) / Self.stepMs))
        levels = Array(levels[a..<b])
    }

    /// Joins AAC m4a files (in order) and keeps [from, to) ms of the joined timeline (to: nil — the
    /// end) as one AAC m4a. Returns the new file and its length in ms.
    nonisolated static func join(_ parts: [URL], from: Int, to: Int?) async throws -> (url: URL, ms: Int) {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var cursor = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
        }
        guard cursor > .zero else { throw CocoaError(.fileReadCorruptFile) }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let start = CMTime(value: CMTimeValue(max(0, from)), timescale: 1000)
        let end = to.map { CMTimeMinimum(CMTime(value: CMTimeValue($0), timescale: 1000), cursor) } ?? cursor
        guard end > start else { throw CocoaError(.fileReadCorruptFile) }
        export.timeRange = CMTimeRange(start: start, end: end)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
        try await export.export(to: out, as: .m4a)
        let duration = try await AVURLAsset(url: out).load(.duration)
        let ms = duration.seconds.isFinite ? Int(duration.seconds * 1000) : Int((end - start).seconds * 1000)
        return (out, ms)
    }

    /// ≤ 100 values 6…255, each the loudest sample of its slice, scaled to the peak.
    nonisolated static func outline(_ levels: [Double], _ n: Int) -> Data {
        guard !levels.isEmpty else { return Data(repeating: 8, count: n) }
        let peak = max(0.05, levels.max() ?? 1)
        var out = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            let a = min(i * levels.count / n, levels.count - 1)
            let b = max(a + 1, (i + 1) * levels.count / n)
            let v = levels[a..<min(b, levels.count)].max() ?? 0
            out[i] = UInt8(max(6, min(255, Int(v / peak * 255))))
        }
        return Data(out)
    }
}

// MARK: - Files

/// A file: an icon tile, the name and size; a tap downloads it and opens Quick Look.
struct ChatFileContent: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let media: MediaRef
    var onAccent: Bool
    @State private var opening = false
    @State private var preview: URL?

    var body: some View {
        Button {
            open()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(onAccent ? Color.white.opacity(0.2) : Cd.accentSoft)
                    if message.delivery == .sending, let p = message.progress {
                        ChatUploadRing(progress: p, tint: onAccent ? .white : Cd.accentInk).padding(9)
                    } else if opening {
                        ProgressView().tint(onAccent ? .white : Cd.accentInk)
                    } else {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(onAccent ? .white : Cd.accentInk)
                    }
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(media.filename ?? "Файл")
                        .font(.onest(14.5, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(onAccent ? .white : Cd.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(ChatFormat.size(media.size))
                        .font(.onest(12.5, relativeTo: .caption))
                        .foregroundStyle(onAccent ? Color.white.opacity(0.75) : Cd.inkFaint)
                }
                .frame(maxWidth: 190, alignment: .leading)
            }
            .padding(.vertical, 4)
            .padding(.trailing, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .quickLookPreview($preview)
        .accessibilityLabel("Файл \(media.filename ?? "")")
    }

    private func open() {
        guard !opening else { return }
        opening = true
        let client = app.connection.client
        Task {
            defer { opening = false }
            do {
                preview = try await Self.namedCopy(media, client: client)
            } catch {
                app.showToast("Файл не открылся", error: true)
            }
        }
    }

    /// Quick Look shows the file name: a copy under its real name.
    static func namedCopy(_ media: MediaRef, client: RpcClient) async throws -> URL {
        let source = try await MediaCache.shared.file(media, client: client)
        guard let name = media.filename, !name.isEmpty else { return source }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("open-\(media.fileID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.copyItem(at: source, to: target)
        }
        return target
    }
}

// MARK: - Picking and preparing files

/// A movie from the photo picker, copied into our temp folder.
struct ChatPickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let target = ChatMediaPrep.tempURL(ext: ext)
            try FileManager.default.copyItem(at: received.file, to: target)
            return ChatPickedMovie(url: target)
        }
    }
}

/// One picked photo / video waiting in «Перед отправкой».
struct ChatPickedItem: Identifiable, Hashable {
    let id = UUID()
    var url: URL
    var isVideo: Bool
    var size: Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

/// Copies, compresses and measures files before they go to `ChatStore.send(file:)`.
enum ChatMediaPrep {
    static func tempURL(ext: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
    }

    static func mimeType(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// A document from the Files picker (security-scoped): copied under its own name.
    static func document(from picked: URL) throws -> ChatOutgoingFile {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outbox/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(picked.lastPathComponent)
        try FileManager.default.copyItem(at: picked, to: target)
        return ChatOutgoingFile(url: target, contentType: mimeType(target), kind: .file, filename: picked.lastPathComponent)
    }

    /// «Сжать»: long side ≤ 2560, JPEG 85 (HEIC always becomes JPEG so every client can show it).
    /// Off: the original goes as a file.
    static func photo(_ item: ChatPickedItem, compress: Bool) -> ChatOutgoingFile {
        let type = mimeType(item.url)
        let name = "IMG_\(item.id.uuidString.prefix(8)).\(item.url.pathExtension.lowercased())"
        guard compress, type != "image/gif", let image = UIImage(contentsOfFile: item.url.path) else {
            return ChatOutgoingFile(url: item.url, contentType: type, kind: .file, filename: name)
        }
        let pixel = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let k = min(1, 2560 / max(pixel.width, pixel.height, 1))
        let target = CGSize(width: (pixel.width * k).rounded(), height: (pixel.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let scaled = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        let isHEIC = type == "image/heic" || type == "image/heif"
        if let jpeg = scaled.jpegData(compressionQuality: 0.85),
           isHEIC || type != "image/jpeg" || Int64(jpeg.count) < item.size {
            let out = tempURL(ext: "jpg")
            if (try? jpeg.write(to: out)) != nil {
                return ChatOutgoingFile(
                    url: out, contentType: "image/jpeg", kind: .photo, filename: "IMG_\(item.id.uuidString.prefix(8)).jpg",
                    width: Int(target.width), height: Int(target.height)
                )
            }
        }
        return ChatOutgoingFile(url: item.url, contentType: type, kind: .photo, filename: name, width: Int(pixel.width), height: Int(pixel.height))
    }

    /// A video with its size and duration, to be compressed while it is sent (layer 22, `finish`);
    /// «Оригиналом» sends it as a file, untouched.
    static func video(_ item: ChatPickedItem, compress: Bool) async -> ChatOutgoingFile {
        let type = mimeType(item.url)
        let name = "VID_\(item.id.uuidString.prefix(8)).\(item.url.pathExtension.lowercased())"
        guard compress else { return ChatOutgoingFile(url: item.url, contentType: type, kind: .file, filename: name) }
        let asset = AVURLAsset(url: item.url)
        var width = 0
        var height = 0
        var durationMs = 0
        if let duration = try? await asset.load(.duration), duration.seconds.isFinite {
            durationMs = Int(duration.seconds * 1000)
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let r = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
            width = Int(abs(r.width))
            height = Int(abs(r.height))
        }
        var file = ChatOutgoingFile(url: item.url, contentType: type, kind: .video, filename: name, width: width, height: height, durationMs: durationMs)
        file.compress = true
        return file
    }

    // MARK: Layer 22 — the sender does the heavy part (cordice-docs/media-worker.md §5.2)

    /// How much of the upload ring the compression takes.
    static let compressShare = 0.3

    /// Right before the upload: a video «как медиа» is compressed (≈ 720p H.264 + AAC, moov first),
    /// a video or video message gets its preview frame (`InputMedia.thumb`) and the moov-first flag
    /// (`supports_streaming`; ChatRound writes with `shouldOptimizeForNetworkUse`). Anything else, or
    /// a file that is already finished, comes back as it is. When compression fails the original
    /// goes, without the flag (the server moves the moov itself).
    static func finish(_ file: ChatOutgoingFile, progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> ChatOutgoingFile {
        var out = file
        if file.kind == .video && file.compress {
            out.compress = false
            if let compressed = await compressVideo(file.url, progress: progress) {
                out.url = compressed.url
                out.contentType = "video/mp4"
                out.filename = file.filename.map { ($0 as NSString).deletingPathExtension + ".mp4" } ?? "video.mp4"
                if compressed.width > 0 && compressed.height > 0 {
                    out.width = compressed.width
                    out.height = compressed.height
                }
                out.streamable = true
            }
            progress(1)
        }
        if file.kind == .round { out.streamable = true }
        if (out.kind == .video || out.kind == .round) && out.thumb == nil {
            out.thumb = await videoThumb(out.url)
        }
        return out
    }

    /// AVAssetExportSession with the 1280×720 preset (H.264, the long side ≤ 1280, never larger than
    /// the source) into MP4 with the moov at the start. nil when it can't.
    static func compressVideo(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async -> (url: URL, width: Int, height: Int)? {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else { return nil }
        session.shouldOptimizeForNetworkUse = true
        let target = tempURL(ext: "mp4")
        let watcher = Task {
            for await state in session.states(updateInterval: 0.25) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        do {
            try await session.export(to: target, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
        var width = 0
        var height = 0
        if let track = try? await AVURLAsset(url: target).loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let r = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
            width = Int(abs(r.width))
            height = Int(abs(r.height))
        }
        return (target, width, height)
    }

    /// A video's preview: a frame ~0.1 s in, ≤ 320 px on the long side, JPEG ≤ 64 KiB (the quality
    /// steps down until it fits).
    static func videoThumb(_ url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        guard let result = try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)) else { return nil }
        let image = UIImage(cgImage: result.image)
        for quality in [0.8, 0.7, 0.6, 0.5, 0.4, 0.3] {
            if let jpeg = image.jpegData(compressionQuality: quality), jpeg.count <= 64 * 1024 { return jpeg }
        }
        return nil
    }

    /// A camera photo: written as JPEG 90.
    static func cameraPhoto(_ image: UIImage) -> ChatPickedItem? {
        guard let data = image.jpegData(compressionQuality: 0.9) else { return nil }
        let url = tempURL(ext: "jpg")
        guard (try? data.write(to: url)) != nil else { return nil }
        return ChatPickedItem(url: url, isVideo: false)
    }

    static func preview(_ item: ChatPickedItem) async -> UIImage? {
        if item.isVideo { return await ChatVideoThumbnail.frame(item.url) }
        return UIImage(contentsOfFile: item.url.path)
    }
}
