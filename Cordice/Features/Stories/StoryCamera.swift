import AVFoundation
import CordiceKit
import SwiftUI
import UIKit

/// The longest story video, as in Telegram.
enum StoriesLimits {
    static let maxVideoSeconds: Double = 60
}

/// The story camera's capture session: preview, photo, and video up to 60 s (the movie output's
/// own limit plus a timer as a second guard). Delegate callbacks come back on the main queue.
final class StoriesCamera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    enum Access {
        case unknown
        case granted
        case denied
    }

    let session = AVCaptureSession()
    private let stillOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "org.cordice.story-camera")
    private var guardTimer: DispatchWorkItem?

    @Published var access: Access = .unknown
    @Published var front = false
    @Published var videoOK = true
    @Published var recording = false
    @Published var recordStart: Date?
    @Published var busy = false
    @Published var error: String?

    var onPhoto: ((UIImage) -> Void)?
    var onVideo: ((URL) -> Void)?

    // MARK: Lifecycle

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            access = .granted
            askMicrophoneThenConfigure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.access = ok ? .granted : .denied
                    if ok { self.askMicrophoneThenConfigure() }
                }
            }
        default:
            access = .denied
        }
    }

    func stop() {
        if movieOutput.isRecording { movieOutput.stopRecording() }
        let session = self.session
        queue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    func flip() {
        guard !recording else { return }
        front.toggle()
        configure()
    }

    private func askMicrophoneThenConfigure() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async { self?.configure() }
            }
        } else {
            configure()
        }
    }

    private func configure() {
        let front = self.front
        let session = self.session
        let stillOutput = self.stillOutput
        let movieOutput = self.movieOutput
        queue.async { [weak self] in
            session.beginConfiguration()
            session.sessionPreset = .high
            for input in session.inputs { session.removeInput(input) }
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back),
                  let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
                session.commitConfiguration()
                DispatchQueue.main.async { self?.error = "Камера недоступна" }
                return
            }
            session.addInput(input)
            if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
               let mic = AVCaptureDevice.default(for: .audio),
               let audio = try? AVCaptureDeviceInput(device: mic), session.canAddInput(audio) {
                session.addInput(audio)
            }
            if !session.outputs.contains(stillOutput), session.canAddOutput(stillOutput) {
                session.addOutput(stillOutput)
            }
            var videoOK = session.outputs.contains(movieOutput)
            if !videoOK, session.canAddOutput(movieOutput) {
                session.addOutput(movieOutput)
                videoOK = true
            }
            movieOutput.maxRecordedDuration = CMTime(seconds: StoriesLimits.maxVideoSeconds, preferredTimescale: 600)
            for connection in [stillOutput.connection(with: .video), movieOutput.connection(with: .video)].compactMap({ $0 }) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = front
                }
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            DispatchQueue.main.async {
                self?.videoOK = videoOK
                self?.error = nil
            }
        }
    }

    // MARK: Photo

    func takePhoto() {
        guard !busy, !recording else { return }
        busy = true
        let settings = AVCapturePhotoSettings()
        stillOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photo.fileDataRepresentation().flatMap { UIImage(data: $0) }
        DispatchQueue.main.async {
            self.busy = false
            if let image, error == nil {
                self.onPhoto?(image)
            } else {
                self.error = "Не получилось снять фото"
            }
        }
    }

    // MARK: Video

    func startRecording() {
        guard videoOK, !recording, !busy, !movieOutput.isRecording else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).mov")
        recording = true
        recordStart = Date()
        movieOutput.startRecording(to: url, recordingDelegate: self)
        // Belt and braces: never past 60 s even if the output's own limit is ignored.
        let item = DispatchWorkItem { [weak self] in self?.stopRecording() }
        guardTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + StoriesLimits.maxVideoSeconds + 0.3, execute: item)
    }

    func stopRecording() {
        guardTimer?.cancel()
        guardTimer = nil
        if movieOutput.isRecording { movieOutput.stopRecording() }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        // Reaching the 60 s limit ends with an «error» that still means a good file.
        let finished = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        let size = (try? FileManager.default.attributesOfItem(atPath: outputFileURL.path)[.size] as? Int) ?? 0
        DispatchQueue.main.async {
            self.guardTimer?.cancel()
            self.guardTimer = nil
            self.recording = false
            self.recordStart = nil
            if finished && size > 0 {
                self.onVideo?(outputFileURL)
            } else {
                self.error = "Не получилось записать видео"
            }
        }
    }
}

/// The camera picture, filling its frame.
struct StoriesCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> StoriesPreviewLayerView {
        let view = StoriesPreviewLayerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        if let c = view.previewLayer.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        return view
    }

    func updateUIView(_ view: StoriesPreviewLayerView, context: Context) {}
}

final class StoriesPreviewLayerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

/// The story camera (Telegram): full-screen preview; the shutter takes a photo on tap and records
/// video while held (or on tap in «Видео» mode) with a ring that fills up to 60 s and stops there.
/// Gallery on the left, flip on the right. Without the camera permission it offers the gallery.
struct StoriesCameraScreen: View {
    var onPhoto: (UIImage) -> Void
    var onVideo: (URL) -> Void
    var onGallery: () -> Void
    var onClose: () -> Void

    @StateObject private var camera = StoriesCamera()
    @State private var videoMode = false
    @State private var pressing = false
    @State private var heldRecording = false
    @State private var holdTask: Task<Void, Never>?
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.access {
            case .granted:
                StoriesCameraPreview(session: camera.session)
                    .ignoresSafeArea()
            case .denied:
                denied
            case .unknown:
                ProgressView().tint(.white)
            }
            VStack(spacing: 0) {
                topBar
                Spacer()
                if camera.access == .granted { controls }
            }
        }
        .onAppear {
            camera.onPhoto = onPhoto
            camera.onVideo = onVideo
            camera.start()
        }
        .onDisappear {
            holdTask?.cancel()
            camera.stop()
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: camera.recording)
    }

    private var topBar: some View {
        HStack {
            GlassIconButton(symbol: "xmark", label: camera.recording ? "Остановить" : "Закрыть", foreground: .white) {
                if camera.recording { camera.stopRecording() } else { onClose() }
            }
            Spacer()
            if camera.recording, let start = camera.recordStart {
                TimelineView(.periodic(from: start, by: 0.5)) { ctx in
                    let s = min(Int(StoriesLimits.maxVideoSeconds), max(0, Int(ctx.date.timeIntervalSince(start))))
                    HStack(spacing: 8) {
                        Circle().fill(Color(hex: 0xE5484D)).frame(width: 8, height: 8)
                        Text(String(format: "%d:%02d / 1:00", s / 60, s % 60))
                            .font(.onest(14, .semibold, relativeTo: .subheadline))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: Capsule())
                }
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var controls: some View {
        VStack(spacing: 14) {
            if let error = camera.error {
                Text(error)
                    .font(.cdFootnote)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack {
                GlassIconButton(symbol: "photo.on.rectangle", label: "Галерея", size: 50, foreground: .white, action: onGallery)
                    .disabled(camera.recording)
                    .opacity(camera.recording ? 0.4 : 1)
                Spacer()
                shutter
                Spacer()
                GlassIconButton(symbol: "arrow.triangle.2.circlepath.camera", label: "Сменить камеру", size: 50, foreground: .white) {
                    camera.flip()
                }
                .disabled(camera.recording)
                .opacity(camera.recording ? 0.4 : 1)
            }
            .padding(.horizontal, 28)
            if camera.videoOK && !camera.recording {
                HStack(spacing: 6) {
                    modeChip("Фото", on: !videoMode) { videoMode = false }
                    modeChip("Видео", on: videoMode) { videoMode = true }
                }
            }
            if !camera.recording {
                Text(videoMode ? "Нажмите, чтобы начать запись · до 60 секунд" : "Нажмите — фото, удерживайте — видео до 60 секунд")
                    .font(.cdCaption)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 18)
    }

    private func modeChip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.onest(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(on ? Color(hex: 0x111111) : .white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(on ? Color.white : Color.black.opacity(0.35), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// White ring; red core while recording, with the 60 s progress drawn on the ring.
    private var shutter: some View {
        let red = Color(hex: 0xE5484D)
        return ZStack {
            Circle()
                .stroke(.white.opacity(camera.recording ? 0.35 : 1), lineWidth: 5)
                .frame(width: 80, height: 80)
            if camera.recording, let start = camera.recordStart {
                TimelineView(.animation) { ctx in
                    let p = min(1, ctx.date.timeIntervalSince(start) / StoriesLimits.maxVideoSeconds)
                    Circle()
                        .trim(from: 0, to: p)
                        .stroke(red, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 80, height: 80)
                }
            }
            RoundedRectangle(cornerRadius: camera.recording ? 8 : 31, style: .continuous)
                .fill(camera.recording || videoMode ? red : .white)
                .frame(width: camera.recording ? 30 : 62, height: camera.recording ? 30 : 62)
                .animation(Cd.Motion.base, value: camera.recording)
        }
        .frame(width: 84, height: 84)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressing else { return }
                    pressing = true
                    heldRecording = false
                    guard !videoMode, camera.videoOK, !camera.recording else { return }
                    holdTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled, pressing else { return }
                        heldRecording = true
                        camera.startRecording()
                    }
                }
                .onEnded { _ in
                    pressing = false
                    holdTask?.cancel()
                    holdTask = nil
                    if heldRecording {
                        heldRecording = false
                        camera.stopRecording()
                    } else if videoMode {
                        if camera.recording { camera.stopRecording() } else { camera.startRecording() }
                    } else {
                        camera.takePhoto()
                    }
                }
        )
        .accessibilityElement()
        .accessibilityLabel(videoMode ? (camera.recording ? "Остановить запись" : "Начать запись") : "Снять фото")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if videoMode {
                if camera.recording { camera.stopRecording() } else { camera.startRecording() }
            } else {
                camera.takePhoto()
            }
        }
    }

    private var denied: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.fill")
                .font(.system(size: 40))
                .foregroundStyle(.white)
            Text("Нет доступа к камере")
                .font(.onest(18, .bold, relativeTo: .headline))
                .foregroundStyle(.white)
            Text("Разрешите камеру, чтобы снять историю, или выберите фото и видео из галереи.")
                .font(.cdSubhead)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.bottom, 8)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text("Открыть настройки")
                    .font(.cdHeadline)
                    .frame(minWidth: 200, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(Cd.accent)
            Button(action: onGallery) {
                Text("Из галереи")
                    .font(.cdHeadline)
                    .foregroundStyle(.white)
                    .frame(minWidth: 200, minHeight: 44)
            }
            .buttonStyle(.glass)
        }
        .padding(32)
    }
}

/// A gallery video longer than 60 s: pick which minute to keep (a frame of the start is shown),
/// or choose another file. Nothing longer than 60 s gets published.
struct StoriesTrimSheet: View {
    let url: URL
    let durationMs: Int
    var onDone: (URL) -> Void
    var onOther: () -> Void

    @State private var start: Double = 0
    @State private var frame: UIImage?
    @State private var busy = false
    @State private var failed = false

    private var maxStartMs: Int { max(0, durationMs - Int(StoriesLimits.maxVideoSeconds * 1000)) }
    private var startMs: Int { Int(start * Double(maxStartMs)) }

    var body: some View {
        VStack(spacing: 12) {
            Text("Видео длиннее минуты")
                .font(.onest(19, .bold, relativeTo: .title3))
                .foregroundStyle(Cd.ink)
                .padding(.top, 22)
            Text("В историю помещается до 60 секунд — выберите, какую минуту оставить.")
                .font(.cdSubhead)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x121722))
                if let frame {
                    Image(uiImage: frame).resizable().scaledToFill()
                } else {
                    Image(systemName: "play.fill").foregroundStyle(.white)
                }
            }
            .frame(width: 120, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("\(Self.clock(startMs)) – \(Self.clock(startMs + 60_000))  из \(Self.clock(durationMs))")
                .font(.cdHeadline)
                .monospacedDigit()
                .foregroundStyle(Cd.ink)
            if maxStartMs > 0 {
                Slider(value: $start, in: 0...1)
                    .tint(Cd.accent)
                    .disabled(busy)
                    .padding(.horizontal, 20)
            }
            if failed {
                Text("Не получилось обрезать это видео. Выберите другое.")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.danger)
                    .multilineTextAlignment(.center)
            }
            PrimaryButton(title: busy ? "Обрезаем…" : "Обрезать до 60 секунд", isLoading: busy, isEnabled: !busy && !failed) {
                trim()
            }
            .padding(.horizontal, 16)
            SecondaryButton(title: "Выбрать другое", action: onOther)
                .disabled(busy)
                .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(Cd.n2)
        .interactiveDismissDisabled(busy)
        .task(id: startMs / 1000) { await loadFrame() }
    }

    private static func clock(_ ms: Int) -> String {
        let s = max(0, ms / 1000)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func loadFrame() async {
        try? await Task.sleep(nanoseconds: 200_000_000)
        guard !Task.isCancelled else { return }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        if let result = try? await generator.image(at: CMTime(value: CMTimeValue(startMs), timescale: 1000)) {
            frame = UIImage(cgImage: result.image)
        }
    }

    /// Cuts 60 s from the chosen start without re-encoding (passthrough).
    private func trim() {
        busy = true
        let source = url
        let range = CMTimeRange(
            start: CMTime(value: CMTimeValue(startMs), timescale: 1000),
            duration: CMTime(seconds: StoriesLimits.maxVideoSeconds, preferredTimescale: 600)
        )
        Task {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).mov")
            guard let export = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough) else {
                busy = false
                failed = true
                return
            }
            export.timeRange = range
            do {
                try await export.export(to: out, as: .mov)
                busy = false
                onDone(out)
            } catch {
                busy = false
                failed = true
            }
        }
    }
}
