import CordiceKit
import SwiftUI

// Shared pieces of the call screens (board «MF-Calls»): the night-violet backdrop, the glass
// control buttons, the pulsing avatar, people's avatars with the speaking ring, and the
// active-call accessory above the tab bar.

/// The call backdrop (Android `CallBg`).
struct CallsBackdrop: View {
    var body: some View {
        LinearGradient(
            colors: [Color(hex: 0x3B3672), Color(hex: 0x221F4A), Color(hex: 0x141327)],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

/// A round glass control with its label underneath. `on` = a white disc (e.g. muted),
/// `danger` = the red hang-up.
struct CallsControlButton: View {
    var symbol: String
    var label: String
    var on = false
    var danger = false
    var success = false
    var size: CGFloat = 62
    var action: () -> Void

    var body: some View {
        VStack(spacing: 7) {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(on && !danger && !success ? Color(hex: 0x1B1A36) : .white)
                    .frame(width: size, height: size)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .cdGlass(Circle(), tint: tint, interactive: true)
            .accessibilityLabel(label)
            Text(label)
                .font(.onest(12, .medium, relativeTo: .caption))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .fixedSize()
                .accessibilityHidden(true)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: on)
    }

    private var tint: Color? {
        if danger { return Cd.danger }
        if success { return Cd.success }
        if on { return .white }
        return nil
    }
}

/// An avatar with soft rings expanding outwards while it rings / connects.
struct CallsPulsing<Content: View>: View {
    var active: Bool
    var diameter: CGFloat = 124
    @ViewBuilder var content: Content
    @State var phase = false

    var body: some View {
        ZStack {
            if active {
                ForEach(0..<2, id: \.self) { i in
                    Circle()
                        .stroke(.white, lineWidth: 2)
                        .frame(width: diameter + 26, height: diameter + 26)
                        .scaleEffect(phase ? 1.35 : 0.85)
                        .opacity(phase ? 0 : 0.45)
                        .animation(
                            .easeOut(duration: 1.8).repeatForever(autoreverses: false).delay(Double(i) * 0.9),
                            value: phase
                        )
                }
            }
            content
        }
        .onAppear { phase = true }
    }
}

/// A person in the call: their avatar (or mine) with the green ring while they talk.
struct CallsPersonAvatar: View {
    @Environment(AppModel.self) private var app
    var userID: Int64
    var isMe = false
    var size: CGFloat
    var speaking = false

    var body: some View {
        let info = CallsPeople.info(app, userID: userID, isMe: isMe)
        Group {
            if let info {
                Avatar(user: info, size: size)
            } else {
                Avatar(initials: "…", tone: AvatarTone(paletteIndex: 7), size: size)
            }
        }
        .padding(3)
        .overlay(Circle().stroke(speaking ? Cd.success : .clear, lineWidth: 3))
        .animation(Cd.Motion.base, value: speaking)
    }
}

/// Names and avatars of call participants.
enum CallsPeople {
    @MainActor
    static func info(_ app: AppModel, userID: Int64, isMe: Bool) -> UserInfo? {
        if isMe || userID == app.connection.myUserID, let me = app.meUser { return UserInfo(me) }
        return app.users.user(userID)
    }

    @MainActor
    static func name(_ app: AppModel, userID: Int64, isMe: Bool) -> String {
        if isMe || userID == app.connection.myUserID { return "Ты" }
        return app.users.user(userID)?.name ?? "Участник"
    }

    /// «12:48», «1:02:03».
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The room's title and subtitle: the person / group, or «channel» + server.
    @MainActor
    static func room(_ app: AppModel, _ a: CallsActive) -> (title: String, subtitle: String?) {
        if let serverID = a.serverID {
            let channel = app.servers.channel(a.conversationID)?.channel.name ?? a.title
            return (channel, app.servers.server(serverID)?.name)
        }
        if let chat = app.chats.chat(a.conversationID) {
            return (chat.title, chat.kind == .dm ? nil : "\(chat.memberCount) \(RuFormat.plural(chat.memberCount, "участник", "участника", "участников"))")
        }
        return (a.title, nil)
    }

    /// Who to show small: the one talking, else the first other person, else me.
    @MainActor
    static func talker(_ app: AppModel) -> CallsPeer? {
        let peers = app.calls.peers
        return peers.first { $0.speaking && !$0.isMe } ?? peers.first { !$0.isMe } ?? peers.first
    }
}

/// Status line of the room: «подключаемся…», «переподключаемся…», «вызываем…» or the running timer.
struct CallsStatusText: View {
    var active: CallsActive
    var suffix: String?

    var body: some View {
        if active.connecting {
            Text("подключаемся…")
        } else if active.reconnecting {
            Text("переподключаемся…")
        } else if active.ringing {
            Text("вызываем…")
        } else if let suffix {
            Text("\(Text(active.since, style: .timer)) · \(suffix)").monospacedDigit()
        } else {
            Text(active.since, style: .timer).monospacedDigit()
        }
    }
}

/// The ongoing call above the tab bar (iOS 26 `tabViewBottomAccessory`, glass from the system):
/// who talks, the timer, mute and hang up. A tap opens the full call or the voice room sheet.
struct ActiveCallAccessory: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let a = app.calls.active {
            let room = CallsPeople.room(app, a)
            HStack(spacing: 10) {
                if let talker = CallsPeople.talker(app) {
                    CallsPersonAvatar(userID: talker.userID, isMe: talker.isMe, size: 26, speaking: talker.speaking && !talker.isMe)
                } else {
                    Image(systemName: "phone.fill").foregroundStyle(Cd.success)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(room.title)
                        .font(.onest(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    CallsStatusText(active: a, suffix: room.subtitle)
                        .font(.onest(11.5, .medium, relativeTo: .caption))
                        .foregroundStyle(Cd.success)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    app.calls.setMuted(!a.muted)
                } label: {
                    Image(systemName: a.muted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(a.muted ? Cd.danger : Cd.ink)
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(a.muted ? "Включить микрофон" : "Выключить микрофон")
                Button {
                    app.calls.hangup()
                } label: {
                    Image(systemName: "phone.down.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Cd.danger, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(a.isVoiceChannel ? "Выйти" : "Завершить")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .contentShape(Rectangle())
            .onTapGesture { app.calls.openActive() }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Открыть звонок")
        }
    }
}

// MARK: End-to-end encryption

/// The lock in the call screens: closed once the call has an epoch key, the spinner-ish open
/// lock while keys are exchanged. Opens `CallsKeySheet` (the 4 emoji to compare).
struct CallsLockButton: View {
    @Environment(AppModel.self) private var app
    /// Glass on the dark call backdrop; a plain bordered circle in the voice room sheet.
    var glass = true
    @State private var showKeys = false

    var body: some View {
        let ready = app.calls.keys.epoch != nil
        Button {
            showKeys = true
        } label: {
            Image(systemName: ready ? "lock.fill" : "lock.open")
                .font(.system(size: glass ? 17 : 16, weight: .semibold))
                .foregroundStyle(glass ? .white : (ready ? Cd.success : Cd.inkMuted))
                .frame(width: glass ? 44 : 36, height: glass ? 44 : 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(CallsLockChrome(glass: glass))
        .accessibilityLabel(ready ? "Звонок зашифрован" : "Обмен ключами")
        .sheet(isPresented: $showKeys) {
            CallsKeySheet()
                .presentationDetents([.medium])
        }
    }
}

private struct CallsLockChrome: ViewModifier {
    var glass: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if glass {
            content.cdGlass(Circle(), interactive: true)
        } else {
            content.background(Cd.n4, in: Circle())
        }
    }
}

/// «Сквозное шифрование»: the emoji of the current epoch, to compare with the others by voice.
struct CallsKeySheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let keys = app.calls.keys
        VStack(spacing: 18) {
            Image(systemName: keys.epoch == nil ? "lock.open" : "lock.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(keys.epoch == nil ? Cd.inkMuted : Cd.success)
                .frame(width: 48, height: 48)
                .background(keys.epoch == nil ? Cd.n4 : Cd.successSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("Сквозное шифрование")
                .font(.cdTitle2)
                .foregroundStyle(Cd.ink)
            if let epoch = keys.epoch, keys.emoji.count == 4 {
                HStack(spacing: 14) {
                    ForEach(Array(keys.emoji.enumerated()), id: \.offset) { _, e in
                        Text(e).font(.system(size: 44))
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(keys.emoji.joined(separator: " "))
                Text("Эпоха \(epoch)")
                    .font(.cdFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Cd.inkFaint)
                Text("Сравните эмодзи с собеседниками: если совпадают — звонок зашифрован сквозным шифрованием и никто посередине его не слушает.")
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Обмен ключами…")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                }
                .padding(.vertical, 12)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
    }
}
