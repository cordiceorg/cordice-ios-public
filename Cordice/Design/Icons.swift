import SwiftUI

// Icons, as on the web (`cordice-web/src/components/icons.tsx`) and Android: Phosphor glyphs in one weight for
// the whole app — outlined like Telegram's by default, in Phosphor's bold weight so lines are neither
// thin nor noisy, or filled like Discord's (Внешний вид → «Иконки»). Active states (the selected tab)
// are filled in either style; glyphs that are lines by nature (+, ›, ↑, @) stay bold.
//
// The glyphs live in `Assets.xcassets/Phosphor` as template SVGs (`ph.<name>.bold` / `ph.<name>.fill`),
// cut from the same @phosphor-icons package the web uses (MIT, phosphoricons.com).
// New glyph: add it to `scripts/gen-phosphor-ios.py` and run it (usage in its header).
//
// The rest of the app draws SF Symbols; the root applies `.symbolVariant(.fill)` in the filled style so
// those follow the same choice where a filled variant exists.

/// «Иконки»: Залитые · Контурные.
enum IconStyle: String, CaseIterable, Identifiable {
    case line
    case fill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .line: return "Контурные"
        case .fill: return "Залитые"
        }
    }
}

extension Appearance {
    // «.v2»: the default turned to outlines (Telegram-like) — earlier saved choices start over.
    private static let iconStyleKey = "cordice.iconStyle.v2"

    static var iconStyle: IconStyle {
        // The launch build offers no icon style: outlines.
        get { Launch.mvp ? .line : (UserDefaults.standard.string(forKey: iconStyleKey).flatMap(IconStyle.init(rawValue:)) ?? .line) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: iconStyleKey) }
    }
}

/// A Phosphor glyph by its kebab-case name (`chat-circle`, `phone`, `plus`…).
enum Ph {
    /// Glyphs that are lines by nature: bold instead of a solid shape (the web's `LINEAR`).
    private static let linear: Set<String> = ["plus", "caret-right", "arrow-up", "arrow-bend-up-right", "arrow-u-up-left", "at", "check", "x", "link", "magnifying-glass"]

    /// The asset name for the current «Иконки» style; `filled: true` marks an active state (the selected
    /// tab), `false` forces the outline.
    static func asset(_ name: String, filled: Bool? = nil) -> String {
        let fill = filled ?? (Appearance.iconStyle == .fill)
        return fill && !linear.contains(name) ? "ph.\(name).fill" : "ph.\(name).bold"
    }

    static func image(_ name: String, filled: Bool? = nil) -> Image {
        Image(asset(name, filled: filled)).renderingMode(.template)
    }
}

/// A Phosphor glyph sized like an SF Symbol of `size` points (Phosphor's 256 grid has a little air).
struct PhIcon: View {
    var name: String
    var size: CGFloat = 22
    var filled: Bool?

    init(_ name: String, size: CGFloat = 22, filled: Bool? = nil) {
        self.name = name
        self.size = size
        self.filled = filled
    }

    var body: some View {
        Ph.image(name, filled: filled)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

extension View {
    /// SF Symbols follow «Иконки» too: filled variants where they exist.
    func cdSymbolStyle() -> some View {
        symbolVariant(Appearance.iconStyle == .fill ? .fill : .none)
    }
}
