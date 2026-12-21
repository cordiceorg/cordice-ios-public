import CordiceKit
import Foundation
import ImageIO
import SwiftUI
import UIKit

/// Downloads message / story files by reference (`upload.getFile` → short-lived URL → bytes)
/// and keeps them on disk (Caches/media/<fileID>[_<variant>]) and decoded images in memory.
/// Layer 22: everything is keyed by (file id, variant) — a server-made copy ("m", "x", …) is its
/// own file next to the original (variant nil).
@MainActor
final class MediaCache {
    static let shared = MediaCache()

    /// The server answered with something other than the copy asked for (an older server returns
    /// the original): the caller falls back to the original itself.
    struct VariantUnavailable: Error {}

    private let images = NSCache<NSString, UIImage>()
    private var inflight: [String: Task<URL, Error>] = [:]
    private let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("media", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func key(_ fileID: Int64, _ variant: String?) -> String {
        variant.map { "\(fileID)_\($0)" } ?? "\(fileID)"
    }

    private func target(_ fileID: Int64, _ variant: String?, _ ext: String) -> URL {
        let key = Self.key(fileID, variant)
        return dir.appendingPathComponent(ext.isEmpty ? key : "\(key).\(ext)")
    }

    private static func ext(_ media: MediaRef, _ variant: String?) -> String {
        // Server copies are JPEG whatever the original is.
        variant != nil ? "jpg" : media.filename.map { ($0 as NSString).pathExtension } ?? ext(media.contentType)
    }

    /// Already on this phone (downloaded before, or being sent from it): no network needed.
    func hasFile(_ media: MediaRef, variant: String? = nil) -> Bool {
        if variant == nil, media.localFile != nil { return true }
        if cachedImage(media.fileID, variant: variant) != nil { return true }
        return FileManager.default.fileExists(atPath: target(media.fileID, variant, Self.ext(media, variant)).path)
    }

    /// A local file for the media or one of its copies (downloaded once).
    func file(fileID: Int64, reference: Data, ext: String = "", variant: String? = nil, client: RpcClient) async throws -> URL {
        let key = Self.key(fileID, variant)
        let target = self.target(fileID, variant, ext)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        if let running = inflight[key] { return try await running.value }
        let task = Task<URL, Error> {
            let link = try await client.fileLink(fileID: fileID, reference: reference, variant: variant)
            // Never store the original under a copy's name (nor download a whole video for a poster).
            guard link.variant == variant else { throw VariantUnavailable() }
            guard let url = link.url else { throw URLError(.fileDoesNotExist) }
            let (tmp, response) = try await URLSession.shared.download(from: url)
            guard ((response as? HTTPURLResponse)?.statusCode ?? 200) < 300 else { throw URLError(.badServerResponse) }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: tmp, to: target)
            return target
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        return try await task.value
    }

    func file(_ media: MediaRef, variant: String? = nil, client: RpcClient) async throws -> URL {
        if variant == nil, let local = media.localFile { return local }
        return try await file(fileID: media.fileID, reference: media.reference, ext: Self.ext(media, variant), variant: variant, client: client)
    }

    /// The picture of a photo, or a server copy of it / a video's poster (`variant`). A copy the
    /// server does not return throws `VariantUnavailable`.
    func image(_ media: MediaRef, variant: String? = nil, client: RpcClient) async throws -> UIImage {
        let key = Self.key(media.fileID, variant) as NSString
        if let cached = images.object(forKey: key) { return cached }
        let url = try await file(media, variant: variant, client: client)
        guard let image = await Self.decode(url) else {
            throw URLError(.cannotDecodeContentData)
        }
        images.setObject(image, forKey: key)
        return image
    }

    /// Reads and decodes an image off the main thread (ImageIO, downsampled to `maxPixel` on the long
    /// side, rotated per EXIF, decoded at once so drawing it costs nothing).
    nonisolated static func decode(_ url: URL, maxPixel: CGFloat = 2560) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
            let thumb: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumb as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    func cachedImage(_ fileID: Int64, variant: String? = nil) -> UIImage? {
        images.object(forKey: Self.key(fileID, variant) as NSString)
    }

    /// A picture of this photo already decoded in memory: the copy wanted, else the original, else
    /// any copy (a smaller one drawn larger beats an empty placeholder while the right one loads).
    func anyCachedImage(_ media: MediaRef, preferring variant: String?) -> UIImage? {
        if let exact = cachedImage(media.fileID, variant: variant) { return exact }
        if variant != nil, let original = cachedImage(media.fileID) { return original }
        for s in media.sizes where s.type != variant {
            if let image = cachedImage(media.fileID, variant: s.type) { return image }
        }
        return nil
    }

    /// «Хранилище»: bytes on disk and clearing.
    func diskUsage() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// «Хранить медиа»: removes files downloaded more than `days` ago (off the main thread).
    /// Returns the bytes freed.
    @discardableResult
    func trim(olderThanDays days: Int) async -> Int64 {
        guard days > 0 else { return 0 }
        let dir = dir
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let freed = await Task.detached(priority: .utility) { () -> Int64 in
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []
            var total: Int64 = 0
            for url in files {
                guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true,
                      let date = v.contentModificationDate, date < cutoff else { continue }
                if (try? FileManager.default.removeItem(at: url)) != nil { total += Int64(v.fileSize ?? 0) }
            }
            return total
        }.value
        if freed > 0 { images.removeAllObjects() }
        return freed
    }

    func clear() {
        images.removeAllObjects()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private static func ext(_ contentType: String) -> String {
        switch contentType {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/heic": return "heic"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "audio/ogg", "audio/ogg; codecs=opus": return "ogg"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
        case "audio/mpeg": return "mp3"
        case "application/pdf": return "pdf"
        default: return ""
        }
    }
}

/// An image from a message / story, with a placeholder of the right aspect while loading.
/// Layer 22: `pixels` — how big it is drawn (long side, px): the smallest server copy that covers
/// it is fetched instead of the original (the feed — "x" / "m"); nil = the original (full screen).
struct MediaImage: View {
    @Environment(AppModel.self) private var app
    var media: MediaRef
    var contentMode: ContentMode = .fill
    var pixels: Int? = MediaImage.feedPixels
    /// A photo in the chat feed: follows «Автозагрузка медиа» (`MediaAutoDownload`). Off for this
    /// network — a download mark until the photo is opened (opening it loads it).
    var auto = false
    @State private var image: UIImage?
    @State private var failed = false
    private var downloads: MediaAutoDownload { MediaAutoDownload.shared }

    /// A bubble is ~250 pt wide: ~750 px on a 3× screen — "x" (800).
    static let feedPixels = 750

    var body: some View {
        let variant = pixels.flatMap { media.sizeType(forPixels: $0) }
        let held = auto && !downloads.photosAllowed && !MediaCache.shared.hasFile(media, variant: variant)
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Cd.n4)
                if held {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9), Color.black.opacity(0.45))
                        .accessibilityLabel("Фото не загружено")
                } else if failed {
                    Image(systemName: "photo").foregroundStyle(Cd.inkFaint)
                } else {
                    ProgressView().tint(Cd.inkFaint)
                }
            }
        }
        .task(id: "\(media.fileID)/\(variant ?? "")/\(held)") {
            if held {
                // Something drawn already (opened in the gallery) is fine to show.
                if image == nil { image = MediaCache.shared.anyCachedImage(media, preferring: variant) }
                return
            }
            if let local = media.localFile, let img = await MediaCache.decode(local, maxPixel: CGFloat(pixels ?? 2560)) {
                image = img
                return
            }
            if let cached = MediaCache.shared.cachedImage(media.fileID, variant: variant) {
                image = cached
                return
            }
            if image == nil { image = MediaCache.shared.anyCachedImage(media, preferring: variant) }
            let client = app.connection.client
            do {
                image = try await MediaCache.shared.image(media, variant: variant, client: client)
            } catch is MediaCache.VariantUnavailable {
                if let original = try? await MediaCache.shared.image(media, client: client) {
                    image = original
                } else if image == nil {
                    failed = true
                }
            } catch {
                if image == nil { failed = true }
            }
        }
    }
}
