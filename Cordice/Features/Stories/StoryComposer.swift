import AVFoundation
import CordiceKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A picked photo / video, copied into a temporary file, with what the server wants to know.
struct StoriesPick {
    var file: URL
    var contentType: String
    var isVideo: Bool
    var width: Int32
    var height: Int32
    var durationMs: Int32
    var preview: UIImage?
}

/// A gallery video longer than a minute, waiting for «which minute».
struct StoriesTrimRequest: Identifiable {
    let url: URL
    let durationMs: Int
    var id: URL { url }
}

/// Publishing a story (Telegram): the in-app camera first (tap = photo, hold = video up to 60 s),
/// the gallery for photos and videos (longer videos → choose which minute to keep), then the
/// editor: caption, who sees it («Кто увидит»: контакты / друзья / выбранные) and for how long
/// (6 / 12 / 24 / 48 ч). Back from the editor returns to the camera.
struct StoryComposerView: View {
    @Environment(AppModel.self) private var app

    @State var pick: StoriesPick?
    @State var pickerItem: PhotosPickerItem?
    @State var showPicker = false
    @State var loading = false
    @State var trim: StoriesTrimRequest?
    @State var caption = ""
    @State var audience: Cordice_V1_StoryAudience = .contacts
    @State var hours: Int32 = 24
    @State var selected: [Int64] = []
    @State var showAudience = false
    @State var player: AVPlayer?
    @FocusState private var captionFocused: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let pick {
                editor(pick)
            } else {
                StoriesCameraScreen(
                    onPhoto: { image in
                        do { try setImage(image) } catch { app.showToast("Не получилось открыть файл", error: true) }
                    },
                    onVideo: { url in Task { await useVideo(url) } },
                    onGallery: { showPicker = true },
                    onClose: { close() }
                )
                if loading {
                    Color.black.opacity(0.6).ignoresSafeArea()
                    ProgressView().tint(.white)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .sheet(isPresented: $showAudience) {
            StoriesAudienceSheet(audience: $audience, hours: $hours, selected: $selected) {
                showAudience = false
                publish()
            }
        }
        .sheet(item: $trim) { request in
            StoriesTrimSheet(url: request.url, durationMs: request.durationMs) { out in
                trim = nil
                Task { await useVideo(out) }
            } onOther: {
                trim = nil
                Task {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    showPicker = true
                }
            }
            .presentationDetents([.height(520), .large])
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await use(item) }
        }
        .onDisappear { player?.pause() }
    }

    // MARK: Screens

    private func editor(_ pick: StoriesPick) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                GlassIconButton(symbol: "chevron.backward", label: "К камере", foreground: .white) { backToCamera() }
                Text("Новая история")
                    .font(.cdHeadline)
                    .foregroundStyle(.white)
                Spacer()
                GlassIconButton(symbol: "photo.on.rectangle", label: "Другое фото или видео", foreground: .white) {
                    showPicker = true
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)

            ZStack(alignment: .bottom) {
                Color(hex: 0x121722)
                if pick.isVideo, let player {
                    StoriesPlayerView(player: player)
                } else if let image = pick.preview {
                    Image(uiImage: image).resizable().scaledToFill()
                }
                if !caption.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(caption)
                        .font(.onest(20, .bold, relativeTo: .title3))
                        .foregroundStyle(Color(hex: 0x111111))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .rotationEffect(.degrees(-3))
                        .padding(.horizontal, 24)
                        .padding(.bottom, 40)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 6)
            .onTapGesture { captionFocused = false }

            VStack(spacing: 10) {
                TextField("Подпись", text: $caption)
                    .font(.cdBody)
                    .foregroundStyle(.white)
                    .focused($captionFocused)
                    .submitLabel(.done)
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .cdGlassCapsule()
                    .onChange(of: caption) { _, text in
                        if text.count > 200 { caption = String(text.prefix(200)) }
                    }
                HStack {
                    Button {
                        captionFocused = false
                        showAudience = true
                    } label: {
                        Label("\(StoriesAudienceSheet.label(audience, selected.count)) · \(hours) ч", systemImage: "person.2.fill")
                            .font(.onest(13.5, .semibold, relativeTo: .subheadline))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .cdGlassCapsule(interactive: true)
                    Spacer()
                    Button {
                        publish()
                    } label: {
                        Label("Опубликовать", systemImage: "paperplane.fill")
                            .font(.onest(14.5, .semibold, relativeTo: .subheadline))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Cd.accent)
                    .disabled(audience == .selected && selected.isEmpty)
                }
            }
            .padding(12)
        }
    }

    // MARK: Actions

    private func close() {
        player?.pause()
        app.showStoryComposer = false
    }

    private func publish() {
        guard let pick else { return }
        if audience == .selected && selected.isEmpty {
            showAudience = true
            return
        }
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        app.stories.post(
            file: pick.file, contentType: pick.contentType, video: pick.isVideo,
            width: pick.width, height: pick.height, durationMs: pick.durationMs,
            caption: text.isEmpty ? nil : text, audience: audience, periodHours: hours, selected: selected
        )
        close()
    }

    // MARK: Loading media

    private func use(_ item: PhotosPickerItem) async {
        loading = true
        defer { loading = false }
        do {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try await item.loadTransferable(type: StoriesMovie.self) else { throw URLError(.cannotOpenFile) }
                try await setVideo(movie.url)
            } else {
                guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    throw URLError(.cannotDecodeContentData)
                }
                try setImage(image)
            }
        } catch {
            app.showToast("Не получилось открыть файл", error: true)
        }
        pickerItem = nil
    }

    /// A recorded or trimmed video.
    private func useVideo(_ url: URL) async {
        loading = true
        defer { loading = false }
        do {
            try await setVideo(url)
        } catch {
            app.showToast("Не получилось открыть файл", error: true)
        }
    }

    /// Back from the editor to the camera (Telegram).
    private func backToCamera() {
        player?.pause()
        player = nil
        caption = ""
        pick = nil
    }

    /// Upright JPEG, at most 2560 px on the long side.
    private func setImage(_ image: UIImage) throws {
        let px = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let k = min(1, 2560 / max(px.width, px.height, 1))
        let size = CGSize(width: (px.width * k).rounded(), height: (px.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = upright.jpegData(compressionQuality: 0.88) else { throw URLError(.cannotCreateFile) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).jpg")
        try data.write(to: url)
        player?.pause()
        player = nil
        pick = StoriesPick(
            file: url, contentType: "image/jpeg", isVideo: false,
            width: Int32(size.width), height: Int32(size.height), durationMs: 0, preview: upright
        )
    }

    private func setVideo(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        var width: Int32 = 0
        var height: Int32 = 0
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let r = size.applying(transform)
            width = Int32(abs(r.width).rounded())
            height = Int32(abs(r.height).rounded())
        }
        let seconds = duration.seconds.isFinite ? duration.seconds : 0
        if seconds > StoriesLimits.maxVideoSeconds + 0.5 {
            // Longer than a minute: choose which 60 s to keep (or another file).
            trim = StoriesTrimRequest(url: url, durationMs: Int(seconds * 1000))
            return
        }
        let ext = url.pathExtension.lowercased()
        let type = ext == "mp4" || ext == "m4v" ? "video/mp4" : "video/quicktime"
        player?.pause()
        let p = AVPlayer(url: url)
        p.isMuted = true
        player = p
        p.play()
        pick = StoriesPick(
            file: url, contentType: type, isVideo: true,
            width: width, height: height, durationMs: Int32(seconds * 1000), preview: nil
        )
    }
}

/// A video from the photo library, copied to a temporary file.
private struct StoriesMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).\(ext)")
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: received.file, to: target)
            return StoriesMovie(url: target)
        }
    }
}

// MARK: Audience

/// «Кто увидит»: my contacts, mutual friends or chosen people, and how long it stays.
private struct StoriesAudienceSheet: View {
    @Environment(AppModel.self) private var app
    @Binding var audience: Cordice_V1_StoryAudience
    @Binding var hours: Int32
    @Binding var selected: [Int64]
    var publish: () -> Void
    @State var contacts: [Cordice_V1_Contact] = []

    static func label(_ a: Cordice_V1_StoryAudience, _ n: Int) -> String {
        switch a {
        case .friends: return "Друзья"
        case .selected: return "Выбранные: \(n)"
        default: return "Контакты"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row(.contacts, "Мои контакты", "\(contacts.count) \(RuFormat.plural(contacts.count, "человек", "человека", "человек"))")
                    row(.friends, "Друзья", "Только взаимные контакты")
                    NavigationLink {
                        StoriesPeoplePicker(contacts: contacts, selected: $selected)
                            .onAppear { audience = .selected }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Выбранные").font(.cdHeadline).foregroundStyle(Cd.ink)
                                Text(selected.isEmpty ? "Кому показать" : "Выбрано: \(selected.count)")
                                    .font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                            }
                            Spacer()
                            if audience == .selected {
                                Image(systemName: "checkmark").foregroundStyle(Cd.accentInk).fontWeight(.semibold)
                            }
                        }
                    }
                } header: {
                    Text("Кто увидит")
                }
                Section {
                    Picker("Сколько висит", selection: $hours) {
                        ForEach([Int32(6), 12, 24, 48], id: \.self) { h in
                            Text("\(h) ч").tag(h)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } header: {
                    Text("Сколько висит")
                }
            }
            .navigationTitle("Кто увидит")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: "Опубликовать", isEnabled: audience != .selected || !selected.isEmpty, action: publish)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            if let list = try? await app.connection.client.contacts() {
                contacts = list
                for c in list { app.users.remember(c.user) }
            }
        }
    }

    private func row(_ value: Cordice_V1_StoryAudience, _ title: String, _ subtitle: String) -> some View {
        Button {
            audience = value
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.cdHeadline).foregroundStyle(Cd.ink)
                    Text(subtitle).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                }
                Spacer()
                if audience == value {
                    Image(systemName: "checkmark").foregroundStyle(Cd.accentInk).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// «Выбранные»: tick people from my contacts (up to 100).
private struct StoriesPeoplePicker: View {
    let contacts: [Cordice_V1_Contact]
    @Binding var selected: [Int64]

    var body: some View {
        List(contacts, id: \.user.id) { c in
            let user = UserInfo(c.user)
            let on = selected.contains(user.id)
            Button {
                if on {
                    selected.removeAll { $0 == user.id }
                } else if selected.count < 100 {
                    selected.append(user.id)
                }
            } label: {
                HStack(spacing: 12) {
                    Avatar(user: user, size: 36)
                    Text(c.hasAlias && !c.alias.isEmpty ? c.alias : user.name)
                        .font(.cdBody)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        // The empty mark stays an outline under «Иконки: Залитые» (root `.symbolVariant(.fill)`).
                        .symbolVariant(.none)
                        .font(.system(size: 22))
                        .foregroundStyle(on ? Cd.success : Cd.inkFaint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: on)
        }
        .listStyle(.plain)
        .overlay {
            if contacts.isEmpty {
                EmptyStateView(symbol: "person.2", title: "Контактов пока нет", message: "Добавьте друзей — и сможете показывать истории только им")
            }
        }
        .navigationTitle("Выбранные · \(selected.count)")
        .navigationBarTitleDisplayMode(.inline)
    }
}
