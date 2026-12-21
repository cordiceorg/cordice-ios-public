import Foundation
import Observation

/// «Экономия заряда»: what moves by itself. Only switches the app
/// really reads — GIFs in chats start paused (a tap plays them), stickers stay still; video
/// messages' silent autoplay is the player's own setting (`PlayerPrefs.roundsAutoplay`), shown on the
/// same page. On this device only (UserDefaults).
@MainActor
@Observable
final class EnergySaver {
    static let shared = EnergySaver()

    var gifAutoplay: Bool {
        didSet { UserDefaults.standard.set(gifAutoplay, forKey: Self.gifKey) }
    }

    var animatedStickers: Bool {
        didSet { UserDefaults.standard.set(animatedStickers, forKey: Self.stickersKey) }
    }

    private static let gifKey = "cordice.energy.gifAutoplay"
    private static let stickersKey = "cordice.energy.animatedStickers"

    private init() {
        gifAutoplay = UserDefaults.standard.object(forKey: Self.gifKey) as? Bool ?? true
        animatedStickers = UserDefaults.standard.object(forKey: Self.stickersKey) as? Bool ?? true
    }

    /// «Вкл» in «Я» when something is switched off.
    var saving: Bool {
        !gifAutoplay || !animatedStickers || !MediaPlayer.shared.prefs.roundsAutoplay
    }
}
