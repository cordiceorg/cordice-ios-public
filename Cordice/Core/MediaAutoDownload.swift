import Foundation
import Network
import Observation

/// «Автозагрузка медиа» and «Хранить медиа» (Память и загрузки) —
/// only what the app really does by itself: photos in chats load as they appear (`MediaImage(auto:)`),
/// separately for mobile data and Wi-Fi; downloaded files older than the chosen time are removed
/// when the app comes to the front. Videos, files and voice messages load only when opened, so
/// they have no switch. On this device only (UserDefaults).
@MainActor
@Observable
final class MediaAutoDownload {
    static let shared = MediaAutoDownload()

    /// «Хранить медиа» choices: days, 0 — forever.
    static let keepChoices: [(Int, String)] = [(7, "Неделю"), (30, "Месяц"), (0, "Всегда")]

    var photosCellular: Bool {
        didSet { UserDefaults.standard.set(photosCellular, forKey: Self.cellularKey) }
    }

    var photosWifi: Bool {
        didSet { UserDefaults.standard.set(photosWifi, forKey: Self.wifiKey) }
    }

    var keepDays: Int {
        didSet { UserDefaults.standard.set(keepDays, forKey: Self.keepKey) }
    }

    /// The current network is mobile data (or another «expensive» one: a hotspot).
    private(set) var onCellular = false

    @ObservationIgnored private let monitor = NWPathMonitor()

    private static let cellularKey = "cordice.autoload.photosCellular"
    private static let wifiKey = "cordice.autoload.photosWifi"
    private static let keepKey = "cordice.autoload.keepDays"

    private init() {
        let d = UserDefaults.standard
        photosCellular = d.object(forKey: Self.cellularKey) as? Bool ?? true
        photosWifi = d.object(forKey: Self.wifiKey) as? Bool ?? true
        let keep = d.integer(forKey: Self.keepKey)
        keepDays = Self.keepChoices.contains(where: { $0.0 == keep }) ? keep : 0
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive
            Task { @MainActor in self?.onCellular = expensive }
        }
        monitor.start(queue: DispatchQueue(label: "org.cordice.app.network-path"))
    }

    var photosAllowed: Bool { onCellular ? photosCellular : photosWifi }

    var isDefault: Bool { photosCellular && photosWifi }

    func reset() {
        photosCellular = true
        photosWifi = true
    }

    /// The app came to the front: drop what is older than «Хранить медиа».
    func trimIfNeeded() {
        guard keepDays > 0 else { return }
        let days = keepDays
        Task { await MediaCache.shared.trim(olderThanDays: days) }
    }
}
