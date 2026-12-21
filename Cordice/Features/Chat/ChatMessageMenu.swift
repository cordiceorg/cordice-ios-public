import CordiceKit
import SwiftUI
import UIKit

// The long-press menu, like Telegram's: the screen blurs, the message lifts out of the list where it
// was (moved only as far as it takes for the reactions above and the actions below to fit), a row of
// reactions over it and the action list under it; a tap outside puts the message back.

/// One line of the message menu.
struct ChatMenuItem: Identifiable {
    let title: String
    let symbol: String
    var destructive = false
    let action: () -> Void
    var id: String { title }
}

/// Where each message row is on screen (window coordinates), kept outside SwiftUI's state: written
/// on every scroll, read only when a menu opens.
final class ChatRowFrames {
    private var frames: [Int64: CGRect] = [:]

    func set(_ id: Int64, _ rect: CGRect) { frames[id] = rect }
    func frame(_ id: Int64) -> CGRect? { frames[id] }
}

/// A long press (0.3 s, Telegram's) that cancels the row's own taps once it fires, so the photo or
/// the link under the finger doesn't open as well.
struct ChatLongPress: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.3
        g.allowableMovement = 10
        g.isEnabled = enabled
        return g
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.state == .began { action() }
    }
}

struct ChatMessageMenu<Content: View>: View {
    /// The row's frame in the window when the press fired.
    let source: CGRect
    let reactions: [String]?
    let items: [ChatMenuItem]
    let alignTrailing: Bool
    var onReact: (String) -> Void
    var onMoreReactions: () -> Void
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var shown = false

    private let reactionsHeight: CGFloat = 52
    private let rowHeight: CGFloat = 44
    private let gap: CGFloat = 8
    private let menuWidth: CGFloat = 250

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let screen = geo.size
            let menuHeight = min(CGFloat(items.count) * rowHeight, screen.height * 0.5)
            let topRoom = safe.top + 8 + (reactions == nil ? 0 : reactionsHeight + gap)
            let bottomRoom = safe.bottom + 8 + gap + menuHeight
            // A message taller than what's left is cut at the bottom (Telegram scrolls it).
            let height = min(source.height, max(80, screen.height - topRoom - bottomRoom))
            let lifted = min(max(source.minY, topRoom), screen.height - bottomRoom - height)
            let y = shown ? lifted : source.minY
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(0.18))
                    .opacity(shown ? 1 : 0)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                    .accessibilityLabel("Закрыть меню")
                    .accessibilityAddTraits(.isButton)

                content()
                    .frame(width: source.width, height: source.height, alignment: .top)
                    .frame(height: height, alignment: .top)
                    .clipped()
                    .allowsHitTesting(false)
                    .offset(x: source.minX, y: y)

                if let reactions {
                    reactionBar(reactions)
                        .frame(width: min(screen.width - 24, 320), alignment: alignTrailing ? .trailing : .leading)
                        .scaleEffect(shown ? 1 : 0.6, anchor: alignTrailing ? .bottomTrailing : .bottomLeading)
                        .opacity(shown ? 1 : 0)
                        .offset(
                            x: alignTrailing ? screen.width - 12 - min(screen.width - 24, 320) : 12,
                            y: y - gap - reactionsHeight
                        )
                }

                actionList(maxHeight: menuHeight)
                    .frame(width: menuWidth)
                    .scaleEffect(shown ? 1 : 0.5, anchor: alignTrailing ? .topTrailing : .topLeading)
                    .opacity(shown ? 1 : 0)
                    .offset(
                        x: alignTrailing ? screen.width - 12 - menuWidth : 12,
                        y: y + height + gap
                    )
            }
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { shown = true }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: shown) { _, now in now }
    }

    private func close(then: (() -> Void)? = nil) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            shown = false
        } completion: {
            onClose()
            then?()
        }
    }

    private func reactionBar(_ list: [String]) -> some View {
        HStack(spacing: 2) {
            ForEach(list, id: \.self) { e in
                Button {
                    close { onReact(e) }
                } label: {
                    ChatMenuEmoji(emoji: e)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(e)
            }
            Button {
                close { onMoreReactions() }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Cd.inkMuted)
                    .frame(width: 32, height: 32)
                    .background(Cd.n3, in: Circle())
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Все реакции")
        }
        .padding(.horizontal, 6)
        .frame(height: reactionsHeight)
        .cdGlass(Capsule())
        .fixedSize()
    }

    private func actionList(maxHeight: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    if i > 0 {
                        Divider().padding(.leading, 16)
                    }
                    Button {
                        close { item.action() }
                    } label: {
                        HStack {
                            Text(item.title)
                                .font(.onest(16, relativeTo: .body))
                            Spacer(minLength: 12)
                            Image(systemName: item.symbol)
                                .font(.system(size: 17))
                        }
                        .foregroundStyle(item.destructive ? Cd.danger : Cd.ink)
                        .padding(.horizontal, 16)
                        .frame(height: rowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .cdGlassPanel(radius: 14)
    }
}

/// An emoji as the chat draws it (the bundled pack), plain text when the pack lacks it.
private struct ChatMenuEmoji: View {
    let emoji: String

    var body: some View {
        if let img = EmojiPack.shared.png(for: emoji)
            .flatMap({ EmojiPack.shared.inlineImage(png: $0, side: 30) })?
            .withRenderingMode(.alwaysOriginal) {
            Image(uiImage: img)
        } else {
            Text(emoji).font(.system(size: 26))
        }
    }
}

/// What the open menu is for.
struct ChatMenuTarget {
    let message: ChatMessage
    let first: Bool
    let last: Bool
    let frame: CGRect
}

/// The system context menu, only where it is still used (an album row).
struct ChatAlbumRowMenu<Menu: View, Preview: View>: ViewModifier {
    var active: Bool
    @ViewBuilder var menu: () -> Menu
    @ViewBuilder var preview: () -> Preview

    func body(content: Content) -> some View {
        if active {
            content.contextMenu { menu() } preview: { preview() }
        } else {
            content
        }
    }
}
