import CordiceKit
import SwiftUI

// Sheets of the chat screen (board MF-Chat «Действия»): forward to chats, all reactions, who
// reacted, a time for «Напомнить» / «Отправить позже», scheduled messages, pinned messages.

/// «Переслать · N»: pick one or several chats, add a comment, optionally hide the author.
struct ChatForwardSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    let ids: [Int64]
    /// Layer 20: only this photo of the album.
    var albumIndex: Int? = nil
    var onDone: () -> Void = {}
    @State private var query = ""
    @State private var picked: [Int64] = []
    @State private var comment = ""
    @State private var hideAuthor = false
    @State private var sending = false

    private var targets: [ChatSummary] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return app.chats.chats.filter { c in
            !c.e2ee && c.peer?.isSystem != true && (q.isEmpty || c.title.localizedCaseInsensitiveContains(q))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(targets) { chat in
                    Button {
                        if let i = picked.firstIndex(of: chat.id) { picked.remove(at: i) } else { picked.append(chat.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(chat: chat, size: 40)
                            emojiText(chat.title, font: .cdHeadline)
                                .foregroundStyle(Cd.ink)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: picked.contains(chat.id) ? "checkmark.circle.fill" : "circle")
                                // The empty mark stays an outline under «Иконки: Залитые» (root `.symbolVariant(.fill)`).
                                .symbolVariant(.none)
                                .font(.system(size: 22))
                                .foregroundStyle(picked.contains(chat.id) ? Cd.accent : Cd.ink4)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked.contains(chat.id) ? .isSelected : [])
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Кому переслать")
            .navigationTitle("Переслать · \(ids.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
            .sensoryFeedback(.selection, trigger: picked)
            .safeAreaInset(edge: .bottom) { bottom }
        }
    }

    /// Comment, «Скрыть автора», «Переслать в N чатов».
    private var bottom: some View {
        VStack(spacing: 8) {
            TextField("Добавить комментарий", text: $comment, axis: .vertical)
                .lineLimit(1...4)
                .font(.cdBody)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .cdGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            Toggle(isOn: $hideAuthor) {
                Label("Скрыть автора", systemImage: "eye.slash")
                    .font(.onest(15, .medium, relativeTo: .body))
                    .foregroundStyle(Cd.ink)
            }
            .tint(Cd.accent)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .cdGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            PrimaryButton(
                title: picked.count > 1 ? "Переслать в \(picked.count) \(RuFormat.plural(picked.count, "чат", "чата", "чатов"))" : "Переслать",
                isLoading: sending,
                isEnabled: !picked.isEmpty
            ) {
                send()
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func send() {
        sending = true
        let targets = picked
        Task {
            let ok = await store.forward(ids: ids, to: targets, comment: comment, hideAuthor: hideAuthor, albumIndex: albumIndex)
            sending = false
            dismiss()
            onDone()
            app.showToast(ok == targets.count ? "Переслано" : "Не всё удалось переслать", error: ok != targets.count)
        }
    }
}

/// «Реакция»: every emoji behind «+» (the picker with search, skin tone and recents).
struct ChatReactionPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    let message: ChatMessage

    var body: some View {
        NavigationStack {
            EmojiPicker(
                onPick: { emoji in
                    store.toggleReaction(emoji, on: message)
                    dismiss()
                },
                selected: Set(message.reactions.filter(\.mine).map(\.emoji))
            )
            .navigationTitle("Реакция")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
        }
    }
}

/// Who reacted: «Все · N» and a chip per emoji, then the people.
struct ChatReactorsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    let message: ChatMessage
    @State private var emoji: String?
    @State private var list: [Cordice_V1_ReactionUser]?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        chip(nil, "Все · \(message.reactions.reduce(0) { $0 + $1.count })", on: emoji == nil) { emoji = nil }
                        ForEach(message.reactions, id: \.emoji) { r in
                            chip(r.emoji, "\(r.count)", on: emoji == r.emoji) { emoji = r.emoji }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                if let list {
                    List(list, id: \.self) { r in
                        HStack(spacing: 12) {
                            Avatar(user: UserInfo(r.user), size: 40)
                            VStack(alignment: .leading, spacing: 1) {
                                emojiText(UserInfo(r.user).name, font: .cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                                Text(RuFormat.listTime(Date(ms: r.dateMs))).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                            }
                            Spacer()
                            EmojiImage(r.emoji, size: 26)
                        }
                    }
                    .listStyle(.plain)
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
            }
            .navigationTitle("Реакции")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
        .task(id: emoji) {
            list = nil
            list = (try? await store.reactors(message, emoji: emoji)) ?? []
        }
    }

    private func chip(_ emoji: String?, _ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let emoji { EmojiImage(emoji, size: 18) }
                Text(text)
                    .font(.onest(13.5, .semibold, relativeTo: .footnote))
                    .foregroundStyle(on ? .white : Cd.inkMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(on ? Cd.accent : Cd.n3, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(emoji.map { "\($0) \(text)" } ?? text)
    }
}

/// «Напомнить» / «Отправить позже»: the usual moments or an exact date.
struct ChatTimePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    var title: String
    var note: String?
    var onPick: (Date) -> Void
    @State private var custom = Date().addingTimeInterval(3600)

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(ChatFormat.presetTimes().enumerated()), id: \.offset) { _, preset in
                        Button {
                            dismiss()
                            onPick(preset.1)
                        } label: {
                            HStack {
                                Text(preset.0).foregroundStyle(Cd.ink)
                                Spacer()
                                Text(ChatFormat.when(preset.1)).foregroundStyle(Cd.inkFaint)
                            }
                            .font(.cdBody)
                        }
                    }
                } footer: {
                    if let note { Text(note) }
                }
                Section("Другое время") {
                    DatePicker("Когда", selection: $custom, in: Date().addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                        .tint(Cd.accent)
                    Button("Выбрать \(ChatFormat.when(custom))") {
                        dismiss()
                        onPick(custom)
                    }
                    .foregroundStyle(Cd.accentInk)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
        }
    }
}

/// «Отложенные» of a chat: send now or delete.
struct ChatScheduledSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    @State private var list: [Cordice_V1_ScheduledMessage]?

    var body: some View {
        NavigationStack {
            Group {
                if let list {
                    if list.isEmpty {
                        EmptyStateView(symbol: "clock", title: "Ничего не запланировано", message: "Зажмите «отправить», чтобы отправить позже.")
                    } else {
                        List {
                            ForEach(list, id: \.id) { s in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(ChatFormat.when(Date(ms: s.sendAtMs)))
                                        .font(.onest(13, .semibold, relativeTo: .footnote))
                                        .foregroundStyle(Cd.accentInk)
                                    emojiText(s.hasBody ? s.body : "Опрос", font: .cdBody)
                                        .foregroundStyle(Cd.ink)
                                        .lineLimit(3)
                                    HStack(spacing: 16) {
                                        Button("Отправить сейчас") { act { try await store.sendScheduledNow(s.id) } }
                                            .foregroundStyle(Cd.accentInk)
                                        Button("Удалить", role: .destructive) { act { try await store.deleteScheduled(s.id) } }
                                            .foregroundStyle(Cd.danger)
                                    }
                                    .font(.onest(13.5, .semibold, relativeTo: .footnote))
                                    .buttonStyle(.borderless)
                                }
                                .padding(.vertical, 4)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { act { try await store.deleteScheduled(s.id) } } label: {
                                        Label("Удалить", systemImage: "trash")
                                    }
                                    Button { act { try await store.sendScheduledNow(s.id) } } label: {
                                        Label("Отправить", systemImage: "paperplane")
                                    }
                                    .tint(Cd.accent)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Отложенные")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
        .task { await reload() }
    }

    private func reload() async {
        do {
            list = try await store.scheduledMessages()
        } catch {
            list = []
            app.showToast(userMessage(for: error), error: true)
        }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            await reload()
        }
    }
}

/// «3 закреплённых» with «Изменить» (unpin one by one): who and when, the text; tap to jump,
/// swipe to unpin, «Открепить все» below.
struct ChatPinnedSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    var canPin: Bool
    var onJump: (Int64) -> Void
    @State private var editing = false

    var body: some View {
        let pins = store.pins
        NavigationStack {
            List {
                if pins.isEmpty {
                    Text("Пока ничего не закрепили. Зажмите сообщение → «Закрепить».")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkFaint)
                }
                ForEach(pins) { m in
                    HStack(spacing: 12) {
                        Button {
                            dismiss()
                            onJump(m.id)
                        } label: {
                            row(m)
                        }
                        .buttonStyle(.plain)
                        .disabled(editing)
                        if editing && canPin {
                            Button {
                                unpin(m)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Cd.danger)
                                    .frame(width: 34, height: 34)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Открепить")
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if canPin {
                            Button(role: .destructive) {
                                unpin(m)
                            } label: {
                                Label("Открепить", systemImage: "pin.slash")
                            }
                        }
                    }
                }
                if canPin && pins.count > 1 {
                    Section {
                        Button("Открепить все", role: .destructive) {
                            Task {
                                let failed = await store.unpinAll()
                                dismiss()
                                if failed > 0 { app.showToast("Не всё получилось открепить", error: true) } else { app.showToast("Всё откреплено", symbol: "pin.slash") }
                            }
                        }
                        .foregroundStyle(Cd.danger)
                    }
                }
            }
            .animation(Cd.Motion.base, value: editing)
            .navigationTitle(pins.isEmpty ? "Закреплённые" : "\(pins.count) \(RuFormat.plural(pins.count, "закреплённое", "закреплённых", "закреплённых"))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canPin && !pins.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(editing ? "Готово" : "Изменить") { editing.toggle() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Закрыть") { dismiss() } }
            }
        }
    }

    private func row(_ m: ChatMessage) -> some View {
        let author = m.authorID.flatMap { app.users.user($0) }
        let mine = m.authorID != nil && m.authorID == store.myUserID
        return HStack(spacing: 12) {
            if let author {
                Avatar(user: author, size: 36)
            } else {
                Avatar(initials: "?", tone: AvatarTone(serverColor: 0), size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    emojiText(mine ? "Вы" : ChatFormat.firstName(app.users.name(m.authorID)), font: .onest(13.5, .semibold, relativeTo: .footnote), size: 13.5)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    Text(" " + RuFormat.day(m.createdAt).lowercased())
                        .font(.onest(12.5, relativeTo: .caption))
                        .foregroundStyle(Cd.inkFaint)
                        .lineLimit(1)
                }
                emojiText(m.preview.isEmpty ? (m.media?.filename ?? "Вложение") : m.preview, font: .cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func unpin(_ m: ChatMessage) {
        Task {
            do {
                let text = try await store.togglePin(m)
                app.showToast(text, symbol: "pin.slash")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
