import CordiceKit
import QuickLook
import SwiftUI
import UIKit

private enum ChatMediaSection: String, CaseIterable, Identifiable {
    case media = "Медиа"
    case files = "Файлы"
    case links = "Ссылки"
    case voice = "Голосовые"

    var id: String { rawValue }

    var empty: String {
        switch self {
        case .media: return "Фото и видео из чата появятся тут"
        case .files: return "Файлов пока нет"
        case .links: return "Ссылок пока нет"
        case .voice: return "Голосовых пока нет"
        }
    }

    var symbol: String {
        switch self {
        case .media: return "photo.on.rectangle"
        case .files: return "doc"
        case .links: return "link"
        case .voice: return "waveform"
        }
    }

    func matches(_ m: ChatMessage) -> Bool {
        let kind = m.media?.kind
        switch self {
        case .media: return kind == .photo || kind == .video || kind == .round
        case .files: return kind == .file
        case .voice: return kind == .voice || kind == .audio
        case .links: return true
        }
    }
}

/// Shared media of one conversation (board «MF-Chat-2 · Собеседник и чат», Android `SharedMedia`):
/// Медиа · Файлы · Ссылки · Голосовые, backed by `messages.search` filters.
struct ChatMediaView: View {
    @Environment(AppModel.self) private var app
    let conversationID: Int64
    @State private var tab: ChatMediaSection = .media
    @State private var lists: [ChatMediaSection: [ChatMessage]] = [:]
    @State private var next: [ChatMediaSection: Int64] = [:]
    @State private var ended: Set<ChatMediaSection> = []
    @State private var loading = false
    @State private var error: String?
    @State private var viewer: ChatAlbumViewerItem?
    @Namespace private var galleryNS
    @State private var preview: URL?

    private var noForwards: Bool { app.chats.chat(conversationID)?.noForwards == true }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, tab == .media ? 2 : 0)
                .padding(.bottom, 20)
        }
        .background(Cd.n1)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Раздел", selection: $tab) {
                ForEach(ChatMediaSection.allCases) { t in Text(t.rawValue).tag(t) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .navigationTitle("Медиа и файлы")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task(id: tab) {
            if lists[tab] == nil { await load(tab) }
        }
        .fullScreenCover(item: $viewer) { item in
            ChatAlbumViewer(item: item, allowSave: !noForwards, namespace: galleryNS)
        }
        .quickLookPreview($preview)
        .sensoryFeedback(.selection, trigger: tab)
    }

    @ViewBuilder
    private var content: some View {
        if let list = lists[tab] {
            if list.isEmpty {
                EmptyStateView(symbol: tab.symbol, title: tab.empty)
                    .padding(.top, 60)
            } else if tab == .media {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(list) { m in
                        thumb(m)
                            .onAppear { if m.id == list.last?.id { Task { await load(tab) } } }
                    }
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(list) { m in
                        line(m)
                            .onAppear { if m.id == list.last?.id { Task { await load(tab) } } }
                        Divider().padding(.leading, 66)
                    }
                }
            }
            if loading {
                ProgressView().padding(20)
            }
        } else if let error {
            EmptyStateView(symbol: "wifi.exclamationmark", title: "Не загрузилось", message: error, actionTitle: "Повторить") {
                self.error = nil
                Task { await load(tab) }
            }
            .padding(.top, 40)
        } else {
            ProgressView().padding(.top, 80)
        }
    }

    private func thumb(_ m: ChatMessage) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let media = m.media {
                    if media.isMovie {
                        ChatVideoThumbnail(media: media)
                    } else {
                        // Layer 22: the grid draws "m" (320), cropped.
                        MediaImage(media: media, pixels: 320)
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let media = m.media, media.isMovie {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill").font(.system(size: 9))
                        if media.durationMs > 0 { Text(ChatFormat.duration(ms: media.durationMs)) }
                    }
                    .font(.onest(11, .semibold, relativeTo: .caption2))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(4)
                }
            }
            .clipped()
            .matchedTransitionSource(id: chatGallerySourceID(m, 0), in: galleryNS)
            .contentShape(Rectangle())
            .onTapGesture {
                // Pages through the whole «Медиа» list, like Telegram's shared media.
                let all = (lists[.media] ?? []).filter { !$0.isService }
                viewer = ChatAlbumViewerItem(message: m, index: 0, entries: ChatGalleryEntry.all(in: Array(all.reversed()), opening: m))
            }
            .accessibilityLabel(m.media?.isMovie == true ? "Видео" : "Фото")
            .accessibilityAddTraits(.isButton)
    }

    private func line(_ m: ChatMessage) -> some View {
        let media = m.media
        let link = tab == .links ? Self.firstLink(m.text) : nil
        let ext = media?.filename.map { ($0 as NSString).pathExtension.uppercased() }.map { String($0.prefix(4)) }
        let player = MediaPlayer.shared
        let playing = PlayerTrack(m).map { player.track?.key == $0.key && player.playing } ?? false
        return Button {
            open(m, link: link)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tab == .links ? Cd.accent : (tab == .voice ? Cd.success : Self.fileTint(ext)))
                    switch tab {
                    case .links:
                        Image(systemName: "link").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    case .voice:
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    default:
                        Text(ext.flatMap { $0.isEmpty ? nil : $0 } ?? "FILE")
                            .font(.onest(10.5, .bold, relativeTo: .caption2))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(primary(m, link: link))
                        .font(.onest(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(tab == .links ? Cd.accentInk : Cd.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(secondary(m))
                        .font(.onest(12.5, relativeTo: .caption))
                        .foregroundStyle(Cd.inkFaint)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func primary(_ m: ChatMessage, link: URL?) -> String {
        switch tab {
        case .links: return link?.absoluteString ?? m.text
        case .voice: return app.users.name(m.authorID)
        default: return m.media?.filename ?? "Файл"
        }
    }

    private func secondary(_ m: ChatMessage) -> String {
        let day = RuFormat.day(m.createdAt)
        switch tab {
        case .links: return "\(app.users.name(m.authorID)) · \(day)"
        case .voice: return "\(ChatFormat.duration(ms: m.media?.durationMs ?? 0)) · \(day)"
        default: return "\(ChatFormat.size(m.media?.size ?? 0)) · \(day)"
        }
    }

    private func open(_ m: ChatMessage, link: URL?) {
        switch tab {
        case .links:
            if let link { UIApplication.shared.open(link) }
        case .voice:
            if let track = PlayerTrack(m) { MediaPlayer.shared.toggle(track) }
        default:
            guard let media = m.media else { return }
            let client = app.connection.client
            Task {
                do {
                    preview = try await ChatFileContent.namedCopy(media, client: client)
                } catch {
                    app.showToast("Файл не открылся", error: true)
                }
            }
        }
    }

    private func load(_ tab: ChatMediaSection) async {
        guard !loading, !ended.contains(tab) else { return }
        loading = true
        defer { loading = false }
        let kind: Cordice_V1_SearchMediaKind
        switch tab {
        case .media: kind = .photoVideo
        case .files: kind = .file
        case .voice: kind = .voice
        case .links: kind = .unspecified
        }
        do {
            let result = try await app.connection.client.chatMediaSearch(
                conversationID: conversationID, mediaKind: kind, hasLink: tab == .links, offsetID: next[tab]
            )
            let page = result.messages.compactMap { ChatMessage($0) }.filter(tab.matches)
            var list = lists[tab] ?? []
            let known = Set(list.map(\.id))
            list += page.filter { !known.contains($0.id) }
            lists[tab] = list
            app.users.ensure(page.compactMap(\.authorID))
            if result.hasNextOffsetID && !result.messages.isEmpty {
                next[tab] = result.nextOffsetID
            } else {
                ended.insert(tab)
            }
            error = nil
        } catch {
            if lists[tab] == nil { self.error = userMessage(for: error) }
        }
    }

    static func firstLink(_ text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return detector.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))?.url
    }

    static func fileTint(_ ext: String?) -> Color {
        switch ext {
        case "PDF": return Color(hex: 0xE9504D)
        case "XLS", "XLSX", "CSV": return Color(hex: 0x43C07A)
        case "DOC", "DOCX", "TXT": return Color(hex: 0x2377A9)
        case "ZIP", "RAR", "7Z": return Color(hex: 0x7A7A86)
        default: return Color(hex: 0x6468AF)
        }
    }
}
