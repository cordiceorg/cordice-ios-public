import CordiceKit
import PhotosUI
import SwiftUI
import UIKit

/// «Новая группа» (MF-Groups · 01): step 1 — people (picked ones as chips on top),
/// step 2 — photo, name, description; «Создать» opens the new group.
struct NewGroupView: View {
    @Environment(AppModel.self) private var app
    @State private var picked: [Cordice_V1_User] = []
    @State private var details = false

    var body: some View {
        GroupPeoplePicker(picked: $picked)
            .navigationTitle("Новая группа")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Новая группа").font(.cdHeadline).foregroundStyle(Cd.ink)
                        Text("Шаг 1 из 2 · \(picked.count) \(RuFormat.plural(picked.count, "выбран", "выбрано", "выбрано"))")
                            .font(.cdCaption)
                            .foregroundStyle(Cd.inkFaint)
                            .contentTransition(.numericText())
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Далее") { details = true }
                        .disabled(picked.isEmpty)
                }
            }
            .navigationDestination(isPresented: $details) {
                NewGroupDetailsView(picked: picked)
            }
    }
}

/// Step 2: photo, name (64), description (255), the members.
private struct NewGroupDetailsView: View {
    @Environment(AppModel.self) private var app
    let picked: [Cordice_V1_User]

    @State private var title = ""
    @State private var about = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var photo: Data?
    @State private var preview: UIImage?
    @State private var busy = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        ZStack {
                            Circle().fill(Cd.accentSoft)
                            if let preview {
                                Image(uiImage: preview).resizable().scaledToFill()
                            } else {
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(Cd.accentInk)
                            }
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Фото группы")
                    TextField("Название группы", text: $title)
                        .font(.cdHeadline)
                        .focused($titleFocused)
                        .onChange(of: title) { _, v in if v.count > 64 { title = String(v.prefix(64)) } }
                }
            } footer: {
                Text("\(title.count)/64").frame(maxWidth: .infinity, alignment: .trailing)
            }
            Section {
                TextField("О чём группа", text: $about, axis: .vertical)
                    .lineLimit(2...6)
                    .onChange(of: about) { _, v in if v.count > 255 { about = String(v.prefix(255)) } }
            } header: {
                Text("Описание")
            } footer: {
                Text("Необязательно")
            }
            Section("Участники · \(picked.count)") {
                ForEach(picked, id: \.id) { u in
                    let info = UserInfo(u)
                    HStack(spacing: 12) {
                        Avatar(user: info, size: 40, presence: app.users.status(u.id))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(info.name).font(.cdHeadline).foregroundStyle(Cd.ink)
                            if let seen = app.users.lastSeenText(u.id) {
                                Text(seen).font(.cdCaption).foregroundStyle(seen == "в сети" ? Cd.success : Cd.inkFaint)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Новая группа")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Новая группа").font(.cdHeadline).foregroundStyle(Cd.ink)
                    Text("Шаг 2 из 2").font(.cdCaption).foregroundStyle(Cd.inkFaint)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button("Создать") { create() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onAppear { titleFocused = true }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let jpeg = GroupPhoto.squareJPEG(data) else { return }
                photo = jpeg
                preview = UIImage(data: jpeg)
            }
        }
    }

    private func create() {
        let t = title.trimmingCharacters(in: .whitespaces)
        let a = about.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        let client = app.connection.client
        let ids = picked.map(\.id)
        let jpeg = photo
        busy = true
        Task {
            defer { busy = false }
            do {
                let conv = try await client.createGroup(title: t, memberIDs: ids)
                if !a.isEmpty { _ = try? await client.editGroup(conversationID: conv.id, about: a) }
                if let jpeg {
                    do {
                        try await GroupPhoto.upload(jpeg, conversationID: conv.id, client: client)
                    } catch {
                        app.showToast("Фото не загрузилось — поставьте его в «Изменить»", error: true)
                    }
                }
                await app.chats.reload()
                app.open(ChatRoute(conversationID: conv.id, title: t, kind: .group, serverID: nil))
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
