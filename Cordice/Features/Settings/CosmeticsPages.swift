import CordiceKit
import SwiftUI

// Layer 15: «Плашка имени» and «Тег сервера» — what others see behind and next to my name in
// member lists (Android `ui/settings/Cosmetics.kt`, web «Профиль → Оформление»). Both save at once
// with `account.updateProfile` (`nameplate_id` / `tag_server_id`, 0 — none).

/// How my row looks in a member list right now, with what's being picked.
private struct MeRowPreview: View {
    @Environment(AppModel.self) private var app
    var nameplate: URL?
    var tag: UserTag?

    var body: some View {
        if let u = app.meUser {
            let base = UserInfo(u)
            let info = previewInfo(base)
            let presence = app.contacts.myPresence == .invisible ? nil : app.contacts.myPresence
            MemberRowContent(
                info: info,
                name: info.name,
                nameStyle: nil,
                presence: presence,
                online: true,
                status: customStatusLine(app.contacts.myCustom)
            )
            .background(MemberRowBackground(nameplate: nameplate, base: Cd.n2))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func previewInfo(_ base: UserInfo) -> UserInfo {
        var info = base
        info.nameplateURL = nameplate
        info.tag = tag
        return info
    }
}

/// «Плашка имени»: the catalog (`account.getNameplates`) as previews, «Без плашки» first.
struct MeNameplatePage: View {
    @Environment(AppModel.self) private var app
    @State private var plates: [Cordice_V1_Nameplate]?
    @State private var failed: String?
    @State private var saving: Int64?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                MeRowPreview(nameplate: currentURL, tag: currentTag)

                Text("Плашка рисуется за вашим ником в списках участников серверов.")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)

                if let plates {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 10)], spacing: 10) {
                        cell(id: 0, title: "Без плашки", url: nil)
                        ForEach(plates, id: \.id) { p in
                            cell(id: p.id, title: p.title, url: URL(string: p.url))
                        }
                    }
                } else if let failed {
                    EmptyStateView(symbol: "photo", title: "Плашки не загрузились", message: failed, actionTitle: "Повторить") {
                        Task { await load() }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(16)
        }
        .background(Cd.n1)
        .navigationTitle("Плашка имени")
        .navigationBarTitleDisplayMode(.inline)
        .task { if plates == nil { await load() } }
    }

    private var currentURL: URL? {
        guard let u = app.meUser else { return nil }
        return UserInfo(u).nameplateURL
    }

    private var currentTag: UserTag? {
        app.meUser.map(UserInfo.init)?.tag
    }

    /// The worn nameplate's id: matched by its picture (the user record carries only the URL).
    private var currentID: Int64 {
        guard let url = currentURL?.absoluteString, let plates else { return 0 }
        return plates.first { $0.url == url }?.id ?? 0
    }

    private func cell(id: Int64, title: String, url: URL?) -> some View {
        let on = id == currentID
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            pick(id)
        } label: {
            ZStack(alignment: .leading) {
                MemberRowBackground(nameplate: url, base: Cd.n2)
                HStack(spacing: 8) {
                    if id == 0 {
                        Image(systemName: "nosign")
                            .foregroundStyle(Cd.inkFaint)
                    }
                    Text(title)
                        .font(.cdHeadline)
                        .foregroundStyle(Cd.ink)
                        .shadow(color: url == nil ? .clear : Color.black.opacity(0.55), radius: 2, x: 0, y: 1)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if saving == id {
                        ProgressView()
                    } else if on {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Cd.accent)
                    }
                }
                .padding(.horizontal, 14)
            }
            .frame(height: 58)
            .clipShape(shape)
            .overlay(shape.stroke(on ? Cd.accent : Cd.n4, lineWidth: on ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(saving != nil)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func load() async {
        failed = nil
        do {
            plates = try await app.connection.client.nameplates()
        } catch {
            failed = userMessage(for: error)
        }
    }

    private func pick(_ id: Int64) {
        guard id != currentID else { return }
        saving = id
        let client = app.connection.client
        Task {
            do {
                let user = try await client.updateProfile(nameplateID: id)
                app.setMe(user)
                app.showToast(id == 0 ? "Плашка снята" : "Плашка надета")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            saving = nil
        }
    }
}

/// A server of mine with a tag.
private struct MeTaggedServer: Identifiable {
    let item: ServerItem
    let server: Cordice_V1_Server
    var id: Int64 { item.id }
}

/// «Тег сервера»: the servers I'm in that have a tag, and «Не показывать».
struct MeServerTagPage: View {
    @Environment(AppModel.self) private var app
    @State private var saving: Int64?

    var body: some View {
        List {
            Section {
                MeRowPreview(nameplate: app.meUser.map(UserInfo.init)?.nameplateURL, tag: currentTag)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                row(id: 0) {
                    Label {
                        Text("Не показывать").foregroundStyle(Cd.ink)
                    } icon: {
                        Image(systemName: "nosign").foregroundStyle(Cd.inkFaint)
                    }
                }
                ForEach(tagged) { item in
                    let server = item.item
                    let s = item.server
                    row(id: server.id) {
                        HStack(spacing: 12) {
                            Avatar(initials: server.initials, tone: server.tone, size: 32, square: true)
                            Text(server.name).foregroundStyle(Cd.ink).lineLimit(1)
                            Spacer(minLength: 4)
                            ServerTagChip(tag: s.tag, badge: s.hasTagBadge ? s.tagBadge : "")
                        }
                    }
                }
            } footer: {
                Text(tagged.isEmpty
                     ? "На ваших серверах пока нет тегов. Тег задают админы в настройках сервера."
                     : "Тег виден рядом с ником в списках участников всех серверов.")
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Тег сервера")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// My servers whose record has a tag, by name.
    private var tagged: [MeTaggedServer] {
        app.servers.servers.compactMap { item -> MeTaggedServer? in
            guard let s = app.servers.full(item.id)?.server, s.hasTag, !s.tag.isEmpty else { return nil }
            return MeTaggedServer(item: item, server: s)
        }
        .sorted { $0.item.name.localizedCaseInsensitiveCompare($1.item.name) == .orderedAscending }
    }

    private var currentTag: UserTag? {
        app.meUser.map(UserInfo.init)?.tag
    }

    private var currentID: Int64 { currentTag?.serverID ?? 0 }

    private func row<Content: View>(id: Int64, @ViewBuilder content: () -> Content) -> some View {
        Button {
            pick(id)
        } label: {
            HStack {
                content()
                Spacer(minLength: 0)
                if saving == id {
                    ProgressView()
                } else if id == currentID {
                    Image(systemName: "checkmark").foregroundStyle(Cd.accentInk)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(saving != nil)
        .accessibilityAddTraits(id == currentID ? .isSelected : [])
    }

    private func pick(_ id: Int64) {
        guard id != currentID else { return }
        saving = id
        let client = app.connection.client
        Task {
            do {
                let user = try await client.updateProfile(tagServerID: id)
                app.setMe(user)
                app.showToast(id == 0 ? "Тег скрыт" : "Тег выбран")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            saving = nil
        }
    }
}
