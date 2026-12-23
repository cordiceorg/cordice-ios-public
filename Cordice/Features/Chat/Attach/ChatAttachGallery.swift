import AVFoundation
import Photos
import SwiftUI

/// «Галерея» of the attach sheet: the latest photos and videos in three columns, the live camera
/// first. The circle at a cell's corner picks it (numbered in the order picked, up to ten); a tap on
/// the picture opens it large in «Перед отправкой».
struct ChatAttachGallery: View {
    @Environment(\.openURL) private var openURL
    let library: ChatPhotoLibrary
    @Binding var picked: [String]
    /// The camera or «Перед отправкой» is up: the live preview lets go of the camera.
    var cameraPaused: Bool
    var onCamera: () -> Void
    var onOpen: (String) -> Void
    var onSystemPicker: () -> Void

    static let limit = 10
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        Group {
            switch library.access {
            case .unknown:
                ProgressView().tint(Cd.inkFaint).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .denied:
                denied
            case .limited, .full:
                grid
            }
        }
        .task { await library.start() }
        .onDisappear { library.stop() }
    }

    private var grid: some View {
        ScrollView {
            if library.access == .limited {
                limitedBanner
            }
            LazyVGrid(columns: columns, spacing: 2) {
                square { ChatCameraCell(paused: cameraPaused, action: onCamera) }
                ForEach(0..<library.assets.count, id: \.self) { i in
                    let asset = library.assets.object(at: i)
                    let id = asset.localIdentifier
                    square {
                        ChatAssetCell(
                            asset: asset, images: library.images,
                            order: picked.firstIndex(of: id).map { $0 + 1 },
                            full: picked.count >= Self.limit
                        ) {
                            toggle(id)
                        } open: {
                            onOpen(id)
                        }
                    }
                    // A new photo shifts the indexes: the cell follows its asset, not its place.
                    .id(id)
                }
            }
            // Room for the floating tab bar.
            .padding(.bottom, 8)
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: picked)
    }

    /// A square cell as wide as its column.
    private func square<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { content() }
            .clipped()
    }

    private var limitedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo.badge.checkmark")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
            Text("Cordice видит только выбранные вами фото")
                .font(.onest(13.5, relativeTo: .footnote))
                .foregroundStyle(Cd.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Изменить") { library.changeLimitedSelection() }
                .font(.onest(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Cd.accentInk)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var denied: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(Cd.inkFaint)
            Text("Нет доступа к фото")
                .font(.onest(17, .semibold, relativeTo: .headline))
                .foregroundStyle(Cd.ink)
            Text("Разрешите доступ в настройках, чтобы ваши снимки были здесь. Или выберите их в системной галерее — для неё доступ не нужен.")
                .font(.onest(14, relativeTo: .subheadline))
                .foregroundStyle(Cd.inkFaint)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Открыть настройки") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.glass)
                Button("Выбрать фото", action: onSystemPicker)
                    .buttonStyle(.glassProminent)
                    .tint(Cd.accent)
            }
            .font(.onest(15, .semibold, relativeTo: .subheadline))
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggle(_ id: String) {
        if let i = picked.firstIndex(of: id) {
            picked.remove(at: i)
        } else if picked.count < Self.limit {
            picked.append(id)
        }
    }
}

/// One photo / video of the grid: the thumbnail, the video's length, the pick circle.
private struct ChatAssetCell: View {
    let asset: PHAsset
    let images: PHCachingImageManager
    /// 1-based place in the selection, nil when not picked.
    var order: Int?
    /// Ten are picked: the others can't be.
    var full: Bool
    var toggle: () -> Void
    var open: () -> Void

    @State private var image: UIImage?
    @State private var request: PHImageRequestID?
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Rectangle().fill(Cd.n3)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            }
            .overlay(alignment: .bottomLeading) {
                if asset.mediaType == .video {
                    Text(Self.duration(asset.duration))
                        .font(.onest(12, .semibold, relativeTo: .caption2))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .padding(6)
                }
            }
            .overlay {
                if order != nil { Rectangle().fill(Color.black.opacity(0.18)) }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .overlay(alignment: .topTrailing) { circle }
            .onAppear { load(side: geo.size.width) }
        }
        .clipped()
        .onDisappear {
            if let request { images.cancelImageRequest(request) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(asset.mediaType == .video ? "Видео, \(Self.duration(asset.duration))" : "Фото")
        .accessibilityValue(order.map { "Выбрано, \($0)" } ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: order == nil ? "Выбрать" : "Убрать из выбранных", toggle)
        .accessibilityAction(.default, open)
    }

    private var circle: some View {
        Button(action: toggle) {
            ZStack {
                if let order {
                    Circle().fill(Cd.accent)
                    Text("\(order)")
                        .font(.onest(13, .bold, relativeTo: .caption))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                } else {
                    Circle().fill(Color.black.opacity(0.18))
                }
                Circle().strokeBorder(Color.white, lineWidth: 1.6)
            }
            .frame(width: 24, height: 24)
            .shadow(color: .black.opacity(0.25), radius: 2)
            .opacity(full && order == nil ? 0.45 : 1)
            // A finger-sized target around the small circle.
            .padding(7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Cd.Motion.bouncy, value: order)
    }

    private func load(side: CGFloat) {
        guard image == nil, request == nil else { return }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let px = max(1, side) * scale
        // Twice when needed: a quick degraded copy, then the sharp one (both on the main queue).
        request = images.requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFill, options: options) { img, _ in
            if let img { image = img }
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The first cell: the back camera, live (only when access was already given — the grid never
/// asks for the camera by itself); a tap opens the camera.
private struct ChatCameraCell: View {
    var paused: Bool
    var action: () -> Void
    @State private var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized

    var body: some View {
        Button(action: action) {
            ZStack {
                Rectangle().fill(Cd.n4)
                if allowed && UIImagePickerController.isSourceTypeAvailable(.camera) {
                    ChatAttachCameraPreview(running: !paused)
                        .allowsHitTesting(false)
                }
                Image(systemName: "camera.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clipped()
        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
        .accessibilityLabel("Камера")
    }
}

/// A live picture of the back camera (no recording) for the camera cell.
private struct ChatAttachCameraPreview: UIViewRepresentable {
    var running: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = context.coordinator.session
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.set(running: running)
    }

    static func dismantleUIView(_ view: PreviewView, coordinator: Coordinator) {
        coordinator.set(running: false)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        // Portrait, as in the video-message camera (ChatCameraPreview).
        override func layoutSubviews() {
            super.layoutSubviews()
            if let c = previewLayer.connection, c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 {
                c.videoRotationAngle = 90
            }
        }
    }

    final class Coordinator {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "org.cordice.attach.camera")
        private var configured = false

        func set(running: Bool) {
            let session = session
            queue.async { [self] in
                if running {
                    if !configured {
                        configured = true
                        session.beginConfiguration()
                        session.sessionPreset = .medium
                        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                           let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                            session.addInput(input)
                        }
                        session.commitConfiguration()
                    }
                    if !session.isRunning { session.startRunning() }
                } else if session.isRunning {
                    session.stopRunning()
                }
            }
        }
    }
}
