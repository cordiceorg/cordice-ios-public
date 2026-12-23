import AVKit
import CordiceKit
import SwiftUI
import UIKit

// The full-screen media viewer, like Telegram's gallery: it zooms out of the picture in the bubble
// and back into it (the system zoom transition, whose source follows the page), pages through every
// photo and video of the chat (albums opened up), zooms with a real UIScrollView (pinch, double tap
// to the point), closes with a vertical swipe past Telegram's marks (a twelfth of the screen or
// 1000 pt/s) while the black fades, and keeps the caption and the actions at the bottom. Layer 20
// stays: an area of a photo is selected to reply to, and a quote's area opens zoomed in.

/// One page of the gallery: a message and which of its photos / videos.
struct ChatGalleryEntry: Identifiable {
    let message: ChatMessage
    let index: Int
    var id: String { chatGallerySourceID(message, index) }

    var media: MediaRef? {
        let list = photosOf(message)
        return list.indices.contains(index) ? list[index] : nil
    }

    /// Every photo and video of these messages, oldest first. A veiled message (spoiler, sensitive)
    /// joins only when it is the one opened: paging never uncovers what the chat still hides.
    static func all(in messages: [ChatMessage], opening start: ChatMessage) -> [ChatGalleryEntry] {
        var out: [ChatGalleryEntry] = []
        for m in messages where !m.isService && m.withheld == nil {
            let veiled = m.spoiler || m.sensitive != nil
            if veiled && m.id != start.id { continue }
            for (i, media) in photosOf(m).enumerated() where media.kind == .photo || media.kind == .video {
                out.append(ChatGalleryEntry(message: m, index: i))
            }
        }
        if !out.contains(where: { $0.message.id == start.id }) {
            out = photosOf(start).indices.map { ChatGalleryEntry(message: start, index: $0) }
        }
        return out
    }
}

/// The id a picture in a bubble and its gallery page share (the zoom transition's source).
func chatGallerySourceID(_ m: ChatMessage, _ index: Int) -> String {
    "\(m.nonce ?? String(m.id))-\(index)"
}

extension EnvironmentValues {
    /// The chat's namespace for the gallery's zoom transition (nil — no zoom, e.g. in a preview).
    @Entry var chatGalleryNamespace: Namespace.ID? = nil
}

extension View {
    /// Marks a picture in a bubble as the place the gallery zooms out of and back into.
    func chatGallerySource(_ m: ChatMessage, _ index: Int) -> some View {
        modifier(ChatGallerySourceModifier(id: chatGallerySourceID(m, index)))
    }
}

private struct ChatGallerySourceModifier: ViewModifier {
    @Environment(\.chatGalleryNamespace) private var namespace
    let id: String

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

private struct ChatGalleryZoomModifier: ViewModifier {
    let namespace: Namespace.ID?
    let id: String

    func body(content: Content) -> some View {
        if let namespace {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

/// What the gallery opens with.
struct ChatAlbumViewerItem: Identifiable {
    let message: ChatMessage
    var index: Int
    var region: [Double]?
    var selecting = false
    /// All the pages (the chat's media); empty — just this message's photos.
    var entries: [ChatGalleryEntry] = []
    var id: String { "\(message.id)-\(index)-\(selecting)" }
}

struct ChatAlbumViewer: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: ChatAlbumViewerItem
    var allowSave = true
    var namespace: Namespace.ID?
    /// Nil — no replying from here (shared media, a chat one can't write to).
    var onReply: ((ChatMessage, Int, [Double]?) -> Void)?

    private let entries: [ChatGalleryEntry]
    @State private var page: String
    @State private var selecting: Bool
    @State private var region: [Double]?
    @State private var picked: [Double]?
    @State private var dragFrom: CGPoint?
    @State private var dragTo: CGPoint?
    @State private var pull: CGFloat = 0
    @State private var pullVertical: Bool?
    @State private var chromeHidden = false
    @State private var zoomed = false
    @State private var captionOpen = false
    @State private var saving = false
    /// Originals the pages have loaded, for «Поделиться» / «Сохранить».
    @State private var loaded: [String: UIImage] = [:]
    @State private var screenHeight: CGFloat = 800

    init(
        item: ChatAlbumViewerItem, allowSave: Bool = true, namespace: Namespace.ID? = nil,
        onReply: ((ChatMessage, Int, [Double]?) -> Void)? = nil
    ) {
        self.item = item
        self.allowSave = allowSave
        self.namespace = namespace
        self.onReply = onReply
        let list = item.entries.isEmpty
            ? photosOf(item.message).indices.map { ChatGalleryEntry(message: item.message, index: $0) }
            : item.entries
        entries = list
        let startID = chatGallerySourceID(item.message, item.index)
        _page = State(initialValue: list.contains { $0.id == startID } ? startID : (list.first?.id ?? startID))
        _selecting = State(initialValue: item.selecting)
        _region = State(initialValue: item.region)
    }

    private var current: ChatGalleryEntry? { entries.first { $0.id == page } }
    private var currentNumber: Int { (entries.firstIndex { $0.id == page } ?? 0) + 1 }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                    .opacity(1.0 - Double(min(1, abs(pull) / (geo.size.height * 0.5))))
                    .ignoresSafeArea()
                TabView(selection: $page) {
                    ForEach(entries) { entry in
                        pageView(entry, height: geo.size.height)
                            .tag(entry.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
                if !chromeHidden && pull == 0 {
                    chrome
                        .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
        .preferredColorScheme(.dark)
        .statusBarHidden(chromeHidden)
        // Our own swipe-down closes it (Telegram's marks), not the zoom transition's.
        .interactiveDismissDisabled()
        .modifier(ChatGalleryZoomModifier(namespace: namespace, id: page))
        .onChange(of: page) { _, now in
            if region != item.region || now != chatGallerySourceID(item.message, item.index) { region = nil }
            picked = nil
            zoomed = false
            captionOpen = false
            if current?.media?.isMovie == true { selecting = false }
        }
    }

    // MARK: Pages

    @ViewBuilder
    private func pageView(_ entry: ChatGalleryEntry, height: CGFloat) -> some View {
        let isCurrent = entry.id == page
        if let media = entry.media {
            if media.isMovie {
                ZStack {
                    if isCurrent {
                        ChatRemoteVideo(media: media)
                            .padding(.top, ChatScreenInsets.top + 56)
                            .padding(.bottom, 90)
                    } else {
                        ChatVideoThumbnail(media: media)
                            .aspectRatio(contentMode: .fit)
                    }
                }
                .offset(y: isCurrent ? pull : 0)
                .simultaneousGesture(videoPull(height: height))
            } else if selecting && isCurrent {
                areaPage(media)
            } else {
                ChatGalleryPhotoPage(
                    media: media,
                    region: isCurrent ? region : nil,
                    onTap: {
                        if region != nil {
                            region = nil
                        } else {
                            withAnimation(Cd.Motion.base) { chromeHidden.toggle() }
                        }
                    },
                    onZoom: { if isCurrent { zoomed = $0 } },
                    onPull: { dy in if isCurrent { pull = dy } },
                    onPullEnd: { dy, vy in if isCurrent { endPull(dy, velocity: vy, height: height) } },
                    onLoaded: { loaded[entry.id] = $0 }
                )
                .offset(y: isCurrent ? pull : 0)
                .accessibilityLabel("Фото")
            }
        } else {
            Color.black
        }
    }

    /// Telegram's marks: a twelfth of the screen, or a flick faster than 1000 pt/s.
    private func endPull(_ dy: CGFloat, velocity vy: CGFloat, height: CGFloat) {
        if abs(dy) > height / 12 || abs(vy) > 1000 {
            dismiss()
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { pull = 0 }
        }
    }

    /// A vertical drag on a video page (the player has no scroll view to carry it).
    private func videoPull(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                if pullVertical == nil { pullVertical = abs(v.translation.height) > abs(v.translation.width) }
                if pullVertical == true { pull = v.translation.height }
            }
            .onEnded { v in
                if pullVertical == true {
                    let dt = v.predictedEndTranslation.height - v.translation.height
                    // predictedEnd ≈ translation + velocity / 4 (UIKit's deceleration): back to pt/s.
                    endPull(v.translation.height, velocity: dt * 4, height: height)
                }
                pullVertical = nil
            }
    }

    /// Layer 20: the photo laid out as is, with the drawn area over it.
    private func areaPage(_ media: MediaRef) -> some View {
        let ratio = media.width > 0 && media.height > 0 ? CGFloat(media.width) / CGFloat(media.height) : 1.3
        return GeometryReader { geo in
            let w = min(geo.size.width, geo.size.height * ratio)
            let h = w / ratio
            ZStack(alignment: .topLeading) {
                MediaImage(media: media, contentMode: .fit, pixels: nil)
                    .frame(width: w, height: h)
                if let shown = shownRect(w: w, h: h) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(.white, lineWidth: 2)
                        .frame(width: shown[2] * w, height: shown[3] * h)
                        .offset(x: shown[0] * w, y: shown[1] * h)
                }
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .gesture(selectDrag(w: w, h: h))
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    private func shownRect(w: CGFloat, h: CGFloat) -> [CGFloat]? {
        if let a = dragFrom, let b = dragTo {
            return [min(a.x, b.x) / w, min(a.y, b.y) / h, abs(b.x - a.x) / w, abs(b.y - a.y) / h]
        }
        return picked.map { $0.map { CGFloat($0) } }
    }

    private func selectDrag(w: CGFloat, h: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragFrom == nil { dragFrom = v.startLocation; picked = nil }
                dragTo = v.location
            }
            .onEnded { v in
                let a = v.startLocation, b = v.location
                let x = max(0, min(1, Double(min(a.x, b.x) / w)))
                let y = max(0, min(1, Double(min(a.y, b.y) / h)))
                let rw = min(1 - x, Double(abs(b.x - a.x) / w))
                let rh = min(1 - y, Double(abs(b.y - a.y) / h))
                picked = rw >= 0.04 && rh >= 0.04 ? [x, y, rw, rh] : nil
                dragFrom = nil
                dragTo = nil
            }
    }

    // MARK: Chrome

    private var chrome: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.top, ChatScreenInsets.top + 6)
                .background(alignment: .top) {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: ChatScreenInsets.top + 110)
                        .allowsHitTesting(false)
                }
            Spacer(minLength: 0)
            bottom
                .background(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                        .padding(.top, -40)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            // 44 pt glass circles (Telegram's viewer): easy to hit over any photo.
            GlassIconButton(symbol: "xmark", label: "Закрыть", foreground: .white) { dismiss() }
            if let m = current?.message {
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.users.name(m.authorID))
                        .font(.onest(15, .semibold, relativeTo: .headline))
                        .lineLimit(1)
                    Text(entries.count > 1
                        ? "\(currentNumber) из \(entries.count) · \(RuFormat.day(m.createdAt)), \(RuFormat.time(m.createdAt))"
                        : "\(RuFormat.day(m.createdAt)), \(RuFormat.time(m.createdAt))")
                        .font(.onest(12, relativeTo: .caption))
                        .monospacedDigit()
                        .opacity(0.7)
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.4), radius: 4)
            }
            Spacer()
            if onReply != nil, let media = current?.media, !media.isMovie {
                GlassIconButton(
                    symbol: selecting ? "viewfinder.circle.fill" : "viewfinder",
                    label: selecting ? "Не выделять" : "Выделить часть фото",
                    foreground: .white
                ) {
                    selecting.toggle()
                    picked = nil
                    region = nil
                }
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var bottom: some View {
        VStack(spacing: 10) {
            if selecting, let picked, let entry = current {
                Button {
                    onReply?(entry.message, entry.index, picked)
                    dismiss()
                } label: {
                    Label("Ответить на выделенное", systemImage: "arrowshape.turn.up.left")
                        .font(.onest(15, .semibold, relativeTo: .body))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Cd.accent, in: Capsule())
                        .foregroundStyle(.white)
                }
            } else if selecting || region != nil {
                Text(selecting ? "Выделите часть фото" : "Нажмите, чтобы увидеть фото целиком")
                    .font(.onest(13, relativeTo: .footnote))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.6), in: Capsule())
            } else if let text = current?.message.text, !text.isEmpty, !zoomed {
                caption(text)
            }
            if !selecting {
                actionBar
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// The caption: three lines, a tap shows all of it (scrolling past 40 % of the screen).
    @ViewBuilder
    private func caption(_ text: String) -> some View {
        let label = Text(text)
            .font(.onest(15, relativeTo: .body))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if captionOpen {
                ScrollView { label }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: screenHeight * 0.4)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                label.lineLimit(3)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 3)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(Cd.Motion.base) { captionOpen.toggle() } }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            if allowSave, let entry = current, let image = loaded[entry.id], entry.media?.isMovie == false {
                ShareLink(item: Image(uiImage: image), preview: SharePreview("Фото", image: Image(uiImage: image))) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .cdGlass(Circle(), interactive: true)
                .accessibilityLabel("Поделиться")
            }
            Spacer()
            if let onReply, let entry = current {
                GlassIconButton(symbol: "arrowshape.turn.up.left", label: "Ответить на это фото", foreground: .white) {
                    onReply(entry.message, entry.index, nil)
                    dismiss()
                }
            }
            if allowSave {
                Button {
                    save()
                } label: {
                    ZStack {
                        if saving {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "arrow.down.to.line")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(saving)
                .cdGlass(Circle(), interactive: true)
                .accessibilityLabel("Сохранить в галерею")
            }
        }
    }

    private func save() {
        guard let entry = current, let media = entry.media, !saving else { return }
        if !media.isMovie {
            if let image = loaded[entry.id] {
                UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                app.showToast("Сохранено в галерею")
            } else {
                Task { await saveAlbumPhoto(media, app: app) }
            }
            return
        }
        saving = true
        let client = app.connection.client
        Task {
            defer { saving = false }
            do {
                let url = try await MediaCache.shared.file(media, client: client)
                UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
                app.showToast("Сохранено в галерею")
            } catch {
                app.showToast("Не получилось сохранить", error: true)
            }
        }
    }
}

// MARK: - A photo page

/// Loads the photo (the feed's copy at once, the original over it) into the zooming scroll view.
private struct ChatGalleryPhotoPage: View {
    @Environment(AppModel.self) private var app
    let media: MediaRef
    var region: [Double]?
    var onTap: () -> Void
    var onZoom: (Bool) -> Void
    var onPull: (CGFloat) -> Void
    var onPullEnd: (CGFloat, CGFloat) -> Void
    var onLoaded: (UIImage) -> Void

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            ChatZoomableImage(
                image: image, region: region,
                onTap: onTap, onZoom: onZoom, onPull: onPull, onPullEnd: onPullEnd
            )
            if image == nil {
                if failed {
                    VStack(spacing: 10) {
                        Image(systemName: "photo").font(.system(size: 34)).foregroundStyle(.white.opacity(0.6))
                        Text("Фото не загрузилось").font(.cdSubhead).foregroundStyle(.white.opacity(0.8))
                    }
                } else {
                    ProgressView().tint(.white)
                }
            }
        }
        .task(id: media.fileID) {
            if let local = media.localFile, let img = await MediaCache.decode(local, maxPixel: 4096) {
                image = img
                onLoaded(img)
                return
            }
            // Layer 22: the feed's copy ("x" / "m") at once, the original over it when it comes.
            image = MediaCache.shared.anyCachedImage(media, preferring: nil)
            do {
                let full = try await MediaCache.shared.image(media, client: app.connection.client)
                image = full
                onLoaded(full)
            } catch {
                if image == nil { failed = true }
            }
        }
    }
}

/// A UIScrollView that zooms a picture like Telegram's gallery: pinch 1…4×, double tap zooms to the
/// point (until the picture fills the screen, at least 2×) and back, and at 1× a vertical pan is
/// handed out as the swipe that closes the viewer.
private struct ChatZoomableImage: UIViewRepresentable {
    var image: UIImage?
    var region: [Double]?
    var onTap: () -> Void
    var onZoom: (Bool) -> Void
    var onPull: (CGFloat) -> Void
    var onPullEnd: (CGFloat, CGFloat) -> Void

    final class Coordinator {
        var region: [Double]?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ChatZoomScrollView {
        let view = ChatZoomScrollView()
        context.coordinator.region = region
        view.pendingRegion = region
        return view
    }

    func updateUIView(_ view: ChatZoomScrollView, context: Context) {
        view.onTap = onTap
        view.onZoom = onZoom
        view.onPull = onPull
        view.onPullEnd = onPullEnd
        view.image = image
        if region != context.coordinator.region {
            context.coordinator.region = region
            if let region {
                view.zoomRegion(region, animated: true)
            } else {
                view.setZoomScale(view.minimumZoomScale, animated: true)
            }
        }
    }
}

final class ChatZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    var onTap: (() -> Void)?
    var onZoom: ((Bool) -> Void)?
    var onPull: ((CGFloat) -> Void)?
    var onPullEnd: ((CGFloat, CGFloat) -> Void)?
    /// A quote's area to zoom into once the picture is laid out.
    var pendingRegion: [Double]?

    private var fittedFor: CGSize = .zero
    private var fitted: CGSize = .zero
    private var wasZoomed = false
    private lazy var pullPan = UIPanGestureRecognizer(target: self, action: #selector(pulled(_:)))

    var image: UIImage? {
        didSet {
            guard image !== oldValue else { return }
            imageView.image = image
            // The original replacing the feed's copy keeps the zoom; another picture is fitted anew.
            let sameShape = oldValue.map { old in
                guard let image, old.size.height > 0, image.size.height > 0 else { return false }
                return abs(old.size.width / old.size.height - image.size.width / image.size.height) < 0.01
            } ?? false
            if !sameShape {
                fittedFor = .zero
                setNeedsLayout()
            }
        }
    }

    init() {
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        minimumZoomScale = 1
        maximumZoomScale = 4
        bouncesZoom = true
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped))
        single.require(toFail: double)
        addGestureRecognizer(double)
        addGestureRecognizer(single)
        addGestureRecognizer(pullPan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image, bounds.width > 0, bounds.height > 0, image.size.width > 0, image.size.height > 0 else { return }
        if fittedFor != bounds.size {
            fittedFor = bounds.size
            zoomScale = minimumZoomScale
            let ratio = image.size.width / image.size.height
            let w = min(bounds.width, bounds.height * ratio)
            fitted = CGSize(width: w, height: w / ratio)
            imageView.frame = CGRect(origin: .zero, size: fitted)
            contentSize = fitted
            centerPicture()
            if let region = pendingRegion {
                pendingRegion = nil
                zoomRegion(region, animated: false)
            }
        }
    }

    /// Keeps a picture smaller than the screen in the middle.
    private func centerPicture() {
        let s = contentSize
        let dx = max(0, (bounds.width - s.width) / 2)
        let dy = max(0, (bounds.height - s.height) / 2)
        let inset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        if contentInset != inset { contentInset = inset }
    }

    func zoomRegion(_ r: [Double], animated: Bool) {
        guard r.count == 4 else { return }
        guard fitted.width > 0 else {
            pendingRegion = r
            return
        }
        let rect = CGRect(
            x: r[0] * fitted.width, y: r[1] * fitted.height,
            width: max(1, r[2] * fitted.width), height: max(1, r[3] * fitted.height)
        )
        zoom(to: rect, animated: animated)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPicture()
        let now = zoomScale > minimumZoomScale + 0.01
        if now != wasZoomed {
            wasZoomed = now
            onZoom?(now)
        }
    }

    @objc private func singleTapped() { onTap?() }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        guard fitted.width > 0, fitted.height > 0 else { return }
        let fill = max(bounds.width / fitted.width, bounds.height / fitted.height)
        let scale = min(maximumZoomScale, max(2, fill))
        let p = g.location(in: imageView)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    /// At 1× a mostly vertical pan is the closing swipe; zoomed in, the scroll view pans the picture.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === pullPan {
            guard zoomScale <= minimumZoomScale + 0.01 else { return false }
            let v = pullPan.velocity(in: self)
            return abs(v.y) > abs(v.x)
        }
        return super.gestureRecognizerShouldBegin(g)
    }

    @objc private func pulled(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            // In window coordinates: the view itself moves with the finger.
            onPull?(g.translation(in: nil).y)
        case .ended, .cancelled, .failed:
            onPullEnd?(g.translation(in: nil).y, g.velocity(in: nil).y)
        default:
            break
        }
    }
}
