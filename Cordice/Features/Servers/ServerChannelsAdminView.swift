import CordiceKit
import SwiftUI

/// «Каналы» (MF-Servers · 04): categories with their channels; create a channel or a category,
/// rename / delete categories, a channel opens its settings.
struct ServerChannelsAdminView: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64

    @State private var newChannel = false
    @State private var newChannelCategory: Int64?
    @State private var askCategory = false
    @State private var categoryName = ""
    @State private var renaming: Cordice_V1_Category?
    @State private var askRename = false
    @State private var deletingCategory: Cordice_V1_Category?
    @State private var confirmDeleteCategory = false

    var body: some View {
        let full = app.servers.full(serverID)
        let channels = (full?.channels ?? []).sorted { $0.position < $1.position }
        let categories = (full?.categories ?? []).sorted { $0.position < $1.position }
        let loose = channels.filter { ch in !categories.contains { ch.hasCategoryID && $0.id == ch.categoryID } }
        List {
            if !loose.isEmpty {
                Section {
                    ForEach(loose, id: \.id) { channelLink($0) }
                }
            }
            ForEach(categories, id: \.id) { cat in
                Section {
                    let inside = channels.filter { $0.hasCategoryID && $0.categoryID == cat.id }
                    if inside.isEmpty {
                        Text("Пусто").font(.cdSubhead).foregroundStyle(Cd.inkFaint)
                    }
                    ForEach(inside, id: \.id) { channelLink($0) }
                } header: {
                    HStack {
                        Text(cat.name)
                        Spacer()
                        Menu {
                            Button {
                                newChannelCategory = cat.id
                                newChannel = true
                            } label: {
                                Label("Канал в категорию", systemImage: "plus")
                            }
                            Button {
                                renaming = cat
                                categoryName = cat.name
                                askRename = true
                            } label: {
                                Label("Переименовать", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                deletingCategory = cat
                                confirmDeleteCategory = true
                            } label: {
                                Label("Удалить категорию", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Категория \(cat.name)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if full == nil { ProgressView() }
        }
        .navigationTitle("Каналы")
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await app.servers.refresh(serverID) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        newChannelCategory = nil
                        newChannel = true
                    } label: {
                        Label("Канал", systemImage: "number")
                    }
                    Button {
                        categoryName = ""
                        askCategory = true
                    } label: {
                        Label("Категория", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Создать")
            }
        }
        .sheet(isPresented: $newChannel) {
            NewServerChannelSheet(serverID: serverID, categories: categories, initialCategory: newChannelCategory)
        }
        .alert("Новая категория", isPresented: $askCategory) {
            TextField("Название", text: $categoryName)
            Button("Создать") { createCategory() }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Переименовать категорию", isPresented: $askRename) {
            TextField("Название", text: $categoryName)
            Button("Сохранить") { renameCategory() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить категорию «\(deletingCategory?.name ?? "")»?", isPresented: $confirmDeleteCategory, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { deleteCategory() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Каналы останутся, просто без категории.")
        }
    }

    private func channelLink(_ ch: Cordice_V1_Channel) -> some View {
        NavigationLink {
            ServerChannelEditor(serverID: serverID, channelID: ch.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: SrvChannelKind.symbol(ch.type, isPrivate: ch.`private`))
                    .foregroundStyle(Cd.inkFaint)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ch.name).font(.cdBody).foregroundStyle(Cd.ink)
                    if let sub = subtitle(ch) {
                        Text(sub).font(.cdCaption).foregroundStyle(Cd.inkFaint).lineLimit(1)
                    }
                }
            }
        }
    }

    private func subtitle(_ ch: Cordice_V1_Channel) -> String? {
        var parts: [String] = []
        if ch.type != .text { parts.append(SrvChannelKind.title(ch.type)) }
        if ch.slowmodeSeconds > 0 { parts.append("Медленный режим \(SrvSlowmode.title(ch.slowmodeSeconds))") }
        if ch.`private` { parts.append("Приватный") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func run(_ done: String, _ work: @escaping (RpcClient) async throws -> Void) {
        let client = app.connection.client
        Task {
            do {
                try await work(client)
                await app.servers.refresh(serverID)
                app.showToast(done)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func createCategory() {
        let name = categoryName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        run("Категория создана") { [serverID] client in
            _ = try await client.createCategory(serverID: serverID, name: name)
        }
    }

    private func renameCategory() {
        let name = categoryName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let cat = renaming else { return }
        run("Сохранено") { [serverID] client in
            _ = try await client.updateCategory(serverID: serverID, categoryID: cat.id, name: name)
        }
    }

    private func deleteCategory() {
        guard let cat = deletingCategory else { return }
        run("Категория удалена") { [serverID] client in
            try await client.deleteCategory(serverID: serverID, categoryID: cat.id)
        }
    }
}

enum SrvChannelKind {
    static let creatable: [Cordice_V1_ChannelType] = [.text, .voice, .forum, .announce, .stage]

    static func title(_ t: Cordice_V1_ChannelType) -> String {
        switch t {
        case .voice: return "Голосовой"
        case .forum: return "Форум"
        case .announce: return "Объявления"
        case .stage: return "Сцена"
        default: return "Текстовый"
        }
    }

    static func sub(_ t: Cordice_V1_ChannelType) -> String {
        switch t {
        case .voice: return "Голос, видео, демонстрация экрана"
        case .forum: return "Посты-темы, чтобы обсуждения не терялись"
        case .announce: return "Пишут модераторы, на канал подписываются"
        case .stage: return "Эфир: спикеры и слушатели"
        default: return "Сообщения, картинки, GIF, мнения"
        }
    }

    /// Text channels are lower-case with dashes («поиск-группы»); voice keeps what was typed.
    static func cleanName(_ v: String, textual: Bool) -> String {
        let s = textual ? v.lowercased().replacingOccurrences(of: " ", with: "-") : v
        return String(s.prefix(100))
    }

    static func symbol(_ t: Cordice_V1_ChannelType, isPrivate: Bool = false) -> String {
        switch t {
        case .voice: return "speaker.wave.2"
        case .forum: return "bubble.left.and.text.bubble.right"
        case .announce: return "megaphone"
        case .stage: return "dot.radiowaves.left.and.right"
        default: return isPrivate ? "lock" : "number"
        }
    }
}

enum SrvSlowmode {
    static let values: [Int32] = [0, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 21_600]

    static func title(_ s: Int32) -> String {
        switch s {
        case 0: return "Выкл"
        case ..<60: return "\(s) с"
        case ..<3600: return "\(s / 60) мин"
        default: return "\(s / 3600) ч"
        }
    }
}

/// «Новый канал»: the five kinds, name, category and «Приватный канал» (only chosen roles see it).
struct NewServerChannelSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    let categories: [Cordice_V1_Category]
    var initialCategory: Int64?

    @State private var type: Cordice_V1_ChannelType = .text
    @State private var name = ""
    @State private var categoryID: Int64 = 0
    @State private var isPrivate = false
    @State private var roles: [Cordice_V1_Role] = []
    @State private var picked: Set<Int64> = []
    @State private var busy = false
    @State private var filled = false

    private var textual: Bool { type == .text || type == .forum || type == .announce }

    var body: some View {
        NavigationStack {
            Form {
                Section("Тип") {
                    ForEach(SrvChannelKind.creatable, id: \.self) { t in
                        Button {
                            type = t
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: SrvChannelKind.symbol(t))
                                    .foregroundStyle(Cd.accentInk)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(SrvChannelKind.title(t)).foregroundStyle(Cd.ink)
                                    Text(SrvChannelKind.sub(t)).font(.cdCaption).foregroundStyle(Cd.inkFaint)
                                }
                                Spacer()
                                if type == t {
                                    Image(systemName: "checkmark").foregroundStyle(Cd.accentInk)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section("Название") {
                    TextField(textual ? "новый-канал" : "Лобби", text: Binding(get: { name }, set: { name = SrvChannelKind.cleanName($0, textual: textual) }))
                        .textInputAutocapitalization(.never)
                }
                if !categories.isEmpty {
                    Section("Категория") {
                        Picker("Категория", selection: $categoryID) {
                            Text("Без категории").tag(Int64(0))
                            ForEach(categories, id: \.id) { c in Text(c.name).tag(c.id) }
                        }
                    }
                }
                Section {
                    Toggle(isOn: $isPrivate) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Приватный канал")
                            Text("Видят только выбранные роли").font(.cdCaption).foregroundStyle(Cd.inkFaint)
                        }
                    }
                }
                if isPrivate && !roles.isEmpty {
                    Section("Роли") {
                        ForEach(roles, id: \.id) { r in
                            Button {
                                if picked.contains(r.id) { picked.remove(r.id) } else { picked.insert(r.id) }
                            } label: {
                                HStack {
                                    Circle().fill(SrvRoleColor.color(r)).frame(width: 10, height: 10)
                                    Text(r.name).foregroundStyle(Cd.ink)
                                    Spacer()
                                    if picked.contains(r.id) {
                                        Image(systemName: "checkmark").foregroundStyle(Cd.accentInk)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Новый канал")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Создать") { create() }
                            .disabled(name.trimmingCharacters(in: CharacterSet(charactersIn: " -")).isEmpty)
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: type)
        }
        .onAppear {
            guard !filled else { return }
            categoryID = initialCategory ?? 0
            filled = true
        }
        .task {
            if let list = try? await app.connection.client.roles(serverID: serverID) {
                roles = list.filter { !$0.isEveryone }.sorted { $0.position > $1.position }
            }
        }
    }

    private func create() {
        let client = app.connection.client
        let n = name.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        let roleIDs = isPrivate ? Array(picked) : []
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await client.createChannel(
                    serverID: serverID, name: n, type: type,
                    categoryID: categoryID == 0 ? nil : categoryID, isPrivate: isPrivate, roleIDs: roleIDs
                )
                await app.servers.refresh(serverID)
                app.showToast("Канал создан")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// «Настройки канала»: name, topic, slow mode, category; delete with confirmation.
struct ServerChannelEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    let channelID: Int64

    @State private var name = ""
    @State private var topic = ""
    @State private var slowmode: Int32 = 0
    @State private var categoryID: Int64 = 0
    @State private var filled = false
    @State private var saving = false
    @State private var confirmDelete = false

    private var channel: Cordice_V1_Channel? {
        app.servers.full(serverID)?.channels.first { $0.id == channelID }
    }

    var body: some View {
        Form {
            if let channel {
                Section("Название") {
                    TextField("Название", text: Binding(
                        get: { name },
                        set: { name = SrvChannelKind.cleanName($0, textual: channel.type != .voice && channel.type != .stage) }
                    ))
                    .textInputAutocapitalization(.never)
                }
                if channel.type != .voice && channel.type != .stage {
                    Section {
                        TextField("О чём канал", text: $topic, axis: .vertical)
                            .lineLimit(2...5)
                    } header: {
                        Text("Тема")
                    } footer: {
                        Text("Видна в шапке канала")
                    }
                    Section {
                        Picker("Медленный режим", selection: $slowmode) {
                            ForEach(SrvSlowmode.values, id: \.self) { v in Text(SrvSlowmode.title(v)).tag(v) }
                        }
                    } footer: {
                        Text("Как часто участник может писать. Модераторов не касается.")
                    }
                }
                let categories = (app.servers.full(serverID)?.categories ?? []).sorted { $0.position < $1.position }
                if !categories.isEmpty {
                    Section("Категория") {
                        Picker("Категория", selection: $categoryID) {
                            Text("Без категории").tag(Int64(0))
                            ForEach(categories, id: \.id) { c in Text(c.name).tag(c.id) }
                        }
                    }
                }
                Section {
                    Button("Удалить канал", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .overlay {
            if channel == nil { EmptyStateView(mascot: "think", title: "Канала больше нет") }
        }
        .navigationTitle(channel.map { ch -> String in "# \(ch.name)" } ?? "Канал")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Сохранить") { save() }
                        .disabled(channel == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .confirmationDialog("Удалить # \(channel?.name ?? "")?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { delete() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Сообщения и файлы канала удалятся у всех. Это нельзя отменить.")
        }
        .onAppear(perform: fill)
    }

    private func fill() {
        guard !filled, let channel else { return }
        name = channel.name
        topic = channel.hasTopic ? channel.topic : ""
        slowmode = channel.slowmodeSeconds
        categoryID = channel.hasCategoryID ? channel.categoryID : 0
        filled = true
    }

    private func save() {
        guard let old = channel else { return }
        let client = app.connection.client
        let n = name.trimmingCharacters(in: .whitespaces)
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldCategory: Int64 = old.hasCategoryID ? old.categoryID : 0
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await client.updateChannel(
                    serverID: serverID, channelID: channelID,
                    name: n == old.name ? nil : n,
                    topic: t == (old.hasTopic ? old.topic : "") ? nil : t,
                    slowmodeSeconds: slowmode == old.slowmodeSeconds ? nil : slowmode,
                    categoryID: categoryID == oldCategory ? nil : categoryID
                )
                await app.servers.refresh(serverID)
                app.showToast("Сохранено")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func delete() {
        let client = app.connection.client
        Task {
            do {
                try await client.deleteChannel(serverID: serverID, channelID: channelID)
                await app.servers.refresh(serverID)
                app.showToast("Канал удалён", symbol: "trash.fill")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
