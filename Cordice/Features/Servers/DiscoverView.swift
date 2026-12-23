import CordiceKit
import SwiftUI

/// «Найти сервер»: open communities (`servers.searchPublic`); join one and it opens.
struct DiscoverView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var results: [Cordice_V1_ServerPreview]?
    @State private var joining: Int64?
    @State private var failed: String?

    var body: some View {
        List {
            Section {
                ForEach(results ?? [], id: \.id) { s in
                    HStack(spacing: 12) {
                        Avatar(initials: RuFormat.initials(s.name), tone: AvatarTone(serverColor: s.avatarColor), size: 52, square: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name)
                                .font(.cdHeadline)
                                .foregroundStyle(Cd.ink)
                                .lineLimit(1)
                            if s.hasDescription_p, !s.description_p.isEmpty {
                                Text(s.description_p)
                                    .font(.cdSubhead)
                                    .foregroundStyle(Cd.inkMuted)
                                    .lineLimit(2)
                            }
                            Text(SrvFormat.members(Int(s.memberCount)))
                                .font(.cdCaption)
                                .foregroundStyle(Cd.inkFaint)
                        }
                        Spacer(minLength: 4)
                        if joining == s.id {
                            ProgressView()
                        } else if s.joined || app.servers.server(s.id) != nil {
                            Button("Открыть") { app.openServer(s.id) }
                                .buttonStyle(.bordered)
                        } else {
                            Button("Войти") { join(s) }
                                .buttonStyle(.borderedProminent)
                                .tint(Cd.accent)
                        }
                    }
                    .font(.onest(14, .semibold, relativeTo: .subheadline))
                    .padding(.vertical, 4)
                }
            } header: {
                if results?.isEmpty == false {
                    Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "Популярные сообщества" : "Найдено")
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if results == nil {
                ProgressView()
            } else if let failed, results?.isEmpty == true {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Не получилось загрузить", message: failed, actionTitle: "Повторить") {
                    Task { await search(debounce: false) }
                }
            } else if results?.isEmpty == true {
                EmptyStateView(mascot: "think", title: "Ничего не нашлось", message: "Попробуйте другое название — или создайте свой сервер")
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название сообщества")
        .navigationTitle("Найти сервер")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    app.push(.newServer)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Создать сервер")
            }
        }
        .task(id: query) { await search(debounce: true) }
        .refreshable { await search(debounce: false) }
    }

    private func search(debounce: Bool) async {
        if debounce && results != nil {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
        }
        do {
            let q = query.trimmingCharacters(in: .whitespaces)
            let found = try await app.connection.client.searchPublicServers(q.isEmpty ? nil : q, limit: 30)
            guard !Task.isCancelled else { return }
            results = found
            failed = nil
        } catch {
            guard !Task.isCancelled else { return }
            if results == nil { results = [] }
            failed = userMessage(for: error)
        }
    }

    private func join(_ s: Cordice_V1_ServerPreview) {
        let client = app.connection.client
        joining = s.id
        Task {
            defer { joining = nil }
            do {
                let server = try await client.joinPublicServer(s.id)
                await app.servers.reload()
                app.showToast("Вы на «\(server.name)»")
                app.openServer(server.id)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
