import CordiceKit
import SwiftUI

// Layer 18: «Важные посты» of a muted chat (Android `ImportantSheet.kt`, web `ImportantSheet.tsx`;
// Telegram's «Unmute Similar»). The chat stays muted; posts with these words or of these kinds come
// with sound and get the bell. The post's words are offered: a tap adds one, a tap on an added one
// removes it.

private let mediaKinds: [(String, String)] = [
    ("photo", "Фото"), ("video", "Видео"), ("voice", "Голосовые"), ("round", "Видеосообщения"),
    ("music", "Музыка"), ("file", "Файлы"), ("sticker", "Стикеры"), ("gif", "GIF"),
]
private let otherKinds: [(String, String)] = [("link", "Ссылки"), ("poll", "Опросы"), ("story", "Истории")]
private let maxKeywords = 30

struct ChatImportantSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationID: Int64
    let chatName: String
    let postText: String

    @State private var rule: ImportantRule?
    @State private var word = ""
    @State private var mediaOpen = false
    @State private var saving = false
    @State private var error: String?
    /// What the server has: «Удалить все исключения» is about it, not about unsaved edits.
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Group {
                if let rule {
                    form(rule)
                } else {
                    ProgressView().tint(Cd.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Cd.n1)
            .navigationTitle("Важные посты")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { if let rule { save(rule) } }
                        .disabled(rule == nil || saving)
                }
            }
        }
        .task {
            let loaded = (try? await app.connection.client.importantRule(conversationID: conversationID)) ?? ImportantRule()
            rule = loaded
            saved = !loaded.isEmpty
        }
    }

    private func form(_ r: ImportantRule) -> some View {
        let offer = ImportantRule.suggestions(from: postText).filter { !r.keywords.contains($0) }
        let mediaOn = mediaKinds.filter { r.kinds.contains($0.0) }.count
        return List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "bell.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Cd.accentInk)
                        .frame(width: 56, height: 56)
                        .background(Cd.accentSoft, in: Circle())
                    Text("«\(chatName)» остаётся без звука — со звуком придут только посты с этими словами или этих типов.")
                        .font(.onest(14, relativeTo: .subheadline))
                        .foregroundStyle(Cd.inkMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                ImportantChipFlow(spacing: 6) {
                    ForEach(r.keywords, id: \.self) { k in
                        chip(k, on: true) { toggle(k) }
                    }
                    TextField(r.keywords.isEmpty ? "Добавить слово" : "Ещё слово", text: $word)
                        .font(.onest(14, relativeTo: .subheadline))
                        .frame(minWidth: 120)
                        .submitLabel(.done)
                        .onSubmit {
                            toggle(word)
                            word = ""
                        }
                        .onChange(of: word) { _, typed in typeWords(typed) }
                }
                if !offer.isEmpty {
                    ImportantChipFlow(spacing: 6) {
                        ForEach(offer, id: \.self) { w in
                            chip(w, on: false) { toggle(w) }
                        }
                    }
                }
            } header: {
                Text("Ключевые слова · \(r.keywords.count)/\(maxKeywords)")
            } footer: {
                Text("Нажмите на серое слово из поста, чтобы добавить его. Слово ловит и другие формы: «созвон» — «созвона».")
            }
            Section {
                Toggle("Все текстовые посты", isOn: binding(["text"]))
                Toggle(isOn: binding(mediaKinds.map(\.0))) {
                    Button {
                        withAnimation(Cd.Motion.base) { mediaOpen.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Text("Медиа").foregroundStyle(Cd.ink)
                            Text("\(mediaOn)/\(mediaKinds.count)").foregroundStyle(Cd.inkFaint)
                            Image(systemName: mediaOpen ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Cd.inkFaint)
                        }
                    }
                    .buttonStyle(.plain)
                }
                if mediaOpen {
                    ForEach(mediaKinds, id: \.0) { k, title in
                        Toggle(title, isOn: binding([k])).padding(.leading, 16)
                    }
                }
                ForEach(otherKinds, id: \.0) { k, title in
                    Toggle(title, isOn: binding([k]))
                }
            } header: {
                Text("Ещё со звуком")
            } footer: {
                Text("Посты этих типов придут со звуком и без ключевых слов.")
            }
            .tint(Cd.accent)
            if let error {
                Section { Text(error).foregroundStyle(Cd.danger) }
            }
            if saved {
                Section {
                    Button("Удалить все исключения", role: .destructive) { save(ImportantRule()) }
                        .disabled(saving)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .font(.onest(15, relativeTo: .body))
    }

    private func chip(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(text)
                if on { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
            }
            .font(.onest(13.5, on ? .semibold : .regular, relativeTo: .footnote))
            .foregroundStyle(on ? Cd.accentInk : Cd.inkMuted)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(on ? Cd.accentSoft : .clear, in: Capsule())
            .overlay { if !on { Capsule().strokeBorder(Cd.inkFaint.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Убрать «\(text)»" : "Добавить «\(text)»")
    }

    /// «a, b; c» typed or pasted: every finished word goes in, the last one stays in the field.
    private func typeWords(_ typed: String) {
        let parts = typed.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" }).map(String.init)
        guard parts.count > 1, var r = rule else { return }
        for p in parts.dropLast() {
            let k = p.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !k.isEmpty && !r.keywords.contains(k) && r.keywords.count < maxKeywords { r.keywords.append(k) }
        }
        rule = r
        word = String(parts.last ?? "").trimmingCharacters(in: .whitespaces)
    }

    private func toggle(_ w: String) {
        let k = w.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !k.isEmpty, var r = rule else { return }
        if let i = r.keywords.firstIndex(of: k) {
            r.keywords.remove(at: i)
        } else if r.keywords.count < maxKeywords {
            r.keywords.append(k)
        }
        rule = r
    }

    /// On when every one of `kinds` is in the rule; switching adds or removes them all.
    private func binding(_ kinds: [String]) -> Binding<Bool> {
        Binding {
            guard let rule else { return false }
            return kinds.allSatisfy(rule.kinds.contains)
        } set: { on in
            guard var r = rule else { return }
            r.kinds = on ? r.kinds + kinds.filter { !r.kinds.contains($0) } : r.kinds.filter { !kinds.contains($0) }
            rule = r
        }
    }

    private func save(_ next: ImportantRule) {
        saving = true
        error = nil
        Task {
            do {
                try await app.connection.client.setImportantRule(conversationID: conversationID, next)
                dismiss()
            } catch {
                self.error = "Не получилось сохранить"
            }
            saving = false
        }
    }
}

/// Chips wrapped like words.
private struct ImportantChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += line + spacing
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: proposal.width ?? x, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > bounds.width {
                x = 0
                y += line + spacing
                line = 0
            }
            s.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: .init(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
