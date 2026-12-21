import AVFoundation
import SwiftUI

// The locked voice recording, Telegram-style (Android `LockedBar` / `LiveTrack` / `PausedTrack` /
// `TrimWave` in Composer.kt). Recording: the timer with live bars. Paused: play / stop the kept part,
// the whole recording's outline with two handles to cut the start and the end (at least a second
// stays), the kept length. Each part observes the recorder itself, so the 60 ms level ticks redraw
// only these small views, not the whole composer.

/// The pulsing dot, the timer and the live bars (recording, locked).
struct ChatVoiceLiveTrack: View {
    let recorder: ChatVoiceRecorder

    var body: some View {
        let ms = Int(recorder.elapsed * 1000)
        HStack(spacing: 10) {
            Image(systemName: "circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(Cd.danger)
                .symbolEffect(.pulse, options: .repeating)
            Text(String(format: "%d:%02d,%d", ms / 60000, ms / 1000 % 60, ms / 100 % 10))
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(Cd.ink)
                .monospacedDigit()
            HStack(spacing: 2) {
                let bars = recorder.recent.suffix(26)
                ForEach(bars.indices, id: \.self) { i in
                    Capsule()
                        .fill(Cd.accentInk)
                        .frame(width: 3, height: 4 + bars[i] * 22)
                }
            }
            // As many bars as fit: their natural width must not widen the composer.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
            .clipped()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Идёт запись голосового, \(ms / 60000) мин \(ms / 1000 % 60) с")
    }
}

/// The timer while holding the mic (with tenths) and the slide-to-cancel hint.
struct ChatVoiceHoldTrack: View {
    let recorder: ChatVoiceRecorder
    var dragX: CGFloat

    var body: some View {
        let ms = Int(recorder.elapsed * 1000)
        HStack(spacing: 10) {
            ZStack {
                if dragX < -8 {
                    // Telegram: sliding left, the dot turns into the bin that fills towards the mark
                    // (120 pt, the composer's cancel distance), where the recording is thrown away.
                    let p = min(1, -dragX / 120)
                    Image(systemName: p > 0.85 ? "trash.fill" : "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Cd.danger)
                        .contentTransition(.symbolEffect(.replace))
                        .scaleEffect(0.8 + 0.4 * p)
                } else {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Cd.danger)
                        .symbolEffect(.pulse, options: .repeating)
                }
            }
            .frame(width: 20)
            Text(String(format: "%d:%02d,%d", ms / 60000, ms / 1000 % 60, ms / 100 % 10))
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(Cd.ink)
                .monospacedDigit()
            // Telegram: the hint slides with the finger; past the mark it turns red.
            Text("‹ Влево — отмена")
                .font(.onest(13.5, .semibold, relativeTo: .footnote))
                .foregroundStyle(dragX < -70 ? Cd.danger : Cd.inkFaint)
                .lineLimit(1)
                .fixedSize()
                .offset(x: max(-60, min(0, dragX) * 0.5))
                .opacity(1 + Double(max(-110, min(0, dragX))) / 160)
                .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Идёт запись голосового")
    }
}

/// The halo behind the big record button that breathes with the voice (Telegram).
struct ChatVoiceLevelHalo: View {
    let recorder: ChatVoiceRecorder

    var body: some View {
        ChatRecordHalo(level: recorder.level)
    }
}

/// The same halo while holding the camera button (the round recorder's microphone).
struct ChatRoundLevelHalo: View {
    let recorder: ChatRoundRecorder

    var body: some View {
        ChatRecordHalo(level: recorder.level)
    }
}

/// Two soft accent rings: the inner one follows the level quickly, the outer one lags behind.
struct ChatRecordHalo: View {
    var level: Double

    var body: some View {
        ZStack {
            Circle()
                .fill(Cd.accent.opacity(0.16))
                .scaleEffect(1.1 + level * 0.9)
                .animation(.easeOut(duration: 0.35), value: level)
            Circle()
                .fill(Cd.accent.opacity(0.28))
                .scaleEffect(1 + level * 0.55)
                .animation(.easeOut(duration: 0.1), value: level)
        }
        .allowsHitTesting(false)
    }
}

/// Paused: listen to the kept part and move the handles. Playback stops at the end handle.
struct ChatVoicePausedTrack: View {
    let preview: ChatVoiceRecorder.Preview
    @Binding var cut: ClosedRange<Double>
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var playhead: Double?
    @State private var ticker: Task<Void, Never>?

    var body: some View {
        let kept = Int((cut.upperBound - cut.lowerBound) * Double(preview.durationMs))
        HStack(spacing: 8) {
            Button {
                playing ? stop() : play()
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Cd.accent, in: Circle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Остановить" : "Прослушать")
            ChatVoiceTrimWave(
                levels: preview.levels, cut: $cut, playhead: playhead, durationMs: preview.durationMs,
                onDrag: { stop() },
                onScrub: { at in scrub(to: at) }
            )
            .frame(height: 34)
            Text(String(format: "%d:%02d", kept / 60000, kept / 1000 % 60))
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(Cd.ink)
                .monospacedDigit()
        }
        .onChange(of: preview) { _, _ in
            stop()
            player = nil
            playhead = nil
        }
        // A handle moved past the playhead: it starts from the kept part again.
        .onChange(of: cut) { _, r in
            if let h = playhead, !r.contains(h) { playhead = nil }
        }
        .onDisappear { stop() }
    }

    private func play() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? session.setActive(true)
        if player == nil { player = try? AVAudioPlayer(contentsOf: preview.url) }
        guard let player, player.duration > 0 else { return }
        let total = Double(preview.durationMs) / 1000
        let from = cut.lowerBound * total
        let to = cut.upperBound * total
        let at = playhead.map { $0 * total }.flatMap { ($0 >= from && $0 < to - 0.1) ? $0 : nil } ?? from
        player.currentTime = at
        guard player.play() else { return }
        playing = true
        playhead = at / max(total, 0.001)
        ticker?.cancel()
        ticker = Task { @MainActor in
            while !Task.isCancelled, playing {
                let now = player.currentTime
                playhead = now / max(total, 0.001)
                if now >= to || !player.isPlaying {
                    stop()
                    playhead = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }
    }

    /// The finger moved the playhead (between the handles); playing — it plays on from there.
    private func scrub(to share: Double) {
        let at = max(cut.lowerBound, min(cut.upperBound, share))
        playhead = at
        if playing, let player {
            player.currentTime = at * Double(preview.durationMs) / 1000
        }
    }

    private func stop() {
        ticker?.cancel()
        ticker = nil
        player?.pause()
        playing = false
    }
}

/// The recording's outline; outside the kept part it is dim. Two handles (a drag that starts near
/// one moves it; at least one second stays between them); a drag anywhere else moves the playhead
/// (Telegram), what is before it is drawn in full colour.
struct ChatVoiceTrimWave: View {
    var levels: [Double]
    @Binding var cut: ClosedRange<Double>
    var playhead: Double?
    var durationMs: Int
    var onDrag: () -> Void
    var onScrub: (Double) -> Void = { _ in }
    /// What the current drag moves (chosen where it starts).
    @State private var target: DragTarget?

    private enum DragTarget {
        case low, high, playhead
    }

    var body: some View {
        let minShare = min(1, 1000 / Double(max(durationMs, 1)))
        let peak = max(0.05, levels.max() ?? 1)
        GeometryReader { geo in
            Canvas { ctx, size in
                let n = max(1, Int(size.width / 4))
                let w: CGFloat = 2.5
                for i in 0..<n {
                    let share = (Double(i) + 0.5) / Double(n)
                    var v = 0.1
                    if !levels.isEmpty {
                        let a = min(levels.count - 1, i * levels.count / n)
                        let b = max(a + 1, min(levels.count, (i + 1) * levels.count / n))
                        v = (levels[a..<b].max() ?? 0) / peak
                    }
                    let h = min(size.height, size.height * 0.15 + size.height * 0.7 * v)
                    let x = CGFloat(share) * size.width
                    let inside = cut.contains(share)
                    let played = playhead.map { share <= $0 } ?? false
                    let color: Color = !inside ? Cd.inkFaint.opacity(0.35)
                        : ((played || playhead == nil) ? Cd.accentInk : Cd.accentInk.opacity(0.55))
                    let rect = CGRect(x: x - w / 2, y: (size.height - h) / 2, width: w, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(color))
                }
                if let playhead, playhead > cut.lowerBound + 0.002, playhead < cut.upperBound - 0.002 {
                    let x = CGFloat(playhead) * size.width
                    let rect = CGRect(x: x - 1, y: size.height * 0.1, width: 2, height: size.height * 0.8)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Cd.accent))
                }
                for edge in [cut.lowerBound, cut.upperBound] {
                    let x = CGFloat(edge) * size.width
                    let rect = CGRect(x: x - 2, y: 0, width: 4, height: size.height)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Cd.ink))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = max(1, geo.size.width)
                        let x = max(0, min(1, Double(value.location.x / width)))
                        let r = cut
                        if target == nil {
                            // 22 pt around a handle grabs it; elsewhere — the playhead.
                            let start = Double(value.startLocation.x / width)
                            let grab = 22 / Double(width)
                            let toLow = abs(start - r.lowerBound)
                            let toHigh = abs(start - r.upperBound)
                            if min(toLow, toHigh) <= grab {
                                target = toLow <= toHigh ? .low : .high
                            } else {
                                target = .playhead
                            }
                        }
                        switch target ?? .playhead {
                        case .low:
                            onDrag()
                            cut = max(0, min(x, r.upperBound - minShare))...r.upperBound
                        case .high:
                            onDrag()
                            cut = r.lowerBound...min(1, max(x, r.lowerBound + minShare))
                        case .playhead:
                            onScrub(x)
                        }
                    }
                    .onEnded { _ in target = nil }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Обрезка записи")
        .accessibilityValue("с \(Int(cut.lowerBound * 100))% по \(Int(cut.upperBound * 100))%")
    }
}
