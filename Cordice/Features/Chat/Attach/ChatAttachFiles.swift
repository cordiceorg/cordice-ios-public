import CordiceKit
import PDFKit
import SwiftUI
import VisionKit

/// «Файл» (and «Аудио») of the attach sheet: where to take a file from — the gallery (as a file,
/// uncompressed), Files, the document scanner — and below the files I sent lately anywhere
/// («Недавно отправленные файлы»); a tap sends one again.
struct ChatAttachFiles: View {
    @Environment(AppModel.self) private var app
    var audio: Bool
    /// The header's search: filters the recent files by name.
    var query: String
    var onGallery: () -> Void
    var onFiles: () -> Void
    var onScan: () -> Void
    var onRecent: (URL, MediaKind) -> Void

    @State private var recent: [Recent]?
    @State private var fetching: Int64?

    struct Recent: Identifiable, Hashable {
        var id: Int64 { message }
        let message: Int64
        let media: MediaRef
        let at: Date
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if query.isEmpty { sources }
                recentList
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .task(id: audio) { await load() }
    }

    private var sources: some View {
        VStack(spacing: 0) {
            if audio {
                source("Выбрать из файлов", symbol: "folder", action: onFiles)
            } else {
                source("Выбрать из галереи", symbol: "photo.on.rectangle", action: onGallery)
                divider
                source("Выбрать из файлов", symbol: "folder", action: onFiles)
                if VNDocumentCameraViewController.isSupported {
                    divider
                    source("Сканировать документ", symbol: "doc.viewfinder", action: onScan)
                }
            }
        }
        .background(Cd.n3, in: RoundedRectangle(cornerRadius: Cd.Radius.card, style: .continuous))
        .padding(.top, 4)
    }

    private var divider: some View {
        Rectangle().fill(Cd.line).frame(height: 0.5).padding(.leading, 56)
    }

    private func source(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 26)
                Text(title)
                    .font(.onest(16, .medium, relativeTo: .body))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Cd.accentInk)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var recentList: some View {
        let rows = (recent ?? []).filter { r in
            query.isEmpty || (r.media.filename ?? "").localizedCaseInsensitiveContains(query)
        }
        if recent == nil {
            ProgressView().tint(Cd.inkFaint).frame(maxWidth: .infinity).padding(.top, 32)
        } else if !rows.isEmpty {
            SectionLabel(text: audio ? "Недавно отправленная музыка" : "Недавно отправленные файлы")
                .padding(.leading, 16)
                .padding(.top, 22)
                .padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(rows) { r in
                    row(r)
                    if r.id != rows.last?.id {
                        Rectangle().fill(Cd.line).frame(height: 0.5).padding(.leading, 72)
                    }
                }
            }
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: Cd.Radius.card, style: .continuous))
        } else if !query.isEmpty {
            Text("Ничего не нашлось")
                .font(.onest(14, relativeTo: .subheadline))
                .foregroundStyle(Cd.inkFaint)
                .frame(maxWidth: .infinity)
                .padding(.top, 32)
        }
    }

    private func row(_ r: Recent) -> some View {
        Button {
            resend(r)
        } label: {
            HStack(spacing: 12) {
                ChatFileBadge(filename: r.media.filename ?? "", contentType: r.media.contentType, busy: fetching == r.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.media.filename ?? "Файл")
                        .font(.onest(15.5, .semibold, relativeTo: .body))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(ChatFormat.size(r.media.size)) · \(RuFormat.day(r.at)) в \(RuFormat.time(r.at))")
                        .font(.onest(13, relativeTo: .footnote))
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
        .disabled(fetching != nil)
        .accessibilityHint("Отправить ещё раз")
    }

    private func load() async {
        guard let me = app.me?.id else {
            recent = []
            return
        }
        let found = (try? await app.connection.client.searchEverywhere(nil, mediaKind: audio ? .music : .file, fromUserID: me, limit: 40).messages) ?? []
        var seen = Set<String>()
        recent = found.compactMap { ChatMessage($0) }.compactMap { m -> Recent? in
            guard m.authorID == me, let media = m.media, media.kind == (audio ? .audio : .file) else { return nil }
            // The same file sent to several chats shows once.
            let key = "\(media.filename ?? "")|\(media.size)"
            guard seen.insert(key).inserted else { return nil }
            return Recent(message: m.id, media: media, at: m.createdAt)
        }
    }

    /// A file stays in its chat on the server: it is downloaded (or taken from the cache) and sent anew.
    private func resend(_ r: Recent) {
        fetching = r.id
        let client = app.connection.client
        Task {
            defer { fetching = nil }
            do {
                let url = try await ChatFileContent.namedCopy(r.media, client: client)
                onRecent(url, audio ? .audio : .file)
            } catch {
                app.showToast("Файл не скачался", error: true)
            }
        }
    }
}

/// A file's tile by its type: «pdf», «zip», «doc»… on a colour of its kind (Telegram's list).
struct ChatFileBadge: View {
    var filename: String
    var contentType: String
    var busy = false

    var body: some View {
        let ext = (filename as NSString).pathExtension.lowercased()
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.color(ext: ext, type: contentType))
            if busy {
                ProgressView().tint(.white)
            } else {
                Text(ext.isEmpty ? "file" : String(ext.prefix(4)))
                    .font(.onest(13, .bold, relativeTo: .caption))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 46, height: 46)
        .accessibilityHidden(true)
    }

    static func color(ext: String, type: String) -> Color {
        switch ext {
        case "pdf": return Color(hex: 0xE5534B)
        case "zip", "rar", "7z", "tar", "gz": return Color(hex: 0xF0883E)
        case "doc", "docx", "pages", "rtf", "txt", "md": return Color(hex: 0x3D7EEA)
        case "xls", "xlsx", "numbers", "csv": return Color(hex: 0x2FA85F)
        case "ppt", "pptx", "key": return Color(hex: 0xE0A526)
        case "apk", "ipa", "dmg", "exe": return Color(hex: 0x6E7681)
        default:
            if type.hasPrefix("audio/") { return Color(hex: 0xD9547A) }
            if type.hasPrefix("image/") || type.hasPrefix("video/") { return Color(hex: 0x2377A9) }
            return Color(hex: 0x6468AF)
        }
    }
}

/// «Сканировать документ»: the system scanner; the pages come back as one PDF («Скан 13.11.2026.pdf»).
struct ChatDocumentScanner: UIViewControllerRepresentable {
    var done: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: (URL?) -> Void

        init(done: @escaping (URL?) -> Void) {
            self.done = done
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pages = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            let done = done
            // A few full-size pages: the PDF is written off the main thread.
            Task.detached {
                let url = Self.pdf(pages)
                await MainActor.run { done(url) }
            }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            done(nil)
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            done(nil)
        }

        nonisolated private static func pdf(_ pages: [UIImage]) -> URL? {
            guard !pages.isEmpty else { return nil }
            let doc = PDFDocument()
            for (i, image) in pages.enumerated() {
                if let page = PDFPage(image: image) { doc.insert(page, at: i) }
            }
            let f = DateFormatter()
            f.dateFormat = "dd.MM.yyyy HH-mm"
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("Скан \(f.string(from: Date())).pdf")
            return doc.write(to: url) ? url : nil
        }
    }
}
