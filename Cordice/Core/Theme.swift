import CordiceKit
import SwiftUI
import UIKit

/// Cordice tokens (the same values as Android `ui/theme/Theme.kt`, from Unified.dc.html):
/// neutrals n0–n6, text ink…ink4, accent and status colours, dark and light.
///
/// Liquid Glass rule (Apple HIG, iOS 26): glass is for the navigation layer that floats over
/// content — tab bar, toolbars, the composer, call controls, sheets. Content (lists, bubbles,
/// cards) uses these solid tokens. See `Design/Glass.swift`.
enum Cd {
    static let n0 = Color.dynamic(dark: 0x0B0A09, light: 0xE7E6E4, amoled: 0x000000)
    static let n1 = Color.dynamic(dark: 0x121110, light: 0xF4F3F2, amoled: 0x000000)
    static let n2 = Color.dynamic(dark: 0x191817, light: 0xFFFFFF, amoled: 0x0E0E0E)
    static let n3 = Color.dynamic(dark: 0x22201E, light: 0xF0EEEC, amoled: 0x181818)
    static let n4 = Color.dynamic(dark: 0x2B2A28, light: 0xE5E2E0, amoled: 0x222222)
    static let n5 = Color.dynamic(dark: 0x373533, light: 0xDAD7D4)
    static let n6 = Color.dynamic(dark: 0x4F4D4A, light: 0xBAB7B3)

    static let line = Color.dynamic(dark: 0x12FFF8F0, light: 0x141E140A, alpha: true)
    static let line2 = Color.dynamic(dark: 0x1FFFF8F0, light: 0x241E140A, alpha: true)

    static let ink = Color.dynamic(dark: 0xEEECEB, light: 0x171614)
    static let inkMuted = Color.dynamic(dark: 0xBFBDBB, light: 0x4A4744)
    static let inkFaint = Color.dynamic(dark: 0x989591, light: 0x6B6865)
    static let ink4 = Color.dynamic(dark: 0x777471, light: 0x9A9692)

    /// The user's accent («Внешний вид»), default #6462DC / #5952D2.
    static let accent = Color(uiColor: UIColor { t in Appearance.accentUIColor(dark: t.userInterfaceStyle == .dark) })
    static let accentInk = Color(uiColor: UIColor { t in Appearance.accentInkUIColor(dark: t.userInterfaceStyle == .dark) })
    static let accentSoft = Color(uiColor: UIColor { t in
        let dark = t.userInterfaceStyle == .dark
        return Appearance.accentUIColor(dark: dark).withAlphaComponent(dark ? 0.18 : 0.12)
    })
    static let onAccent = Color.white

    static let pulse = Color.dynamic(dark: 0xF27636, light: 0xD9601F)
    static let pulseSoft = pulse.opacity(0.16)
    static let success = Color.dynamic(dark: 0x43C07A, light: 0x1F9A57)
    static let successSoft = success.opacity(0.15)
    static let warn = Color.dynamic(dark: 0xF3B94C, light: 0xB8800F)
    static let danger = Color.dynamic(dark: 0xE9504D, light: 0xD23B38)
    static let dangerSoft = danger.opacity(0.14)

    static let bubbleIn = n3
    static var bubbleOut: Color { accent }

    // Presence.
    static let online = success
    static let idle = warn
    static let dnd = danger

    /// People colours p1…p8 (one brightness, different hue).
    static let people: [Color] = [
        Color(hex: 0xA7544F), Color(hex: 0x9B611C), Color(hex: 0x6E771E), Color(hex: 0x2F8353),
        Color(hex: 0x008384), Color(hex: 0x2377A9), Color(hex: 0x6468AF), Color(hex: 0x93578E),
    ]

    static func color(_ tone: AvatarTone) -> Color {
        people[max(0, min(people.count - 1, tone.palette - 1))]
    }

    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let card: CGFloat = 22
        static let bubble: CGFloat = 18
        static let sheet: CGFloat = 28
    }

    /// Motion: the standard curve of the boards (D_BASE 160 ms, D_PANEL 240 ms).
    enum Motion {
        static let base = Animation.easeOut(duration: 0.16)
        static let panel = Animation.smooth(duration: 0.24)
        static let bouncy = Animation.spring(response: 0.32, dampingFraction: 0.72)
    }
}

/// Older names the first screens used (kept so they still compile; new code uses `Cd`).
enum Theme {
    static let bgRail = Cd.n0
    static let bgSide = Cd.n1
    static let bgChat = Cd.n1
    static let bgRaised = Cd.n3
    static let bgFloat = Cd.n2
    static let bgHover = Cd.n3
    static let bgActive = Cd.n5
    static let line = Cd.line
    static let lineStrong = Cd.line2
    static let ink = Cd.ink
    static let inkMuted = Cd.inkMuted
    static let inkFaint = Cd.inkFaint
    static let accent = Cd.accent
    static let accentInk = Cd.accentInk
    static let accentSoft = Cd.accentSoft
    static let onAccent = Cd.onAccent
    static let bubbleIn = Cd.bubbleIn
    static var bubbleOut: Color { Cd.bubbleOut }
    static let pulse = Cd.pulse
    static let success = Cd.success
    static let danger = Cd.danger

    static func color(_ tone: AvatarTone) -> Color { Cd.color(tone) }

    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 10
        static let lg: CGFloat = 14
        static let island: CGFloat = 16
        static let bubble: CGFloat = 18
        static let xl: CGFloat = 20
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    /// A colour that follows the light / dark appearance.
    init(dark: UInt32, light: UInt32) {
        self = .dynamic(dark: dark, light: light)
    }

    /// `alpha: true` reads the values as 0xAARRGGBB; `amoled` replaces the dark value
    /// when «Чёрная тема» is on.
    static func dynamic(dark: UInt32, light: UInt32, amoled: UInt32? = nil, alpha: Bool = false) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            var v = isDark ? dark : light
            if isDark, let amoled, Appearance.amoled { v = amoled }
            return UIColor(argb: v, alpha: alpha)
        })
    }
}

extension UIColor {
    convenience init(argb v: UInt32, alpha: Bool = false) {
        self.init(
            red: CGFloat((v >> 16) & 0xFF) / 255,
            green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255,
            alpha: alpha ? CGFloat((v >> 24) & 0xFF) / 255 : 1
        )
    }
}

/// «Как в системе / Тёмная / Светлая».
enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Как в системе"
        case .dark: return "Тёмная"
        case .light: return "Светлая"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

/// «Внешний вид» values the dynamic colours read (UserDefaults; the root view re-renders
/// on change through `AppModel.appearanceRevision`).
enum Appearance {
    private static let accentKey = "cordice.accent"
    private static let amoledKey = "cordice.amoled"
    private static let bubbleKey = "cordice.bubbleRadius"
    private static let textScaleKey = "cordice.textScale"

    /// Accent presets of the Android «Внешний вид» page (0 = the default).
    static let accents: [UInt32] = [0, 0x2F80ED, 0x14A3A3, 0x2FA85F, 0xE0A526, 0xF08A24, 0xE5484D, 0xD8569A]

    // The launch build offers no choice of accent, black theme or bubble radius: the defaults
    // are read whatever was saved before (Android `MainActivity`).
    static var accent: UInt32 {
        get { Launch.mvp ? 0 : UInt32(UserDefaults.standard.integer(forKey: accentKey)) }
        set { UserDefaults.standard.set(Int(newValue), forKey: accentKey) }
    }

    static var amoled: Bool {
        get { !Launch.mvp && UserDefaults.standard.bool(forKey: amoledKey) }
        set { UserDefaults.standard.set(newValue, forKey: amoledKey) }
    }

    static var bubbleRadius: CGFloat {
        // Telegram's main bubble radius.
        get {
            let v = Launch.mvp ? 0 : UserDefaults.standard.double(forKey: bubbleKey)
            return v == 0 ? 16 : v
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: bubbleKey) }
    }

    /// Extra text scale on top of Dynamic Type (0.9…1.2).
    static var textScale: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: textScaleKey); return v == 0 ? 1 : v }
        set { UserDefaults.standard.set(Double(newValue), forKey: textScaleKey) }
    }

    static func accentUIColor(dark: Bool) -> UIColor {
        accent == 0 ? UIColor(argb: dark ? 0x6462DC : 0x5952D2) : UIColor(argb: accent)
    }

    /// Text-on-background accent: lighter in dark, a bit darker in light.
    static func accentInkUIColor(dark: Bool) -> UIColor {
        if accent == 0 { return UIColor(argb: dark ? 0xA9B0FD : 0x4F45C4) }
        let base = UIColor(argb: accent)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        let mix: (CGFloat) -> CGFloat = dark ? { $0 + (1 - $0) * 0.45 } : { $0 * 0.88 }
        return UIColor(red: mix(r), green: mix(g), blue: mix(b), alpha: 1)
    }
}
