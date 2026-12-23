import CordiceKit
import SwiftUI

/// Stories full screen (`.sv`), Telegram behaviour: segment bars, author and age, the media.
/// Tap the left third = previous story (at the first one — the previous person's last story),
/// tap elsewhere = next, hold = pause, swipe left / right = next / previous person, drag down =
/// close (follows the finger, springs back under the threshold). Someone else's story: reply
/// (goes to the DM as a story reply) and reactions. Mine: who watched it and the reactions;
/// «Удалить историю» is in that sheet.
struct StoryViewerOverlay: View {
    @Environment(AppModel.self) private var app
    let userID: Int64

    @State var order: [Int64] = []
    @State var person = 0
    @State var index = 0
    @State var progress: Double = 0
    @State var ready = false
    @State var holding = false
    @State var pressStart: Date?
    /// The one source of truth for the drag-to-close offset (set only by the gesture and the
    /// release animation).
    @State var dragY: CGFloat = 0
    @State var axis: StoriesDragAxis = .none
    @State var closing = false
    @State var reply = ""
    @State var showViewers = false
    @State var loaded = false
    @State var seenBy: [Cordice_V1_User] = []
    @FocusState private var replyFocused: Bool

    private static let reactions = ["❤️", "🔥", "😂", "😮", "😢", "👏"]

    private var ownerID: Int64? { order.indices.contains(person) ? order[person] : nil }
    private var owner: Cordice_V1_UserStories? { ownerID.flatMap { app.stories.stories(of: $0) } }
    private var list: [Cordice_V1_Story] { owner?.stories ?? [] }
    private var story: Cordice_V1_Story? { list.indices.contains(index) ? list[index] : list.last }
    private var mine: Bool { ownerID != nil && ownerID == app.connection.myUserID }

    private var running: Bool {
        ready && !holding && !replyFocused && !showViewers && dragY == 0 && axis == .none && !closing && reply.isEmpty
    }

    var body: some View {
        GeometryReader { root in
            ZStack {
                Color.black
                    .opacity(1 - min(0.7, Double(dragY / max(root.size.height, 1)) * 1.4))
                    .ignoresSafeArea()
                if let story, let owner {
                    content(story: story, owner: owner, screen: root.size)
                        .scaleEffect(1 - min(0.12, dragY / max(root.size.height, 1) * 0.35), anchor: .top)
                        .offset(y: dragY)
                } else if !loaded {
                    ProgressView().tint(.white)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationBackground(.clear)
        .statusBarHidden(true)
        .task { await prepare() }
        .task(id: story?.id) { await run() }
        .task(id: mine ? story?.id : nil) { await loadSeenBy() }
        .onChange(of: list.count) { _, n in
            if n == 0 { advancePerson(+1) } else if index >= n { index = n - 1 }
        }
        .sheet(isPresented: $showViewers) {
            if let story {
                StoriesViewersSheet(story: story) {
                    showViewers = false
                    deleteCurrent()
                }
            }
        }
    }

    // MARK: Layout

    private func content(story: Cordice_V1_Story, owner: Cordice_V1_UserStories, screen: CGSize) -> some View {
        let user = UserInfo(owner.user)
        return VStack(spacing: 0) {
            bars
            header(user: user, story: story)
            GeometryReader { geo in
                StoriesMediaView(story: story, paused: !running) { ready = true }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .overlay(alignment: .bottom) { caption(story) }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .contentShape(Rectangle())
                    .gesture(pressGesture(frame: geo.frame(in: .global), screen: screen))
            }
            .padding(.horizontal, 6)
            bottom(user: user, story: story)
        }
    }

    private var bars: some View {
        HStack(spacing: 4) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, _ in
                GeometryReader { geo in
                    Capsule().fill(.white.opacity(0.3))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white)
                                .frame(width: geo.size.width * share(i))
                        }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .accessibilityHidden(true)
    }

    private func share(_ i: Int) -> CGFloat {
        if i < index { return 1 }
        if i == index { return CGFloat(min(1, progress)) }
        return 0
    }

    private func header(user: UserInfo, story: Cordice_V1_Story) -> some View {
        HStack(spacing: 10) {
            Avatar(user: user, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                emojiText(mine ? "Моя история" : user.name, font: .cdHeadline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(story.storiesAgo + (mine && story.audience != .unspecified ? " · " + Self.audienceLabel(story) : ""))
                    .font(.cdCaption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer()
            if !mine {
                GlassIconButton(symbol: "person.crop.circle", label: "Профиль", size: 40, foreground: .white) {
                    let id = user.id
                    close()
                    app.push(.user(id, conversationID: nil))
                }
            }
            GlassIconButton(symbol: "xmark", label: "Закрыть", size: 40, foreground: .white) {
                close()
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.bottom, 10)
    }

    static func audienceLabel(_ story: Cordice_V1_Story) -> String {
        switch story.audience {
        case .friends: return "Друзья"
        case .selected: return "Выбранные: \(story.selectedUserIds.count)"
        default: return "Контакты"
        }
    }

    @ViewBuilder
    private func caption(_ story: Cordice_V1_Story) -> some View {
        if story.hasCaption && !story.caption.trimmingCharacters(in: .whitespaces).isEmpty {
            emojiText(story.caption, font: .onest(20, .bold, relativeTo: .title3), size: 20)
                .foregroundStyle(Color(hex: 0x111111))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .rotationEffect(.degrees(-3))
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func bottom(user: UserInfo, story: Cordice_V1_Story) -> some View {
        if mine {
            let views = story.hasViewCount ? Int(story.viewCount) : seenBy.count
            let reactions = story.hasReactionCount ? Int(story.reactionCount) : 0
            HStack(spacing: 10) {
                Button {
                    showViewers = true
                } label: {
                    HStack(spacing: 8) {
                        if seenBy.isEmpty {
                            Image(systemName: "eye.fill")
                        } else {
                            HStack(spacing: -10) {
                                ForEach(seenBy.prefix(3), id: \.id) { u in
                                    Avatar(user: UserInfo(u), size: 26)
                                        .padding(2)
                                        .background(.black, in: Circle())
                                }
                            }
                        }
                        Text("\(views)")
                            .monospacedDigit()
                    }
                    .font(.onest(15, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .cdGlassCapsule(interactive: true)
                .accessibilityLabel("Просмотры: \(views)")
                Spacer()
                if reactions > 0 {
                    Button {
                        showViewers = true
                    } label: {
                        HStack(spacing: 6) {
                            EmojiImage("❤️", size: 18)
                            Text("\(reactions)").monospacedDigit()
                        }
                        .font(.onest(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .cdGlassCapsule(interactive: true)
                    .accessibilityLabel("Реакции: \(reactions)")
                }
            }
            .padding(12)
        } else {
            let first = user.name.split(separator: " ").first.map(String.init) ?? user.name
            let liked = story.hasMyReaction && !story.myReaction.isEmpty
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Ответить \(first)…", text: $reply)
                        .font(.cdBody)
                        .foregroundStyle(.white)
                        .focused($replyFocused)
                        .submitLabel(.send)
                        .onSubmit { sendReply(story) }
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .cdGlassCapsule()
                    if reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            app.stories.react(story, emoji: liked ? "" : "❤️")
                        } label: {
                            EmojiImage(liked ? story.myReaction : "🤍", size: 24)
                                .frame(width: 46, height: 46)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .cdGlass(Circle(), interactive: true)
                        .sensoryFeedback(.impact(weight: .light), trigger: liked)
                        .accessibilityLabel(liked ? "Убрать реакцию" : "Нравится")
                        Menu {
                            ForEach(Self.reactions, id: \.self) { emoji in
                                Button(emoji) { app.stories.react(story, emoji: emoji) }
                            }
                        } label: {
                            Image(systemName: "face.smiling")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .contentShape(Circle())
                        }
                        .cdGlass(Circle(), interactive: true)
                        .accessibilityLabel("Реакция")
                    } else {
                        Button {
                            sendReply(story)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .cdGlass(Circle(), tint: Cd.accent, interactive: true)
                        .accessibilityLabel("Отправить")
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
    }

    // MARK: Gestures

    /// One gesture in the global space (the content moves with the finger, so local coordinates
    /// would feed back into themselves and jitter). The axis is decided once per touch.
    private func pressGesture(frame: CGRect, screen: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                if pressStart == nil {
                    pressStart = Date()
                    holding = true
                }
                let dx = v.translation.width
                let dy = v.translation.height
                if axis == .none, max(abs(dx), abs(dy)) > 10 {
                    axis = dy > 0 && dy > abs(dx) ? .down : (abs(dx) > abs(dy) ? .sideways : .up)
                }
                if axis == .down {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { dragY = max(0, dy) }
                }
            }
            .onEnded { v in
                let quick = Date().timeIntervalSince(pressStart ?? Date()) < 0.25
                let lock = axis
                pressStart = nil
                holding = false
                axis = .none
                switch lock {
                case .down:
                    let flung = v.predictedEndTranslation.height - v.translation.height > 220
                    if dragY > 140 || flung {
                        dismissAnimated(to: screen.height)
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { dragY = 0 }
                    }
                case .sideways:
                    let dx = v.translation.width
                    let predicted = v.predictedEndTranslation.width
                    if abs(dx) > 60 || abs(predicted) > 160 {
                        advancePerson((abs(dx) > 60 ? dx : predicted) < 0 ? +1 : -1)
                    }
                case .up:
                    break
                case .none:
                    if replyFocused {
                        replyFocused = false
                    } else if quick {
                        if v.startLocation.x - frame.minX < frame.width * 0.33 { previous() } else { next() }
                    }
                }
            }
    }

    private func dismissAnimated(to height: CGFloat) {
        closing = true
        withAnimation(.easeOut(duration: 0.22)) { dragY = height }
        Task {
            try? await Task.sleep(nanoseconds: 220_000_000)
            close()
        }
    }

    // MARK: Flow

    private func prepare() async {
        var ids = app.stories.ordered.map(\.user.id)
        if !ids.contains(userID) {
            _ = await app.stories.load(userID: userID)
            ids = app.stories.hasStories(userID) ? [userID] : []
        }
        order = ids
        person = ids.firstIndex(of: userID) ?? 0
        index = firstUnseen()
        loaded = true
        if ids.isEmpty { close() }
    }

    /// Runs the current segment; marks it viewed. Paused while held, dragged or replying.
    private func run() async {
        guard let story else { return }
        progress = 0
        if !mine { app.stories.markViewed(story) }
        let duration = story.storiesDuration
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }
            guard running else { continue }
            progress += 0.05 / duration
            if progress >= 1 {
                next()
                return
            }
        }
    }

    private func loadSeenBy() async {
        guard mine, let story else {
            seenBy = []
            return
        }
        seenBy = (try? await app.stories.viewers(story.id))?.viewers.map(\.user) ?? []
    }

    private func firstUnseen() -> Int {
        guard !mine else { return 0 }
        return list.firstIndex { !$0.seen } ?? 0
    }

    private func next() {
        ready = false
        progress = 0
        if index < list.count - 1 {
            index += 1
        } else {
            advancePerson(+1)
        }
    }

    /// Back one story; at the first one — the previous person's last story.
    private func previous() {
        progress = 0
        if index > 0 {
            ready = false
            index -= 1
        } else if person > 0 {
            ready = false
            person -= 1
            let count = order.indices.contains(person) ? (app.stories.stories(of: order[person])?.stories.count ?? 1) : 1
            index = max(0, count - 1)
        }
        // At the very first story it simply starts over (progress is back at 0).
    }

    private func advancePerson(_ step: Int) {
        let target = person + step
        guard order.indices.contains(target) else {
            if step > 0 { close() }
            return
        }
        ready = false
        progress = 0
        person = target
        index = firstUnseen()
    }

    private func close() {
        replyFocused = false
        app.storyViewerUser = nil
    }

    private func sendReply(_ story: Cordice_V1_Story) {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        reply = ""
        replyFocused = false
        let ownerID = story.ownerID
        let client = app.connection.client
        Task {
            do {
                let conversation = try await client.createDm(userID: ownerID)
                _ = try await client.replyToStory(
                    conversationID: conversation.id, ownerID: ownerID, storyID: story.id, text: text, nonce: UUID().uuidString
                )
                app.showToast("Ответ отправлен")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func deleteCurrent() {
        guard let story else { return }
        Task {
            do {
                try await app.stories.delete(story)
                app.showToast("История удалена")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// Which way a touch on a story is moving (decided once, after 10 pt).
enum StoriesDragAxis {
    case none
    case down
    case up
    case sideways
}

/// «Кто смотрел» (board): «Просмотры · N» / «Реакции · N», the people, then «Удалить историю».
private struct StoriesViewersSheet: View {
    @Environment(AppModel.self) private var app
    let story: Cordice_V1_Story
    var onDelete: () -> Void
    @State var list: Cordice_V1_StoryViewerList?
    @State var failed = false
    @State var tab = 0
    @State var confirmDelete = false

    var body: some View {
        let reacted = (list?.viewers ?? []).filter { $0.hasReaction && !$0.reaction.isEmpty }
        let views = list.map { Int($0.count) } ?? (story.hasViewCount ? Int(story.viewCount) : 0)
        let shown = tab == 0 ? (list?.viewers ?? []) : reacted
        NavigationStack {
            List {
                Section {
                    Picker("Раздел", selection: $tab) {
                        Text("Просмотры · \(views)").tag(0)
                        Text("Реакции · \(reacted.count)").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    if list == nil && !failed {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if failed {
                        Text("Не загрузилось. Попробуйте ещё раз позже.").font(.cdSubhead).foregroundStyle(Cd.inkFaint)
                    } else if shown.isEmpty {
                        Text(tab == 0 ? "Пока никто не смотрел" : "Реакций пока нет").font(.cdSubhead).foregroundStyle(Cd.inkFaint)
                    }
                    ForEach(shown, id: \.user.id) { v in
                        HStack(spacing: 12) {
                            Avatar(user: UserInfo(v.user), size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                emojiText(UserInfo(v.user).name, font: .cdHeadline)
                                    .foregroundStyle(Cd.ink)
                                    .lineLimit(1)
                                Text(RuFormat.listTime(Date(ms: v.viewedAtMs)))
                                    .font(.cdFootnote)
                                    .foregroundStyle(Cd.inkFaint)
                            }
                            Spacer()
                            if v.hasReaction && !v.reaction.isEmpty {
                                EmojiImage(v.reaction, size: 24)
                            }
                        }
                    }
                }
                Section {
                    Button("Удалить историю", role: .destructive) { confirmDelete = true }
                        .frame(maxWidth: .infinity)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Кто смотрел")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Удалить историю?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { onDelete() }
                Button("Отмена", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            do {
                list = try await app.stories.viewers(story.id)
            } catch {
                failed = true
            }
        }
    }
}
