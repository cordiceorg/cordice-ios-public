import CordiceKit
import SwiftUI

/// A server voice channel I'm in (Android `DockSheet`): who is here (green ring on whoever talks,
/// muted / deafened marks from the server), and Микрофон · Звук · Динамик · Выйти.
struct CallsRoomSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let a = app.calls.active {
            let room = CallsPeople.room(app, a)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Cd.success)
                            .frame(width: 40, height: 40)
                            .background(Cd.successSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(room.title)
                                .font(.cdTitle2)
                                .foregroundStyle(Cd.ink)
                                .lineLimit(1)
                            CallsStatusText(active: a, suffix: room.subtitle)
                                .font(.cdFootnote)
                                .foregroundStyle(Cd.inkFaint)
                                .lineLimit(1)
                        }
                        Spacer()
                        CallsLockButton(glass: false)
                        if let serverID = a.serverID {
                            Button {
                                dismiss()
                                app.openServer(serverID)
                            } label: {
                                Image(systemName: "number")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.circle)
                            .tint(Cd.inkMuted)
                            .accessibilityLabel("Открыть сервер")
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], alignment: .leading, spacing: 14) {
                        ForEach(app.calls.peers) { peer in
                            CallsRoomPerson(peer: peer, state: app.calls.voiceState(of: peer.userID, in: a.conversationID))
                        }
                    }

                    if app.calls.micDenied {
                        HStack(spacing: 10) {
                            Image(systemName: "mic.slash.fill").foregroundStyle(Cd.danger)
                            Text("Нет доступа к микрофону — тебя не слышат")
                                .font(.cdSubhead)
                                .foregroundStyle(Cd.ink)
                            Spacer(minLength: 0)
                            Button("Настройки") { CallsAudio.openSettings() }
                                .font(.cdSubhead.weight(.semibold))
                        }
                        .padding(12)
                        .background(Cd.dangerSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    HStack(alignment: .top) {
                        CallsRoomControl(
                            symbol: a.muted ? "mic.slash.fill" : "mic.fill", label: a.muted ? "Включить" : "Микрофон",
                            background: a.muted ? Cd.dangerSoft : Cd.n4, foreground: a.muted ? Cd.danger : Cd.ink
                        ) { app.calls.setMuted(!a.muted) }
                        Spacer()
                        CallsRoomControl(
                            symbol: a.deafened ? "speaker.slash.fill" : "headphones", label: a.deafened ? "Звук выкл." : "Звук",
                            background: a.deafened ? Cd.dangerSoft : Cd.n4, foreground: a.deafened ? Cd.danger : Cd.ink
                        ) { app.calls.setDeafened(!a.deafened) }
                        Spacer()
                        CallsRoomControl(
                            symbol: a.speaker ? "speaker.wave.2.fill" : "iphone", label: a.speaker ? "Динамик" : "Трубка",
                            background: Cd.n4, foreground: Cd.ink
                        ) { app.calls.setSpeaker(!a.speaker) }
                        Spacer()
                        CallsRoomControl(symbol: "phone.down.fill", label: "Выйти", background: Cd.danger, foreground: .white) {
                            app.calls.hangup()
                            dismiss()
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .padding(.horizontal, 18)
                .padding(.top, 22)
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct CallsRoomPerson: View {
    @Environment(AppModel.self) private var app
    var peer: CallsPeer
    var state: Cordice_V1_VoiceState?

    var body: some View {
        VStack(spacing: 6) {
            CallsPersonAvatar(userID: peer.userID, isMe: peer.isMe, size: 52, speaking: peer.speaking)
                .overlay(alignment: .bottomTrailing) {
                    if let mark {
                        Image(systemName: mark)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(Cd.danger, in: Circle())
                            .overlay(Circle().stroke(Cd.n2, lineWidth: 2))
                    }
                }
            Text(firstName)
                .font(.onest(12.5, .medium, relativeTo: .caption))
                .foregroundStyle(Cd.inkMuted)
                .lineLimit(1)
        }
        .frame(width: 72)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(firstName + (peer.speaking ? ", говорит" : ""))
    }

    private var firstName: String {
        let name = CallsPeople.name(app, userID: peer.userID, isMe: peer.isMe)
        return name.split(separator: " ").first.map(String.init) ?? name
    }

    private var mark: String? {
        guard let state else { return nil }
        if state.selfDeaf || state.serverDeaf { return "speaker.slash.fill" }
        if state.selfMute || state.serverMute { return "mic.slash.fill" }
        return nil
    }
}

private struct CallsRoomControl: View {
    var symbol: String
    var label: String
    var background: Color
    var foreground: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(foreground)
                    .frame(width: 56, height: 56)
                    .background(background, in: Circle())
                Text(label)
                    .font(.onest(11.5, .medium, relativeTo: .caption))
                    .foregroundStyle(Cd.inkMuted)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: symbol)
    }
}
