import SwiftUI

// Liquid Glass (iOS 26) — how Cordice uses it, following Apple's HIG:
//
// • Glass lives in the navigation / control layer that floats above content: the tab bar,
//   toolbars, the chat composer, the jump-to-bottom button, call controls, the active-call
//   accessory, toasts. Never on content itself (message bubbles, list rows, cards).
// • System components get glass automatically: TabView (floating bar, minimises on scroll),
//   NavigationStack toolbars, sheets with detents, menus, alerts, `.searchable`. Prefer them.
// • Custom controls use `.glassEffect(...)`; several glass shapes near each other go in one
//   `GlassEffectContainer` so they blend and morph (`glassEffectID`).
// • `.interactive()` for things you tap (scales and shimmers under the finger); `.tint` only to
//   convey meaning (accent = primary action, danger = hang up), never as decoration.
// • Don't stack glass on glass; keep content legible with `scrollEdgeEffectStyle`.

extension View {
    /// Regular glass in a shape; `tint` only for meaning (primary / destructive).
    func cdGlass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
    }

    /// A capsule of glass (toolbars, chips, the composer field).
    func cdGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        cdGlass(Capsule(), tint: tint, interactive: interactive)
    }

    /// A rounded panel of glass (floating panels: the call card, toasts, the reaction bar).
    func cdGlassPanel(radius: CGFloat = Cd.Radius.card, tint: Color? = nil) -> some View {
        cdGlass(RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint)
    }

    private static func glass(tint: Color?, interactive: Bool) -> Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

/// A round glass icon button (44 pt hit target): back-style actions over media, call controls,
/// «вниз» in a chat.
struct GlassIconButton: View {
    var symbol: String
    var label: String
    var size: CGFloat = 44
    var tint: Color?
    var foreground: Color = Cd.ink
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(tint == nil ? foreground : .white)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .cdGlass(Circle(), tint: tint, interactive: true)
        .accessibilityLabel(label)
    }
}

/// The primary call to action at the bottom of a flow («Продолжить», «Создать»):
/// a full-width prominent glass capsule.
struct PrimaryButton: View {
    var title: String
    var isLoading = false
    var isEnabled = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).font(.onest(17, .semibold, relativeTo: .headline)).opacity(isLoading ? 0 : 1)
                if isLoading { ProgressView().tint(.white) }
            }
            .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.glassProminent)
        .tint(Cd.accent)
        .disabled(!isEnabled || isLoading)
        .sensoryFeedback(.impact(weight: .light), trigger: isLoading)
    }
}

/// A secondary full-width glass button.
struct SecondaryButton: View {
    var title: String
    var role: ButtonRole?
    var action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.onest(17, .semibold, relativeTo: .headline))
                .foregroundStyle(role == .destructive ? Cd.danger : Cd.ink)
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.glass)
    }
}

/// A toast that floats at the top on glass (copy done, scheduled, errors) — `AppModel.toast`.
struct GlassToast: View {
    var text: String
    var symbol: String = "checkmark.circle.fill"
    var tint: Color = Cd.success

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.cdSubhead.weight(.medium)).foregroundStyle(Cd.ink).lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .cdGlassCapsule()
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
    }
}
