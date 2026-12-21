import SwiftUI

/// Onest (the brand face, OFL) on Dynamic Type: every style scales with the system text size
/// (`relativeTo:`), like the Android typography in `ui/theme/Theme.kt`.
extension Font {
    static func onest(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(OnestFace.name(weight), size: size * Appearance.textScale, relativeTo: style)
    }

    // Android names → iOS: displaySmall, titleLarge, titleMedium, bodyLarge, bodyMedium, labelMedium…
    //
    // Discord's rhythm, as the web has it (81643e3, 3a2e9a8, 46691e7): text 16/22, the small sizes one
    // step up (12→13, 13→14, 14→15), headings unchanged, fewer styles competing — so the callout is
    // the body size now. (The web also sets Onest one notch heavier through its variable font; the app
    // bundles the four static faces, so weights stay Regular / Medium / SemiBold / Bold.)
    static let cdLargeTitle = onest(30, .bold, relativeTo: .largeTitle)
    static let cdDisplay = onest(28, .bold, relativeTo: .largeTitle)
    static let cdTitle = onest(22, .bold, relativeTo: .title)
    static let cdTitle2 = onest(20, .bold, relativeTo: .title2)
    static let cdTitle3 = onest(17, .semibold, relativeTo: .title3)
    /// The web's --type-head: 16/20 semibold.
    static let cdHeadline = onest(16, .semibold, relativeTo: .headline)
    /// Messages and list rows: 16 (the web's --type-row / message size).
    static let cdBody = onest(16, .regular, relativeTo: .body)
    static let cdCallout = onest(16, .regular, relativeTo: .callout)
    static let cdSubhead = onest(15, .regular, relativeTo: .subheadline)
    static let cdFootnote = onest(14, .regular, relativeTo: .footnote)
    /// Times and small labels: the web's --type-time 12 → 13 here (a phone is held further away).
    static let cdCaption = onest(13, .medium, relativeTo: .caption)
    static let cdCaption2 = onest(12, .semibold, relativeTo: .caption2)
    /// Group headers in sentence case (the web's --type-group: 14/18 medium).
    static let cdGroup = onest(14, .medium, relativeTo: .footnote)
}

private enum OnestFace {
    static func name(_ weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: return "Onest-Bold"
        case .semibold: return "Onest-SemiBold"
        case .medium: return "Onest-Medium"
        default: return "Onest-Regular"
        }
    }
}

extension View {
    /// The brand face as the default for a whole subtree (system controls keep SF where Apple
    /// draws them: tab bar labels, navigation titles in large style follow the app font via
    /// `UINavigationBar.appearance` in `CordiceApp`).
    func cdFont(_ font: Font = .cdBody) -> some View {
        self.font(font)
    }
}
