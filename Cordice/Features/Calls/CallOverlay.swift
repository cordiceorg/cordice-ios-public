import CordiceKit
import SwiftUI

/// The root call layer (RootView puts it over the tabs): someone calling me, the call on the whole
/// screen, «Звонок завершён»; the voice room sheet; call errors as toasts. Nothing when idle.
struct CallOverlay: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let calls = app.calls
        ZStack {
            if let incoming = calls.incoming {
                CallsIncomingScreen(call: incoming)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let a = calls.active, calls.isFullScreen, !a.isVoiceChannel {
                CallsFullScreen(active: a)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if calls.active == nil, let ended = calls.ended {
                CallsEndedScreen(ended: ended)
                    .transition(.opacity)
            } else {
                Color.clear
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(Cd.Motion.panel, value: calls.incoming?.id)
        .animation(Cd.Motion.panel, value: calls.isFullScreen)
        .animation(Cd.Motion.panel, value: calls.ended?.id)
        .sheet(isPresented: Binding(
            get: { app.calls.showRoomSheet && app.calls.active?.isVoiceChannel == true },
            set: { app.calls.showRoomSheet = $0 }
        )) {
            CallsRoomSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: calls.errorText) { _, text in
            guard let text else { return }
            app.showToast(text, error: true)
            app.calls.errorText = nil
        }
        // The camera did not turn on because it is not allowed: the way to the Settings.
        .alert("Нет доступа к камере", isPresented: Binding(
            get: { app.calls.cameraDenied },
            set: { app.calls.cameraDenied = $0 }
        )) {
            Button("Настройки") { CallsAudio.openSettings() }
            Button("Не сейчас", role: .cancel) {}
        } message: {
            Text("Разрешите Cordice камеру в Настройках, чтобы вас видели в звонке.")
        }
        .task {
            // CallKit and the call screens need titles of conversations the call store doesn't hold.
            app.calls.describe = { [weak app] id in
                guard let app else { return nil }
                if let chat = app.chats.chat(id) {
                    return CallsChatInfo(title: chat.title, isDirect: chat.kind == .dm, peerUserID: chat.kind == .dm ? chat.peer?.id : nil,
                                         personal: chat.kind == .dm || chat.kind == .secret)
                }
                if let ref = app.servers.channel(id) {
                    return CallsChatInfo(title: ref.channel.name, isDirect: false, peerUserID: nil)
                }
                return nil
            }
        }
    }
}

// MARK: Incoming

/// Someone calls me — over everything: Принять / Отклонить / Ответить текстом.
private struct CallsIncomingScreen: View {
    @Environment(AppModel.self) private var app
    let call: Cordice_V1_Call

    var body: some View {
        let chat = app.chats.chat(call.conversationID)
        let group = chat.map { $0.kind != .dm } ?? false
        let caller = app.users.user(call.callerID)
        let callerName = caller?.name ?? "Звонок"
        ZStack {
            CallsBackdrop()
            VStack(spacing: 0) {
                Spacer(minLength: 40)
                CallsPulsing(active: true) {
                    if group, let chat {
                        Avatar(chat: chat, size: 124)
                    } else if let caller {
                        Avatar(user: caller, size: 124)
                    } else {
                        Avatar(initials: "…", tone: AvatarTone(paletteIndex: 7), size: 124)
                    }
                }
                Text(group ? (chat?.title ?? callerName) : callerName)
                    .font(.onest(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.top, 22)
                    .padding(.horizontal, 24)
                Text(group ? "\(callerName) зовёт в звонок" : (call.video ? "Cordice · видеозвонок" : "Cordice · аудиозвонок"))
                    .font(.cdCallout)
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.top, 6)
                Spacer()
                Button {
                    if let id = app.calls.declineWithText() { app.openChat(id) }
                } label: {
                    Label("Ответить текстом", systemImage: "bubble.left.fill")
                        .font(.onest(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.plain)
                .cdGlassCapsule(interactive: true)
                .padding(.bottom, 34)
                HStack {
                    CallsControlButton(symbol: "phone.down.fill", label: "Отклонить", danger: true, size: 72) {
                        app.calls.decline()
                    }
                    Spacer()
                    CallsAcceptButton(video: call.video) { app.calls.accept() }
                }
                .padding(.horizontal, 44)
                .padding(.bottom, 36)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// The green «Принять» that wiggles.
private struct CallsAcceptButton: View {
    var video: Bool
    var action: () -> Void

    var body: some View {
        VStack(spacing: 7) {
            Button(action: action) {
                Image(systemName: video ? "video.fill" : "phone.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolEffect(.wiggle, options: .repeating)
                    .frame(width: 72, height: 72)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .cdGlass(Circle(), tint: Cd.success, interactive: true)
            .accessibilityLabel("Принять")
            Text("Принять")
                .font(.onest(12, .medium, relativeTo: .caption))
                .foregroundStyle(.white.opacity(0.9))
                .accessibilityHidden(true)
        }
    }
}

// MARK: The call

/// The call on the whole screen: the person (pulsing while it rings) or the group grid, video
/// tiles, and the glass control bar. «Свернуть» shrinks it to the accessory above the tab bar.
private struct CallsFullScreen: View {
    @Environment(AppModel.self) private var app
    let active: CallsActive
    @State var selfOffset: CGSize = .zero
    @GestureState var selfDrag: CGSize = .zero

    var body: some View {
        let peers = app.calls.peers
        let others = peers.filter { !$0.isMe }
        let peerID = active.peerUserID ?? others.first?.userID
        let remoteVideo = active.isDirect ? others.first(where: { $0.hasVideo }) : nil
        let me = peers.first { $0.isMe }
        ZStack {
            CallsBackdrop()
            if let remoteVideo {
                CallsVideoView(media: app.calls.media, userID: remoteVideo.userID, isMe: false)
                    .ignoresSafeArea()
            }
            VStack(spacing: 0) {
                topBar(peerCount: peers.count)
                if active.isDirect {
                    if remoteVideo == nil {
                        Spacer(minLength: 20)
                        directPerson(peerID: peerID, speaking: others.first?.speaking ?? false)
                        Spacer()
                    } else {
                        Spacer()
                    }
                } else {
                    CallsGrid(peers: peers)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
                if app.calls.micDenied {
                    CallsMicDenied(peerName: active.isDirect ? peerID.map { CallsPeople.name(app, userID: $0, isMe: false) } : nil)
                }
                controls
            }
            if active.isDirect, active.camera, me?.hasVideo == true {
                selfPreview
            }
        }
        .environment(\.colorScheme, .dark)
        .gesture(
            DragGesture(minimumDistance: 30).onEnded { v in
                if v.translation.height > 120 && abs(v.translation.width) < 80 { app.calls.isFullScreen = false }
            }
        )
    }

    private func topBar(peerCount: Int) -> some View {
        HStack {
            GlassIconButton(symbol: "chevron.down", label: "Свернуть", foreground: .white) {
                app.calls.isFullScreen = false
            }
            Spacer()
            if !active.isDirect {
                let room = CallsPeople.room(app, active)
                VStack(spacing: 2) {
                    Text(room.title)
                        .font(.onest(15, .bold, relativeTo: .headline))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Group {
                        if active.connecting || active.ringing || active.reconnecting {
                            CallsStatusText(active: active, suffix: nil)
                        } else {
                            Text("\(peerCount) \(RuFormat.plural(peerCount, "участник", "участника", "участников")) · \(Text(active.since, style: .timer))")
                        }
                    }
                    .font(.cdCaption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.7))
                }
            }
            Spacer()
            CallsLockButton()
            CallsRoutePicker()
                .frame(width: 44, height: 44)
                .cdGlass(Circle())
                .accessibilityLabel("Куда звук")
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private func directPerson(peerID: Int64?, speaking: Bool) -> some View {
        let room = CallsPeople.room(app, active)
        let name = peerID.flatMap { app.users.user($0)?.name } ?? room.title
        return VStack(spacing: 0) {
            CallsPulsing(active: active.ringing || active.connecting) {
                if let peerID {
                    CallsPersonAvatar(userID: peerID, size: 124, speaking: speaking)
                } else if let chat = app.chats.chat(active.conversationID) {
                    Avatar(chat: chat, size: 124)
                }
            }
            Text(name)
                .font(.onest(28, .bold, relativeTo: .largeTitle))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.top, 18)
                .padding(.horizontal, 24)
            Group {
                if active.connecting {
                    Text("Подключаемся…")
                } else if active.reconnecting {
                    Text("Переподключаемся…")
                } else if active.ringing {
                    Text("Вызов…")
                } else {
                    Text(active.since, style: .timer).monospacedDigit()
                }
            }
            .font(.onest(16, .regular, relativeTo: .callout))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.top, 6)
        }
    }

    private var controls: some View {
        VStack(spacing: 26) {
            GlassEffectContainer(spacing: 18) {
                HStack(spacing: 18) {
                    CallsControlButton(symbol: active.speaker ? "speaker.wave.2.fill" : "speaker.fill", label: "Динамик", on: active.speaker) {
                        app.calls.setSpeaker(!active.speaker)
                    }
                    if active.canVideo {
                        CallsControlButton(symbol: active.camera ? "video.fill" : "video.slash.fill", label: "Видео", on: active.camera) {
                            app.calls.setCamera(!active.camera)
                        }
                    }
                    CallsControlButton(symbol: active.muted ? "mic.slash.fill" : "mic.fill", label: "Микрофон", on: active.muted) {
                        app.calls.setMuted(!active.muted)
                    }
                    if active.camera {
                        CallsControlButton(symbol: "arrow.triangle.2.circlepath.camera.fill", label: "Камера") {
                            app.calls.flipCamera()
                        }
                    }
                }
            }
            CallsControlButton(symbol: "phone.down.fill", label: active.ringing ? "Отмена" : "Завершить", danger: true, size: 70) {
                app.calls.hangup()
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 24)
    }

    /// Me in the corner — drag it anywhere.
    private var selfPreview: some View {
        GeometryReader { geo in
            CallsVideoView(media: app.calls.media, userID: app.connection.myUserID ?? 0, isMe: true)
                .frame(width: 108, height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.25), lineWidth: 1))
                .shadow(radius: 12)
                .offset(x: selfOffset.width + selfDrag.width, y: selfOffset.height + selfDrag.height)
                .position(x: geo.size.width - 70, y: 150)
                .gesture(
                    DragGesture()
                        .updating($selfDrag) { v, state, _ in state = v.translation }
                        .onEnded { v in
                            selfOffset.width += v.translation.width
                            selfOffset.height += v.translation.height
                        }
                )
                .accessibilityLabel("Ваша камера")
        }
    }
}

/// Group call: tiles of everyone, the talker outlined in green.
private struct CallsGrid: View {
    var peers: [CallsPeer]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(peers) { peer in
                    CallsTile(peer: peer)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct CallsTile: View {
    @Environment(AppModel.self) private var app
    var peer: CallsPeer

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.white.opacity(0.08))
            if peer.hasVideo {
                CallsVideoView(media: app.calls.media, userID: peer.userID, isMe: peer.isMe)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                CallsPersonAvatar(userID: peer.userID, isMe: peer.isMe, size: 76)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(CallsPeople.name(app, userID: peer.userID, isMe: peer.isMe))
                .font(.onest(12.5, .semibold, relativeTo: .caption))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(8)
        }
        .aspectRatio(0.86, contentMode: .fit)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(peer.speaking ? Cd.success : .clear, lineWidth: 2)
        )
        .animation(Cd.Motion.base, value: peer.speaking)
    }
}

/// «Нет доступа к микрофону» with the way to the settings.
private struct CallsMicDenied: View {
    var peerName: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color(hex: 0xFF8A87))
            Text("Нет доступа к микрофону")
                .font(.onest(17, .bold, relativeTo: .headline))
                .foregroundStyle(.white)
            Text(peerName.map { "\($0.split(separator: " ").first.map(String.init) ?? $0) вас не слышит. Разрешите Cordice доступ к микрофону в настройках телефона." }
                 ?? "Вас не слышат. Разрешите Cordice доступ к микрофону в настройках телефона.")
                .font(.cdSubhead)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            Button("Открыть настройки") { CallsAudio.openSettings() }
                .font(.onest(14, .semibold, relativeTo: .subheadline))
                .buttonStyle(.glassProminent)
                .tint(Cd.accent)
                .padding(.top, 6)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(Cd.danger.opacity(0.33), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(16)
    }
}

// MARK: Ended

/// «Звонок завершён · 12:48» with Написать / Перезвонить; goes away by itself after 5 s.
private struct CallsEndedScreen: View {
    @Environment(AppModel.self) private var app
    let ended: CallsEnded

    var body: some View {
        ZStack {
            CallsBackdrop()
            VStack(spacing: 0) {
                Spacer()
                Group {
                    if let id = ended.peerUserID, let user = app.users.user(id) {
                        Avatar(user: user, size: 104)
                    } else if let chat = app.chats.chat(ended.conversationID) {
                        Avatar(chat: chat, size: 104)
                    } else {
                        Avatar(initials: RuFormat.initials(ended.title), tone: AvatarTone(paletteIndex: 7), size: 104)
                    }
                }
                Text("Звонок завершён")
                    .font(.onest(26, .bold, relativeTo: .title))
                    .foregroundStyle(.white)
                    .padding(.top, 18)
                Text("\(ended.title) · \(CallsPeople.duration(ended.duration))")
                    .font(.cdCallout)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.top, 6)
                Spacer()
                GlassEffectContainer(spacing: 24) {
                    HStack {
                        CallsControlButton(symbol: "bubble.left.fill", label: "Написать") {
                            let id = ended.conversationID
                            app.calls.ended = nil
                            app.openChat(id)
                        }
                        Spacer()
                        CallsControlButton(symbol: ended.video ? "video.fill" : "phone.fill", label: "Перезвонить", success: true) {
                            let e = ended
                            app.calls.ended = nil
                            app.calls.startCall(conversationID: e.conversationID, video: e.video)
                        }
                    }
                }
                .padding(.horizontal, 44)
                .padding(.bottom, 44)
            }
        }
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onTapGesture { app.calls.ended = nil }
        .task(id: ended.id) {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if app.calls.ended?.id == ended.id { app.calls.ended = nil }
        }
    }
}
