import SwiftUI

// Shared pieces of the sign-in screens: the scrolling page with one primary button pinned
// above the keyboard, the large title, inputs, the sign-up progress and Дайс.

/// A sign-in page: content scrolls, `bottom` (the primary button) rides above the keyboard.
struct AuthPage<Content: View, Bottom: View>: View {
    var alignment: HorizontalAlignment = .leading
    @ViewBuilder var content: Content
    @ViewBuilder var bottom: Bottom

    var body: some View {
        ScrollView {
            VStack(alignment: alignment, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .background(Cd.n1.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                bottom
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
    }
}

extension AuthPage where Bottom == EmptyView {
    init(alignment: HorizontalAlignment = .leading, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
        self.bottom = EmptyView()
    }
}

/// «Твой номер» + the line under it.
struct AuthHeading: View {
    var title: String
    var subtitle: String?
    var centered = false

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 8) {
            Text(title)
                .font(.cdLargeTitle)
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(centered ? .center : .leading)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.cdCallout)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

/// The rounded icon above a centred heading (code, two-step verification).
struct AuthIconTile: View {
    var symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(Cd.accentInk)
            .frame(width: 64, height: 64)
            .background(Cd.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Sign-up progress: three bars (name · username · setup).
struct AuthProgress: View {
    var step: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .fill(i < step ? Cd.accent : Cd.n4)
                    .frame(height: 3)
            }
        }
        .animation(.easeOut(duration: 0.4), value: step)
        .padding(.bottom, 22)
        .accessibilityElement()
        .accessibilityLabel("Шаг \(step) из 3")
    }
}

/// Small caps label above an input («ИМЯ», «ЮЗЕРНЕЙМ»).
struct AuthFieldLabel: View {
    var text: String

    var body: some View {
        Text(text.uppercased())
            .font(.cdCaption)
            .tracking(0.6)
            .foregroundStyle(Cd.inkFaint)
            .padding(.leading, 4)
            .padding(.bottom, 8)
            .accessibilityHidden(true)
    }
}

/// A red line under the form.
struct AuthErrorLine: View {
    var text: String
    var centered = false

    var body: some View {
        Text(text)
            .font(.cdSubhead)
            .foregroundStyle(Cd.danger)
            .multilineTextAlignment(centered ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .padding(.top, 14)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A plain accent text button («Войти по QR-коду», «изменить»).
struct AuthLinkButton: View {
    var title: String
    var muted = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.onest(15, muted ? .medium : .semibold, relativeTo: .callout))
                .foregroundStyle(muted ? Cd.inkMuted : Cd.accentInk)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// The design's input: n3 surface, 14 pt corners, accent ring when focused, red on error.
    func authInput(focused: Bool, error: Bool = false, height: CGFloat = 56) -> some View {
        padding(.horizontal, 14)
            .frame(minHeight: height)
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(error ? Cd.danger : (focused ? Cd.accent : .clear), lineWidth: 1.5)
            )
            .animation(Cd.Motion.base, value: focused)
            .animation(Cd.Motion.base, value: error)
    }
}

/// Дайс, gently bobbing (the board animates every pose); still with Reduce Motion.
struct AuthMascot: View {
    var name: String
    var size: CGFloat
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false

    var body: some View {
        Mascot(name: name, size: size)
            .offset(y: up ? -7 : 0)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true).delay(delay)) {
                    up = true
                }
            }
    }
}

/// Shakes horizontally when `shakes` grows (a wrong code).
struct AuthShake: GeometryEffect {
    var shakes: CGFloat

    var animatableData: CGFloat {
        get { shakes }
        set { shakes = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(shakes * .pi * 4), y: 0))
    }
}

/// «m:ss».
func authClock(_ seconds: Int) -> String {
    let s = max(0, seconds)
    return "\(s / 60):" + String(format: "%02d", s % 60)
}

/// A run of `authRich` text: some words bold or in another colour.
struct AuthRun {
    var text: String
    var weight: Font.Weight?
    var color: Color?

    init(_ text: String, weight: Font.Weight? = nil, color: Color? = nil) {
        self.text = text
        self.weight = weight
        self.color = color
    }
}

/// Mixed-style text without `Text + Text`: runs without a colour take the view's foreground.
func authRich(_ runs: [AuthRun], size: CGFloat) -> AttributedString {
    var out = AttributedString()
    for run in runs where !run.text.isEmpty {
        var part = AttributedString(run.text)
        if let weight = run.weight { part.font = .onest(size, weight, relativeTo: .callout) }
        if let color = run.color { part.foregroundColor = color }
        out += part
    }
    return out
}
