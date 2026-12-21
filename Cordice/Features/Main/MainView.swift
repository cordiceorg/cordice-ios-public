import CordiceKit
import SwiftUI
import UIKit

/// The signed-in app (Mobile-V2): the dock is navigation only — Чаты · Звонки · Контакты · Я in
/// the person's order. Search lives at the top of «Чаты» (`.searchable` that folds on scroll).
///
/// Two looks (Внешний вид → «Нижняя панель», `DockStyle`):
/// • «Капсула» (default) — our own floating capsule of icons over the content (`CapsuleDock`), the
///   active tab on a soft pill, dark blurred glass; an ongoing call / the player float above it.
/// • «Системная» — iOS 26's native tab bar: floating Liquid Glass that minimises while a list scrolls
///   down; an ongoing call sits in its bottom accessory (the board's call pill).
/// «Я» is my avatar (Внешний вид → «Вкладка профиля») without a caption, never with a presence dot.
struct MainView: View {
    @Environment(AppModel.self) private var app
    /// My avatar drawn for the tab bar (a circle, original colours).
    @State private var avatarImage: UIImage?

    var body: some View {
        Group {
            switch app.dockStyle {
            case .system: systemTabs
            case .capsule: CapsuleTabs(avatarImage: avatarImage, badge: badge, root: root)
            }
        }
        .onChange(of: app.tab) { _, tab in
            if tab == .calls { app.calls.markSeen() }
        }
        .task(id: avatarKey) { await renderAvatar() }
        .sheet(isPresented: Bindable(app).showCreate) {
            CreateSheet()
                .presentationDetents([.medium, .large])
        }
    }

    /// «Системная»: the native Liquid Glass tab bar (with captions, the call / player accessory).
    private var systemTabs: some View {
        @Bindable var app = app
        return TabView(selection: $app.tab) {
            ForEach(app.dockOrder, id: \.self) { t in
                Tab(value: t) {
                    root(t)
                } label: {
                    label(t)
                }
                .badge(badge(t))
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(DockAccessory(call: app.calls.hasActiveCall, player: dockPlayer))
        .tint(Cd.accent)
    }

    /// A voice / video message playing: its bar in the accessory (not on settings pages unless asked).
    private var dockPlayer: Bool {
        let p = MediaPlayer.shared
        // In a conversation the bar sits under its header (Telegram) — not a second one below.
        return p.track != nil && !app.onChatScreen && (!app.onSettingsPage || p.prefs.inSettings)
    }

    @ViewBuilder
    private func root(_ t: MainTab) -> some View {
        @Bindable var app = app
        switch t {
        case .chats: stack($app.chatsPath) { ChatsTab() }
        case .calls: stack($app.callsPath) { CallsTab() }
        case .contacts: stack($app.contactsPath) { ContactsTab() }
        case .me: stack($app.mePath) { MeTab() }
        }
    }

    /// «Я» is my avatar (or the person icon) without a caption — no «Я» text in the dock;
    /// VoiceOver reads «Профиль».
    @ViewBuilder
    private func label(_ t: MainTab) -> some View {
        if t == .me {
            if app.profileTabMode != .iconLabel, let avatarImage {
                Image(uiImage: avatarImage)
                    .renderingMode(.original)
                    .accessibilityLabel("Профиль")
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .accessibilityLabel("Профиль")
            }
        } else {
            Label(t.title, systemImage: t.symbol)
        }
    }

    private func badge(_ t: MainTab) -> Int {
        switch t {
        case .chats: return app.chats.unreadChatsCount
        case .calls: return app.calls.missedUnseen
        case .contacts: return app.contacts.incomingCount
        case .me: return 0
        }
    }

    private func stack<Root: View>(_ path: Binding<[AppRoute]>, @ViewBuilder root: () -> Root) -> some View {
        NavigationStack(path: path) {
            root()
                .navigationDestination(for: AppRoute.self) { AppRouteView(route: $0) }
        }
    }

    // MARK: The avatar tab icon

    private var avatarKey: String {
        let user = app.meUser.map(UserInfo.init)
        return "\(user?.avatarURL?.absoluteString ?? "")|\(user?.initials ?? app.me?.initials ?? "")|\(user?.tone.palette ?? app.me?.palette ?? 0)|\(app.appearanceRevision)"
    }

    private func renderAvatar() async {
        let user = app.meUser.map(UserInfo.init)
        let initials = user?.initials ?? app.me?.initials ?? "Я"
        let tone = user?.tone ?? AvatarTone(paletteIndex: app.me?.palette ?? 7)
        var photo: UIImage?
        if let url = user?.avatarURL, let loaded = try? await URLSession.shared.data(from: url) {
            photo = UIImage(data: loaded.0)
        }
        guard !Task.isCancelled else { return }
        avatarImage = MainTabAvatar.render(initials: initials, color: UIColor(Cd.color(tone)), photo: photo)
    }
}

/// My avatar as a 28 pt tab bar picture: the photo (aspect fill) or initials on my colour, in a circle.
enum MainTabAvatar {
    static func render(initials: String, color: UIColor, photo: UIImage?, side: CGFloat = 28) -> UIImage {
        let size = CGSize(width: side, height: side)
        let renderer = UIGraphicsImageRenderer(size: size, format: UIGraphicsImageRendererFormat.preferred())
        let image = renderer.image { context in
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(ovalIn: rect).addClip()
            if let photo, photo.size.width > 0, photo.size.height > 0 {
                let scale = max(side / photo.size.width, side / photo.size.height)
                let w = photo.size.width * scale
                let h = photo.size.height * scale
                photo.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
            } else {
                color.setFill()
                context.fill(rect)
                let font = UIFont.systemFont(ofSize: side * (initials.count > 1 ? 0.36 : 0.42), weight: .semibold)
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
                let text = initials as NSString
                let t = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: (side - t.width) / 2, y: (side - t.height) / 2), withAttributes: attributes)
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}

/// Above the tab bar (glass, from the system): the ongoing call, else the player (Android puts both
/// rows in the dock; the accessory holds one — with a call the player shows as the top pill).
///
/// iOS 26.1+ switches the accessory on and off in place (`isEnabled`), so the tabs keep their state.
/// On 26.0 the accessory can only be added or removed, which rebuilds the TabView: there it is used
/// for calls only (rare, and the call screen covers everything anyway) and the player uses the pill.
struct DockAccessory: ViewModifier {
    var call: Bool
    var player: Bool

    /// The player bar can live in the accessory on this system.
    static var playerInDock: Bool {
        if #available(iOS 26.1, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: call || player) {
                if call {
                    ActiveCallAccessory()
                } else {
                    PlayerAccessoryBar()
                }
            }
        } else if call {
            content.tabViewBottomAccessory { ActiveCallAccessory() }
        } else {
            content
        }
    }
}

/// Route → screen. Each feature owns its screens; this is the only switchboard.
struct AppRouteView: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .chat(let chat):
            ChatView(route: chat)
        case .thread(let conversationID, let rootID):
            ThreadView(conversationID: conversationID, rootID: rootID)
        case .chatMedia(let conversationID):
            ChatMediaView(conversationID: conversationID)
        case .server(let id):
            ServerView(serverID: id)
        case .serverSettings(let id):
            ServerSettingsView(serverID: id)
        case .group(let id):
            GroupInfoView(conversationID: id)
        case .user(let id, let conversationID):
            UserProfileView(userID: id, conversationID: conversationID)
        case .settings(let page):
            SettingsPageView(page: page)
        case .newGroup:
            NewGroupView()
        case .newServer:
            NewServerView()
        case .discover:
            DiscoverView()
        case .mentions:
            MentionsView()
        case .archive:
            ChatsArchiveView()
        }
    }
}
