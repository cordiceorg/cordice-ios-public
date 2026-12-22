import CordiceKit
import Combine
import SwiftUI
import UIKit

@main
struct CordiceApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Self.styleSystemBars()
        // Parse the Twemoji pack off the main thread before the chat list needs it.
        EmojiPack.preload()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.model)
                .tint(Cd.accent)
                .onOpenURL { delegate.model.handle(url: $0) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { delegate.model.handle(url: url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // «Код-пароль»: a cover in the app switcher, the lock screen on return when it is due.
            if phase == .background { PasscodeLock.shared.sceneDidEnterBackground() }
            if phase == .active {
                PasscodeLock.shared.sceneBecameActive()
                delegate.model.becameActive()
                // Every start and every return after a while: is this version still fine?
                AppUpdates.shared.checkIfDue()
            }
        }
    }

    /// Navigation titles in Onest (the bars themselves stay system Liquid Glass).
    private static func styleSystemBars() {
        let nav = UINavigationBar.appearance()
        if let large = UIFont(name: "Onest-Bold", size: 32) {
            nav.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large)]
        }
        if let inline = UIFont(name: "Onest-SemiBold", size: 17) {
            nav.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline)]
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    /// Layer 21: an «18+» space answered AGE_RESTRICTED (ask «мне есть 18») or AGE_RESTRICTED_HIDDEN.
    @State private var ageGate: AgeGateAsk?
    @State private var adultSheet = false
    private var updates: AppUpdates { AppUpdates.shared }

    // Split in three: one modifier chain this long is more than the type checker manages in time.
    var body: some View {
        withAlerts(withSheets(content))
    }

    private var content: some View {
        ZStack(alignment: .top) {
            switch app.phase {
            case .signedOut:
                LoginFlowView(flow: app.auth)
                    .transition(.opacity)
            case .signedIn:
                if OnboardingState.shared.pending {
                    // After sign-up: friends from contacts, notifications.
                    OnboardingView()
                        .transition(.opacity)
                } else {
                    MainView()
                        .transition(.opacity)
                    // The voice / video message player where the dock can't hold it, and the mini
                    // circle of a video message whose bubble is off screen (both under the call screens).
                    if playerPill {
                        PlayerPill { app.openTrack($0) }
                            .padding(.top, 52)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    MiniRoundOverlay()
                    // Incoming call, the full-screen call, «Звонок завершён».
                    CallOverlay()
                }
            }
            if let notice = app.notice {
                NoticeBanner(text: notice) { app.notice = nil }
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let toast = app.toast {
                GlassToast(
                    text: toast.text, symbol: toast.symbol,
                    tint: toast.isError ? Cd.danger : Cd.success
                )
                .id(toast.id)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { app.toast = nil }
            }
            // This version is no longer supported: over everything, the sign-in screen too.
            if updates.required {
                RequiredUpdateView(updates: updates)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .background(Cd.n1.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.24), value: app.phase)
        .animation(.easeInOut(duration: 0.24), value: OnboardingState.shared.pending)
        .animation(Cd.Motion.panel, value: app.notice)
        .animation(Cd.Motion.bouncy, value: app.toast)
        .animation(Cd.Motion.panel, value: playerPill)
        // A call takes the sound: the voice / video message pauses.
        .onChange(of: app.calls.hasActiveCall) { _, now in if now { MediaPlayer.shared.pause() } }
        .preferredColorScheme(app.appearance.colorScheme)
        // «Иконки»: SF Symbols take their filled variants in the filled style (Phosphor glyphs read it themselves).
        .cdSymbolStyle()
        // Group headers in sentence case, never letter-spaced capitals (the web's --type-group).
        .textCase(nil)
        .id(app.appearanceRevision)
    }

    private func withSheets(_ view: some View) -> some View {
        @Bindable var app = app
        // Read here (not only inside the bindings) so the body follows them.
        let termsDue = app.phase == .signedIn && app.termsToAccept != nil
        let problemDraft = ProblemReportCenter.shared.draft
        return view
        .fullScreenCover(item: Binding(
            get: { app.storyViewerUser.map(StoryOwner.init) },
            set: { app.storyViewerUser = $0?.id }
        )) { owner in
            StoryViewerOverlay(userID: owner.id)
        }
        .fullScreenCover(isPresented: $app.showStoryComposer) {
            StoryComposerView()
        }
        // «Сообщить о проблеме» (cordice-docs/crowd-testing.md): from Помощь or a shake, over anything.
        .sheet(item: Binding(get: { problemDraft }, set: { ProblemReportCenter.shared.draft = $0 })) { draft in
            ProblemReportView(draft: draft)
                .environment(app)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cordiceShake)) { _ in
            if app.phase == .signedIn, AppSettings.shakeToReport { ProblemReportCenter.shared.open() }
        }
        // Layer 12: a bot's Mini App (opened from a chat; another one replaces it).
        .sheet(item: $app.miniApp) { spec in
            MiniAppSheet(spec: spec)
        }
        // Layer 14: `crdc.xyz/addstickers/<name>` / `addemoji/<name>`.
        .sheet(item: Binding(get: { app.gifPackLink.map(GifPackLinkItem.init) }, set: { app.gifPackLink = $0?.pack })) { item in
            GifPackLinkSheet(pack: item.pack)
                .environment(app)
        }
        .sheet(item: $app.stickerSetLink) { set in
            StickerSetSheet(initial: set)
        }
        // The legal documents changed: the consent checkbox again, nothing else until «Продолжить».
        .fullScreenCover(isPresented: Binding(
            get: { termsDue },
            set: { if !$0 { app.termsToAccept = nil } }
        )) {
            TermsAcceptSheet { app.acceptTerms() }
        }
        // «Доступна версия …» (recommended): after the legal screen, «Позже» puts it off.
        .sheet(isPresented: Binding(
            get: { updates.prompt && !updates.required && !termsDue },
            set: { if !$0 { updates.later() } }
        )) {
            RecommendedUpdateSheet(updates: updates)
        }
        // Signed in: the policy may differ for this server.
        .onChange(of: app.phase) { _, phase in
            if phase == .signedIn { Task { await updates.check() } }
        }
        .animation(.easeInOut(duration: 0.24), value: updates.required)
    }

    private func withAlerts(_ view: some View) -> some View {
        withInvite(withAgeGate(withMiniAppNotice(withLoginAlerts(view))))
    }

    private func withLoginAlerts(_ view: some View) -> some View {
        @Bindable var app = app
        return view
        .sheet(item: Binding(
            get: { app.loginToken.map(LoginTokenItem.init) },
            set: { app.loginToken = $0?.id }
        )) { item in
            LoginConfirmSheet(token: item.id)
                .presentationDetents([.medium])
        }
        .sheet(item: Binding(
            get: { app.e2eeGrantCode.map(LoginTokenItem.init) },
            set: { app.e2eeGrantCode = $0?.id }
        )) { item in
            E2eeLinkGrantSheet(code: item.id)
                .presentationDetents([.medium])
        }
        .alert(
            "Новый вход — это ты?",
            isPresented: Binding(get: { app.newSession != nil }, set: { if !$0 { app.newSession = nil } }),
            presenting: app.newSession
        ) { session in
            Button("Завершить сеанс", role: .destructive) {
                let client = app.connection.client
                Task {
                    if session.unconfirmed {
                        try? await client.confirmSession(session.sessionID, confirmed: false)
                    } else {
                        try? await client.resetSession(session.sessionID)
                    }
                }
            }
            Button("Это я", role: .cancel) {
                // Layer 24: confirms the new sign-in (until then it cannot touch security settings).
                guard session.unconfirmed else { return }
                let client = app.connection.client
                Task { try? await client.confirmSession(session.sessionID, confirmed: true) }
            }
        } message: { session in
            let place = [session.deviceName, session.hasCity ? session.city : nil, session.hasIp ? session.ip : nil]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            Text((place.isEmpty ? "Новое устройство" : place) + ". Если не ты — заверши сеанс.")
        }
        // A bot's Mini App, the first time: someone else's app — or, for an official bot, a partner
        // service (like Wallet in Telegram), with links to its own terms and privacy policy.
    }

    private func withMiniAppNotice(_ view: some View) -> some View {
        @Bindable var app = app
        return view
        .alert(
            app.miniAppNotice.map { MiniAppNoticeText.title($0, profile: app.bots.profiles[$0.botID]) } ?? "",
            isPresented: Binding(get: { app.miniAppNotice != nil }, set: { if !$0 { app.miniAppNotice = nil } }),
            presenting: app.miniAppNotice
        ) { request in
            Button("Открыть") { app.confirmMiniApp(request) }
            if let terms = MiniAppNoticeText.link(app.bots.profiles[request.botID]?.termsURL) {
                Button("Условия") { UIApplication.shared.open(terms) }
            }
            if let privacy = MiniAppNoticeText.link(app.bots.profiles[request.botID]?.privacyURL) {
                Button("Политика конфиденциальности") { UIApplication.shared.open(privacy) }
            }
            Button("Отмена", role: .cancel) { app.miniAppNotice = nil }
        } message: { request in
            Text(MiniAppNoticeText.message(request, profile: app.bots.profiles[request.botID]))
        }
    }

    private func withAgeGate(_ view: some View) -> some View {
        @Bindable var app = app
        return view
        .onReceive(NotificationCenter.default.publisher(for: .cordiceAgeGate).receive(on: DispatchQueue.main)) { n in
            ageGate = AgeGateAsk(hidden: (n.userInfo?["type"] as? String) == "AGE_RESTRICTED_HIDDEN")
        }
        // Layer 21 (cordice-docs/security/sensitive-content.md): «мне есть 18», or where «18+» is allowed for iOS.
        .alert(
            ageGate?.hidden == true ? "Скрыто в приложении для iOS" : "Контент 18+",
            isPresented: Binding(get: { ageGate != nil }, set: { if !$0 { ageGate = nil } }),
            presenting: ageGate
        ) { ask in
            if ask.hidden {
                Button("Понятно", role: .cancel) {}
            } else {
                // Layer 25: the age is confirmed with the birthday (the sheet below).
                Button("Указать дату рождения") { adultSheet = true }
                Button("Отмена", role: .cancel) {}
            }
        } message: { ask in
            Text(ask.hidden
                ? "Пространства 18+ в приложении для iOS скрыты. Включить их можно в веб-версии или на компьютере: «Настройки → Приватность → Контент 18+»."
                : "Владелец отметил это пространство как «18+»: мат, алкоголь, шокирующие темы. Порнография запрещена и здесь. Чтобы войти, подтверди возраст датой рождения — она сохранится в профиле.")
        }
        .sheet(isPresented: $adultSheet) {
            MeAdultBirthdaySheet { _ in app.notice = "Готово — открой ещё раз" }
                .environment(app)
        }
        // An invite link (opened, scanned or typed): which server, how many people — then «Вступить».
    }

    private func withInvite(_ view: some View) -> some View {
        @Bindable var app = app
        return view
        .alert(
            app.pendingInvite.map { "Вступить в «\($0.server.name)»?" } ?? "",
            isPresented: Binding(get: { app.pendingInvite != nil }, set: { if !$0 { app.pendingInvite = nil } }),
            presenting: app.pendingInvite
        ) { invite in
            Button("Вступить") { app.join(invite: invite) }
            Button("Отмена", role: .cancel) {}
        } message: { invite in
            let about = invite.server.hasDescription_p ? invite.server.description_p.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            Text([SrvFormat.members(Int(invite.server.memberCount)), about].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }
}

extension RootView {
    /// The player as a floating pill: outside conversations (they have it under the header), not on
    /// settings pages unless «Плеер в настройках», and only where the dock doesn't show it (a screen
    /// without the tab bar, a call in the accessory, or iOS 26.0 — with «Системная» panel).
    fileprivate var playerPill: Bool {
        let p = MediaPlayer.shared
        guard app.phase == .signedIn, p.track != nil, !app.onChatScreen else { return false }
        if app.onSettingsPage && !p.prefs.inSettings { return false }
        var dockHidden = false
        if case .chatMedia? = app.currentPath.last { dockHidden = true }
        // «Капсула» holds the player above itself next to a call, on any iOS 26.
        if app.dockStyle == .capsule { return dockHidden }
        return dockHidden || app.calls.hasActiveCall || !DockAccessory.playerInDock
    }
}

private struct StoryOwner: Identifiable {
    let id: Int64
}

private struct LoginTokenItem: Identifiable {
    let id: String
}

private struct NoticeBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Cd.pulse)
            Text(text)
                .font(.cdSubhead)
                .foregroundStyle(Cd.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Cd.inkFaint)
            }
            .accessibilityLabel("Закрыть")
        }
        .padding(14)
        .cdGlassPanel(radius: Cd.Radius.lg)
    }
}

/// Layer 21: what the «18+» alert asks.
struct AgeGateAsk: Identifiable {
    let id = UUID()
    /// AGE_RESTRICTED_HIDDEN: nothing to confirm here, only where to allow it.
    let hidden: Bool
}
