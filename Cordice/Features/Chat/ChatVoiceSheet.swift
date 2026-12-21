import CordiceKit
import SwiftUI
import UIKit

// Layer 17: a voice or video message as text (Android `VoiceSheet.kt`, web `VoiceSheet.tsx`). The
// transcript follows the playback, a tap on a word jumps there, a long press starts a selection to
// quote or copy; «Кратко» is the summary with a moment for every point. Both are made on the server
// the first time someone asks, so the sheet asks again every two seconds while it answers `.pending`.

private let pollStartNs: UInt64 = 2_000_000_000
private let pollMaxNs: UInt64 = 10_000_000_000
/// A connection that blinks doesn't end the wait: only this many errors in a row do.
private let pollErrors = 5
private let stepMs = 5000

/// A word of the transcript, numbered through the whole message (a selection may cross lines).
private struct VoiceWord: Identifiable {
    var id: Int
    var text: String
    var startMs: Int
    var endMs: Int
}

/// A line without word timings (some speech services) is one long «word».
private func wordsOf(_ segments: [Cordice_V1_VoiceSegment]) -> [[VoiceWord]] {
    var n = 0
    return segments.map { s in
        let parts: [(String, Int32, Int32)] = s.words.isEmpty ? [(s.text, s.startMs, s.endMs)] : s.words.map { ($0.text, $0.startMs, $0.endMs) }
        return parts.map { p in
            defer { n += 1 }
            return VoiceWord(id: n, text: p.0.trimmingCharacters(in: .whitespaces), startMs: Int(p.1), endMs: Int(p.2))
        }
    }
}

/// The transcript with its words, kept for as long as the sheet is open.
private struct VoiceLines {
    let segments: [Cordice_V1_VoiceSegment]
    let words: [[VoiceWord]]
    let all: [VoiceWord]

    init(_ segments: [Cordice_V1_VoiceSegment]) {
        self.segments = segments
        words = wordsOf(segments)
        all = words.flatMap { $0 }
    }
}

struct ChatVoiceSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let message: ChatMessage
    /// Nil where this chat can't be written to.
    var onQuote: ((VoiceQuote) -> Void)?

    private enum Tab: Hashable { case text, summary }
    @State private var tab = Tab.text
    @State private var transcript: Cordice_V1_VoiceTranscript?
    @State private var summary: Cordice_V1_VoiceSummary?
    @State private var failed = false
    @State private var summaryFailed = false
    @State private var summaryAsked = false
    @State private var attempt = 0
    /// Built once from the transcript: the body runs on every tick of the player.
    @State private var lines: VoiceLines?

    var body: some View {
        let player = MediaPlayer.shared
        let track = PlayerTrack(message)
        let mine = track != nil && player.track?.key == track?.key
        let positionMs = mine ? Int(player.position * 1000) : 0
        let knownMs = mine && player.duration > 0 ? Int(player.duration * 1000) : (message.media?.durationMs ?? 0)
        let totalMs = knownMs > 0 ? knownMs : Int(transcript?.segments.last?.endMs ?? 0)
        let seek: (Int) -> Void = { ms in
            if let track, totalMs > 0 { player.seekOrPlay(track, share: Double(ms) / Double(totalMs)) }
        }
        VStack(spacing: 0) {
            Picker("Вид", selection: $tab) {
                Text("Текст").tag(Tab.text)
                Text("Кратко").tag(Tab.summary)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Group {
                if tab == .summary {
                    summaryTab(seek)
                } else {
                    transcriptTab(playing: mine && player.playing, positionMs: positionMs, seek: seek)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let track {
                playerRow(player, track, positionMs: positionMs, totalMs: totalMs, playing: mine && player.playing, seek: seek)
            }
        }
        .background(Cd.n2)
        .task(id: attempt) { await loadTranscript() }
        .onChange(of: tab) { _, t in if t == .summary { summaryAsked = true } }
        .task(id: "\(summaryAsked)-\(attempt)") { if summaryAsked { await loadSummary() } }
    }

    private func loadTranscript() async {
        let client = app.connection.client
        let done = await poll { try await client.voiceTranscript(conversationID: message.conversationID, messageID: message.id) } got: { r in
            if r.state != .pending { lines = VoiceLines(r.segments) }
            transcript = r
            return r.state != .pending
        }
        failed = !done && !Task.isCancelled
    }

    private func loadSummary() async {
        let client = app.connection.client
        let done = await poll { try await client.voiceSummary(conversationID: message.conversationID, messageID: message.id) } got: { r in
            summary = r
            return r.state != .pending
        }
        summaryFailed = !done && !Task.isCancelled
    }

    /// Asks until `got` says it's over, less and less often: a long voice takes minutes.
    private func poll<T>(_ ask: () async throws -> T, got: (T) -> Bool) async -> Bool {
        var wait = pollStartNs
        var errors = 0
        while !Task.isCancelled {
            do {
                if got(try await ask()) { return true }
                errors = 0
            } catch {
                errors += 1
                if errors >= pollErrors { return false }
            }
            try? await Task.sleep(nanoseconds: wait)
            wait = min(pollMaxNs, wait * 3 / 2)
        }
        return false
    }

    private func retry() {
        failed = false
        summaryFailed = false
        transcript = nil
        summary = nil
        attempt += 1
    }

    @ViewBuilder
    private func transcriptTab(playing: Bool, positionMs: Int, seek: @escaping (Int) -> Void) -> some View {
        if failed {
            notice("Не получилось загрузить текст", retry: retry)
        } else if let t = transcript, t.state != .pending {
            switch t.state {
            case .unavailable: notice("Текст для этого сообщения недоступен")
            case .failed: notice("Не получилось распознать речь", retry: retry)
            default:
                if let lines, !lines.segments.isEmpty {
                    VoiceTranscriptView(lines: lines, playing: playing, positionMs: positionMs, seek: seek, onQuote: onQuote.map { quote in
                        { q in quote(q); dismiss() }
                    })
                } else {
                    notice("В этом сообщении нет речи")
                }
            }
        } else {
            waiting("Распознаём речь…")
        }
    }

    @ViewBuilder
    private func summaryTab(_ seek: @escaping (Int) -> Void) -> some View {
        if summaryFailed {
            notice("Не получилось загрузить", retry: retry)
        } else if let s = summary, s.state != .pending {
            switch s.state {
            case .unavailable: notice("Краткое содержание недоступно")
            case .failed: notice("Не получилось составить краткое содержание", retry: retry)
            default:
                if s.takeaways.isEmpty && s.questions.isEmpty && s.tasks.isEmpty {
                    notice("Здесь нечего сокращать")
                } else {
                    List {
                        section("Главное", s.takeaways, seek)
                        section("Вопросы", s.questions, seek)
                        section("Задачи", s.tasks, seek)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
        } else {
            waiting("Собираем главное…")
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [Cordice_V1_VoiceSummaryItem], _ seek: @escaping (Int) -> Void) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items.indices, id: \.self) { i in
                    Button {
                        seek(Int(items[i].atMs))
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(items[i].text)
                                .font(.onest(15, relativeTo: .body))
                                .foregroundStyle(Cd.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(ChatFormat.duration(ms: Int(items[i].atMs)))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Cd.accentInk)
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                }
            }
        }
    }

    private func notice(_ text: String, retry: (() -> Void)? = nil) -> some View {
        VStack(spacing: 10) {
            Text(text)
                .font(.onest(15, relativeTo: .body))
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
            if let retry {
                Button("Попробовать снова", action: retry)
                    .font(.onest(14, .semibold, relativeTo: .subheadline))
                    .tint(Cd.accentInk)
            }
        }
        .padding(24)
    }

    private func waiting(_ text: String) -> some View {
        VStack(spacing: 10) {
            ProgressView().tint(Cd.accent)
            Text(text)
                .font(.onest(14, relativeTo: .subheadline))
                .foregroundStyle(Cd.inkMuted)
        }
    }

    private func playerRow(_ player: MediaPlayer, _ track: PlayerTrack, positionMs: Int, totalMs: Int, playing: Bool, seek: @escaping (Int) -> Void) -> some View {
        VStack(spacing: 4) {
            ChatWaveform(waveform: message.media?.waveform, share: totalMs > 0 ? min(1, Double(positionMs) / Double(totalMs)) : 0, onAccent: false) { at in
                seek(Int(at * Double(totalMs)))
            }
            .frame(height: 28)
            HStack(spacing: 8) {
                Text("\(ChatFormat.duration(ms: positionMs)) / \(ChatFormat.duration(ms: totalMs))")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Cd.inkMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                stepButton("gobackward.5", "Назад на 5 секунд") { seek(max(0, positionMs - stepMs)) }
                Button {
                    player.toggle(track)
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Cd.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playing ? "Пауза" : "Слушать")
                stepButton("goforward.5", "Вперёд на 5 секунд") { seek(min(totalMs, positionMs + stepMs)) }
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        player.cycleSpeed()
                    } label: {
                        Text(PlayerPrefs.speedText(player.prefs.speed))
                            .font(.onest(13, .bold, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Cd.accentInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Cd.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Скорость \(PlayerPrefs.speedText(player.prefs.speed))")
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func stepButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(Cd.ink)
                .frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The lines, search and the selection bar.
private struct VoiceTranscriptView: View {
    let lines: VoiceLines
    var playing: Bool
    var positionMs: Int
    var seek: (Int) -> Void
    var onQuote: ((VoiceQuote) -> Void)?

    @State private var query = ""
    @State private var anchor: Int?
    @State private var head = 0

    var body: some View {
        let segments = lines.segments
        let all = lines.all
        let q = query.trimmingCharacters(in: .whitespaces)
        let shown = segments.indices.filter { q.isEmpty || segments[$0].text.localizedCaseInsensitiveContains(q) }
        let range = anchor.map { min($0, head)...max($0, head) }
        let active = segments.lastIndex { Int($0.startMs) <= positionMs }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Cd.inkFaint)
                TextField("Поиск по тексту", text: $query)
                    .font(.onest(14, relativeTo: .subheadline))
                    .foregroundStyle(Cd.ink)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            if shown.isEmpty {
                Text("Ничего не нашлось")
                    .font(.onest(15, relativeTo: .body))
                    .foregroundStyle(Cd.inkMuted)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(shown, id: \.self) { i in
                                VoiceLineView(
                                    index: i, start: Int(segments[i].startMs), words: lines.words[i], liveMs: i == active && playing ? positionMs : nil,
                                    range: range, selecting: anchor != nil, query: q, seek: seek
                                ) { w in
                                    if anchor != nil { head = w.id } else { seek(w.startMs) }
                                } onLong: { w in
                                    anchor = w.id
                                    head = w.id
                                }
                                .equatable()
                                .id(i)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                    }
                    // Follows the voice unless the reader is searching.
                    .onChange(of: active) { _, i in
                        if let i, playing, q.isEmpty { withAnimation(Cd.Motion.base) { proxy.scrollTo(i, anchor: .center) } }
                    }
                }
            }
            if let range, range.lowerBound < all.count {
                let picked = Array(all[range.lowerBound...min(range.upperBound, all.count - 1)])
                selectionBar(picked)
            }
        }
    }

    private func selectionBar(_ picked: [VoiceWord]) -> some View {
        let text = picked.map(\.text).joined(separator: " ")
        let from = picked.first?.startMs ?? 0
        let to = picked.last?.endMs ?? 0
        return HStack(spacing: 12) {
            Text("\(ChatFormat.duration(ms: from)) – \(ChatFormat.duration(ms: to))")
                .font(.onest(13, relativeTo: .footnote))
                .foregroundStyle(Cd.inkMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onQuote {
                Button("Цитировать") { onQuote(VoiceQuote(fromMs: from, toMs: to, text: text)) }
            }
            Button("Копировать") {
                UIPasteboard.general.string = text
                anchor = nil
            }
            Button {
                anchor = nil
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Снять выделение")
        }
        .font(.onest(14, .semibold, relativeTo: .subheadline))
        .tint(Cd.accentInk)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Cd.n3)
    }
}

/// One line. Equatable: on the player's ticks only the line being said draws again.
private struct VoiceLineView: View, Equatable {
    let index: Int
    let start: Int
    let words: [VoiceWord]
    let liveMs: Int?
    let range: ClosedRange<Int>?
    let selecting: Bool
    let query: String
    let seek: (Int) -> Void
    let onTap: (VoiceWord) -> Void
    let onLong: (VoiceWord) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.index == b.index && a.liveMs == b.liveMs && a.query == b.query && a.selecting == b.selecting && a.range == b.range
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(ChatFormat.duration(ms: start))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Cd.accentInk)
                .onTapGesture { seek(start) }
            VoiceWordFlow(spacing: 4, lineSpacing: 3) {
                ForEach(words) { w in word(w) }
            }
        }
    }

    private func word(_ w: VoiceWord) -> some View {
        let now = liveMs.map { $0 >= w.startMs && $0 < w.endMs } ?? false
        let heard = liveMs.map { w.endMs <= $0 } ?? false
        let selected = range?.contains(w.id) == true
        let match = !query.isEmpty && w.text.localizedCaseInsensitiveContains(query)
        return Text(w.text)
            .font(.onest(16, match ? .semibold : .regular, relativeTo: .body))
            .foregroundStyle(now || match ? Cd.accentInk : (liveMs != nil && !heard ? Cd.inkMuted : Cd.ink))
            .padding(.horizontal, 1)
            .background((selected || now) ? Cd.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { onTap(w) }
            .onLongPressGesture { onLong(w) }
    }
}

/// Words wrapped like prose, each its own tap target.
private struct VoiceWordFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.init(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.init(width: bounds.width, height: nil))
            if x > 0 && x + size.width > bounds.width {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            s.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: .init(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// «→A» beside a voice or video message.
struct ChatVoiceTextButton: View {
    var onAccent: Bool
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            Text("→A")
                .font(.onest(12, .bold, relativeTo: .caption))
                .foregroundStyle(onAccent ? Color.white : Cd.accentInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(onAccent ? Color.white.opacity(0.22) : Cd.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Показать текстом")
    }
}
