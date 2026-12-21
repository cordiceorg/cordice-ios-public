import Combine
import CordiceKit
import SwiftUI
import UIKit

/// «Капсула» (`DockStyle.capsule`): the tabs without the system tab bar. Every visited tab keeps its
/// NavigationStack alive under the others (like TabView), and the capsule floats over the content in
/// the bottom safe-area inset, so lists scroll under its glass and stop above it.
///
/// It steps aside where the system bar hides too (a conversation, its media) and while the keyboard is
/// up (search), so it never rides above the keyboard.
struct CapsuleTabs<Root: View>: View {
    @Environment(AppModel.self) private var app
    var avatarImage: UIImage?
    var badge: (MainTab) -> Int
    @ViewBuilder var root: (MainTab) -> Root

    /// Tabs built so far: a tab's stack is made on its first visit and kept from then on.
    @State private var visited: Set<MainTab> = []
    @State private var keyboard = false

    var body: some View {
        ZStack {
            ForEach(app.dockOrder, id: \.self) { t in
                if visited.contains(t) || app.tab == t {
                    let on = app.tab == t
                    root(t)
                        .opacity(on ? 1 : 0)
                        .allowsHitTesting(on)
                        .accessibilityHidden(!on)
                        .zIndex(on ? 1 : 0)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !dockHidden {
                VStack(spacing: 8) {
                    if app.calls.hasActiveCall {
                        CapsuleDockRow { ActiveCallAccessory() }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if dockPlayer {
                        CapsuleDockRow { PlayerAccessoryBar() }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    CapsuleDock(order: app.dockOrder, avatarImage: avatarImage, badge: badge)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Cd.Motion.panel, value: dockHidden)
        .animation(Cd.Motion.panel, value: app.calls.hasActiveCall)
        .animation(Cd.Motion.panel, value: dockPlayer)
        .onAppear { visited.insert(app.tab) }
        .onChange(of: app.tab) { _, t in visited.insert(t) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
    }

    /// Where the system bar would be hidden: a conversation, its media — and while typing.
    private var dockHidden: Bool {
        if keyboard || app.onChatScreen { return true }
        if case .chatMedia? = app.currentPath.last { return true }
        return false
    }

    /// The player bar above the capsule (outside conversations; on settings pages only if asked).
    private var dockPlayer: Bool {
        let p = MediaPlayer.shared
        return p.track != nil && !app.onChatScreen && (!app.onSettingsPage || p.prefs.inSettings)
    }
}

/// The capsule itself (Instagram iOS 2025): icons only, the active one on a soft pill that slides
/// between tabs; dark blurred glass of our own (not the system tab bar, not Liquid Glass), a hairline
/// edge and a soft shadow. A tap on the active tab goes back to its first screen.
struct CapsuleDock: View {
    @Environment(AppModel.self) private var app
    var order: [MainTab]
    var avatarImage: UIImage?
    var badge: (MainTab) -> Int
    /// The settings preview: no taps, no badges.
    var preview = false

    @Namespace private var pill

    static let height: CGFloat = 60

    var body: some View {
        HStack(spacing: 0) {
            ForEach(order, id: \.self) { t in
                item(t)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background { CapsuleDockGlass() }
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.selection, trigger: app.tab)
        .animation(Cd.Motion.bouncy, value: app.tab)
        .animation(Cd.Motion.bouncy, value: order)
    }

    private func item(_ t: MainTab) -> some View {
        let on = app.tab == t
        let count = preview ? 0 : badge(t)
        return Button {
            select(t)
        } label: {
            ZStack {
                if on {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(height: 44)
                        .padding(.horizontal, 4)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
                icon(t, on: on)
                    .overlay(alignment: .topTrailing) {
                        if count > 0 { CapsuleDockBadge(count: count).offset(x: 10, y: -6) }
                    }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(CapsuleDockButtonStyle())
        .disabled(preview)
        .accessibilityLabel(t.title)
        .accessibilityValue(count > 0 ? "\(count)" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder
    private func icon(_ t: MainTab, on: Bool) -> some View {
        if t == .me, app.profileTabMode != .iconLabel, let avatarImage {
            Image(uiImage: avatarImage)
                .resizable()
                .frame(width: 28, height: 28)
                .clipShape(Circle())
                .padding(2)
                .overlay(Circle().stroke(Color.white.opacity(on ? 0.95 : 0), lineWidth: 1.5))
        } else {
            // Filled glyphs in the filled style; in the outlined one the active tab still fills (Instagram).
            PhIcon(t.ph, size: 26, filled: Appearance.iconStyle == .fill || on)
                .foregroundStyle(Color.white.opacity(on ? 1 : 0.62))
        }
    }

    private func select(_ t: MainTab) {
        if app.tab == t {
            // Again on the active tab: back to its first screen.
            if !app.currentPath.isEmpty { app.currentPath = [] }
        } else {
            app.tab = t
        }
    }
}

/// Dark blurred glass: the system's thin material in the dark scheme under a warm-black tint (`n1`),
/// a hairline edge and a soft shadow so it reads over photos and white pages alike.
struct CapsuleDockGlass: View {
    var body: some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay(Capsule().fill(Color(hex: 0x121110).opacity(0.62)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
            .environment(\.colorScheme, .dark)
    }
}

/// A row above the capsule (the ongoing call, the player): the same glass, a 52 pt rounded bar.
struct CapsuleDockRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(height: 52)
            .frame(maxWidth: .infinity)
            .background { CapsuleDockGlass() }
            .environment(\.colorScheme, .dark)
    }
}

/// The unread count on a tab: a small red capsule (a dot-sized one up to 9).
private struct CapsuleDockBadge: View {
    var count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.onest(10.5, .bold, relativeTo: .caption2))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, count > 9 ? 5 : 0)
            .frame(minWidth: 17, minHeight: 17)
            .background(Cd.danger, in: Capsule())
            .overlay(Capsule().stroke(Color(hex: 0x121110), lineWidth: 2))
            .fixedSize()
    }
}

/// A press: the glyph dips a little (no system highlight).
private struct CapsuleDockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(Cd.Motion.base, value: configuration.isPressed)
    }
}
