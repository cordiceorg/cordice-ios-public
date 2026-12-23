import CordiceKit
import SwiftUI

// The player's UI (Android `ui/media/PlayerUi.kt`): the bar (under the chat header, in the dock's
// accessory, in a floating pill elsewhere), the seek line, and the mini circle of a video message
// whose bubble is off screen. Each reads `MediaPlayer.shared` itself, so the screens around them
// don't redraw on the position ticks.

/// «Голосовое сообщение · 14:03» (today) / «… · Вчера» / «… · 12 сентября» (Telegram: what and when).
private func playerLine(_ t: PlayerTrack) -> String {
    let what: String
    switch t.media.kind {
    case .round: what = "Видеосообщение"
    case .audio: what = t.media.filename.map { ($0 as NSString).deletingPathExtension } ?? "Аудио"
    default: what = "Голосовое сообщение"
    }
    let day = RuFormat.day(t.sentAt)
    return what + " · " + (day == "Сегодня" ? RuFormat.time(t.sentAt) : day)
}

/// The player bar (Telegram): ‹‹ play / pause ››, who and «Голосовое сообщение · 14:03», the speed
/// (voice / video messages), close, and a line to seek. A tap on the text opens the chat at that message.
struct PlayerBar: View {
    @Environment(AppModel.self) private var app
    var onOpen: (PlayerTrack) -> Void

    var body: some View {
        let p = MediaPlayer.shared
        if let t = p.track {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    PlayerSkipButton(forward: false, size: 34)
                    PlayerPlayButton(size: 38)
                    PlayerSkipButton(forward: true, size: 34)
                    PlayerTitle(track: t, onOpen: onOpen)
                        .padding(.leading, 6)
                    if t.isMessageAudio { PlayerSpeedChip() }
                    PlayerCloseButton(size: 40)
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)
                PlayerSeekLine(share: p.shareDone) { p.seek($0) }
                    .padding(.horizontal, 14)
            }
        }
    }
}

/// Who and «Голосовое сообщение · 14:03»; a tap opens the chat at the message.
private struct PlayerTitle: View {
    @Environment(AppModel.self) private var app
    let track: PlayerTrack
    var compact = false
    var onOpen: (PlayerTrack) -> Void

    var body: some View {
        Button {
            onOpen(track)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                emojiText(app.users.name(track.authorID), font: .onest(13.5, .semibold, relativeTo: .footnote), size: 13.5)
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                Text(playerLine(track))
                    .font(.onest(compact ? 11.5 : 12, relativeTo: .caption))
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Открыть сообщение")
    }
}

/// ‹‹ / ››: the previous / next voice or video message of the chat (‹‹ past 3 s: from the start).
/// Reads only the track, so the position ticks don't redraw it.
struct PlayerSkipButton: View {
    var forward: Bool
    var size: CGFloat = 34

    var body: some View {
        let p = MediaPlayer.shared
        let enabled = p.track.map { !forward || p.neighbour(of: $0, forward: true) != nil } ?? false
        Button {
            p.skip(forward: forward)
        } label: {
            Image(systemName: forward ? "forward.fill" : "backward.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(enabled ? Cd.accentInk : Cd.inkFaint.opacity(0.5))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(forward ? "Следующее" : "Предыдущее")
    }
}

/// Play / pause (a spinner while the file loads).
struct PlayerPlayButton: View {
    var size: CGFloat = 40

    var body: some View {
        let p = MediaPlayer.shared
        Button {
            if p.playing { p.pause() } else { p.resume() }
        } label: {
            ZStack {
                if p.loading {
                    ProgressView().controlSize(.small).tint(Cd.accentInk)
                } else {
                    Image(systemName: p.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Cd.accentInk)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(p.loading)
        .accessibilityLabel(p.playing ? "Пауза" : "Слушать")
    }
}

/// «1×» · «1,5×» · «2×» — cycles, remembered.
struct PlayerSpeedChip: View {
    var body: some View {
        let p = MediaPlayer.shared
        let s = p.prefs.speed
        Button {
            p.cycleSpeed()
        } label: {
            Text(PlayerPrefs.speedText(s))
                .font(.onest(13, .bold, relativeTo: .footnote))
                .monospacedDigit()
                .foregroundStyle(s != 1 ? Cd.accentInk : Cd.inkMuted)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Cd.n4, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Скорость \(PlayerPrefs.speedText(s))")
        .accessibilityHint("Нажмите — сменить скорость")
    }
}

struct PlayerCloseButton: View {
    var size: CGFloat = 40

    var body: some View {
        Button {
            MediaPlayer.shared.stop()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Cd.inkFaint)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Закрыть плеер")
    }
}

/// The progress line: tap or drag to seek (the knob grows while dragging).
struct PlayerSeekLine: View {
    var share: Double
    var onSeek: (Double) -> Void
    @State private var drag: Double?

    var body: some View {
        let shown = max(0, min(1, drag ?? share))
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(Cd.n4).frame(height: 3)
                Capsule().fill(Cd.accentInk).frame(width: w * shown, height: 3)
                Circle()
                    .fill(Cd.accentInk)
                    .frame(width: drag != nil ? 14 : 10, height: drag != nil ? 14 : 10)
                    .offset(x: w * shown - (drag != nil ? 7 : 5))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in drag = max(0, min(1, v.location.x / w)) }
                    .onEnded { v in
                        onSeek(max(0, min(1, v.location.x / w)))
                        drag = nil
                    }
            )
        }
        .frame(height: 18)
        .animation(Cd.Motion.base, value: drag != nil)
        .accessibilityElement()
        .accessibilityLabel("Перемотка")
        .accessibilityValue("\(Int(shown * 100))%")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: onSeek(min(1, share + 0.1))
            case .decrement: onSeek(max(0, share - 0.1))
            @unknown default: break
            }
        }
    }
}

/// The bar on screens where the dock can't hold it: a floating glass card at the top.
struct PlayerPill: View {
    var onOpen: (PlayerTrack) -> Void

    var body: some View {
        PlayerBar(onOpen: onOpen)
            .padding(.bottom, 2)
            .cdGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 10)
    }
}

/// The player in the tab bar's bottom accessory (where an ongoing call shows): one compact row with
/// a thin progress line; the inline (minimised tab bar) form drops the speed and the line.
struct PlayerAccessoryBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        let p = MediaPlayer.shared
        if let t = p.track {
            let inline = placement == .inline
            HStack(spacing: 0) {
                if !inline { PlayerSkipButton(forward: false, size: 30) }
                PlayerPlayButton(size: 36)
                if !inline { PlayerSkipButton(forward: true, size: 30) }
                PlayerTitle(track: t, compact: true) { app.openTrack($0) }
                    .padding(.leading, 4)
                if !inline && t.isMessageAudio { PlayerSpeedChip() }
                PlayerCloseButton(size: 36)
            }
            .padding(.leading, 6)
            .padding(.trailing, 4)
            .overlay(alignment: .bottom) {
                if !inline {
                    PlayerSeekLine(share: p.shareDone) { p.seek($0) }
                        .frame(height: 10)
                        .padding(.horizontal, 18)
                        .offset(y: 5)
                }
            }
        }
    }
}

/// A video message playing with sound whose bubble is not on screen (scrolled away, another screen):
/// a 128 pt circle over the app (Telegram). Drag it — it snaps to the nearest corner, fling it off the
/// side — it closes; tap — pause / play; hold — open the chat at the message; × — stop. The ring shows how far.
struct MiniRoundOverlay: View {
    @Environment(AppModel.self) private var app
    @State private var center: CGPoint?
    @State private var dragging: CGSize = .zero

    private let d: CGFloat = 128
    private let margin: CGFloat = 12

    var body: some View {
        let p = MediaPlayer.shared
        let show = p.track.map { $0.kind == .round && !p.visible.contains($0.key) && p.prefs.roundPip } ?? false
        GeometryReader { geo in
            if show, let t = p.track {
                let base = center ?? CGPoint(x: geo.size.width - d / 2 - margin, y: geo.safeAreaInsets.top + 150 + d / 2)
                circle(t)
                    .position(x: base.x + dragging.width, y: base.y + dragging.height)
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { v in dragging = v.translation }
                            .onEnded { v in
                                let x = base.x + v.translation.width
                                let y = base.y + v.translation.height
                                // Flung off the side: closed (Telegram).
                                let flungX = base.x + v.predictedEndTranslation.width
                                if flungX < -d / 4 || flungX > geo.size.width + d / 4 {
                                    let out = flungX < 0 ? -d : geo.size.width + d
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        center = CGPoint(x: out, y: y)
                                        dragging = .zero
                                    }
                                    p.stop()
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 300_000_000)
                                        center = nil
                                    }
                                    return
                                }
                                // The nearest corner (where the flick was heading).
                                let aimX = base.x + v.predictedEndTranslation.width * 0.5
                                let aimY = base.y + v.predictedEndTranslation.height * 0.5
                                let tx = aimX < geo.size.width / 2 ? d / 2 + margin : geo.size.width - d / 2 - margin
                                let top = geo.safeAreaInsets.top + 80 + d / 2
                                let bottom = max(top, geo.size.height - geo.safeAreaInsets.bottom - 110 - d / 2)
                                let ty = aimY < (top + bottom) / 2 ? top : bottom
                                center = CGPoint(x: x, y: y)
                                dragging = .zero
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                    center = CGPoint(x: tx, y: ty)
                                }
                            }
                    )
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .animation(Cd.Motion.bouncy, value: show)
    }

    private func circle(_ t: PlayerTrack) -> some View {
        let p = MediaPlayer.shared
        return ZStack {
            Circle().fill(Color.black)
            PlayerVideoView(owner: "mini")
                .clipShape(Circle())
            Circle().stroke(Color.white.opacity(0.25), lineWidth: 3).padding(1.5)
            Circle()
                .trim(from: 0, to: max(0.001, p.shareDone))
                .stroke(Cd.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(1.5)
            if !p.playing {
                Image(systemName: p.loading ? "hourglass" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.black.opacity(0.5), in: Circle())
            }
        }
        .frame(width: d, height: d)
        .contentShape(Circle())
        .onTapGesture {
            if p.playing { p.pause() } else { p.resume() }
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            app.openTrack(t)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                p.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Color.black.opacity(0.6), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .offset(x: 10, y: -10)
            .accessibilityLabel("Закрыть видеосообщение")
        }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .sensoryFeedback(.impact(weight: .light), trigger: p.playing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Видеосообщение, \(app.users.name(t.authorID))")
        .accessibilityHint("Нажмите — пауза, удерживайте — открыть сообщение")
    }
}

/// A ring (the outer band of a circle, `inner` = the hole's share of the radius): drags that start on
/// it seek a playing video message, drags inside still scroll the chat.
struct ChatRingBand: Shape {
    var inner: CGFloat = 0.58

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: rect)
        let r = min(rect.width, rect.height) / 2 * inner
        path.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        return path
    }
}

/// The share of a full turn (clockwise from the top) at `point` in a `side` × `side` square. Dragged
/// across twelve o'clock it stays at the end it came from (`prev`) instead of jumping round (Telegram).
func ringShare(at point: CGPoint, side: CGFloat, prev: Double? = nil) -> Double {
    let c = side / 2
    let degrees = atan2(Double(point.y - c), Double(point.x - c)) * 180 / .pi
    let share = ((degrees + 90).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
    guard let prev else { return share }
    if share - prev > 0.5 { return 0 }
    if prev - share > 0.5 { return 1 }
    return share
}
