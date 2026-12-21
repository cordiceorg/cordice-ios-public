import AVFoundation
import CordiceKit
import CryptoKit
import ImageIO
import SwiftUI
import UIKit

// Layer 14: drawing stickers, custom emoji and GIFs. Their pictures are public https URLs (the
// user-content site): `RemoteImageCache` keeps them on disk and
// decoded in memory. WebP (still and animated) and GIF decode natively through ImageIO; WebM video
// stickers don't play in AVFoundation, so they show their emoji. GIF clips are MP4 loops.

/// Public pictures by URL: Caches/remote/<sha256> on disk, decoded images in memory.
@MainActor
final class RemoteImageCache {
    static let shared = RemoteImageCache()

    private let images = NSCache<NSString, UIImage>()
    private var inflight: [URL: Task<URL?, Never>] = [:]
    private let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("remote", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        images.countLimit = 400
    }

    private static func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The file on disk (downloaded once).
    func file(_ url: URL) async -> URL? {
        let target = dir.appendingPathComponent(Self.key(url))
        if FileManager.default.fileExists(atPath: target.path) { return target }
        if let running = inflight[url] { return await running.value }
        let task = Task<URL?, Never> {
            guard let result = try? await URLSession.shared.download(from: url) else { return nil }
            let (tmp, response) = result
            guard ((response as? HTTPURLResponse)?.statusCode ?? 200) < 300 else { return nil }
            try? FileManager.default.removeItem(at: target)
            guard (try? FileManager.default.moveItem(at: tmp, to: target)) != nil else { return nil }
            return target
        }
        inflight[url] = task
        let result = await task.value
        inflight[url] = nil
        return result
    }

    func cached(_ url: URL, animated: Bool = false, maxPixel: CGFloat = 512) -> UIImage? {
        images.object(forKey: "\(animated ? "a" : "s")\(Int(maxPixel))|\(url.absoluteString)" as NSString)
    }

    /// The picture (the first frame), downsampled to `maxPixel`.
    func image(_ url: URL, maxPixel: CGFloat = 512) async -> UIImage? {
        await load(url, animated: false, maxPixel: maxPixel)
    }

    /// Every frame of a GIF / animated WebP as an animated `UIImage` (a still picture as is).
    func animated(_ url: URL, maxPixel: CGFloat = 512) async -> UIImage? {
        await load(url, animated: true, maxPixel: maxPixel)
    }

    private func load(_ url: URL, animated: Bool, maxPixel: CGFloat) async -> UIImage? {
        let key = "\(animated ? "a" : "s")\(Int(maxPixel))|\(url.absoluteString)" as NSString
        if let hit = images.object(forKey: key) { return hit }
        guard let local = await file(url) else { return nil }
        guard let img = await Self.decode(local, animated: animated, maxPixel: maxPixel) else { return nil }
        images.setObject(img, forKey: key)
        return img
    }

    /// ImageIO off the main thread: the first frame, or all frames with their delays (≤ 150).
    nonisolated static func decode(_ url: URL, animated: Bool, maxPixel: CGFloat) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            let count = CGImageSourceGetCount(source)
            if !animated || count < 2 {
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                return UIImage(cgImage: cg)
            }
            var frames: [UIImage] = []
            var total: Double = 0
            for i in 0..<min(count, 150) {
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, i, options as CFDictionary) else { continue }
                frames.append(UIImage(cgImage: cg))
                total += frameDelay(source, i)
            }
            guard !frames.isEmpty else { return nil }
            return UIImage.animatedImage(with: frames, duration: max(0.1, total))
        }.value
    }

    private nonisolated static func frameDelay(_ source: CGImageSource, _ i: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any] ?? [:]
        let dict = (props[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            ?? (props[kCGImagePropertyWebPDictionary] as? [CFString: Any])
            ?? [:]
        let unclamped = (dict[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (dict[kCGImagePropertyWebPUnclampedDelayTime] as? Double)
        let clamped = (dict[kCGImagePropertyGIFDelayTime] as? Double)
            ?? (dict[kCGImagePropertyWebPDelayTime] as? Double)
        let d = unclamped ?? clamped ?? 0.1
        // Browsers treat ≤ 10 ms as 100 ms.
        return d < 0.011 ? 0.1 : d
    }
}

/// A public picture: still (SwiftUI image) or animated (a `UIImageView` playing its frames).
struct RemoteImage<Placeholder: View>: View {
    var url: URL?
    var animated = false
    var maxPixel: CGFloat = 512
    var contentMode: ContentMode = .fit
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                if animated, image.images != nil {
                    AnimatedImageView(image: image, contentMode: contentMode)
                } else {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                }
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { return }
            if let hit = RemoteImageCache.shared.cached(url, animated: animated, maxPixel: maxPixel) {
                image = hit
                return
            }
            let loaded: UIImage?
            if animated {
                loaded = await RemoteImageCache.shared.animated(url, maxPixel: maxPixel)
            } else {
                loaded = await RemoteImageCache.shared.image(url, maxPixel: maxPixel)
            }
            if let loaded { image = loaded }
        }
    }
}

/// `UIImageView` for animated images (SwiftUI's `Image` draws only the first frame).
struct AnimatedImageView: UIViewRepresentable {
    let image: UIImage
    var contentMode: ContentMode = .fit

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        view.contentMode = contentMode == .fit ? .scaleAspectFit : .scaleAspectFill
        if view.image !== image {
            view.image = image
            view.startAnimating()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? image.size.width, height: proposal.height ?? image.size.height)
    }
}

/// A sticker's picture in a square of `side` points: still / animated image; a WebM video sticker
/// (AVFoundation can't decode VP9 with alpha) and a missing picture show its emoji.
struct StickerImage: View {
    let sticker: StickerItem
    var side: CGFloat
    var animate = true

    var body: some View {
        Group {
            if sticker.kind == .video || sticker.url == nil {
                fallback
            } else {
                // «Экономия заряда → Анимированные стикеры» off: the first frame only.
                RemoteImage(url: sticker.url, animated: animate && EnergySaver.shared.animatedStickers && sticker.kind == .animated, maxPixel: max(96, side * 2.5)) {
                    fallback.opacity(0.35)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel(ChatMessage.stickerLabel(sticker.emoji))
    }

    private var fallback: some View {
        Group {
            if sticker.emoji.isEmpty {
                Image(systemName: "face.smiling")
                    .font(.system(size: side * 0.45))
                    .foregroundStyle(Cd.inkFaint)
            } else {
                EmojiImage(sticker.emoji, size: side * 0.62)
            }
        }
        .frame(width: side, height: side)
    }
}

/// A set's icon (its thumb or first sticker), for strips and lists.
struct StickerSetIcon: View {
    let set: StickerSetItem
    var side: CGFloat = 30

    var body: some View {
        Group {
            if let first = set.stickers.first, set.thumbURL == nil {
                StickerImage(sticker: first, side: side, animate: false)
            } else if let url = set.iconURL {
                RemoteImage(url: url, maxPixel: side * 3) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Cd.n4)
                }
            } else {
                Image(systemName: set.isEmoji ? "face.smiling" : "square.on.square")
                    .font(.system(size: side * 0.5))
                    .foregroundStyle(Cd.inkFaint)
            }
        }
        .frame(width: side, height: side)
    }
}

// MARK: - Looping clips (GIFs)

/// A silent looping MP4 (`AVQueuePlayer` + `AVPlayerLooper`) that plays only while on screen and
/// not paused by hand. Never touches the person's music (an untouched session becomes ambient).
@MainActor
@Observable
final class LoopingClip {
    let player = AVQueuePlayer()
    private(set) var ready = false
    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    var paused = false {
        didSet { update() }
    }

    init() {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    func appear(_ url: URL?) {
        visible = true
        if let url, self.url != url || looper == nil {
            self.url = url
            let item = AVPlayerItem(url: url)
            ready = false
            // The looper plays copies of the template item: "ready" is the player actually playing.
            statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let ok = player.timeControlStatus == .playing
                Task { @MainActor in if ok { self?.ready = true } }
            }
            looper = AVPlayerLooper(player: player, templateItem: item)
        }
        update()
    }

    func disappear() {
        visible = false
        player.pause()
        // Comes back with a fresh looper when it scrolls in again (a grid of many GIFs stays light).
        looper?.disableLooping()
        looper = nil
        statusObservation = nil
        player.removeAllItems()
        url = nil
        ready = false
    }

    private func update() {
        if visible && !paused && looper != nil {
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

/// A GIF: its preview under, the silent loop over it once ready; `cornerRadius` clips both.
struct GifClipView: View {
    let gif: GifItem
    var paused = false
    var contentMode: ContentMode = .fill
    @State private var clip = LoopingClip()

    var body: some View {
        ZStack {
            RemoteImage(url: gif.previewURL, animated: false, maxPixel: 480, contentMode: contentMode) {
                Rectangle().fill(Cd.n4)
            }
            if clip.ready {
                ChatPlayerLayerView(player: clip.player)
                    .transition(.opacity)
            }
        }
        .onAppear {
            clip.paused = paused
            clip.appear(gif.url)
        }
        .onDisappear { clip.disappear() }
        .onChange(of: paused) { _, now in clip.paused = now }
        .accessibilityLabel(gif.title.map { "GIF: \($0)" } ?? "GIF")
    }
}

struct GifPackLinkItem: Identifiable {
    let pack: Cordice_V1_GifPack
    var id: Int64 { pack.id }
}

/// `crdc.xyz/addgifs/<name>`: the pack's GIFs and «Добавить в GIF» (`gifs.installPack`).
struct GifPackLinkSheet: View {
    let pack: Cordice_V1_GifPack

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    var body: some View {
        let installed = pack.installed || app.stickers.gifPacks.contains { $0.id == pack.id }
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: Self.columns, spacing: 4) {
                        ForEach(pack.gifs.map(GifItem.init)) { g in
                            GifClipView(gif: g)
                                .frame(height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(8)
                }
                Group {
                    if installed {
                        SecondaryButton(title: "Уже в GIF") { dismiss() }
                    } else {
                        PrimaryButton(title: "Добавить в GIF · \(pack.count)", isLoading: busy) { install() }
                    }
                }
                .padding(16)
            }
            .navigationTitle(pack.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func install() {
        busy = true
        Task {
            do {
                try await app.stickers.installGifPack(pack)
                app.showToast("Набор «\(pack.title)» во вкладке GIF")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            busy = false
        }
    }
}
