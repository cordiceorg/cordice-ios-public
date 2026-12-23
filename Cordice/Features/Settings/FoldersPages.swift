import CordiceKit
import SwiftUI

// «Папки с чатами» (layer 25): my folders on the server (create,
// reorder, delete), ready ones to add, and the editor — name and emoji, which kinds of chats and
// which chats go in, what stays out.

struct MeFoldersPage: View {
    @Environment(AppModel.self) private var app
    @State private var suggested: [Cordice_V1_SuggestedFolder] = []
    @State private var deleting: Cordice_V1_ChatFolder?

    var body: some View {
        let folders = app.folders.folders
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Cd.accentInk)
                        .frame(width: 64, height: 64)
                        .background(Cd.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Text("Разложите чаты по папкам — они появятся над списком чатов на всех ваших устройствах.")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            Section {
                if folders.count < FoldersStore.maxFolders {
                    NavigationLink {
                        MeFolderEditorPage(folder: nil)
                    } label: {
                        Label("Создать папку", systemImage: "plus.circle.fill")
                            .foregroundStyle(Cd.accentInk)
                    }
                }
                ForEach(folders, id: \.id) { f in
                    NavigationLink {
                        MeFolderEditorPage(folder: f)
                    } label: {
                        MeValueLabel(title: Self.title(f), value: nil, subtitle: summary(f))
                    }
                    .swipeActions {
                        Button("Удалить", role: .destructive) { deleting = f }
                    }
                }
                .onMove { from, to in
                    Task {
                        do {
                            try await app.folders.move(from: from, to: to)
                        } catch {
                            app.showToast("Не удалось сохранить порядок", error: true)
                        }
                    }
                }
            } header: {
                Text("Мои папки")
            } footer: {
                if folders.count >= FoldersStore.maxFolders {
                    Text("Папок может быть не больше \(FoldersStore.maxFolders).")
                } else if folders.count > 1 {
                    Text("«Изменить» вверху — чтобы поменять порядок. Смахните влево, чтобы удалить.")
                }
            }
            .meRow()

            let fresh = suggested.filter { s in !folders.contains { $0.title == s.folder.title } }
            if !fresh.isEmpty && folders.count < FoldersStore.maxFolders {
                Section {
                    ForEach(fresh, id: \.folder.title) { s in
                        HStack(spacing: 12) {
                            MeValueLabel(title: Self.title(s.folder), subtitle: s.description_p.isEmpty ? nil : s.description_p)
                            Button("Добавить") { add(s.folder) }
                                .buttonStyle(.borderedProminent)
                                .tint(Cd.accent)
                                .controlSize(.small)
                        }
                    }
                } header: {
                    Text("Готовые папки")
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Папки")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if folders.count > 1 {
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
        .task {
            await app.folders.load()
            let all = (try? await app.folders.suggested()) ?? []
            // The launch build: no ready folder of only servers or bots.
            let hidden = FoldersStore.TypeBit.servers | FoldersStore.TypeBit.bots
            suggested = Launch.mvp ? all.filter { $0.folder.includeTypes == 0 || $0.folder.includeTypes & ~hidden != 0 } : all
        }
        .confirmationDialog(
            "Удалить папку «\(deleting?.title ?? "")»?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { f in
            Button("Удалить", role: .destructive) { delete(f) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Чаты из неё останутся в списке.")
        }
    }

    static func title(_ f: Cordice_V1_ChatFolder) -> String {
        f.hasEmoji && !f.emoji.isEmpty ? "\(f.emoji) \(f.title)" : f.title
    }

    /// «Группы, Каналы · 3 чата».
    private func summary(_ f: Cordice_V1_ChatFolder) -> String? {
        var parts = FoldersStore.TypeBit.offered.filter { f.includeTypes & $0.0 != 0 }.map(\.1)
        let chats = Set(f.includeIds + f.pinnedIds).count
        if chats > 0 { parts.append("\(chats) \(RuFormat.plural(chats, "чат", "чата", "чатов"))") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func add(_ f: Cordice_V1_ChatFolder) {
        Task {
            do {
                var folder = f
                folder.id = 0
                try await app.folders.save(folder)
                app.showToast("Папка «\(f.title)» добавлена", symbol: "folder.fill")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func delete(_ f: Cordice_V1_ChatFolder) {
        Task {
            do {
                try await app.folders.delete(f.id)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// One folder: name (≤ 12) and an emoji, «Включить» (kinds + chats), «Не включать» (muted, read,
/// archived + chats), and «Удалить папку». Saved with `folders.save` («Готово»).
struct MeFolderEditorPage: View {
    let folder: Cordice_V1_ChatFolder?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft = Cordice_V1_ChatFolder()
    @State private var filled = false
    @State private var busy = false
    @State private var emojiOpen = false
    @State private var picking: Bool?
    @State private var confirmDelete = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Button { emojiOpen = true } label: {
                        Group {
                            if draft.hasEmoji, !draft.emoji.isEmpty {
                                EmojiImage(draft.emoji, size: 24)
                            } else {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Cd.accentInk)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(Cd.n3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Значок папки")
                    TextField("Название", text: Binding(
                        get: { draft.title },
                        set: { draft.title = String($0.prefix(FoldersStore.maxTitle)) }
                    ))
                    Text("\(FoldersStore.maxTitle - draft.title.count)")
                        .font(.cdCaption)
                        .foregroundStyle(Cd.inkFaint)
                        .monospacedDigit()
                }
            } header: {
                Text("Название и значок")
            }
            .meRow()

            Section {
                ForEach(FoldersStore.TypeBit.offered, id: \.0) { bit in
                    Toggle(isOn: Binding(
                        get: { draft.includeTypes & bit.0 != 0 },
                        set: { on in
                            if on { draft.includeTypes |= bit.0 } else { draft.includeTypes &= ~bit.0 }
                        }
                    )) {
                        Label(bit.1, systemImage: bit.2).foregroundStyle(Cd.ink)
                    }
                    .tint(Cd.accent)
                }
                Button { picking = true } label: {
                    MeValueLabel(title: "Чаты", value: draft.includeIds.isEmpty ? "Выбрать" : "\(draft.includeIds.count)")
                }
            } header: {
                Text("Включить")
            } footer: {
                Text("Типы чатов и отдельные чаты. Можно до \(FoldersStore.maxChats) чатов.")
            }
            .meRow()

            Section {
                Toggle("Без звука", isOn: $draft.excludeMuted).tint(Cd.accent)
                Toggle("Прочитанные", isOn: $draft.excludeRead).tint(Cd.accent)
                Toggle("В архиве", isOn: $draft.excludeArchived).tint(Cd.accent)
                Button { picking = false } label: {
                    MeValueLabel(title: "Чаты", value: draft.excludeIds.isEmpty ? "Выбрать" : "\(draft.excludeIds.count)")
                }
            } header: {
                Text("Не включать")
            } footer: {
                Text("Что не показывать в этой папке, даже если оно подходит под «Включить».")
            }
            .meRow()

            if let folder {
                Section {
                    Button { confirmDelete = true } label: {
                        Text("Удалить папку").foregroundStyle(Cd.danger)
                    }
                }
                .meRow()
                .confirmationDialog("Удалить папку «\(folder.title)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Удалить", role: .destructive) { delete(folder.id) }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text("Чаты из неё останутся в списке.")
                }
            }
        }
        .meListStyle()
        .disabled(busy)
        .navigationTitle(folder == nil ? "Новая папка" : "Папка")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button("Готово") { save() }
                        .disabled(!valid)
                }
            }
        }
        .onAppear {
            guard !filled else { return }
            filled = true
            if let folder { draft = folder }
        }
        .sheet(isPresented: $emojiOpen) {
            NavigationStack {
                EmojiPicker(onPick: { e in
                    draft.emoji = e
                    emojiOpen = false
                }, selected: draft.hasEmoji ? [draft.emoji] : [])
                .navigationTitle("Значок папки")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if draft.hasEmoji {
                        ToolbarItem(placement: .destructiveAction) {
                            Button("Убрать") {
                                draft.clearEmoji()
                                emojiOpen = false
                            }
                        }
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { emojiOpen = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: Binding(get: { picking.map(MePickTarget.init) }, set: { picking = $0?.include })) { target in
            MeChatsMultiPicker(
                title: target.include ? "Включить чаты" : "Не включать чаты",
                initial: Set(target.include ? draft.includeIds : draft.excludeIds)
            ) { ids in
                let list = Array(ids.prefix(FoldersStore.maxChats))
                if target.include {
                    draft.includeIds = list
                    draft.excludeIds.removeAll { ids.contains($0) }
                } else {
                    draft.excludeIds = list
                    draft.includeIds.removeAll { ids.contains($0) }
                    draft.pinnedIds.removeAll { ids.contains($0) }
                }
            }
        }
    }

    /// A name, and something to include (the server's rule too).
    private var valid: Bool {
        !draft.title.trimmingCharacters(in: .whitespaces).isEmpty
            && (draft.includeTypes != 0 || !draft.includeIds.isEmpty || !draft.pinnedIds.isEmpty)
    }

    private func save() {
        busy = true
        var f = draft
        f.title = f.title.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                try await app.folders.save(f)
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            busy = false
        }
    }

    private func delete(_ id: Int64) {
        Task {
            do {
                try await app.folders.delete(id)
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

private struct MePickTarget: Identifiable {
    let include: Bool
    var id: Bool { include }
}

/// Chats with ticks (groups, channels, private chats), searchable; «Готово» returns the ticked ids.
struct MeChatsMultiPicker: View {
    let title: String
    let initial: Set<Int64>
    var onDone: (Set<Int64>) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<Int64> = []
    @State private var query = ""
    @State private var filled = false

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let chats = app.chats.chats.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }
        NavigationStack {
            List {
                ForEach(chats) { c in
                    let on = picked.contains(c.id)
                    Button {
                        if on { picked.remove(c.id) } else if picked.count < FoldersStore.maxChats { picked.insert(c.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(chat: c, size: 36)
                            Text(c.title).foregroundStyle(Cd.ink).lineLimit(1)
                            Spacer(minLength: 8)
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .symbolVariant(.none)
                                .font(.system(size: 22))
                                .foregroundStyle(on ? Cd.accent : Cd.n6)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                .meRow()
            }
            .meListStyle()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск чатов")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "Готово" : "Готово · \(picked.count)") {
                        onDone(picked)
                        dismiss()
                    }
                }
            }
            .onAppear {
                guard !filled else { return }
                filled = true
                picked = initial
            }
        }
    }
}
