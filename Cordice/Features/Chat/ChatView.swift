import CordiceKit
import SwiftUI
import UIKit

/// One conversation (DM / group / broadcast / «Избранное» / server text channel).
struct ChatView: View {
    @Environment(AppModel.self) private var app
    let route: ChatRoute
    @State private var store: ChatStore?
    @State private var token = ChatAttachToken()

    var body: some View {
        Group {
            if let store {
                ChatConversationView(store: store)
            } else {
                Cd.n1.ignoresSafeArea()
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            if store == nil {
                let made = app.makeChatStore(route)
                store = made
                let model = app
                let id = route.conversationID
                token.release = {
                    model.detach(made)
                    // Gone for good (not just covered by a profile): «Продолжать при выходе из чата».
                    if !model.isChatOpen(id) { MediaPlayer.shared.chatClosed(id) }
                }
            }
            if let store { app.attach(store) }
        }
    }
}

/// The thread under a message: the root on top, its replies, and its own field.
struct ThreadView: View {
    @Environment(AppModel.self) private var app
    let conversationID: Int64
    let rootID: Int64
    @State private var store: ChatStore?
    @State private var token = ChatAttachToken()

    var body: some View {
        Group {
            if let store {
                ChatConversationView(store: store)
            } else {
                Cd.n1.ignoresSafeArea()
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            if store == nil {
                let made = app.makeChatStore(app.route(for: conversationID), threadRootID: rootID)
                store = made
                let model = app
                token.release = { model.detach(made) }
            }
            if let store { app.attach(store) }
        }
    }
}

/// Keeps the store receiving live updates while its screen is anywhere in the stack (a profile
/// or a thread pushed on top) and detaches it once the screen is gone for good.
final class ChatAttachToken {
    var release: (@MainActor () -> Void)?

    deinit {
        guard let release else { return }
        Task { @MainActor in release() }
    }
}

private final class ChatBottomGap {
    var value: CGFloat = .infinity
}

private struct ChatConvScrollState: Equatable {
    var nearTop: Bool
    var atBottom: Bool
}

/// «Вниз» as in Telegram (its page-down button): not while reading back up into history; it shows
/// after ~100 pt of the user scrolling back down toward the newest, hides after ~100 pt up again (if
/// scrolling showed it). Kept out of the view state: it changes on every scroll frame.
private final class ChatDownTracker {
    static let step: CGFloat = 100
    var total: CGFloat = 0
    var shownByScroll = false
    /// The finger is on the list or it is coasting from a fling (not a programmatic scroll).
    var userScrolling = false
}

private struct ChatConvRowItem: Identifiable {
    enum Kind {
        case day(String)
        case message(ChatMessage, first: Bool, last: Bool)
    }

    var id: String
    var kind: Kind
}

private enum ChatConvSheet: Identifiable {
    case forward([Int64])
    case reactionPicker(ChatMessage)
    case reactors(ChatMessage)
    case poll
    case reminder(ChatMessage)
    case schedule
    case scheduled
    case pins
    case voters(ChatMessage, Int)
    /// Layer 14: a sticker's set (tapped sticker, the picker's «Открыть набор»).
    case stickerSet(Int64)
    /// Layer 17: a voice message as text.
    case voiceText(ChatMessage)
    /// Layer 18: what of a muted chat still comes with sound.
    case important(ChatMessage)
    /// Layer 20: edit my album; forward one photo of an album.
    case editAlbum(ChatMessage)
    case forwardPhoto(ChatMessage, Int)

    var id: String {
        switch self {
        case .voiceText(let m): return "voice-text-\(m.id)"
        case .important(let m): return "important-\(m.id)"
        case .editAlbum(let m): return "edit-album-\(m.id)"
        case .forwardPhoto(let m, let i): return "forward-photo-\(m.id)-\(i)"
        case .forward(let ids): return "forward-\(ids)"
        case .reactionPicker(let m): return "react-\(m.id)"
        case .reactors(let m): return "reactors-\(m.id)"
        case .poll: return "poll"
        case .reminder(let m): return "remind-\(m.id)"
        case .schedule: return "schedule"
        case .scheduled: return "scheduled"
        case .pins: return "pins"
        case .voters(let m, let o): return "voters-\(m.id)-\(o)"
        case .stickerSet(let id): return "stickers-\(id)"
        }
    }
}

/// The chat's confirmation dialogs and error alert (kept apart so the screen's modifier chain
/// stays small for the type checker).
private struct ChatConvDialogs: ViewModifier {
    var deleteTitle: String
    @Binding var deleting: [ChatMessage]?
    @Binding var failedFor: ChatMessage?
    @Binding var reportFor: ChatMessage?
    @Binding var error: String?
    var online: Bool
    var canCopy: Bool
    var deleteButtons: ([ChatMessage]) -> AnyView
    var retry: (ChatMessage) -> Void
    var copy: (ChatMessage) -> Void
    var discard: (ChatMessage) -> Void
    var report: (ChatMessage, Cordice_V1_ReportReason) -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible, presenting: deleting
            ) { list in
                deleteButtons(list)
            }
            .confirmationDialog(
                "Сообщение не отправлено", isPresented: Binding(get: { failedFor != nil }, set: { if !$0 { failedFor = nil } }),
                titleVisibility: .visible, presenting: failedFor
            ) { m in
                Button("Повторить") { retry(m) }
                if !m.text.isEmpty && canCopy {
                    Button("Скопировать текст") { copy(m) }
                }
                Button("Удалить", role: .destructive) { discard(m) }
                Button("Отмена", role: .cancel) {}
            } message: { _ in
                Text(online ? "Сервер не принял сообщение. Попробуйте ещё раз." : "Нет соединения. Повторите, когда сеть появится.")
            }
            .confirmationDialog(
                "Пожаловаться", isPresented: Binding(get: { reportFor != nil }, set: { if !$0 { reportFor = nil } }),
                titleVisibility: .visible, presenting: reportFor
            ) { m in
                Button("Спам") { report(m, .spam) }
                Button("Оскорбления или травля") { report(m, .abuse) }
                Button("Порнография") { report(m, .porn) }
                Button("Шокирующее без пометки") { report(m, .sensitive) }
                Button("Незаконный контент") { report(m, .illegal) }
                Button("Чужой аккаунт") { report(m, .impersonation) }
                Button("Другое") { report(m, .other) }
                Button("Отмена", role: .cancel) {}
            } message: { _ in
                Text("Жалобу на сообщение увидят модераторы Cordice")
            }
            .alert("Не получилось", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("Понятно", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
    }
}

/// The conversation screen shared by chats and threads (Android `ChatScreen` + `ThreadScreen`):
/// newest at the bottom, older pages load on scroll up; long press → context menu with the
/// reaction palette; swipe left → reply; «Выбрать» → selection with its own bottom bar.
struct ChatConversationView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var store: ChatStore

    @State private var position = ScrollPosition(idType: String.self)
    @State private var atBottom = true
    @State private var downShown = false
    @State private var downTracker = ChatDownTracker()
    @State private var settled = false
    /// Distance of the end of the list from the bottom edge (read without re-rendering the view).
    @State private var bottomGap = ChatBottomGap()
    @State private var visible = false
    @State private var unseenBelow = 0
    @State private var selecting = false
    @State private var selected: Set<Int64> = []
    /// The message list's width: bubbles count their maximum from it (Telegram), not from what is
    /// left of a row, so nothing beside a bubble narrows it.
    @State private var listWidth: CGFloat?
    /// Layer 20: the album viewer (a photo, an area to zoom into, or the area selection on).
    @State private var albumViewer: ChatAlbumViewerItem?
    @State private var searching = false
    @State private var query = ""
    @State private var hits: [Int64] = []
    @State private var hitIndex = 0
    @State private var flashID: Int64?
    @State private var pinIndex = 0
    @Namespace private var galleryNS
    /// The long-press menu: which message, and where its row was when the press fired.
    @State private var menuTarget: ChatMenuTarget?
    @State private var rowFrames = ChatRowFrames()
    /// Telegram's floating date: the day of the topmost row, shown while the list moves.
    @State private var floatingDay: String?
    @State private var floatingShown = false
    @State private var floatingHide: Task<Void, Never>?
    @State private var sheet: ChatConvSheet?
    @State private var deleting: [ChatMessage]?
    @State private var failedFor: ChatMessage?
    @State private var reportFor: ChatMessage?
    @FocusState private var searchFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var emoji = ChatEmojiPanel()
    @State private var recording = false
    /// Layer 13: recording a video message (the composer drives it, the overlay covers the screen).
    @State private var roundRecorder = ChatRoundRecorder()
    @State private var reactTick = 0
    @State private var flashTick = 0

    // MARK: Derived

    private var route: ChatRoute { store.route }
    private var chat: ChatSummary? { store.summary }
    private var peer: UserInfo? { chat?.kind == .dm || chat?.kind == .secret ? chat?.peer : nil }
    private var isSaved: Bool { chat?.isSaved == true }
    private var isSystem: Bool { peer?.isSystem == true }
    private var noForwards: Bool { chat?.noForwards == true }
    private var e2ee: Bool { store.isSealed }
    private var isDirect: Bool { route.kind == .dm || route.kind == .secret }
    private var isBlocked: Bool {
        guard isDirect, !isSaved, let peer else { return false }
        return app.contacts.blocked.contains(peer.id)
    }
    private var readOnlyBroadcast: Bool { chat?.kind == .broadcast && chat?.myRole == .member }
    private var canWrite: Bool { !isSystem && !isBlocked && !readOnlyBroadcast && !e2ee }
    private var canCall: Bool {
        isDirect && !isSaved && !isSystem && peer != nil && peer?.isBot != true && !store.isThread
    }
    private var channelName: String {
        route.title.hasPrefix("#") ? String(route.title.dropFirst()) : route.title
    }
    /// Layer 12: a DM with a bot.
    private var isBotPeer: Bool { isDirect && peer?.isBot == true && !store.isThread }
    /// Layer 12: a DM with a bot, or a group (bots may be in it): their commands, menu, keyboard.
    /// The launch build has no bots: no bar, commands, menu or keyboard.
    private var botsEnabled: Bool { !Launch.mvp && !route.isChannel && !store.isThread && (isBotPeer || route.kind == .group) }
    private var botBar: ChatBotBar? {
        guard botsEnabled else { return nil }
        let list = app.bots.bots(in: route.conversationID)
        guard !list.isEmpty else { return nil }
        return ChatBotBar(conversationID: route.conversationID, bots: list, folded: app.bots.folded.contains(route.conversationID))
    }
    /// An empty chat with a bot: its card in the feed and «Начать» instead of the composer.
    private var botEmpty: Bool { isBotPeer && store.loadedOnce && store.visibleMessages.isEmpty }

    private var placeholder: String {
        if let p = botBar?.keyboard?.placeholder, !p.isEmpty { return p }
        if store.isThread { return "Ответить в треде" }
        if route.isChannel { return "Написать в #\(channelName)" }
        if isSaved { return "Заметка для себя" }
        return "Сообщение"
    }

    static func rowKey(_ m: ChatMessage) -> String {
        m.nonce.map { "n-\($0)" } ?? "m-\(m.id)"
    }

    /// Day dividers and «same author within 5 minutes» runs (first → author / avatar, last → tail).
    private var rows: [ChatConvRowItem] {
        let list = store.visibleMessages
        let cal = Calendar.current
        let now = Date()
        var out: [ChatConvRowItem] = []
        out.reserveCapacity(list.count + 8)
        for (i, m) in list.enumerated() {
            let prev = i > 0 ? list[i - 1] : nil
            let next = i + 1 < list.count ? list[i + 1] : nil
            let newDay = prev.map { !cal.isDate($0.createdAt, inSameDayAs: m.createdAt) } ?? true
            if newDay {
                let day = RuFormat.day(m.createdAt, now: now)
                out.append(ChatConvRowItem(id: "day-\(day)", kind: .day(day)))
            }
            let first = newDay || (prev.map {
                $0.authorID != m.authorID || $0.isService || m.isService || m.createdAt.timeIntervalSince($0.createdAt) > 300
            } ?? true)
            let last = next.map {
                $0.authorID != m.authorID || $0.isService || m.isService
                    || !cal.isDate($0.createdAt, inSameDayAs: m.createdAt) || $0.createdAt.timeIntervalSince(m.createdAt) > 300
            } ?? true
            out.append(ChatConvRowItem(id: Self.rowKey(m), kind: .message(m, first: first, last: last)))
        }
        return out
    }

    private var rowActions: ChatRowActions {
        let conversationID = route.conversationID
        return ChatRowActions(
            openMedia: { m in openGallery(m, 0) },
            jump: { id in jump(to: id) },
            openThread: { m in if !Launch.mvp { app.push(.thread(conversationID: conversationID, rootID: m.id)) } },
            failed: { m in failedFor = m },
            voters: { m, option in sheet = .voters(m, option) },
            openStory: { owner in app.storyViewerUser = owner },
            openStickerSet: { id in sheet = .stickerSet(id) },
            openVoiceText: { m in sheet = .voiceText(m) },
            playVoiceQuote: { q in if !playVoiceQuote(q) { jump(to: q.messageID) } },
            openAlbum: { m, i in openGallery(m, i) },
            albumAction: { a, m, i in albumAction(a, m, i) },
            // Like Telegram: first to the original message (scroll + flash), then the photo opens from there.
            openPhotoQuote: { q in
                jump(to: q.messageID) {
                    if let m = store.messages.first(where: { $0.id == q.messageID }) {
                        openGallery(m, q.photo?.index ?? 0, region: q.photo?.rect)
                    }
                }
            },
            photoOf: { q in
                guard let p = q.photo, let m = store.messages.first(where: { $0.id == q.messageID }) else { return nil }
                let list = photosOf(m)
                return list.indices.contains(p.index) ? list[p.index] : nil
            }
        )
    }

    /// The gallery over every photo and video of the chat, opened at this one.
    private func openGallery(_ m: ChatMessage, _ index: Int, region: [Double]? = nil, selecting: Bool = false) {
        albumViewer = ChatAlbumViewerItem(
            message: m, index: index, region: region, selecting: selecting,
            entries: ChatGalleryEntry.all(in: store.visibleMessages, opening: m)
        )
    }

    /// Layer 20: a reply to one photo of an album, or to an area of it.
    private func replyToPhoto(_ m: ChatMessage, _ index: Int, _ rect: [Double]?) {
        guard canWrite else { return }
        var target = m
        target.photoQuote = PhotoQuote(index: index, rect: rect)
        store.startReply(target)
    }

    /// Layer 20: what a long press on one photo of an album asked for.
    private func albumAction(_ a: ChatAlbumAction, _ m: ChatMessage, _ i: Int) {
        switch a {
        case .reply: replyToPhoto(m, i, nil)
        case .selectArea: openGallery(m, i, selecting: true)
        case .save:
            let list = photosOf(m)
            if list.indices.contains(i) { Task { await saveAlbumPhoto(list[i], app: app) } }
        case .forward: sheet = .forwardPhoto(m, i)
        case .edit: sheet = .editAlbum(m)
        case .drop:
            let left = photosOf(m).enumerated().filter { $0.offset != i }.map { ChatStore.AlbumEditItem.kept($0.element) }
            Task {
                do {
                    try await store.editAlbum(m, items: left, caption: m.text)
                    app.showToast("Фото убрано из альбома", symbol: "checkmark")
                } catch {
                    app.showToast(userMessage(for: error), error: true)
                }
            }
        }
    }

    /// Plays a quoted moment if the message is loaded; false — it isn't, so the row scrolls to it instead.
    private func playVoiceQuote(_ q: ReplyPreview) -> Bool {
        guard let v = q.voice, let m = store.messages.first(where: { $0.id == q.messageID }),
              let track = PlayerTrack(m), let total = m.media?.durationMs, total > 0 else { return false }
        MediaPlayer.shared.seekOrPlay(track, share: Double(v.fromMs) / Double(total))
        return true
    }

    // MARK: Body

    var body: some View {
        screen
            .overlay { menuOverlay }
            .sheet(item: $sheet) { sheetView($0) }
            .fullScreenCover(item: $albumViewer) { item in
                ChatAlbumViewer(
                    item: item, allowSave: !noForwards, namespace: galleryNS,
                    onReply: canWrite ? { m, i, rect in replyToPhoto(m, i, rect) } : nil
                )
            }
            .modifier(dialogs)
            .environment(\.openURL, OpenURLAction { url in open(url) })
    }

    @ViewBuilder
    private var messageList: some View {
        if store.loadedOnce || !store.messages.isEmpty {
            messageScroll
                // The gallery zooms out of the picture in the bubble and back into it.
                .environment(\.chatGalleryNamespace, galleryNS)
        } else {
            Cd.n1.overlay { emptyState }
        }
    }

    private var messageScroll: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if store.isLoadingOlder {
                    ProgressView().padding(14)
                }
                if store.isThread {
                    threadHeader
                }
                ForEach(rows) { row in
                    rowView(row)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)
            // Never wider than the screen: one wide row must not shift the whole conversation sideways.
            .containerRelativeFrame(.horizontal)
            .environment(\.chatListWidth, listWidth)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if listWidth != w { listWidth = w }
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        // Keeps the view in place when older pages are prepended and when the field / keyboard grows.
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        // The open emoji panel follows a swipe down through the chat, like the keyboard does.
        .gesture(ChatPanelFollowPan(enabled: emoji.mode == .open && !emoji.pickerSearching, onMove: { y, h in
            emoji.follow(fingerY: y, windowHeight: h)
        }, onEnd: { v in
            emoji.endFollow(velocity: v)
        }))
        // iOS 26: messages soften under the glass header and composer instead of a frosted band.
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            geo.contentSize.height - (geo.contentOffset.y + geo.containerSize.height)
        } action: { old, gap in
            bottomGap.value = gap
            // The distance to the bottom (not the offset): pages prepended above don't move it.
            trackDown(towardNewest: old - gap)
        }
        .onScrollPhaseChange { _, phase in
            let moving = phase == .interacting || phase == .decelerating
            downTracker.userScrolling = moving
            floatingHide?.cancel()
            if moving {
                if !floatingShown { withAnimation(.easeOut(duration: 0.15)) { floatingShown = true } }
            } else if floatingShown {
                // Telegram keeps it a moment after the list stops.
                floatingHide = Task {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.3)) { floatingShown = false }
                }
            }
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
            // The oldest visible message (the list is chronological; the ids come unordered).
            let seen = Set(ids)
            guard let m = store.visibleMessages.first(where: { seen.contains(Self.rowKey($0)) }) else { return }
            let day = RuFormat.day(m.createdAt)
            if day != floatingDay { floatingDay = day }
        }
        .overlay(alignment: .top) {
            if floatingShown, let floatingDay {
                ChatDayPill(text: floatingDay)
                    .padding(.top, 6)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onScrollGeometryChange(for: ChatConvScrollState.self) { geo in
            // Distance of the newest message from the bottom edge. Whether `containerSize` counts the
            // insets (island + player on top; composer, keyboard below) differs between OS versions: at
            // the true bottom this is anywhere in [-bottomInset, topInset + bottomInset], so the slack
            // covers both (with the keyboard up the bottom inset alone is ~350 pt).
            let below = geo.contentSize.height - (geo.contentOffset.y + geo.containerSize.height)
            let slack = geo.contentInsets.top + geo.contentInsets.bottom
            return ChatConvScrollState(
                nearTop: geo.contentOffset.y + geo.contentInsets.top < 400,
                atBottom: below <= slack + 80
            )
        } action: { _, state in
            scrolled(state)
        }
        .background(Cd.n1)
        .overlay { emptyState }
        // Layer 13: recording a video message — the camera circle over the chat, above the composer
        // (which keeps its controls); the dim reaches under the header.
        .overlay {
            if roundRecorder.active {
                ChatRoundRecordingOverlay(recorder: roundRecorder)
                    .transition(.opacity)
            }
        }
        .animation(Cd.Motion.base, value: roundRecorder.active)
        // Runs again when the first page lands, instead of polling for it.
        .task(id: store.loadedOnce) {
            guard store.loadedOnce, !settled else { return }
            await settle()
        }
    }

    /// The list is only created once there is something to show (see `messageList`), so its
    /// bottom anchor applies on the very first layout: no hiding, no waiting, no jump. This is a
    /// safety net for the rare frame where lazy size estimates leave it short of the end.
    private func settle() async {
        await Task.yield()
        if bottomGap.value > 2 && bottomGap.value.isFinite {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { position.scrollTo(edge: .bottom) }
        }
        settled = true
    }

    private var screen: some View {
        messageList
        // One floating island on top (back, who, actions, pinned, voice); the list scrolls under it.
        .safeAreaInset(edge: .top, spacing: 0) {
            island
                .background(alignment: .top) { islandFade }
                .opacity(roundRecorder.active ? 0.3 : 1)
                .allowsHitTesting(!roundRecorder.active)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .toolbar(.hidden, for: .navigationBar)
        .background { ChatSwipeBackEnabler(fullScreen: !recording && !selecting && !roundRecorder.active).frame(width: 0, height: 0) }
        .task { await store.loadInitial() }
        .task { await store.loadImportant() }
        #if DEBUG
        .task(id: store.loadedOnce) { if store.loadedOnce { demoChatState() } }
        #endif
        .onChange(of: app.chats.importantTicks[route.conversationID]) { _, _ in Task { await store.refreshImportant() } }
        .onAppear {
            visible = true
            markReadIfVisible()
        }
        .onDisappear {
            visible = false
            store.commitDeletion()
            emoji.close()
        }
        // «Открыть» from the player (the bar, the dock, the mini circle): this chat, that message.
        .onChange(of: MediaPlayer.shared.jump, initial: true) { _, target in
            guard let target, target.conversationID == route.conversationID, !store.isThread else { return }
            MediaPlayer.shared.jump = nil
            Task {
                var waited = 0
                while !store.loadedOnce && waited < 50 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    waited += 1
                }
                jump(to: target.messageID)
            }
        }
        .onChange(of: emoji.keyboard) { old, new in
            if new > old && atBottom { keepBottom() }
        }
        .onChange(of: emoji.room) { old, new in
            if new > old && atBottom { keepBottom() }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: reactTick)
        .sensoryFeedback(.selection, trigger: flashTick)
        .onChange(of: store.messages.last?.id) { _, _ in newestChanged() }
        // Layer 24: a screenshot of the «Cordice» chat while it shows a login code — every open code stops
        // working (Telegram's account.invalidateSignInCodes; forwarding is caught by the server itself).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            guard store.messages.contains(where: { $0.authorID == 777_000 && $0.text.hasPrefix("Код для входа в Cordice") }) else { return }
            let client = app.connection.client
            Task { try? await client.invalidateSignInCodes() }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { markReadIfVisible() } }
        .onChange(of: selected) { _, now in if selecting && now.isEmpty { selecting = false } }
        .onChange(of: store.pins.count) { _, count in if pinIndex >= count { pinIndex = 0 } }
        .task(id: searching ? query : nil) { await runSearch() }
        .task(id: botsEnabled) { if botsEnabled { app.bots.load(route.conversationID) } }
        // Layer 12: «force reply» — the answer goes to the bot's question.
        .onChange(of: forceReplyID, initial: true) { _, id in
            guard let id, store.replyTo == nil, store.editing == nil,
                  let m = store.visibleMessages.first(where: { $0.id == id }) else { return }
            store.startReply(m)
        }
        .sensoryFeedback(.selection, trigger: selected)
        .sensoryFeedback(.success, trigger: store.pendingDeletion?.id) { _, new in new != nil }
    }

    private var forceReplyID: Int64? {
        if case .force(_, let id, _)? = botBar?.keyboard, store.loadedOnce { return id }
        return nil
    }

    private var dialogs: ChatConvDialogs {
        ChatConvDialogs(
            deleteTitle: deleteTitle,
            deleting: $deleting,
            failedFor: $failedFor,
            reportFor: $reportFor,
            error: Binding(get: { store.loadedOnce ? store.error : nil }, set: { if $0 == nil { store.clearError() } }),
            online: app.connectionState == .ready,
            canCopy: !noForwards,
            deleteButtons: { list in AnyView(deleteButtons(list)) },
            retry: { store.retry($0) },
            copy: { copy([$0]) },
            discard: { store.requestDelete([$0], forEveryone: false) },
            report: { m, reason in report(m, reason) }
        )
    }


    // MARK: The island (header)

    /// The conversation header in floating Liquid Glass pieces: back, who (avatar, name, status) and
    /// the actions; a pinned message / a playing voice message get a panel under them. Selection and
    /// in-chat search swap the top row for one capsule.
    /// A light shade under the status bar only. No material behind the island: Liquid Glass has to see
    /// the messages under it to look like glass (over a frosted layer it turns into a flat dark plate).
    /// The list's own soft scroll edge (`scrollEdgeEffectStyle`) keeps the text on top legible.
    private var islandFade: some View {
        LinearGradient(stops: [.init(color: Cd.n1.opacity(0.8), location: 0), .init(color: Cd.n1.opacity(0), location: 0.45)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
    }

    private var island: some View {
        // Telegram's glass header: separate pieces (back · who · actions; the player and the pinned
        // message in a panel under them) in one container, so they blend and morph as they change.
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 6) {
                Group {
                    if selecting {
                        selectionTop
                            .frame(minHeight: 48)
                            .cdGlass(Capsule())
                    } else if searching {
                        searchTop
                            .frame(minHeight: 48)
                            .cdGlass(Capsule())
                    } else {
                        headerTop
                    }
                }
                .transition(.opacity)
                if !selecting && !searching && (playerOn || hasPins) {
                    VStack(spacing: 0) {
                        if playerOn {
                            // The app's player (a voice / video message from this chat or another).
                            PlayerBar { t in
                                if t.conversationID == route.conversationID && !store.isThread { jump(to: t.messageID) } else { app.openTrack(t) }
                            }
                            .padding(.bottom, 2)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        if hasPins {
                            if playerOn {
                                Divider().overlay(Cd.line).padding(.horizontal, 12)
                            }
                            pinnedRow
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .cdGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .animation(Cd.Motion.panel, value: selecting)
        .animation(Cd.Motion.panel, value: searching)
        .animation(Cd.Motion.panel, value: store.pins.count)
        .animation(Cd.Motion.panel, value: playerOn)
    }

    private var hasPins: Bool { !store.isThread && !store.pins.isEmpty }

    private var selectionTop: some View {
        HStack(spacing: 8) {
            Button("Отмена") { endSelection() }
                .font(.onest(16, .medium, relativeTo: .body))
                .foregroundStyle(Cd.accentInk)
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
            Spacer(minLength: 0)
            Text("Выбрано: \(selected.count)")
                .font(.cdHeadline)
                .foregroundStyle(Cd.ink)
                .contentTransition(.numericText())
                .animation(Cd.Motion.base, value: selected.count)
            Spacer(minLength: 0)
            Button("Все") { selectAll() }
                .font(.onest(16, .medium, relativeTo: .body))
                .foregroundStyle(Cd.accentInk)
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
        }
    }

    private var searchTop: some View {
        HStack(spacing: 4) {
            searchField
            Button("Отмена") { stopSearch() }
                .font(.onest(16, .medium, relativeTo: .body))
                .foregroundStyle(Cd.accentInk)
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
        }
    }

    private var headerTop: some View {
        HStack(spacing: 8) {
            islandButton("chevron.left", "Назад", size: 19) { dismiss() }
                .frame(width: 48, height: 48)
                .cdGlass(Circle(), interactive: true)
            header
                .padding(.leading, 7)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .cdGlass(Capsule())
            HStack(spacing: 0) {
                if canCall {
                    islandButton("phone", "Позвонить") { startCall(video: false) }
                }
                if !store.isThread {
                    islandButton("magnifyingglass", "Поиск в чате") { startSearch() }
                }
                moreMenu
            }
            .padding(.horizontal, 2)
            .frame(minHeight: 48)
            .cdGlass(Capsule())
        }
    }

    private func islandButton(_ symbol: String, _ label: String, size: CGFloat = 17, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Cd.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var header: some View {
        Button {
            openInfo()
        } label: {
            HStack(spacing: 10) {
                headerAvatar
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        if route.isChannel && !store.isThread {
                            Image(systemName: "number")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Cd.inkFaint)
                        }
                        // The web's --type-head: 16/20 semibold.
                        emojiText(title, font: .cdHeadline, size: 16)
                            .foregroundStyle(Cd.ink)
                            .lineLimit(1)
                        // Auto-delete is on: a small timer by the name (the web's `TtlBadge`).
                        if let ttl = chat?.messageTTL, ttl > 0, !store.isThread {
                            PhIcon("timer", size: 13)
                                .foregroundStyle(Cd.inkFaint)
                                .accessibilityLabel("Автоудаление: сообщения исчезают \(ChatTTL.after(ttl))")
                        }
                        if isBotPeer {
                            Text("бот")
                                .font(.onest(11.5, .semibold, relativeTo: .caption2))
                                .foregroundStyle(Cd.accentInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Cd.accentSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .padding(.leading, 4)
                        }
                    }
                    if app.connectionState != .ready {
                        ConnectionStatusText()
                    } else if let sub = subtitle {
                        Text(sub.text)
                            .font(.cdCaption)
                            .foregroundStyle(sub.color)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(infoRoute != nil)
        .accessibilityLabel(title)
        .accessibilityHint(infoRoute == nil ? "" : "Открыть профиль")
    }

    @ViewBuilder
    private var headerAvatar: some View {
        if store.isThread {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
                .frame(width: 34, height: 34)
                .background(Cd.accentSoft, in: Circle())
        } else if route.isChannel {
            EmptyView()
        } else if let chat {
            Avatar(chat: chat, size: 34, presence: isBotPeer ? nil : peer.flatMap { app.users.status($0.id) })
        } else {
            Avatar(initials: RuFormat.initials(route.title), tone: AvatarTone(serverColor: 0), size: 34, square: route.kind == .broadcast)
        }
    }

    private var title: String {
        if store.isThread {
            let t = store.threadRoot?.thread?.title ?? ""
            return t.isEmpty ? "Тред" : t
        }
        if route.isChannel { return channelName }
        return chat?.title ?? route.title
    }

    private var subtitle: (text: String, color: Color)? {
        if store.isThread {
            let n = store.visibleMessages.count
            return ("\(n) \(RuFormat.plural(n, "ответ", "ответа", "ответов"))", Cd.inkFaint)
        }
        if route.isChannel {
            if let typing = store.channelTypingText { return (typing, Cd.accentInk) }
            guard let server = route.serverID.flatMap({ app.servers.server($0) }) else { return nil }
            return ("\(server.name) · \(server.memberCount) участн.", Cd.inkFaint)
        }
        if let typing = app.chats.typingText(for: route.conversationID, isGroup: !isDirect) {
            return (typing, Cd.accentInk)
        }
        if isSaved { return ("Только вы · все устройства", Cd.inkFaint) }
        if isDirect {
            if isSystem { return ("служебный", Cd.inkFaint) }
            if peer?.isBot == true { return ("бот", Cd.inkFaint) }
            guard let peer, let seen = app.users.lastSeenText(peer.id) else { return nil }
            return (seen, app.users.status(peer.id) == .online ? Cd.success : Cd.inkFaint)
        }
        if let line = chat?.subtitle { return (line, Cd.inkFaint) }
        return nil
    }

    private var infoRoute: AppRoute? {
        guard !store.isThread, !route.isChannel, !isSaved, !isSystem else { return nil }
        if isDirect {
            return peer.map { .user($0.id, conversationID: route.conversationID) }
        }
        return .group(route.conversationID)
    }

    private func openInfo() {
        if let infoRoute { app.push(infoRoute) }
    }

    private var moreMenu: some View {
        Menu {
            if canCall {
                Button {
                    startCall(video: true)
                } label: {
                    Label("Видеозвонок", systemImage: "video")
                }
            }
            if store.isThread {
                Button {
                    startSearch()
                } label: {
                    Label("Поиск в чате", systemImage: "magnifyingglass")
                }
            }
            if !store.isThread {
                Button {
                    app.push(.chatMedia(conversationID: route.conversationID))
                } label: {
                    Label("Медиа и файлы", systemImage: "photo.on.rectangle.angled")
                }
            }
            if !store.isThread && !store.pins.isEmpty {
                Button {
                    sheet = .pins
                } label: {
                    Label("Закреплённые", systemImage: "pin")
                }
            }
            if !Launch.mvp && !store.isThread && store.scheduledCount > 0 {
                Button {
                    sheet = .scheduled
                } label: {
                    Label("Отложенные · \(store.scheduledCount)", systemImage: "clock")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Cd.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .accessibilityLabel("Ещё")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Cd.inkFaint)
            TextField("Поиск в чате", text: $query)
                .font(.cdBody)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Cd.inkFaint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Стереть")
            }
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 220, minHeight: 36)
    }

    // MARK: Rows

    @ViewBuilder
    private var threadHeader: some View {
        if let root = store.threadRoot {
            VStack(spacing: 0) {
                messageContent(root, first: true, last: true, interactive: false)
                ChatDayDivider(text: "Начало треда")
                if store.loadedOnce && store.visibleMessages.isEmpty {
                    Text("Ответов пока нет")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkFaint)
                        .padding(.vertical, 20)
                }
            }
            .padding(.top, 6)
        } else if !store.loadedOnce {
            ProgressView().padding(20)
        }
    }

    @ViewBuilder
    private func rowView(_ row: ChatConvRowItem) -> some View {
        switch row.kind {
        case .day(let text):
            ChatDayDivider(text: text)
                .id(row.id)
        case .message(let m, let first, let last):
            VStack(spacing: 0) {
                if m.id == store.newLineMessageID {
                    ChatNewMessagesLine()
                }
                messageRow(m, first: first, last: last)
            }
            .modifier(ChatSendRise(fresh: m.isLocal && store.isMine(m) && -m.createdAt.timeIntervalSinceNow < 1))
            .id(row.id)
        }
    }

    private func messageRow(_ m: ChatMessage, first: Bool, last: Bool) -> some View {
        let selectable = !m.isLocal && !m.isService
        let isSelected = selected.contains(m.id)
        let check = selecting && !m.isService
        // Bubbles: the check lies over the row's leading edge and incoming rows slide right to make
        // room (Telegram) — the layout of the row, and so every bubble's width, stays as it was.
        // A server channel's rows are full-width text: they make room by narrowing, as before.
        let bubbles = !route.isChannel && !m.isService
        return HStack(spacing: 8) {
            if check && !bubbles {
                selectMark(isSelected, selectable: selectable)
            }
            messageContent(m, first: first, last: last, interactive: !selecting, selectShift: check && bubbles ? 34 : 0)
        }
        .overlay(alignment: .leading) {
            if check && bubbles {
                selectMark(isSelected, selectable: selectable)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [rowFrames] rect in rowFrames.set(m.id, rect) }
        .padding(.top, m.isService ? 0 : (first ? 6 : 2))
        .background {
            // A bubble flashes itself (ChatBubble); a channel's row or a service line flashes whole.
            if flashID == m.id && (route.isChannel || m.isService) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Cd.accent.opacity(0.32))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -2)
                    .transition(.opacity)
            }
        }
        .brightness(flashID == m.id && route.isChannel ? 0.06 : 0)
        .opacity(menuTarget?.message.id == m.id ? 0 : 1)
        .overlay {
            if selecting {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { if selectable { toggle(m.id) } }
            }
        }
        .animation(Cd.Motion.base, value: selecting)
        .modifier(ChatSwipeToReply(enabled: canWrite && !selecting && selectable, outgoing: store.isMine(m)) { store.startReply(m) })
        // Telegram's menu (ChatMessageMenu). An album keeps the system one: its photos have their own.
        .gesture(ChatLongPress(enabled: !selecting && !m.isService && m.album.count <= 1) { openMenu(m, first: first, last: last) })
        .modifier(ChatAlbumRowMenu(active: !selecting && !m.isService && m.album.count > 1, menu: { menu(m) }, preview: { preview(m) }))
    }

    private func selectMark(_ isSelected: Bool, selectable: Bool) -> some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            // The empty mark stays an outline under «Иконки: Залитые» (root `.symbolVariant(.fill)`).
            .symbolVariant(.none)
            .font(.system(size: 22))
            .foregroundStyle(isSelected ? Cd.accent : Cd.inkFaint)
            .opacity(selectable ? 1 : 0.3)
            .contentTransition(.symbolEffect(.replace))
            .transition(.move(edge: .leading).combined(with: .opacity))
    }

    private func openMenu(_ m: ChatMessage, first: Bool, last: Bool) {
        guard menuTarget == nil, let frame = rowFrames.frame(m.id) else { return }
        searchFocused = false
        menuTarget = ChatMenuTarget(message: m, first: first, last: last, frame: frame)
    }

    @ViewBuilder
    private var menuOverlay: some View {
        if let t = menuTarget {
            let m = t.message
            ChatMessageMenu(
                source: t.frame,
                reactions: m.isLocal || e2ee ? nil : Array(ChatStore.quickReactions.prefix(6)),
                items: menuItems(m),
                alignTrailing: store.isMine(m) && !route.isChannel,
                onReact: { e in
                    store.toggleReaction(e, on: m)
                    reactTick += 1
                },
                onMoreReactions: { sheet = .reactionPicker(m) },
                onClose: { menuTarget = nil }
            ) {
                messageContent(m, first: t.first, last: t.last, interactive: true)
                    .environment(app)
                    .environment(\.chatListWidth, listWidth)
            }
        }
    }

    @ViewBuilder
    private func messageContent(_ m: ChatMessage, first: Bool, last: Bool, interactive: Bool, selectShift: CGFloat = 0) -> some View {
        if m.isService {
            ChatServiceLine(message: m)
        } else if route.isChannel {
            ChatFeedRow(message: m, store: store, head: first, interactive: interactive, actions: rowActions)
        } else {
            let groupish = route.kind == .group || route.kind == .broadcast
            ChatBubbleRow(
                message: m, store: store, showAuthor: first && groupish && !store.isMine(m), tail: last,
                interactive: interactive, actions: rowActions,
                avatarSlot: route.kind == .group, showAvatar: last, flash: flashID == m.id, first: first,
                selectShift: selectShift
            )
        }
    }

    private func preview(_ m: ChatMessage) -> some View {
        messageContent(m, first: true, last: true, interactive: false)
            .frame(width: 320)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .background(Cd.n1)
            .environment(app)
    }

    // MARK: Context menu

    @ViewBuilder
    private func menu(_ m: ChatMessage) -> some View {
        if !m.isLocal && !e2ee {
            ControlGroup {
                ForEach(ChatStore.quickReactions.prefix(6), id: \.self) { e in
                    Button {
                        store.toggleReaction(e, on: m)
                        reactTick += 1
                    } label: {
                        if let img = EmojiPack.shared.png(for: e)
                            .flatMap({ EmojiPack.shared.inlineImage(png: $0, side: 28) })?
                            .withRenderingMode(.alwaysOriginal) {
                            Image(uiImage: img)
                        } else {
                            Text(e)
                        }
                    }
                    .accessibilityLabel(e)
                }
                Button {
                    sheet = .reactionPicker(m)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Все реакции")
            }
            .controlGroupStyle(.palette)
            // A reaction closes the menu at once.
            .menuActionDismissBehavior(.enabled)
        }
        ForEach(menuItems(m)) { item in
            Button(role: item.destructive ? .destructive : nil, action: item.action) {
                Label(item.title, systemImage: item.symbol)
            }
        }
    }

    /// The menu's actions (the reactions are drawn by the menu itself).
    private func menuItems(_ m: ChatMessage) -> [ChatMenuItem] {
        var items: [ChatMenuItem] = []
        if canWrite && !m.isLocal {
            items.append(ChatMenuItem(title: "Ответить", symbol: "arrowshape.turn.up.left") { store.startReply(m) })
        }
        if canThread(m) {
            items.append(ChatMenuItem(title: m.thread == nil ? "Ответить в треде" : "Открыть тред", symbol: "bubble.left.and.text.bubble.right") { openThread(m) })
        }
        if !m.text.isEmpty && !noForwards {
            items.append(ChatMenuItem(title: "Скопировать", symbol: "doc.on.doc") { copy([m]) })
        }
        if !m.isLocal && !noForwards {
            items.append(ChatMenuItem(title: "Переслать", symbol: "arrowshape.turn.up.right") { sheet = .forward([m.id]) })
        }
        // The launch build has no GIF of its own, reminders or polls.
        if !Launch.mvp, let gif = m.gif, !m.isLocal {
            items.append(ChatMenuItem(title: "Сохранить GIF", symbol: "square.and.arrow.down") { saveGif(gif) })
        }
        if !m.isLocal && !store.isThread {
            let pinned = store.isPinned(m)
            items.append(ChatMenuItem(title: pinned ? "Открепить" : "Закрепить", symbol: pinned ? "pin.slash" : "pin") { togglePin(m) })
        }
        if store.isMine(m) && m.media == nil && m.poll == nil && !m.isLocal && !m.text.isEmpty && !m.isEncrypted && !m.forwarded {
            items.append(ChatMenuItem(title: "Изменить", symbol: "pencil") { store.startEditing(m) })
        }
        if !Launch.mvp && !m.isLocal && !e2ee {
            items.append(ChatMenuItem(title: "Напомнить", symbol: "alarm") { sheet = .reminder(m) })
        }
        if !m.isLocal && store.importantApplies {
            items.append(ChatMenuItem(title: "Важные посты со звуком", symbol: "bell.badge") { sheet = .important(m) })
        }
        if !Launch.mvp, let poll = m.poll, store.isMine(m), !poll.closed, !m.isLocal {
            items.append(ChatMenuItem(title: "Завершить опрос", symbol: "checkmark.circle") { store.closePoll(m) })
        }
        if !m.reactions.isEmpty {
            items.append(ChatMenuItem(title: "Кто отреагировал", symbol: "face.smiling") { sheet = .reactors(m) })
        }
        if !m.isLocal {
            items.append(ChatMenuItem(title: "Выбрать", symbol: "checkmark.circle") { selecting = true; selected = [m.id] })
        }
        if !store.isMine(m) && !m.isLocal && m.authorID != nil {
            items.append(ChatMenuItem(title: "Пожаловаться", symbol: "exclamationmark.bubble", destructive: true) { reportFor = m })
        }
        items.append(ChatMenuItem(title: "Удалить", symbol: "trash", destructive: true) { deleting = [m] })
        return items
    }

    /// «Сохранить GIF»: `gifs.save` → on top of «Мои GIF».
    private func saveGif(_ gif: GifItem) {
        Task {
            do {
                try await app.stickers.save(gifID: gif.id)
                app.showToast("Сохранено в «Мои GIF»")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func canThread(_ m: ChatMessage) -> Bool {
        !Launch.mvp && !store.isThread && !isDirect && !e2ee && m.threadRootID == nil && !m.isLocal
    }

    // MARK: Bars

    /// The pinned row inside the island: tap → jump to it and show the next one.
    @ViewBuilder
    private var pinnedRow: some View {
        let pins = store.pins
        if !pins.isEmpty {
            let i = min(pinIndex, pins.count - 1)
            let m = pins[i]
            HStack(spacing: 10) {
                VStack(spacing: 2) {
                    ForEach(0..<min(pins.count, 4), id: \.self) { k in
                        Capsule().fill(k == min(i, 3) ? Cd.accent : Cd.accent.opacity(0.3))
                    }
                }
                .frame(width: 3, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pins.count > 1 ? "Закреплено \(i + 1) из \(pins.count)" : "Закреплено")
                        .font(.onest(13, .semibold, relativeTo: .footnote))
                        .foregroundStyle(Cd.accentInk)
                    emojiText(m.preview.isEmpty ? "Вложение" : m.preview, font: .onest(14, relativeTo: .subheadline), size: 14)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                        .id(m.id)
                        .transition(.push(from: .bottom))
                }
                Spacer(minLength: 0)
                Button {
                    sheet = .pins
                } label: {
                    Image(systemName: "pin")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Cd.inkMuted)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Все закреплённые")
            }
            .padding(.leading, 14)
            .padding(.trailing, 2)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .onTapGesture {
                jump(to: m.id)
                withAnimation(Cd.Motion.panel) { pinIndex = (i + 1) % pins.count }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        }
    }

    /// Something plays in the app's player (the bar reads the details itself).
    private var playerOn: Bool { MediaPlayer.shared.track != nil }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            bottomControls
            emojiPanel
            botKeyboardPanel
        }
    }

    /// Layer 12: the bot's reply keyboard in the system keyboard's place (like the emoji panel).
    @ViewBuilder
    private var botKeyboardPanel: some View {
        if let bar = botBar, let kb = bar.reply, bar.keyboardOpen, emoji.room == 0, canWrite, !selecting, !searching, !recording, store.editing == nil, !botEmpty {
            ReplyKeyboardPanel(conversationID: bar.conversationID, keyboard: kb, height: emoji.height) { text in
                store.send(text: text, reply: store.replyTo)
                store.cancelComposerMode()
                scrollToBottom()
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// The emoji panel in the keyboard's place (see `ChatEmojiPanel`).
    @ViewBuilder
    private var emojiPanel: some View {
        if emoji.room > 0 && canWrite && !selecting && !searching {
            // Layer 14: Эмодзи · Стикеры · GIF (the Twemoji picker is the first tab).
            ChatMediaPanel(
                store: store,
                searching: emoji.pickerSearching,
                onSent: { scrollToBottom() },
                onOpenSet: { id in sheet = .stickerSet(id) }
            )
            .environment(\.emojiSearchFocused, Binding(get: { emoji.pickerSearching }, set: { emoji.pickerSearching = $0 }))
            .frame(height: emoji.pickerHeight)
            .frame(maxWidth: .infinity)
            .frame(height: emoji.room, alignment: .top)
            .clipped()
            .background { Cd.n2.ignoresSafeArea(.container, edges: .bottom) }
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 8) {
            if let pending = store.pendingDeletion {
                undoBar(pending)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if searching {
                searchNavigator
            } else if selecting {
                selectionBar
            } else if isBlocked {
                Button {
                    unblock()
                } label: {
                    Text("Разблокировать")
                        .font(.cdHeadline)
                        .foregroundStyle(Cd.accentInk)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.glass)
            } else if isSystem {
                Text("Это служебный чат Cordice — ответить нельзя")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(12)
            } else if e2ee {
                // iOS cannot encrypt yet: the chat is read-only here.
                Text("Чат защищён сквозным шифрованием. На iPhone писать в него пока нельзя — откройте Cordice в браузере или на Android")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(12)
            } else if botEmpty {
                BotStartBar {
                    store.send(text: "/start")
                    scrollToBottom()
                }
            } else if readOnlyBroadcast {
                Text("Публикуют только администраторы канала")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)
                    .frame(maxWidth: .infinity)
                    .padding(12)
            } else {
                if !Launch.mvp && store.scheduledCount > 0 && !store.isThread && !route.isChannel {
                    HStack {
                        Button {
                            sheet = .scheduled
                        } label: {
                            Label("Отложенные · \(store.scheduledCount)", systemImage: "clock")
                                .font(.onest(13.5, .semibold, relativeTo: .footnote))
                                .foregroundStyle(Cd.accentInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                        .cdGlassCapsule(interactive: true)
                        Spacer()
                    }
                }
                ChatComposerBar(
                    store: store,
                    placeholder: placeholder,
                    allowSendOptions: !e2ee && !store.isThread && !route.isChannel,
                    allowPoll: !e2ee && !Launch.mvp,
                    onPoll: { sheet = .poll },
                    onSchedule: { sheet = .schedule },
                    didSend: { scrollToBottom(animated: false) },
                    emoji: emoji,
                    mentionables: store.mentionables,
                    everyone: store.everyoneCount,
                    onRecordingChange: { recording = $0 },
                    onFocus: { if atBottom { keepBottom() } },
                    bots: botBar,
                    onBotSend: { text in
                        store.send(text: text, reply: store.replyTo)
                        store.cancelComposerMode()
                        scrollToBottom()
                    },
                    roundRecorder: e2ee ? nil : roundRecorder
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(Cd.Motion.panel, value: store.pendingDeletion?.id)
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 10) {
                importantButton
                mentionButton
                jumpButton
            }
            .alignmentGuide(.top) { d in d[.bottom] + 8 }
            .padding(.trailing, 14)
            .animation(Cd.Motion.bouncy, value: store.mentionsLeft)
            .animation(Cd.Motion.bouncy, value: store.importantLeft)
            .animation(Cd.Motion.bouncy, value: atBottom)
            .animation(Cd.Motion.bouncy, value: downShown)
            .animation(Cd.Motion.base, value: recording)
        }
    }

    /// The bell (layer 18): jumps through the unread important posts of a muted chat, oldest first.
    @ViewBuilder
    private var importantButton: some View {
        if store.importantLeft > 0 && !selecting && !recording && !searching {
            GlassIconButton(symbol: "bell.fill", label: "К важному посту", foreground: Cd.accentInk) {
                Task {
                    if let id = await store.nextImportant() { jump(to: id) }
                }
            }
            .overlay(alignment: .topTrailing) {
                UnreadBadge(count: store.importantLeft).offset(x: 6, y: -6)
            }
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    /// «@»: jumps through the mentions of me that were unread when the chat opened, oldest first.
    @ViewBuilder
    private var mentionButton: some View {
        if store.mentionsLeft > 0 && !selecting && !recording && !searching {
            GlassIconButton(symbol: "at", label: "К упоминанию", size: 40, foreground: Cd.pulse) {
                Task {
                    if let id = await store.nextMention() { jump(to: id) }
                }
            }
            .overlay(alignment: .topTrailing) {
                UnreadBadge(count: store.mentionsLeft, mention: true).offset(x: 6, y: -6)
            }
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var jumpButton: some View {
        if !atBottom && (downShown || unseenBelow > 0) && !selecting && !recording && !store.visibleMessages.isEmpty {
            // Telegram's 40 pt round button.
            GlassIconButton(symbol: "chevron.down", label: "Вниз", size: 40) { scrollToBottom() }
                .overlay(alignment: .topTrailing) {
                    if unseenBelow > 0 {
                        UnreadBadge(count: unseenBelow).offset(x: 6, y: -6)
                    }
                }
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private func undoBar(_ pending: ChatPendingDeletion) -> some View {
        let n = pending.messages.count
        return HStack(spacing: 10) {
            ChatUndoRing(started: pending.started, seconds: ChatPendingDeletion.undoSeconds)
            Text(n == 1 ? "Сообщение удалено" : "Удалено: \(n)")
                .font(.onest(14.5, .medium, relativeTo: .subheadline))
                .foregroundStyle(Cd.ink)
            Spacer()
            Button("Отменить") { store.undoDeletion() }
                .font(.onest(14.5, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Cd.accentInk)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .cdGlassCapsule()
    }

    private var searchNavigator: some View {
        HStack(spacing: 4) {
            Text(hits.isEmpty ? (query.trimmingCharacters(in: .whitespaces).isEmpty ? "Поиск в чате" : "Ничего не найдено") : "\(hitIndex + 1) из \(hits.count)")
                .font(.onest(15, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Cd.ink)
                .monospacedDigit()
            Spacer()
            Button {
                if hitIndex < hits.count - 1 { hitIndex += 1; jump(to: hits[hitIndex]) }
            } label: {
                Image(systemName: "chevron.up").frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .disabled(hitIndex >= hits.count - 1)
            .accessibilityLabel("Раньше")
            Button {
                if hitIndex > 0 { hitIndex -= 1; jump(to: hits[hitIndex]) }
            } label: {
                Image(systemName: "chevron.down").frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .disabled(hitIndex <= 0)
            .accessibilityLabel("Позже")
        }
        .font(.system(size: 17, weight: .semibold))
        .tint(Cd.accentInk)
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(minHeight: 50)
        .cdGlassCapsule()
    }

    private var selectionBar: some View {
        let list = store.visibleMessages.filter { selected.contains($0.id) }
        return HStack(spacing: 0) {
            // Layer 19: one reply to up to five of them (only one in end-to-end chats).
            selectionAction("Ответить", "arrowshape.turn.up.left", enabled: canWrite && !list.isEmpty && list.count <= ChatStore.maxReplyQuotes && (!e2ee || list.count == 1) && list.allSatisfy { !$0.isLocal }) {
                store.startMultiReply(list)
                endSelection()
            }
            selectionAction("Переслать", "arrowshape.turn.up.right", enabled: !list.isEmpty && !noForwards) {
                sheet = .forward(list.map(\.id))
            }
            selectionAction("Копировать", "doc.on.doc", enabled: !noForwards && list.contains { !$0.text.isEmpty }) {
                copy(list)
                endSelection()
            }
            if !store.isThread {
                selectionAction("Закрепить", "pin", enabled: list.count == 1) {
                    if let m = list.first { togglePin(m) }
                    endSelection()
                }
            }
            selectionAction("Удалить", "trash", enabled: !list.isEmpty, danger: true) {
                deleting = list
            }
        }
        .padding(.vertical, 6)
        .cdGlassCapsule()
    }

    private func selectionAction(_ title: String, _ symbol: String, enabled: Bool, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                Text(title).font(.onest(11.5, .semibold, relativeTo: .caption2))
            }
            .foregroundStyle(enabled ? (danger ? Cd.danger : Cd.accentInk) : Cd.inkFaint.opacity(0.5))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    @ViewBuilder
    private var emptyState: some View {
        if store.visibleMessages.isEmpty && !store.isThread {
            if let error = store.error, !store.loadedOnce {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "История не загрузилась", message: error, actionTitle: "Повторить") {
                    store.clearError()
                    Task { await store.loadInitial() }
                }
            } else if !store.loadedOnce {
                ProgressView()
            } else if isBotPeer {
                BotIntroView(botID: peer?.id ?? 0, info: app.bots.bots(in: route.conversationID).first)
            } else {
                VStack(spacing: 8) {
                    Mascot(name: "wave", size: 150)
                    Text(route.isChannel ? "Здесь пока тихо" : "Тут пока пусто")
                        .font(.onest(19, .bold, relativeTo: .title3))
                        .foregroundStyle(Cd.ink)
                    Text(route.isChannel ? "Напишите первым — канал оживёт" : "Поздоровайтесь — помашите рукой или запишите голосовое")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkFaint)
                        .multilineTextAlignment(.center)
                    if canWrite && !route.isChannel {
                        Button {
                            store.send(text: "👋")
                        } label: {
                            HStack(spacing: 8) {
                                EmojiImage("👋", size: 24)
                                Text("Помахать")
                                    .font(.onest(15, .semibold, relativeTo: .subheadline))
                                    .foregroundStyle(Cd.ink)
                            }
                            .padding(.horizontal, 6)
                        }
                        .buttonStyle(.glass)
                        .padding(.top, 8)
                    }
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    #if DEBUG
    /// Demo mode (screenshots): `-demoChat <state>` opens that state of the chat once it has loaded.
    private func demoChatState() {
        guard DemoMode.isOn, let state = UserDefaults.standard.string(forKey: "demoChat") else { return }
        let list = store.visibleMessages.filter { !$0.isService }
        guard let last = list.last else { return }
        let mine = list.last { $0.authorID == DemoData.meID } ?? last
        let theirs = list.last { $0.authorID != DemoData.meID } ?? last
        switch state {
        case "reply": store.replyTo = theirs
        case "edit": store.editing = mine
        case "select":
            selecting = true
            selected = Set(list.suffix(3).map(\.id))
        case "search":
            searching = true
            query = "завтра"
        case "poll": sheet = .poll
        case "schedule": sheet = .schedule
        case "scheduled": sheet = .scheduled
        case "pins": sheet = .pins
        case "forward": sheet = .forward([theirs.id])
        case "react": sheet = .reactionPicker(theirs)
        case "reminder": sheet = .reminder(theirs)
        default: break
        }
    }
    #endif

    // MARK: Sheets

    @ViewBuilder
    private func sheetView(_ s: ChatConvSheet) -> some View {
        switch s {
        case .important(let m):
            ChatImportantSheet(conversationID: route.conversationID, chatName: chat?.title ?? route.title, postText: m.text)
                .presentationDetents([.large])
        case .voiceText(let m):
            ChatVoiceSheet(message: m, onQuote: canWrite ? { q in
                var reply = m
                reply.text = q.text
                reply.attachment = nil
                reply.voiceQuote = q
                store.editing = nil
                store.replyTo = reply
            } : nil)
            .presentationDetents([.large, .medium])
        case .editAlbum(let m):
            ChatEditAlbumSheet(store: store, message: m)
        case .forwardPhoto(let m, let i):
            ChatForwardSheet(store: store, ids: [m.id], albumIndex: i)
        case .forward(let ids):
            ChatForwardSheet(store: store, ids: ids) { endSelection() }
        case .reactionPicker(let m):
            ChatReactionPickerSheet(store: store, message: m)
                .presentationDetents([.medium, .large])
        case .reactors(let m):
            ChatReactorsSheet(store: store, message: m)
                .presentationDetents([.medium, .large])
        case .poll:
            ChatPollCreateSheet(store: store)
        case .reminder(let m):
            ChatTimePickerSheet(title: "Напомнить", note: "Напоминание придёт в чат «Cordice» со ссылкой на сообщение") { date in
                remind(m, at: date)
            }
            .presentationDetents([.medium, .large])
        case .schedule:
            ChatTimePickerSheet(title: "Отправить позже", note: nil) { date in schedule(at: date) }
                .presentationDetents([.medium, .large])
        case .scheduled:
            ChatScheduledSheet(store: store)
                .presentationDetents([.medium, .large])
        case .pins:
            ChatPinnedSheet(store: store, canPin: true) { id in jump(to: id) }
                .presentationDetents([.medium, .large])
        case .voters(let m, let option):
            ChatPollVotersSheet(store: store, message: m, option: option)
                .presentationDetents([.medium, .large])
        case .stickerSet(let id):
            // Tapping a sticker there sends it here (when this chat can be written to).
            StickerSetSheet(setID: id, onSend: canWrite ? sendFromSet : nil)
        }
    }

    /// A sticker tapped in its set's sheet goes to this chat.
    private func sendFromSet(_ s: StickerItem) {
        store.sendSticker(s)
        app.stickers.noteSent(s)
        scrollToBottom()
    }

    private var deleteTitle: String {
        let n = deleting?.count ?? 1
        return n == 1 ? "Удалить сообщение?" : "Удалить \(n) \(RuFormat.plural(n, "сообщение", "сообщения", "сообщений"))?"
    }

    @ViewBuilder
    private func deleteButtons(_ list: [ChatMessage]) -> some View {
        let everyone = !isSaved && list.allSatisfy { store.isMine($0) }
        if everyone {
            Button(isDirect ? "Удалить у меня и у \(peer.map { ChatFormat.nameGen(ChatFormat.firstName($0.name)) } ?? "собеседника")" : "Удалить у всех", role: .destructive) {
                delete(list, forEveryone: true)
            }
        }
        Button(everyone ? "Удалить только у меня" : "Удалить", role: .destructive) {
            delete(list, forEveryone: false)
        }
        Button("Отмена", role: .cancel) {}
    }

    // MARK: Actions

    private func scrolled(_ state: ChatConvScrollState) {
        if atBottom != state.atBottom {
            withAnimation(Cd.Motion.base) { atBottom = state.atBottom }
        }
        if state.atBottom {
            unseenBelow = 0
            setDown(false)
            markReadIfVisible()
        }
        if state.nearTop && settled && store.loadedOnce && !store.reachedStart && !store.isLoadingOlder {
            Task { await store.loadOlder() }
        }
    }

    private func newestChanged() {
        guard let last = store.messages.last else { return }
        if store.isMine(last) && last.isLocal {
            // Just sent: an instant jump, the bubble rises in place (`ChatSendRise`).
            scrollToBottom(animated: false)
        } else if atBottom {
            scrollToBottom()
        } else if !store.isMine(last) && !last.isService {
            unseenBelow += 1
            setDown(true)
        }
        markReadIfVisible()
    }

    /// `animated: false` — just sent: the jump is instant and the new bubble rises in place
    /// (`ChatSendRise`) instead of sliding up from behind the composer's glass over «Сообщение».
    private func scrollToBottom(animated: Bool = true) {
        if animated {
            withAnimation(Cd.Motion.panel) { position.scrollTo(edge: .bottom) }
        } else {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { position.scrollTo(edge: .bottom) }
        }
        unseenBelow = 0
        setDown(false)
    }

    /// Shows / hides «Вниз»; `byScroll` — the user's scrolling showed it (scrolling up hides it again).
    private func setDown(_ on: Bool, byScroll: Bool = false) {
        downTracker.shownByScroll = on && byScroll
        downTracker.total = 0
        if downShown != on { withAnimation(Cd.Motion.base) { downShown = on } }
    }

    private func trackDown(towardNewest delta: CGFloat) {
        let t = downTracker
        guard t.userScrolling, delta != 0, !atBottom else { return }
        if delta > 0 {
            if t.total < 0 { t.total = 0 }
            guard !downShown else { return }
            t.total += delta
            if t.total > ChatDownTracker.step { setDown(true, byScroll: true) }
        } else {
            if t.total > 0 { t.total = 0 }
            guard downShown, t.shownByScroll else { return }
            t.total += delta
            if t.total < -ChatDownTracker.step { setDown(false) }
        }
    }

    /// The keyboard / emoji panel / field grew while the newest message was in view: keep it in view.
    private func keepBottom() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000)
            withAnimation(Cd.Motion.panel) { position.scrollTo(edge: .bottom) }
            try? await Task.sleep(nanoseconds: 350_000_000)
            withAnimation(Cd.Motion.base) { position.scrollTo(edge: .bottom) }
        }
    }

    private func markReadIfVisible() {
        guard visible, atBottom, scenePhase == .active else { return }
        store.markRead()
    }

    /// Scrolls to a message (loading older pages until it is there) and flashes it.
    /// Scrolls to a message and flashes it; `then` runs once it is in view (a photo quote opens it after).
    private func jump(to id: Int64, then: (() -> Void)? = nil) {
        Task {
            let found = await store.ensureLoaded(id)
            guard found, let m = store.visibleMessages.first(where: { $0.id == id }) else {
                app.showToast("Сообщение не найдено", error: true)
                return
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
            withAnimation(Cd.Motion.panel) { position.scrollTo(id: Self.rowKey(m), anchor: .center) }
            // The way back down (Telegram), unless it is the newest message.
            if m.id != store.visibleMessages.last?.id { setDown(true) }
            // A clear pulse once the row has arrived, fading over ~1.2 s.
            try? await Task.sleep(nanoseconds: 250_000_000)
            withAnimation(.easeOut(duration: 0.12)) { flashID = id }
            flashTick += 1
            if let then {
                try? await Task.sleep(nanoseconds: 200_000_000)
                then()
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if flashID == id { withAnimation(.easeOut(duration: 1.1)) { flashID = nil } }
        }
    }

    private func runSearch() async {
        guard searching else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            hits = []
            hitIndex = 0
            return
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        let found = await store.search(q)
        guard !Task.isCancelled else { return }
        hits = found
        hitIndex = 0
        if let first = found.first { jump(to: first) }
    }

    private func startSearch() {
        endSelection()
        searching = true
        Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            searchFocused = true
        }
    }

    private func stopSearch() {
        searching = false
        query = ""
        hits = []
        hitIndex = 0
        searchFocused = false
    }

    private func toggle(_ id: Int64) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func selectAll() {
        selected = Set(store.visibleMessages.filter { !$0.isLocal && !$0.isService }.map(\.id))
    }

    private func endSelection() {
        selecting = false
        selected = []
    }

    private func copy(_ list: [ChatMessage]) {
        let text = list.sorted { $0.createdAt < $1.createdAt }.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        app.showToast("Скопировано", symbol: "doc.on.doc")
    }

    private func delete(_ list: [ChatMessage], forEveryone: Bool) {
        store.requestDelete(list, forEveryone: forEveryone)
        endSelection()
    }

    private func togglePin(_ m: ChatMessage) {
        Task {
            do {
                let text = try await store.togglePin(m)
                app.showToast(text, symbol: "pin")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func openThread(_ m: ChatMessage) {
        let conversationID = route.conversationID
        Task {
            do {
                let rootID = try await store.openThread(m)
                app.push(.thread(conversationID: conversationID, rootID: rootID))
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func remind(_ m: ChatMessage, at date: Date) {
        Task {
            do {
                try await store.setReminder(m, at: date)
                app.showToast("Напомню \(ChatFormat.when(date))", symbol: "alarm")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func schedule(at date: Date) {
        Task {
            do {
                try await store.scheduleDraft(at: date)
                app.showToast("Отправится \(ChatFormat.when(date))", symbol: "clock")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func report(_ m: ChatMessage, _ reason: Cordice_V1_ReportReason) {
        Task {
            do {
                try await store.report(m, reason: reason)
                app.showToast("Жалоба отправлена")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func unblock() {
        guard let id = peer?.id else { return }
        let contacts = app.contacts
        Task {
            do {
                try await contacts.unblock(id)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func startCall(video: Bool) {
        let id = route.conversationID
        let calls = app.calls
        Task { @MainActor in
            await calls.startCall(conversationID: id, video: video)
        }
    }

    /// Cordice links (crdc.xyz, cordice.org, the personal-address domain, `cordice://`) open inside
    /// the app via `links.resolve`; everything else in the browser.
    private func open(_ url: URL) -> OpenURLAction.Result {
        guard let path = CordiceLinks.path(of: url.absoluteString) else { return .systemAction }
        app.openLink(path: path, fallback: url)
        return .handled
    }
}

/// The chat hides the system navigation bar for its own island; this keeps the edge swipe back
/// (UIKit turns it off with a hidden bar). The original delegate comes back when the chat leaves.
struct ChatSwipeBackEnabler: UIViewControllerRepresentable {
    var fullScreen = true

    func makeUIViewController(context: Context) -> Controller {
        let c = Controller()
        c.fullScreen = fullScreen
        return c
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.fullScreen = fullScreen
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var original: UIGestureRecognizerDelegate?
        private weak var pop: UIGestureRecognizer?
        private weak var originalContent: UIGestureRecognizerDelegate?
        private weak var contentPop: UIGestureRecognizer?
        private var installed = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !installed, let pop = navigationController?.interactivePopGestureRecognizer else { return }
            original = pop.delegate
            pop.delegate = self
            pop.isEnabled = true
            self.pop = pop
            if let content = navigationController?.interactiveContentPopGestureRecognizer {
                originalContent = content.delegate
                content.delegate = self
                content.isEnabled = true
                self.contentPop = content
            }
            installed = true
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard installed else { return }
            if let pop, pop.delegate === self {
                pop.delegate = original
            }
            if let contentPop, contentPop.delegate === self {
                contentPop.delegate = originalContent
            }
            installed = false
        }

        /// iOS 26's swipe from anywhere in the content (Telegram's full-screen back) pops too, except
        /// while a voice message is recorded or messages are selected; a leftward swipe stays the
        /// row's reply.
        var fullScreen = true

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === contentPop && !fullScreen { return false }
            return (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}

/// A message just sent rises a little and fades in right above the composer, where the field was.
private struct ChatSendRise: ViewModifier {
    var fresh: Bool
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(!fresh || shown ? 1 : 0)
            .offset(y: !fresh || shown ? 0 : 8)
            .onAppear {
                guard fresh, !shown else { return }
                // Telegram: my new message rises 8 pt and fades in, 200 ms — no scale, no side shift.
                withAnimation(.easeOut(duration: 0.2)) { shown = true }
            }
    }
}

/// Telegram's undo countdown: a ring that runs down with the seconds left in it.
struct ChatUndoRing: View {
    let started: Date
    let seconds: Double

    var body: some View {
        TimelineView(.animation) { context in
            let left = max(0, seconds - context.date.timeIntervalSince(started))
            ZStack {
                Circle()
                    .stroke(Cd.accent.opacity(0.2), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: left / seconds)
                    .stroke(Cd.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(left.rounded(.up)))")
                    .font(.onest(12, .bold, relativeTo: .caption))
                    .monospacedDigit()
                    .foregroundStyle(Cd.ink)
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}
