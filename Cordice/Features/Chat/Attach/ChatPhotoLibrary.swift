import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The photo library behind the attach sheet's grid (PhotoKit): access (full, limited, none),
/// the albums for «Недавние ▾», the assets of the chosen one, newest first. Follows the library
/// live — a new screenshot, or a change of the limited selection, shows up at once.
@MainActor @Observable
final class ChatPhotoLibrary: NSObject, PHPhotoLibraryChangeObserver {
    enum Access {
        case unknown, denied, limited, full

        var canRead: Bool { self == .limited || self == .full }
    }

    struct Album: Identifiable, Hashable {
        let id: String
        let title: String
        let count: Int
        /// nil — every photo and video («Недавние»).
        let collection: PHAssetCollection?
    }

    private(set) var access: Access = .unknown
    private(set) var albums: [Album] = []
    private(set) var album: Album?
    private(set) var assets: PHFetchResult<PHAsset> = PHFetchResult()
    let images = PHCachingImageManager()
    private var observing = false

    override init() {
        super.init()
        access = Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Asks once (the system dialog), then loads.
    func start() async {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        access = Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        guard access.canRead else { return }
        if !observing {
            PHPhotoLibrary.shared().register(self)
            observing = true
        }
        reload()
    }

    func stop() {
        if observing {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
            observing = false
        }
        images.stopCachingImagesForAllAssets()
    }

    func select(_ a: Album) {
        album = a
        assets = Self.fetch(in: a.collection)
    }

    func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// «Изменить выбор» of limited access: the system sheet over the app.
    func changeLimitedSelection() {
        guard let top = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController })
            .first.map(Self.topmost) else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            if let details = changeInstance.changeDetails(for: self.assets) {
                self.assets = details.fetchResultAfterChanges
            }
            self.access = Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
            self.albums = Self.albums()
        }
    }

    private func reload() {
        albums = Self.albums()
        let keep = album.flatMap { a in albums.first { $0.id == a.id } }
        select(keep ?? albums.first ?? Album(id: "all", title: "Недавние", count: 0, collection: nil))
    }

    // MARK: Export

    /// The picked assets as files in our temp folder, in the order picked (iCloud originals are
    /// downloaded). Assets that fail are skipped.
    func export(_ ids: [String]) async -> [ChatPickedItem] {
        let found = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var byID: [String: PHAsset] = [:]
        found.enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
        var out: [ChatPickedItem] = []
        for id in ids {
            guard let a = byID[id] else { continue }
            if let item = await Self.export(a) { out.append(item) }
        }
        return out
    }

    private static func export(_ asset: PHAsset) async -> ChatPickedItem? {
        if asset.mediaType == .video {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            options.deliveryMode = .highQualityFormat
            let av: AVAsset? = await withCheckedContinuation { c in
                PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { a, _, _ in c.resume(returning: a) }
            }
            guard let av else { return nil }
            if let url = (av as? AVURLAsset)?.url {
                let target = ChatMediaPrep.tempURL(ext: url.pathExtension.isEmpty ? "mov" : url.pathExtension)
                let copied = await Task.detached { (try? FileManager.default.copyItem(at: url, to: target)) != nil }.value
                return copied ? ChatPickedItem(url: target, isVideo: true) : nil
            }
            // A slow-motion clip comes as a composition: rendered into one file.
            guard let session = AVAssetExportSession(asset: av, presetName: AVAssetExportPresetHighestQuality) else { return nil }
            let target = ChatMediaPrep.tempURL(ext: "mp4")
            do {
                try await session.export(to: target, as: .mp4)
                return ChatPickedItem(url: target, isVideo: true)
            } catch {
                return nil
            }
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.version = .current
        options.deliveryMode = .highQualityFormat
        let (data, uti): (Data?, String?) = await withCheckedContinuation { c in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { d, u, _, _ in c.resume(returning: (d, u)) }
        }
        guard let data else { return nil }
        let ext = uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
        // Several MB per photo: written off the main thread.
        let url = await Task.detached { () -> URL? in
            let url = ChatMediaPrep.tempURL(ext: ext)
            return (try? data.write(to: url)) != nil ? url : nil
        }.value
        return url.map { ChatPickedItem(url: $0, isVideo: false) }
    }

    /// The system photo picker's items (no library access needed) as files in our temp folder.
    static func load(_ items: [PhotosPickerItem]) async -> [ChatPickedItem] {
        var picked: [ChatPickedItem] = []
        for item in items {
            let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
            if isVideo {
                if let movie = try? await item.loadTransferable(type: ChatPickedMovie.self) {
                    picked.append(ChatPickedItem(url: movie.url, isVideo: true))
                }
            } else if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let url = await Task.detached { () -> URL? in
                    let url = ChatMediaPrep.tempURL(ext: ext)
                    return (try? data.write(to: url)) != nil ? url : nil
                }.value
                if let url { picked.append(ChatPickedItem(url: url, isVideo: false)) }
            }
        }
        return picked
    }

    // MARK: Fetching

    private static func access(_ s: PHAuthorizationStatus) -> Access {
        switch s {
        case .authorized: return .full
        case .limited: return .limited
        case .denied, .restricted: return .denied
        default: return .unknown
        }
    }

    private static func fetch(in collection: PHAssetCollection?) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        if let collection { return PHAsset.fetchAssets(in: collection, options: options) }
        return PHAsset.fetchAssets(with: options)
    }

    /// «Недавние», then the useful smart albums, then the person's own albums; empty ones are left out.
    private static func albums() -> [Album] {
        let all = fetch(in: nil)
        var out = [Album(id: "all", title: "Недавние", count: all.count, collection: nil)]
        let smart: [PHAssetCollectionSubtype] = [.smartAlbumFavorites, .smartAlbumVideos, .smartAlbumSelfPortraits, .smartAlbumScreenshots, .smartAlbumLivePhotos]
        for subtype in smart {
            PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil).enumerateObjects { c, _, _ in
                let n = fetch(in: c).count
                if n > 0 { out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Альбом", count: n, collection: c)) }
            }
        }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            let n = fetch(in: c).count
            if n > 0 { out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Альбом", count: n, collection: c)) }
        }
        return out
    }

    private static func topmost(_ vc: UIViewController) -> UIViewController {
        var top = vc
        while let next = top.presentedViewController { top = next }
        return top
    }
}
