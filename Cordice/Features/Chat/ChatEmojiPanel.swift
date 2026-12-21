import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Emoji panel ⇄ keyboard (Telegram, Android `Composer`): never both. The panel takes the
/// keyboard's place at the keyboard's height (learned from the last time it was up), so the
/// composer doesn't jump while one replaces the other: the panel's room is its height minus
/// whatever the keyboard still covers. Searching emoji brings the keyboard up — then the panel is
/// a short strip of results above it.
@MainActor
@Observable
final class ChatEmojiPanel {
    enum Mode {
        case closed
        case open
        /// The field took focus: keep the room until the keyboard has risen into it.
        case toKeyboard
    }

    private(set) var mode: Mode = .closed
    /// The keyboard's visible height above the home indicator (0 when hidden).
    private(set) var keyboard: CGFloat = 0
    /// The panel's height: the last keyboard height.
    private(set) var height: CGFloat
    /// The picker's own search field has the keyboard.
    var pickerSearching = false
    /// Telegram: a swipe down through the chat drags the open panel down with the finger.
    private(set) var pull: CGFloat = 0
    @ObservationIgnored private var pullBase: CGFloat = 0

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var remember: Task<Void, Never>?
    @ObservationIgnored private var fallback: Task<Void, Never>?

    private static let heightKey = "cordice.ui.keyboardHeight"
    static let searchStrip: CGFloat = 176

    init() {
        let saved = UserDefaults.standard.double(forKey: Self.heightKey)
        height = saved > 0 ? min(420, max(220, saved)) : 300
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let info = Self.info(note)
            MainActor.assumeIsolated { self?.keyboardChanged(visible: info.visible, duration: info.duration) }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] note in
            let info = Self.info(note)
            MainActor.assumeIsolated { self?.keyboardChanged(visible: 0, duration: info.duration) }
        })
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    var isOpen: Bool { mode != .closed }

    /// How much room the panel takes under the composer now.
    var room: CGFloat {
        switch mode {
        case .closed: return 0
        case .open: return pickerSearching ? Self.searchStrip : max(0, height - keyboard - pull)
        case .toKeyboard: return max(0, height - keyboard)
        }
    }

    /// The picker's own height inside that room (it is clipped from the bottom while the room grows).
    var pickerHeight: CGFloat {
        pickerSearching && mode == .open ? Self.searchStrip : height
    }

    /// Smile tapped: the panel appears behind the closing keyboard (the caller drops the focus).
    func open() {
        fallback?.cancel()
        if keyboard > 40 {
            mode = .open
        } else {
            withAnimation(Cd.Motion.panel) { mode = .open }
        }
    }

    /// Keyboard key tapped / the field took focus.
    func backToKeyboard() {
        guard mode == .open else { return }
        pickerSearching = false
        mode = .toKeyboard
        fallback?.cancel()
        fallback = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self, !Task.isCancelled, self.mode == .toKeyboard else { return }
            withAnimation(.easeOut(duration: 0.18)) { self.mode = .closed }
        }
    }

    func close() {
        guard mode != .closed else { return }
        fallback?.cancel()
        pickerSearching = false
        withAnimation(.easeOut(duration: 0.2)) {
            mode = .closed
            pull = 0
        }
    }

    /// The finger (window coordinates) moving down through the chat: once it is below the panel's
    /// top edge the panel follows it, like the keyboard's interactive dismissal.
    func follow(fingerY: CGFloat, windowHeight: CGFloat) {
        guard mode == .open, !pickerSearching else { return }
        if pull == 0 { pullBase = room }
        let top = windowHeight - Self.bottomInset() - pullBase
        let next = min(pullBase, max(0, fingerY - top))
        if abs(next - pull) >= 0.5 { pull = next }
    }

    /// Let go: past a third of the panel (or flicked down) it closes, otherwise it springs back.
    func endFollow(velocity: CGFloat) {
        guard pull > 0 else { return }
        if pull > pullBase * 0.33 || velocity > 600 {
            close()
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { pull = 0 }
        }
    }

    private func keyboardChanged(visible: CGFloat, duration: Double) {
        let kb = max(0, visible - Self.bottomInset())
        withAnimation(.easeOut(duration: max(0.12, duration))) { keyboard = kb }
        if mode == .toKeyboard && kb >= height - 12 {
            fallback?.cancel()
            mode = .closed
        }
        // Remember the keyboard height once it settles, so the panel matches it next time.
        remember?.cancel()
        guard kb > 150 else { return }
        remember = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled, abs(self.keyboard - kb) < 1 else { return }
            let next = min(420, max(220, kb))
            if abs(next - self.height) >= 2 {
                if self.mode == .open && !self.pickerSearching {
                    self.height = next
                } else {
                    withAnimation(nil) { self.height = next }
                }
                UserDefaults.standard.set(Double(next), forKey: Self.heightKey)
            }
        }
    }

    private nonisolated static func info(_ note: Notification) -> (visible: CGFloat, duration: Double) {
        let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let screenHeight = (note.object as? UIScreen)?.bounds.height ?? end.maxY
        return (max(0, screenHeight - end.minY), duration)
    }

    private static func bottomInset() -> CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        return window?.safeAreaInsets.bottom ?? 0
    }
}

/// Watches a drag over the chat without taking it from the list (it never prevents and is never
/// prevented), for the emoji panel to follow the finger.
struct ChatPanelFollowPan: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var onMove: (_ fingerY: CGFloat, _ windowHeight: CGFloat) -> Void
    var onEnd: (_ velocityY: CGFloat) -> Void

    final class Pan: UIPanGestureRecognizer {
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }

    func makeUIGestureRecognizer(context: Context) -> Pan {
        let pan = Pan()
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: Pan, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: Pan, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            let height = recognizer.view?.window?.bounds.height ?? 0
            guard height > 0 else { return }
            onMove(recognizer.location(in: nil).y, height)
        case .ended, .cancelled, .failed:
            onEnd(recognizer.velocity(in: nil).y)
        default:
            break
        }
    }
}
