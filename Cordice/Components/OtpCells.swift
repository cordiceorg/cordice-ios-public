import SwiftUI

/// The one-time code in cells, with its check told by motion (the same shape as the web's OtpCells and Android's):
/// typing — cells with a caret; the last digit — the cells close their gaps into one plate and the digits run
/// through random letters while the server checks; the answer — the letters stop left to right on a word of the
/// same length («ГОТОВО» / «ОШИБКА») in green or red. Right: a short hold, then `onSettled(true)`. Wrong: a longer
/// hold, the plate parts back into empty cells and `onSettled(false)`. Only offset and opacity move;
/// «Уменьшение движения» — no plate and no letters running: the word fades in.
enum OtpPhase: Equatable {
    case typing, checking, ok, bad
}

enum OtpTiming {
    static let runChars = Array("АБВГДЕЖЗИКЛМНОПРСТУФХЦЧШЭЮЯ0123456789#%&?")
    /// The letters run at least this long, even when the server answers at once.
    static let minRun: TimeInterval = 0.52
    static let tick: TimeInterval = 0.045
    static let stagger: TimeInterval = 0.07
    static let holdOk: TimeInterval = 0.48
    static let holdBad: TimeInterval = 1.0
    static let part: TimeInterval = 0.26

    /// How long after the answer «ГОТОВО» has been seen: the sign-in waits this long before the app moves on.
    static func okShown(sinceCheck: TimeInterval, length: Int) -> TimeInterval {
        max(0, minRun - sinceCheck) + stagger * Double(length) + holdOk
    }

    /// A word of exactly `n` letters: the six-letter one, cut or padded with a dot for other code lengths.
    static func word(ok: Bool, length n: Int) -> [Character] {
        let w = Array(ok ? "ГОТОВО" : "ОШИБКА")
        return (0..<n).map { $0 < w.count ? w[$0] : "·" }
    }
}

struct OtpCells: View {
    var value: String
    var phase: OtpPhase
    var length: Int = 6
    /// A wrong code was just shown: the empty cells keep a red rim until the next digit.
    var bad: Bool = false
    /// The caret shows only while the field has focus.
    var focused: Bool = true
    var cellWidth: CGFloat = 46
    var cellHeight: CGFloat = 56
    var gap: CGFloat = 8
    var onSettled: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Stage { case typing, run, stop, part }
    @State private var stage: Stage = .typing
    @State private var glyphs: [Character] = []
    @State private var locked = 0
    @State private var result: Bool?
    @State private var merged = false
    @State private var tinted = false
    @State private var started = Date()

    var body: some View {
        let word = result.map { OtpTiming.word(ok: $0, length: length) } ?? []
        let answer = result == true ? Cd.success : Cd.danger
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let mid = CGFloat(length - 1) / 2
        ZStack {
            if !reduceMotion {
                // The plate: exactly the cells without their gaps; the answer tints it.
                shape.fill(Cd.n3)
                    .frame(width: cellWidth * CGFloat(length), height: cellHeight)
                    .opacity(merged ? 1 : 0)
                shape.fill(result == true ? Cd.successSoft : Cd.dangerSoft)
                    .overlay(shape.strokeBorder(answer.opacity(0.45), lineWidth: 1))
                    .frame(width: cellWidth * CGFloat(length), height: cellHeight)
                    .opacity(merged && tinted ? 1 : 0)
            }
            HStack(spacing: gap) {
                ForEach(0..<length, id: \.self) { i in
                    cell(i, word: word, answer: answer, shape: shape)
                        .offset(x: merged ? (mid - CGFloat(i)) * gap : 0)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(announce)
        .onChange(of: phase) { _, p in Task { await follow(p) } }
        .task(id: stage) { await run() }
    }

    private var announce: String {
        switch (phase, result) {
        case (.checking, _): return "Проверяем код"
        case (_, true?): return "Код подошёл"
        case (_, false?): return "Код не подошёл"
        default: return ""
        }
    }

    @ViewBuilder
    private func cell(_ i: Int, word: [Character], answer: Color, shape: RoundedRectangle) -> some View {
        let digits = Array(value)
        let typing = stage == .typing
        let active = typing && focused && i == digits.count && !bad
        let rim: Color = typing && bad ? Cd.danger : active ? Cd.accent : (reduceMotion && result != nil ? answer : .clear)
        ZStack {
            shape.fill(Cd.n3)
                .overlay(shape.strokeBorder(rim, lineWidth: 1.5))
                .opacity(merged ? 0 : 1)
            if typing {
                if i < digits.count {
                    Text(String(digits[i]))
                        .font(.onest(24, .semibold, relativeTo: .title))
                        .foregroundStyle(bad ? Cd.danger : Cd.ink)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                }
                if active { OtpCaret() }
            } else if i < locked, i < word.count {
                OtpLanded(char: word[i], color: answer, mono: !reduceMotion)
                    .opacity(stage == .part ? 0 : 1)
            } else {
                let ch: Character? = reduceMotion ? (i < digits.count ? digits[i] : nil) : (i < glyphs.count ? glyphs[i] : nil)
                Text(ch.map(String.init) ?? "")
                    .font(reduceMotion ? .onest(24, .semibold, relativeTo: .title) : .system(size: 22, weight: .medium, design: .monospaced))
                    .foregroundStyle(Cd.inkFaint)
            }
        }
        .frame(width: cellWidth, height: cellHeight)
        .animation(.easeOut(duration: 0.16), value: value)
        .animation(.easeOut(duration: 0.2), value: rim)
    }

    /// The letters run (full motion only) while the check goes and the cells stop.
    private func run() async {
        guard !reduceMotion, stage == .run || stage == .stop else { return }
        while !Task.isCancelled {
            glyphs = (0..<length).map { _ in OtpTiming.runChars.randomElement() ?? "#" }
            try? await Task.sleep(nanoseconds: UInt64(OtpTiming.tick * 1e9))
        }
    }

    private func sleep(_ s: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1e9))
    }

    @MainActor
    private func follow(_ p: OtpPhase) async {
        switch p {
        case .checking:
            started = Date()
            result = nil
            locked = 0
            glyphs = Array(value)
            stage = .run
            if !reduceMotion { withAnimation(.timingCurve(0.05, 0.7, 0.1, 1, duration: 0.3)) { merged = true } }
        case .ok, .bad:
            let ok = p == .ok
            if stage == .typing {
                stage = .run
                if !reduceMotion { merged = true }
            }
            if !reduceMotion { await sleep(OtpTiming.minRun - Date().timeIntervalSince(started)) }
            result = ok
            stage = .stop
            withAnimation(.easeInOut(duration: 0.3)) { tinted = true }
            if reduceMotion {
                locked = length
            } else {
                for i in 1...length {
                    await sleep(OtpTiming.stagger)
                    locked = i
                }
            }
            if ok {
                await sleep(OtpTiming.holdOk)
                onSettled(true)
            } else {
                await sleep(OtpTiming.holdBad)
                withAnimation(.easeInOut(duration: OtpTiming.part)) {
                    stage = .part
                    tinted = false
                    merged = false
                }
                await sleep(reduceMotion ? 0.12 : OtpTiming.part)
                stage = .typing
                result = nil
                locked = 0
                onSettled(false)
            }
        case .typing:
            if stage != .typing && stage != .part {
                stage = .typing
                result = nil
                locked = 0
                merged = false
                tinted = false
            }
        }
    }
}

/// A stopped letter lands from above in the answer's colour.
private struct OtpLanded: View {
    var char: Character
    var color: Color
    var mono: Bool
    @State private var landed = false

    var body: some View {
        Text(String(char))
            .font(mono ? .system(size: 22, weight: .semibold, design: .monospaced) : .onest(24, .semibold, relativeTo: .title))
            .foregroundStyle(color)
            .opacity(landed ? 1 : (mono ? 0.2 : 0))
            .offset(y: landed || !mono ? 0 : -10)
            .onAppear {
                withAnimation(mono ? .timingCurve(0.34, 1.56, 0.64, 1, duration: 0.2) : .easeOut(duration: 0.2)) { landed = true }
            }
    }
}

private struct OtpCaret: View {
    @State private var on = true

    var body: some View {
        Capsule()
            .fill(Cd.accent)
            .frame(width: 2, height: 24)
            .opacity(on ? 1 : 0)
            .onAppear { withAnimation(.easeInOut(duration: 0.53).repeatForever(autoreverses: true)) { on = false } }
    }
}
