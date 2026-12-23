import AVFoundation
import CordiceKit
import Observation
import SwiftUI
import UIKit

// Video messages («кружки», layer 13: Document.round / InputMedia.round), Android `Round.kt`.
// In the chat: a 220 pt circle that loops silently while on screen; a tap plays it with sound in the
// app's one player (`MediaPlayer`). Recording: the front camera (mirrored) into a 480×480 H.264 + AAC
// mp4 at ~1 Mbit/s, at most a minute; «стоп» gives a preview that loops in the circle before sending.

/// The longest video message (the server allows a minute).
let chatRoundMaxSeconds: Double = 60

// MARK: - In the chat

/// A video message in the chat (no bubble around it; the time is drawn under it by the row), Android
/// `RoundContent`. Not playing: a silent loop while on screen («Автозапуск без звука»), or the first
/// frame. A tap plays it with sound in the app's player (`MediaPlayer`): the circle grows, the ring
/// shows how far and can be dragged around (its outer band only — a drag inside still scrolls the
/// chat) to seek; a tap pauses. Scrolled away while playing, it goes on in the mini circle.
struct ChatRoundContent: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let media: MediaRef
    var size: CGFloat = 220
    /// False in the context menu's preview: no video surface, not counted as on screen.
    var interactive = true
    @State private var loop = ChatRoundLoop()
    /// Dragging the ring: the share under the finger (the ring, its knob and the time show it).
    @State private var scrub: Double?
    @State private var seekedAt = Date.distantPast

    var body: some View {
        let p = MediaPlayer.shared
        let track = PlayerTrack(message)
        let key = track?.key ?? message.id
        let active = p.track?.key == key
        let sending = message.delivery == .sending
        let d = active ? Self.playingSide : size
        ZStack {
            // The first frame while the file loads / before the loop draws.
            ChatVideoThumbnail(media: media)
            if active && interactive {
                PlayerVideoView(owner: "bubble:\(key)")
            } else if interactive && p.prefs.roundsAutoplay {
                ChatPlayerLayerView(player: loop.player)
            }
            if sending, let progress = message.progress {
                ChatUploadRing(progress: progress, tint: .white)
                    .frame(width: 44, height: 44)
                    .padding(4)
                    .background(Color.black.opacity(0.45), in: Circle())
            } else if active && p.loading {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .frame(width: d, height: d)
        .clipShape(Circle())
        .overlay {
            if active { ChatRoundRing(scrub: scrub) }
        }
        .overlay {
            if active && !p.playing && !p.loading {
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            ChatRoundTime(
                media: media, active: active, scrub: scrub,
                unplayed: !active && !message.isLocal && message.authorID != nil
                    && message.authorID != app.connection.myUserID && !p.isPlayed(message)
            )
                .padding(.bottom, 10)
                .allowsHitTesting(false)
        }
        .contentShape(Circle())
        .onTapGesture {
            guard let track, !sending || media.localFile != nil else { return }
            p.toggle(track)
        }
        // Playing: grab the ring and drag round to seek, the knob follows the finger (Telegram); the
        // hole lets touches through to the tap, and a drag that starts inside scrolls the chat.
        .overlay {
            if active && interactive && !p.loading {
                Color.clear
                    .contentShape(ChatRingBand(), eoFill: true)
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { v in
                                let share = ringShare(at: v.location, side: d, prev: scrub)
                                scrub = share
                                // The player follows a few times a second (each seek decodes a frame).
                                if v.time.timeIntervalSince(seekedAt) > 0.1 {
                                    p.seek(share)
                                    seekedAt = v.time
                                }
                            }
                            .onEnded { _ in
                                if let scrub { p.seek(scrub) }
                                scrub = nil
                            }
                    )
                    .sensoryFeedback(.selection, trigger: scrub == nil)
                    .onTapGesture { if let track { p.toggle(track) } }
                    .accessibilityHidden(true)
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.8), value: active)
        .task(id: media.fileID == 0 ? media.localFile?.path ?? "" : String(media.fileID)) {
            guard interactive else { return }
            let url: URL?
            if let local = media.localFile, FileManager.default.fileExists(atPath: local.path) {
                url = local
            } else if media.fileID != 0 {
                url = try? await MediaCache.shared.file(media, client: app.connection.client)
            } else {
                url = nil
            }
            if let url { loop.load(url) }
        }
        .onAppear {
            guard interactive else { return }
            p.setVisible(key, true)
            loop.appear(enabled: p.prefs.roundsAutoplay && !active)
        }
        .onDisappear {
            guard interactive else { return }
            p.setVisible(key, false)
            loop.disappear()
        }
        .onChange(of: active) { _, now in
            loop.setEnabled(p.prefs.roundsAutoplay && !now)
        }
        .onChange(of: p.prefs.roundsAutoplay) { _, on in
            loop.setEnabled(on && !active)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Видеосообщение, \(max(1, media.durationMs / 1000)) с")
        .accessibilityHint(active ? (p.playing ? "Нажмите — пауза" : "Нажмите — продолжить") : "Нажмите — смотреть со звуком")
        .accessibilityAddTraits(.isButton)
    }

    /// The playing circle: ~82 % of the screen width, at most 360 pt, and room for the row's margins.
    static var playingSide: CGFloat {
        let w = UIScreen.main.bounds.width
        return max(220, min(360, w * 0.82, w - 80))
    }
}

/// The progress ring of the playing video message (reads the position itself) with the knob at its
/// end that the finger drags round (Telegram); it grows while held.
private struct ChatRoundRing: View {
    /// The share under the finger while the ring is dragged.
    var scrub: Double?

    var body: some View {
        let share = max(0, min(1, scrub ?? MediaPlayer.shared.shareDone))
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let r = side / 2
            let knob: CGFloat = scrub == nil ? 12 : 18
            let angle = (share * 360 - 90) * .pi / 180
            ZStack {
                Circle().stroke(Color.black.opacity(0.18), lineWidth: 5.5)
                Circle().stroke(Color.white.opacity(0.28), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: max(0.001, share))
                    .stroke(Cd.accent, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Circle()
                    .fill(.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.3), radius: 1.5)
                    .position(x: r + r * CGFloat(cos(angle)), y: r + r * CGFloat(sin(angle)))
                    .animation(.spring(response: 0.25, dampingFraction: 0.7), value: scrub == nil)
            }
            .frame(width: side, height: side)
        }
        // Inside the edge: room for the knob that rides on the ring.
        .padding(9)
        .allowsHitTesting(false)
    }
}

/// «0:12» under the circle: the length, or (playing) what is left; a muted speaker while silent.
private struct ChatRoundTime: View {
    let media: MediaRef
    let active: Bool
    /// Dragging the ring: the time shows where it will play from.
    var scrub: Double? = nil
    /// An incoming video message I have not played yet: the dot after the time.
    var unplayed = false

    var body: some View {
        let p = MediaPlayer.shared
        let totalMs = max(1000, active && p.duration > 0 ? Int(p.duration * 1000) : media.durationMs)
        let leftMs = scrub.map { Int($0 * Double(totalMs)) } ?? (active ? max(0, totalMs - Int(p.position * 1000)) : totalMs)
        HStack(spacing: 4) {
            if !active {
                Image(systemName: "speaker.slash.fill").font(.system(size: 10, weight: .semibold))
            }
            Text(String(format: "%d:%02d", leftMs / 60000, leftMs / 1000 % 60))
                .font(.onest(12, .semibold, relativeTo: .caption))
                .monospacedDigit()
            if unplayed {
                Circle()
                    .fill(Cd.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("Не просмотрено")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Color.black.opacity(0.5), in: Capsule())
    }
}

/// The silent loop of a video message on screen: its own muted player (the app's player plays the
/// one with sound). Never touches the person's music (an untouched session becomes ambient).
@MainActor
@Observable
final class ChatRoundLoop {
    let player = AVPlayer()
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    init() {
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    func load(_ url: URL) {
        guard self.url != url else { return }
        self.url = url
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.player.seek(to: .zero)
                if self.visible && self.enabled { self.player.play() }
            }
        }
        update()
    }

    func appear(enabled: Bool) {
        visible = true
        self.enabled = enabled
        update()
    }

    func disappear() {
        visible = false
        update()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        // Comes back with a fresh item (and observer) when it scrolls in again.
        url = nil
        player.replaceCurrentItem(with: nil)
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        update()
    }

    private func update() {
        if visible && enabled && url != nil {
            let session = AVAudioSession.sharedInstance()
            if session.category == .soloAmbient {
                try? session.setCategory(.ambient, options: [.mixWithOthers])
            }
            player.play()
        } else {
            player.pause()
        }
    }
}

/// An `AVPlayerLayer` filling its frame (aspect fill).
struct ChatPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// MARK: - Recording

/// Recording a video message (Android `RoundRecorder`): the camera and the microphone into a square
/// 480×480 H.264 + AAC mp4 at ~1 Mbit/s via `AVAssetWriter` (aspect-fill scaling crops the 4:3 frames
/// to the square while writing, so there is no export step), at most a minute. The camera can be
/// flipped while recording. «Стоп» (locked) ends it into a preview that loops in the circle before
/// it is sent. The chat screen draws `ChatRoundRecordingOverlay` above the composer while `active`;
/// the composer shows the timer / the locked bar.
@MainActor
@Observable
final class ChatRoundRecorder {
    /// After «Стоп»: the recorded file and its length.
    struct Preview: Equatable {
        var url: URL
        var durationMs: Int
    }

    /// The overlay is up (holding, locked or previewing).
    private(set) var active = false
    /// Frames are being written (the camera opened).
    private(set) var live = false
    /// Seconds recorded.
    private(set) var elapsed: Double = 0
    /// The microphone's loudness 0…1 (the record button's halo breathes with it).
    private(set) var level: Double = 0
    private(set) var front = true
    /// Stopped: the recording to watch before sending.
    private(set) var preview: Preview?
    /// Finishing the file after «Стоп» (the buttons wait).
    private(set) var stopping = false
    /// Slid up: the composer shows delete / the timer / «стоп».
    var locked = false

    /// A finished recording to send (set by the composer).
    @ObservationIgnored var onFinished: ((ChatOutgoingFile) -> Void)?
    /// The camera did not open.
    @ObservationIgnored var onFailed: (() -> Void)?
    @ObservationIgnored private var capture: ChatRoundCapture?

    var session: AVCaptureSession? { capture?.session }

    func start() {
        cancel()
        let c = ChatRoundCapture()
        capture = c
        active = true
        live = false
        locked = false
        elapsed = 0
        front = true
        preview = nil
        stopping = false
        c.onElapsed = { [weak self, weak c] seconds in
            guard let self, let c, self.capture === c else { return }
            self.live = true
            self.elapsed = min(seconds, chatRoundMaxSeconds)
        }
        c.onLevel = { [weak self, weak c] v in
            guard let self, let c, self.capture === c else { return }
            self.level = v
        }
        // The minute is up: watch it first (Android), «Отправить» sends it.
        c.onLimit = { [weak self, weak c] in
            guard let self, let c, self.capture === c else { return }
            self.locked = true
            self.stop()
        }
        c.prepare(url: ChatMediaPrep.tempURL(ext: "mp4")) { [weak self, weak c] ok, front in
            guard let self, let c, self.capture === c else { return }
            if ok {
                self.front = front
            } else {
                self.cancel()
                self.onFailed?()
            }
        }
    }

    /// «Стоп»: the recording ends into the preview (nothing usable — the overlay closes).
    func stop() {
        guard let c = capture, !stopping else { return }
        stopping = true
        c.finish { [weak self] url, ms in
            guard let self, self.capture === c else {
                if let url { try? FileManager.default.removeItem(at: url) }
                return
            }
            self.capture = nil
            self.stopping = false
            self.live = false
            guard let url, ms >= 800 else {
                if let url { try? FileManager.default.removeItem(at: url) }
                self.close()
                return
            }
            self.preview = Preview(url: url, durationMs: min(ms, Int(chatRoundMaxSeconds * 1000)))
        }
    }

    /// Sends the preview, or stops the recording and sends it (nothing for less than 0.8 s).
    func send() {
        if let p = preview {
            close()
            hand(p.url, ms: p.durationMs)
            return
        }
        guard let c = capture, !stopping else { return }
        capture = nil
        close()
        c.finish { [weak self] url, ms in
            guard let url else { return }
            guard ms >= 800 else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            self?.hand(url, ms: min(ms, Int(chatRoundMaxSeconds * 1000)))
        }
    }

    func cancel() {
        if let p = preview { try? FileManager.default.removeItem(at: p.url) }
        close()
        guard let c = capture else { return }
        capture = nil
        c.cancel()
    }

    func flip() {
        capture?.flip { [weak self] front in self?.front = front }
    }

    private func close() {
        active = false
        live = false
        level = 0
        locked = false
        elapsed = 0
        preview = nil
        stopping = false
    }

    private func hand(_ url: URL, ms: Int) {
        let file = ChatOutgoingFile(
            url: url, contentType: "video/mp4", kind: .round, filename: "round.mp4",
            width: ChatRoundCapture.side, height: ChatRoundCapture.side, durationMs: ms
        )
        onFinished?(file)
    }
}

/// The capture session and the writer; everything runs on its own serial queue, results come back
/// on the main actor.
final class ChatRoundCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let side = 480

    let session = AVCaptureSession()
    /// Seconds recorded (about 10 times a second).
    var onElapsed: (@MainActor (Double) -> Void)?
    /// A minute is up.
    var onLimit: (@MainActor () -> Void)?
    /// The microphone's loudness 0…1 (about 16 times a second).
    var onLevel: (@MainActor (Double) -> Void)?

    private let queue = DispatchQueue(label: "org.cordice.round")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var front = true
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var audioIn: AVAssetWriterInput?
    private var startPTS: CMTime?
    private var lastPTS = CMTime.zero
    private var lastReported: Double = -1
    private var lastLevelAt: Double = -1
    private var recording = false
    private var limitHit = false

    func prepare(url: URL, done: @escaping @MainActor (Bool, Bool) -> Void) {
        queue.async {
            let ok = self.configure() && self.makeWriter(url)
            if ok {
                self.recording = true
                self.session.startRunning()
            }
            let running = ok && self.session.isRunning
            if !running { self.recording = false }
            let front = self.front
            Task { @MainActor in done(running, front) }
        }
    }

    private func configure() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else if session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        }
        guard let camera = Self.camera(front: true) ?? Self.camera(front: false),
              let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return false }
        session.addInput(input)
        videoInput = input
        front = camera.position == .front
        if let mic = AVCaptureDevice.default(for: .audio),
           let audio = try? AVCaptureDeviceInput(device: mic), session.canAddInput(audio) {
            session.addInput(audio)
        }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(videoOutput) else { return false }
        session.addOutput(videoOutput)
        audioOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        orient()
        return true
    }

    /// Portrait frames; the front camera mirrored (what the person saw in the preview).
    private func orient() {
        guard let c = videoOutput.connection(with: .video) else { return }
        if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        if c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = front
        }
    }

    private func makeWriter(_ url: URL) -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        w.shouldOptimizeForNetworkUse = true
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Self.side,
            AVVideoHeightKey: Self.side,
            // Crops the 3:4 portrait frames to the centre square.
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ] as [String: Any],
        ])
        video.expectsMediaDataInRealTime = true
        guard w.canAdd(video) else { return false }
        w.add(video)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 44_100,
            AVEncoderBitRateKey: 64_000,
        ])
        audio.expectsMediaDataInRealTime = true
        if w.canAdd(audio) {
            w.add(audio)
            audioIn = audio
        }
        writer = w
        videoIn = video
        return true
    }

    private static func camera(front: Bool) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back)
    }

    // MARK: Frames (on `queue`)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard recording, let writer else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if output === videoOutput {
            if startPTS == nil {
                guard writer.status == .unknown, writer.startWriting() else { return }
                writer.startSession(atSourceTime: pts)
                startPTS = pts
            }
            guard writer.status == .writing, let input = videoIn, input.isReadyForMoreMediaData, let start = startPTS else { return }
            if input.append(sampleBuffer) { lastPTS = pts }
            let seconds = CMTimeSubtract(pts, start).seconds
            if seconds - lastReported >= 0.1 {
                lastReported = seconds
                if let cb = onElapsed { Task { @MainActor in cb(seconds) } }
            }
            if seconds >= chatRoundMaxSeconds, !limitHit {
                limitHit = true
                if let cb = onLimit { Task { @MainActor in cb() } }
            }
        } else if output === audioOutput {
            let at = pts.seconds
            if at.isFinite, abs(at - lastLevelAt) >= 0.06, let channel = connection.audioChannels.first, let cb = onLevel {
                lastLevelAt = at
                // dB → a soft 0…1 curve (as the voice recorder's).
                let v = max(0, min(1, sqrt(pow(10, Double(channel.averagePowerLevel) / 20))))
                Task { @MainActor in cb(v) }
            }
            guard startPTS != nil, writer.status == .writing, let input = audioIn, input.isReadyForMoreMediaData else { return }
            input.append(sampleBuffer)
        }
    }

    // MARK: Control

    /// Front ⇄ back while recording (the writer keeps going; the frames keep their size).
    func flip(done: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            guard let current = self.videoInput,
                  let camera = Self.camera(front: !self.front),
                  let next = try? AVCaptureDeviceInput(device: camera) else { return }
            self.session.beginConfiguration()
            self.session.removeInput(current)
            if self.session.canAddInput(next) {
                self.session.addInput(next)
                self.videoInput = next
                self.front = camera.position == .front
            } else {
                self.session.addInput(current)
            }
            self.session.commitConfiguration()
            self.orient()
            let front = self.front
            Task { @MainActor in done(front) }
        }
    }

    /// Stops; `done` gets the file and its length in ms (nil: nothing was written).
    func finish(done: @escaping @MainActor (URL?, Int) -> Void) {
        queue.async {
            self.recording = false
            self.session.stopRunning()
            let ms = self.startPTS.map { Int(CMTimeSubtract(self.lastPTS, $0).seconds * 1000) } ?? 0
            guard let w = self.writer, w.status == .writing else {
                if let w = self.writer { try? FileManager.default.removeItem(at: w.outputURL) }
                Task { @MainActor in done(nil, 0) }
                return
            }
            self.videoIn?.markAsFinished()
            self.audioIn?.markAsFinished()
            w.finishWriting {
                let url = w.status == .completed ? w.outputURL : nil
                if url == nil { try? FileManager.default.removeItem(at: w.outputURL) }
                Task { @MainActor in done(url, ms) }
            }
        }
    }

    func cancel() {
        queue.async {
            self.recording = false
            self.session.stopRunning()
            if let w = self.writer {
                if w.status == .writing { w.cancelWriting() }
                try? FileManager.default.removeItem(at: w.outputURL)
            }
            self.writer = nil
        }
    }
}

/// The camera preview (aspect fill, portrait).
struct ChatCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = session
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        if view.previewLayer.session !== session { view.previewLayer.session = session }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let c = previewLayer.connection, c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 {
                c.videoRotationAngle = 90
            }
        }
    }
}

/// Over the chat — not over the composer — while recording a video message (Android
/// `RoundRecordingOverlay`): the camera in a circle that grows out of the record button, a ring for
/// the minute and the switch-camera button on it; after «Стоп» the recording loops in the circle (a
/// tap turns its sound on / off). The controls are in the composer below.
struct ChatRoundRecordingOverlay: View {
    let recorder: ChatRoundRecorder
    @State private var grow: CGFloat = 0.6

    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width * 0.8, geo.size.height * 0.72, 360)
            ZStack {
                ZStack {
                    Group {
                        if let preview = recorder.preview {
                            ChatRoundPreviewLoop(url: preview.url)
                        } else if let session = recorder.session {
                            // Double tap: the other camera (Telegram).
                            ChatCameraPreview(session: session)
                                .contentShape(Circle())
                                .onTapGesture(count: 2) {
                                    if recorder.live && !recorder.stopping { recorder.flip() }
                                }
                        } else {
                            Color.black
                        }
                    }
                    .frame(width: d, height: d)
                    .background(Color.black)
                    .clipShape(Circle())
                    if !recorder.live && recorder.preview == nil {
                        ProgressView().controlSize(.large).tint(.white)
                    }
                    Circle()
                        .stroke(Color.white.opacity(0.08), lineWidth: 3)
                        .frame(width: d + 12, height: d + 12)
                    Circle()
                        .trim(from: 0, to: max(0.001, min(1, ringShare)))
                        .stroke(recorder.preview != nil ? Color.white : Cd.danger, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: d + 12, height: d + 12)
                        .animation(.linear(duration: 0.1), value: recorder.elapsed)
                }
                .overlay(alignment: .bottomTrailing) {
                    if recorder.live && recorder.preview == nil && !recorder.stopping {
                        Button {
                            recorder.flip()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Color.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: -6, y: -6)
                        .accessibilityLabel("Другая камера")
                        .accessibilityHint("Или дважды коснитесь круга")
                    }
                }
                .scaleEffect(grow)
                .opacity(Double((grow - 0.6) / 0.4))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background { Color.black.opacity(0.92).ignoresSafeArea(.all, edges: .top) }
        .contentShape(Rectangle())
        .onAppear {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.7)) { grow = 1 }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: recorder.locked) { _, now in now }
        .sensoryFeedback(.selection, trigger: recorder.front)
        .sensoryFeedback(.success, trigger: recorder.preview != nil) { _, now in now }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(recorder.preview != nil ? "Запись видеосообщения, просмотр" : "Идёт запись видеосообщения")
    }

    private var ringShare: Double {
        if let p = recorder.preview { return Double(p.durationMs) / 1000 / chatRoundMaxSeconds }
        return recorder.elapsed / chatRoundMaxSeconds
    }
}

/// The recorded video in the preview: loops silently; a tap turns the sound on / off.
private struct ChatRoundPreviewLoop: View {
    let url: URL
    @State private var player = AVPlayer()
    /// Muted at first (Telegram); a tap turns the sound on.
    @State private var sound = false
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        ChatPlayerLayerView(player: player)
            .overlay {
                if !sound {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .background(Color.black.opacity(0.5), in: Circle())
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { sound.toggle() }
            .onChange(of: sound) { _, on in player.isMuted = !on }
            .onAppear {
                let item = AVPlayerItem(url: url)
                player.replaceCurrentItem(with: item)
                player.actionAtItemEnd = .none
                player.isMuted = !sound
                let p = player
                endObserver = NotificationCenter.default.addObserver(
                    forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
                ) { _ in
                    MainActor.assumeIsolated {
                        p.seek(to: .zero)
                        p.play()
                    }
                }
                let session = AVAudioSession.sharedInstance()
                if session.category != .playAndRecord {
                    try? session.setCategory(.playback, mode: .moviePlayback)
                }
                try? session.setActive(true)
                player.play()
            }
            .onDisappear {
                player.pause()
                player.replaceCurrentItem(with: nil)
                if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
                endObserver = nil
            }
            .accessibilityLabel(sound ? "Звук включён" : "Звук выключен")
            .accessibilityHint("Нажмите — переключить звук")
            .accessibilityAddTraits(.isButton)
    }
}

/// The composer while holding the camera button: the red dot, the timer and «‹ Влево — отмена».
struct ChatRoundHoldTrack: View {
    let recorder: ChatRoundRecorder
    var dragX: CGFloat

    var body: some View {
        let ms = Int(recorder.elapsed * 1000)
        HStack(spacing: 10) {
            Image(systemName: "circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(recorder.live ? Cd.danger : Cd.inkFaint)
                .symbolEffect(.pulse, options: .repeating, isActive: recorder.live)
            Text(recorder.live ? String(format: "%d:%02d,%d", ms / 60000, ms / 1000 % 60, ms / 100 % 10) : "Камера…")
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(Cd.ink)
                .monospacedDigit()
            Text("‹ Влево — отмена")
                .font(.onest(13.5, .semibold, relativeTo: .footnote))
                .foregroundStyle(dragX < -70 ? Cd.danger : Cd.inkFaint)
                .lineLimit(1)
                .fixedSize()
                .offset(x: max(-60, min(0, dragX) * 0.5))
                .opacity(1 + Double(max(-110, min(0, dragX))) / 160)
                .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Идёт запись видеосообщения")
    }
}

/// A locked video message in the composer: delete, the timer (or «Видеосообщение · 0:12» once
/// stopped) and «стоп»; the composer's main button sends.
struct ChatRoundLockedBar: View {
    let recorder: ChatRoundRecorder

    var body: some View {
        let ms = recorder.preview?.durationMs ?? Int(recorder.elapsed * 1000)
        let clock = String(format: "%d:%02d", ms / 60000, ms / 1000 % 60)
        HStack(spacing: 8) {
            Button {
                recorder.cancel()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Cd.danger)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .cdGlass(Circle(), interactive: true)
            .accessibilityLabel("Удалить видеосообщение")
            HStack(spacing: 8) {
                if recorder.preview == nil {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Cd.danger)
                        .symbolEffect(.pulse, options: .repeating, isActive: !recorder.stopping)
                    Text(clock)
                        .font(.system(size: 15, design: .monospaced))
                        .monospacedDigit()
                } else {
                    Text("Видеосообщение · \(clock)")
                        .font(.onest(15, relativeTo: .body))
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Cd.ink)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 44)
            .cdGlassCapsule()
            if recorder.preview == nil {
                Button {
                    recorder.stop()
                } label: {
                    ZStack {
                        if recorder.stopping {
                            ProgressView().tint(Cd.danger)
                        } else {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(Cd.danger)
                                .frame(width: 14, height: 14)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .cdGlass(Circle(), interactive: true)
                .disabled(recorder.stopping || !recorder.live)
                .accessibilityLabel("Остановить и посмотреть")
            }
        }
    }
}
