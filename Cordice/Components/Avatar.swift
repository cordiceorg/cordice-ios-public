import CordiceKit
import SwiftUI

/// A photo when there is one, otherwise initials on the person's colour. Circles for people,
/// rounded squares for places (servers, channels) — the design's «32 %» corner.
struct Avatar: View {
    var initials: String
    var tone: AvatarTone
    var size: CGFloat = 52
    var square = false
    var url: URL? = nil
    /// Presence dot at the bottom-right (nil = none).
    var presence: Cordice_V1_PresenceStatus? = nil
    /// «Избранное»: a bookmark instead of initials.
    var saved = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: square ? size * 0.32 : size / 2, style: .continuous)
        ZStack {
            shape.fill(Cd.color(tone))
            if saved {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                Text(initials)
                    .font(.onest(size * (initials.count > 1 ? 0.36 : 0.42), .semibold))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                if let url {
                    AsyncImage(url: url, transaction: Transaction(animation: Cd.Motion.base)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            if let presence, let color = Self.dot(presence) {
                Circle()
                    .fill(color)
                    .frame(width: size * 0.28, height: size * 0.28)
                    .overlay(Circle().stroke(Cd.n1, lineWidth: max(2, size * 0.05)))
                    .offset(x: size * 0.02, y: size * 0.02)
            }
        }
        .accessibilityHidden(true)
    }

    static func dot(_ s: Cordice_V1_PresenceStatus) -> Color? {
        switch s {
        case .online: return Cd.online
        case .idle: return Cd.idle
        case .dnd: return Cd.dnd
        default: return nil
        }
    }
}

extension Avatar {
    init(user: UserInfo, size: CGFloat = 52, presence: Cordice_V1_PresenceStatus? = nil) {
        self.init(initials: user.initials, tone: user.tone, size: size, url: user.avatarURL, presence: presence)
    }

    init(chat: ChatSummary, size: CGFloat = 52, presence: Cordice_V1_PresenceStatus? = nil) {
        self.init(
            initials: chat.initials, tone: chat.tone, size: size, square: chat.kind == .broadcast,
            url: chat.avatarURL, presence: chat.kind == .dm ? presence : nil, saved: chat.isSaved
        )
    }
}

/// Unread counter: accent; `pulse` for mentions; grey when muted. «999+» above.
struct UnreadBadge: View {
    var count: Int
    var mention = false
    var muted = false

    var body: some View {
        if count > 0 || mention {
            Text(mention && count == 0 ? "@" : (count > 999 ? "999+" : "\(count)"))
                .font(.onest(12.5, .bold, relativeTo: .caption))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(minWidth: 20, minHeight: 20)
                .background(muted ? Cd.ink4 : (mention ? Cd.pulse : Cd.accent), in: Capsule())
                .contentTransition(.numericText())
                .accessibilityLabel("Непрочитанных: \(count)")
        }
    }
}

/// «Подключение…» under a title while the link is not ready.
struct ConnectionStatusText: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let text = Self.text(for: app.connectionState) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(text)
            }
            .font(.cdFootnote)
            .foregroundStyle(Cd.inkMuted)
        }
    }

    static func text(for state: ConnectionState) -> String? {
        switch state {
        case .ready: return nil
        case .reconnecting: return "Нет связи — переподключаемся…"
        case .idle, .connecting, .initializing: return "Подключение…"
        case .closed: return "Нет связи"
        }
    }
}

/// The die mascot (`mascot_*` in Assets): calm, cheer, cool, crystal, d20, d20_calm, dizzy, dots,
/// happy, love, point, proud, pyramid, sleep, think, wave.
///
/// Off for now (`Mascot.enabled = false`): every place that drew
/// the die draws a neutral SF Symbol in a soft accent circle instead, in the same frame, so the
/// layouts stay as they were. Flip the flag back to bring the die back everywhere.
struct Mascot: View {
    static let enabled = false

    var name: String
    var size: CGFloat = 120

    var body: some View {
        if Self.enabled {
            Image("mascot_\(name)")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            let d = min(size, 120) * 0.72
            Image(systemName: Self.symbol(name))
                .font(.system(size: d * 0.42, weight: .regular))
                .foregroundStyle(Cd.accentInk)
                .frame(width: d, height: d)
                .background(Cd.accentSoft, in: Circle())
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    /// The neutral icon standing in for a pose.
    static func symbol(_ name: String) -> String {
        switch name {
        case "wave": return "hand.wave"
        case "think": return "magnifyingglass"
        case "calm", "sleep", "d20_calm": return "tray"
        case "happy", "proud", "cheer": return "checkmark.seal"
        case "dizzy": return "exclamationmark.triangle"
        case "point": return "sparkles"
        case "cool": return "lock.shield"
        case "d20": return "server.rack"
        case "pyramid": return "waveform"
        case "crystal": return "person.2"
        case "love": return "heart"
        default: return "circle.dashed"
        }
    }
}

/// Empty / error states: the mascot, a title, a line and an optional action.
struct EmptyStateView: View {
    var symbol: String = "tray"
    var mascot: String? = nil
    var title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            if let mascot, Mascot.enabled {
                Mascot(name: mascot, size: 132)
            } else {
                Image(systemName: mascot.map(Mascot.symbol) ?? symbol)
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(Cd.accentInk)
                    .padding(18)
                    .background(Cd.accentSoft, in: Circle())
            }
            Text(title)
                .font(.cdTitle3)
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.cdHeadline)
                    .buttonStyle(.glassProminent)
                    .tint(Cd.accent)
                    .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A section header in Cordice lists («ЗАКРЕПЛЁННЫЕ», «ДРУЗЬЯ · 12»).
struct SectionLabel: View {
    var text: String

    var body: some View {
        Text(text.uppercased())
            .font(.cdCaption2)
            .tracking(0.6)
            .foregroundStyle(Cd.inkFaint)
    }
}
