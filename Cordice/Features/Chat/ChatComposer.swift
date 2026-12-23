import AVFoundation
import CordiceKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The message field (`.mx-comp-wrap`) as one Liquid Glass group at the bottom of the chat:
/// «+» for files, the growing field, and the mic that morphs into «send» once there is text.
/// Hold the mic to record a voice message, slide up to lock, slide left to cancel; locked, it can be
/// paused, listened to, trimmed and continued (Telegram). A short tap on the mic switches voice ⇄
/// video message («кружок», remembered); holding then records from the camera. A long press on
/// «send» offers «Без звука» и «Отправить позже».
struct ChatComposerBar: View {
    @Environment(AppModel.self) private var app
    @Bindable var store: ChatStore
    var placeholder: String
    var allowAttach = true
    var allowSendOptions = true
    var allowPoll = true
    var onPoll: () -> Void = {}
    var onSchedule: () -> Void = {}
    var didSend: () -> Void = {}
    /// Emoji panel ⇄ keyboard (owned by the chat screen, which draws the panel under the bar).
    var emoji: ChatEmojiPanel? = nil
    /// Who can be @mentioned here (group or server members); empty in a DM.
    var mentionables: [UserInfo] = []
    /// «@everyone · Уведомить всех · N» (groups and channels), or nil.
    var everyone: Int? = nil
    var onRecordingChange: (Bool) -> Void = { _ in }
    /// The field took focus (the chat keeps its bottom in view).
    var onFocus: () -> Void = {}
    /// Layer 12: the chat's bots — the menu button, «/» commands, their reply keyboard (drawn by the chat).
    var bots: ChatBotBar? = nil
    /// Sends a command or a keyboard button's text (with the reply, if any).
    var onBotSend: (String) -> Void = { _ in }
    /// Layer 13: video messages (the chat screen draws its overlay); nil — voice only.
    var roundRecorder: ChatRoundRecorder? = nil

    @FocusState private var focused: Bool
    @State private var recorder = ChatVoiceRecorder()
    @GestureState private var touching = false
    @State private var started = false
    @State private var gestureDone = false
    @State private var locked = false
    @State private var dragX: CGFloat = 0
    @State private var dragY: CGFloat = 0
    @State private var hint = false
    /// What the hint above the composer says (which mode a tap chose / «too short»).
    @State private var hintText = ""
    @State private var hintTask: Task<Void, Never>?
    /// Slid away / thrown into the bin: a warning tap.
    @State private var cancelTick = 0
    @State private var showAttach = false
    /// Runs once the attach sheet is down («Новый опрос» can't open over it).
    @State private var afterAttach: (() -> Void)?
    @State private var preparing = false
    @State private var sentTick = 0
    @State private var commandsOpen = false
    /// Paused: the part of the recording to keep (shares of its length), set with the handles.
    @State private var cut: ClosedRange<Double> = 0...1
    /// The finger is down but it is not a hold yet (a short tap switches voice ⇄ video).
    @State private var pressTask: Task<Void, Never>?
    /// The press became a hold: recording (or trying to).
    @State private var holding = false
    /// Mic ⇄ camera on the record button (Telegram), remembered.
    @AppStorage("cordice.roundMode") private var roundMode = false
    @Namespace private var glass

    /// A video message is being recorded (its overlay is up).
    private var rounding: Bool { roundRecorder?.active == true }

    /// Voice or video: the composer is in recording mode.
    private var recordingAny: Bool { recorder.isRecording || rounding }

    private var videoMode: Bool { roundMode && roundRecorder != nil }

    /// «/» and the menu button: the bots' commands.
    private var botCommands: [BotCommand] {
        guard let bots, store.editing == nil, !recordingAny else { return [] }
        return matchCommands(bots.commands, draft: commandsOpen ? nil : store.draft)
    }

    private var canSend: Bool {
        !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.editing != nil
    }

    var body: some View {
        VStack(spacing: 8) {
            if hint {
                Text(hintText)
                    .font(.onest(12.5, .medium, relativeTo: .caption))
                    .foregroundStyle(Cd.inkMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .cdGlassCapsule()
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if !recordingAny, !mentionHints.isEmpty || showEveryone {
                mentionList
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !botCommands.isEmpty {
                BotCommandList(commands: botCommands) { c in
                    commandsOpen = false
                    store.draft = ""
                    onBotSend("/" + c.command)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if store.editing == nil && !store.replyMore.isEmpty && !recordingAny {
                ChatComposerReplyDeck(store: store)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let mode = modeLine, !recordingAny {
                modeBar(mode)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if recordingAny && !locked {
                HStack {
                    Spacer()
                    lockIndicator
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    if recorder.isRecording {
                        if locked {
                            Button {
                                discardVoice()
                            } label: {
                                // The whole circle takes the tap (a plain button's hit area is only
                                // its opaque pixels — the glyph alone, which made the bin feel dead).
                                Image(systemName: "trash")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(Cd.danger)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            // Exactly the «+» button: 44 pt of glass. No glass ID shared with «+» —
                            // the morph from it drew a big circle off the left edge.
                            .cdGlass(Circle(), interactive: true)
                            .frame(width: 44, height: 44)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                            .accessibilityLabel("Удалить запись")
                        }
                        recordingBar
                            .glassEffectID("field", in: glass)
                        if locked {
                            pauseButton
                                .glassEffectID("pause", in: glass)
                        }
                    } else if rounding, let roundRecorder {
                        // A video message: held — the timer and «влево — отмена»; locked — delete,
                        // the timer and «стоп» (then the recording loops in the circle above).
                        if locked {
                            ChatRoundLockedBar(recorder: roundRecorder)
                                .glassEffectID("field", in: glass)
                        } else {
                            ChatRoundHoldTrack(recorder: roundRecorder, dragX: dragX)
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .frame(maxWidth: .infinity)
                                .clipShape(Capsule())
                                .cdGlassCapsule(tint: Cd.danger.opacity(0.18))
                                .glassEffectID("field", in: glass)
                        }
                    } else {
                        if let bots, store.editing == nil {
                            BotMenuButtonView(bar: bots, commandsOpen: commandsOpen) { commandsOpen.toggle() }
                        }
                        if allowAttach {
                            attachMenu
                                .glassEffectID("attach", in: glass)
                        }
                        field
                            .glassEffectID("field", in: glass)
                    }
                    trailingButton
                        .glassEffectID("send", in: glass)
                }
            }
        }
        .animation(Cd.Motion.bouncy, value: canSend)
        .animation(Cd.Motion.panel, value: recordingAny)
        .animation(Cd.Motion.panel, value: recorder.state)
        .animation(Cd.Motion.panel, value: locked)
        .animation(Cd.Motion.panel, value: modeLine?.title)
        .animation(Cd.Motion.base, value: hint)
        .sensoryFeedback(.impact(weight: .medium), trigger: recordingAny)
        .sensoryFeedback(.selection, trigger: roundMode)
        .sensoryFeedback(.warning, trigger: cancelTick)
        .animation(Cd.Motion.bouncy, value: roundMode)
        .sensoryFeedback(.impact(weight: .light), trigger: locked) { _, now in now }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: sentTick)
        .animation(Cd.Motion.base, value: mentionToken)
        .onChange(of: store.replyTo?.id) { _, id in if id != nil { focusField() } }
        .onChange(of: store.editing?.id) { _, id in if id != nil { focusField() } }
        .onChange(of: focused) { _, now in
            if now {
                emoji?.backToKeyboard()
                // The system keyboard comes back in place of the bot's.
                if let bots, bots.keyboardOpen { app.bots.fold(bots.conversationID, true) }
                onFocus()
            }
        }
        // A bot keyboard came up (a new one, or the toggle): the system keyboard and the emoji panel step aside.
        .onChange(of: bots?.keyboardOpen == true) { _, open in
            if open {
                focused = false
                emoji?.close()
            }
        }
        .animation(Cd.Motion.base, value: botCommands.map(\.id))
        .onChange(of: recordingAny) { _, now in
            if now { emoji?.close() }
            if !now {
                locked = false
                cut = 0...1
            }
            onRecordingChange(now)
        }
        .onChange(of: touching) { _, now in if !now { released() } }
        .onAppear { wireRoundRecorder() }
        .onDisappear {
            pressTask?.cancel()
            hintTask?.cancel()
            if recorder.isRecording { recorder.cancel() }
            if rounding { roundRecorder?.cancel() }
            locked = false
        }
        .sheet(isPresented: $showAttach, onDismiss: {
            let next = afterAttach
            afterAttach = nil
            next?()
        }) {
            ChatAttachSheet(
                initialCaption: store.draft,
                allowPoll: allowPoll,
                onSendMedia: { items, caption, compress in
                    sendPicked(items, caption: caption, compress: compress)
                },
                onSendFile: { url, kind in
                    pickedDocument(url, kind: kind)
                },
                onSendLocation: { place in
                    sendLocation(place)
                },
                onPoll: {
                    afterAttach = onPoll
                    showAttach = false
                },
                // Paperclip bots this chat allows; one opens its Mini App once the sheet is gone.
                // The launch build has no bots.
                bots: Launch.mvp ? [] : app.bots.attachBots(for: store.summary),
                onBot: { b in
                    let conversationID = store.route.conversationID
                    afterAttach = {
                        app.openMiniApp(MiniAppRequest(botID: b.botID, title: b.name, source: .attachMenu, conversationID: conversationID))
                    }
                    showAttach = false
                }
            )
            .onAppear { if !Launch.mvp { app.bots.loadAttachMenu() } }
        }
    }

    // MARK: Parts

    private struct ModeLine {
        var symbol: String
        var title: String
        var text: String
    }

    private var modeLine: ModeLine? {
        if let editing = store.editing {
            return ModeLine(symbol: "pencil", title: "Изменение", text: editing.preview)
        }
        if let reply = store.replyTo {
            return ModeLine(
                symbol: "arrowshape.turn.up.left",
                title: "Ответ \(store.isMine(reply) ? "себе" : ChatFormat.nameDat(ChatFormat.firstName(app.users.name(reply.authorID))))",
                text: reply.photoQuote.map { $0.label(count: max(1, reply.album.count)) } ?? reply.preview
            )
        }
        return nil
    }

    private func modeBar(_ mode: ModeLine) -> some View {
        HStack(spacing: 10) {
            Image(systemName: mode.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
            RoundedRectangle(cornerRadius: 1.5).fill(Cd.accent).frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                emojiText(mode.title, font: .onest(13, .semibold, relativeTo: .footnote), size: 13)
                    .foregroundStyle(Cd.accentInk)
                    .lineLimit(1)
                emojiText(mode.text.isEmpty ? "Сообщение" : mode.text, font: .onest(13, relativeTo: .footnote), size: 13)
                    .foregroundStyle(Cd.inkMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                store.cancelComposerMode()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Cd.inkMuted)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Отменить")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .cdGlassPanel(radius: 20)
    }

    /// «+»: the attach sheet (gallery, file, location, poll, audio — Telegram).
    private var attachMenu: some View {
        Button {
            focused = false
            showAttach = true
        } label: {
            ZStack {
                if preparing {
                    ProgressView().tint(Cd.ink)
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Cd.inkMuted)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(preparing)
        .cdGlass(Circle(), interactive: true)
        .accessibilityLabel("Прикрепить")
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 4) {
            // Our own placeholder, shown only while the field is empty, and no animation when the
            // text changes: on «send» the composer's springs (mic ⇄ send) used to animate the
            // clearing too, so the sent text flew up over the bar while «Сообщение» was already back.
            TextField("", text: $store.draft, axis: .vertical)
                .lineLimit(1...6)
                .font(.cdBody)
                .foregroundStyle(Cd.ink)
                .tint(Cd.accent)
                .focused($focused)
                .accessibilityLabel(placeholder)
                .background(alignment: .topLeading) {
                    if store.draft.isEmpty {
                        Text(placeholder)
                            .font(.cdBody)
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .transaction(value: store.draft) { t in
                    t.animation = nil
                    t.disablesAnimations = true
                }
                .padding(.vertical, 11)
                .frame(minHeight: 44)
            if let bots, bots.reply != nil, store.editing == nil {
                // Up: back to the system keyboard; folded: the bot's buttons (a grid, like Telegram).
                let up = bots.keyboardOpen
                Button {
                    if up {
                        app.bots.fold(bots.conversationID, true)
                        focused = true
                    } else {
                        app.bots.fold(bots.conversationID, false)
                    }
                } label: {
                    Image(systemName: up ? "keyboard" : "square.grid.2x2")
                        .font(.system(size: 19, weight: .regular))
                        .foregroundStyle(up ? Cd.accentInk : Cd.inkFaint)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(up ? "Обычная клавиатура" : "Клавиатура бота")
            }
            if let emoji {
                let open = emoji.mode == .open
                Button {
                    if open {
                        emoji.backToKeyboard()
                        focused = true
                    } else {
                        if let bots, bots.keyboardOpen { app.bots.fold(bots.conversationID, true) }
                        emoji.open()
                        focused = false
                    }
                } label: {
                    Image(systemName: open ? "keyboard" : "face.smiling")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(open ? Cd.inkMuted : Cd.inkFaint)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Клавиатура" : "Эмодзи")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, emoji == nil ? 16 : 4)
        .cdGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onChange(of: store.draft) { _, _ in store.draftChanged() }
    }

    private func focusField() {
        focused = true
    }

    // MARK: @-mentions

    /// The word being typed when it starts with «@» (without the «@»), else nil.
    private var mentionToken: String? {
        guard store.editing == nil else { return nil }
        let text = store.draft
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at != text.startIndex {
            let before = text[text.index(before: at)]
            guard before.isWhitespace else { return nil }
        }
        let token = String(text[text.index(after: at)...])
        guard token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) else { return nil }
        return token
    }

    private var mentionHints: [UserInfo] {
        guard let token = mentionToken else { return [] }
        let t = token.lowercased()
        return Array(mentionables.filter { u in
            !u.username.isEmpty && (t.isEmpty || u.username.lowercased().hasPrefix(t)
                || u.name.split(separator: " ").contains { $0.lowercased().hasPrefix(t) })
        }.prefix(6))
    }

    private var showEveryone: Bool {
        guard let token = mentionToken, everyone != nil else { return false }
        return "everyone".hasPrefix(token.lowercased())
    }

    private var mentionList: some View {
        VStack(spacing: 0) {
            ForEach(mentionHints, id: \.id) { u in
                Button {
                    putMention(u.username)
                } label: {
                    HStack(spacing: 10) {
                        Avatar(user: u, size: 32)
                        emojiText(u.name, font: .onest(15, .semibold, relativeTo: .body), size: 15)
                            .foregroundStyle(Cd.ink)
                            .lineLimit(1)
                        Text("@\(u.username)")
                            .font(.onest(13.5, relativeTo: .footnote))
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if showEveryone, let everyone {
                Button {
                    putMention("everyone")
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "at")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Cd.pulse)
                            .frame(width: 32, height: 32)
                            .background(Cd.pulseSoft, in: Circle())
                        Text("@everyone")
                            .font(.onest(15, .semibold, relativeTo: .body))
                            .foregroundStyle(Cd.ink)
                        Text("Уведомить всех · \(everyone)")
                            .font(.onest(13.5, relativeTo: .footnote))
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .cdGlassPanel(radius: 20)
    }

    private func putMention(_ nick: String) {
        let token = mentionToken ?? ""
        store.draft = String(store.draft.dropLast(token.count)) + nick + " "
    }

    private func pickedDocument(_ url: URL, kind: MediaKind) {
        preparing = true
        Task {
            // Copying a big file took the main thread with it: off it.
            let copied = await Task.detached { try? ChatMediaPrep.document(from: url) }.value
            preparing = false
            guard var file = copied else {
                app.showToast("Файл не прочитался", error: true)
                return
            }
            file.kind = kind
            let caption = store.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            let reply = store.replyTo
            store.replyTo = nil
            store.draft = ""
            store.send(file: file, caption: caption.isEmpty ? nil : caption, reply: reply)
            sent()
        }
    }

    /// Above the big button while holding: slide up to lock (the padlock closes on the way, the
    /// chevron fades; past the mark the composer locks).
    private var lockIndicator: some View {
        let progress = max(0, min(1, -dragY / Self.lockDistance))
        return VStack(spacing: 4) {
            Image(systemName: progress > 0.85 ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 14, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .bold))
                .opacity(1.0 - Double(progress) * 0.8)
                .offset(y: -CGFloat(progress) * 4)
        }
        .foregroundStyle(progress > 0.55 ? Cd.accentInk : Cd.inkMuted)
        .frame(width: 44)
        .padding(.vertical, 10)
        .cdGlassCapsule()
        // Sits above the grown button and comes down to meet the finger.
        .offset(y: -30 + CGFloat(progress) * 18)
        .animation(Cd.Motion.base, value: progress > 0.85)
        .accessibilityHidden(true)
    }

    /// Slide up this far to lock, this far left to cancel (Telegram: about a third of the width).
    private static let lockDistance: CGFloat = 70
    private static let cancelDistance: CGFloat = 120

    @ViewBuilder
    private var trailingButton: some View {
        if rounding && locked, let roundRecorder {
            Button {
                roundRecorder.send()
            } label: {
                sendIcon("arrow.up")
            }
            .buttonStyle(.plain)
            .cdGlass(Circle(), tint: Cd.accent, interactive: true)
            .disabled(roundRecorder.stopping || (!roundRecorder.live && roundRecorder.preview == nil))
            .accessibilityLabel("Отправить видеосообщение")
        } else if recorder.isRecording && locked {
            Button {
                sendVoice()
            } label: {
                sendIcon("arrow.up")
            }
            .buttonStyle(.plain)
            .cdGlass(Circle(), tint: Cd.accent, interactive: true)
            .disabled(recorder.busy)
            .accessibilityLabel("Отправить голосовое")
        } else if canSend && !recordingAny {
            if store.editing != nil {
                Button {
                    submit()
                } label: {
                    sendIcon("checkmark")
                }
                .buttonStyle(.plain)
                .cdGlass(Circle(), tint: Cd.accent, interactive: true)
                .accessibilityLabel("Сохранить")
            } else if allowSendOptions {
                Menu {
                    Button {
                        submit(silent: true)
                    } label: {
                        Label("Отправить без звука", systemImage: "bell.slash")
                    }
                    // The launch build has no scheduled messages.
                    if !Launch.mvp {
                        Button(action: onSchedule) {
                            Label("Отправить позже", systemImage: "clock")
                        }
                    }
                } label: {
                    sendIcon("arrow.up")
                } primaryAction: {
                    submit()
                }
                .cdGlass(Circle(), tint: Cd.accent, interactive: true)
                .accessibilityLabel("Отправить")
                .accessibilityHint("Удерживайте — без звука или позже")
            } else {
                Button {
                    submit()
                } label: {
                    sendIcon("arrow.up")
                }
                .buttonStyle(.plain)
                .cdGlass(Circle(), tint: Cd.accent, interactive: true)
                .accessibilityLabel("Отправить")
            }
        } else {
            micButton
        }
    }

    private func sendIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }

    /// Locked: pause (listen, trim) ⇄ go on recording (the cut is applied first).
    private var pauseButton: some View {
        let paused = recorder.state == .paused
        return Button {
            pauseOrResume()
        } label: {
            ZStack {
                if recorder.busy {
                    ProgressView().tint(Cd.ink)
                } else {
                    Image(systemName: paused ? "mic.fill" : "pause.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(paused ? Cd.danger : Cd.ink)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(recorder.busy)
        .cdGlass(Circle(), interactive: true)
        .accessibilityLabel(paused ? "Продолжить запись" : "Пауза")
    }

    /// Mic ⇄ camera (a tap switches, with a bounce); held, it grows into the big accent circle under
    /// the finger whose halo breathes with the microphone (Telegram).
    private var micButton: some View {
        let recording = recordingAny
        let held = recording && !locked
        let symbol = rounding || (!recording && videoMode) ? "camera.fill" : "mic.fill"
        // At rest a neutral round button outside the field, in the field's own glass and a quiet grey
        // (the web's 2401a71: only «send» carries the accent); recording, it turns into the accent circle.
        return Image(systemName: symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(recording ? .white : Cd.inkMuted)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: roundMode)
            .frame(width: 44, height: 44)
            .background {
                if held {
                    if recorder.isRecording {
                        ChatVoiceLevelHalo(recorder: recorder)
                    } else if let roundRecorder {
                        ChatRoundLevelHalo(recorder: roundRecorder)
                    }
                }
            }
            .contentShape(Circle())
            .cdGlass(Circle(), tint: recording ? Cd.accent : nil, interactive: true)
            .scaleEffect(held ? 1.8 : 1)
            // Telegram: the big circle stays under the finger (0.9 of its way, along one axis at a
            // time: left towards the bin, up towards the padlock).
            .offset(
                x: held && -dragX >= -dragY ? min(0, dragX) * 0.9 : 0,
                y: held && -dragY > -dragX ? max(-Self.lockDistance, min(0, dragY)) * 0.9 : 0
            )
            .gesture(
                // In screen coordinates: the button moves with the finger, its own frame would not do.
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { value in
                        if !started {
                            started = true
                            holding = false
                            pressTask?.cancel()
                            // Held for a moment: record; released before that: a tap (see `released()`).
                            pressTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 220_000_000)
                                guard !Task.isCancelled, started, !holding else { return }
                                holding = true
                                begin()
                            }
                            return
                        }
                        guard holding, recordingAny, !locked, !gestureDone else { return }
                        dragX = value.translation.width
                        dragY = value.translation.height
                        if dragX < -Self.cancelDistance {
                            gestureDone = true
                            if rounding {
                                roundRecorder?.cancel()
                            } else {
                                recorder.cancel()
                            }
                            store.sendTyping(.cancel)
                            cancelTick += 1
                            dragX = 0
                            dragY = 0
                        } else if dragY < -Self.lockDistance {
                            gestureDone = true
                            locked = true
                            if rounding { roundRecorder?.locked = true }
                            dragX = 0
                            dragY = 0
                        }
                    }
            )
            .accessibilityLabel(videoMode ? "Видеосообщение" : "Голосовое сообщение")
            .accessibilityHint("Удерживайте, чтобы записать; коснитесь — сменить голос и видео")
    }

    /// The recording field: holding — the timer and «влево — отмена»; locked — the live bars, or
    /// (paused) listen and trim. The parts observe the recorder themselves (60 ms ticks stay there).
    private var recordingBar: some View {
        Group {
            if !locked {
                ChatVoiceHoldTrack(recorder: recorder, dragX: dragX)
            } else if recorder.state == .paused {
                if let preview = recorder.preview {
                    ChatVoicePausedTrack(preview: preview, cut: $cut)
                } else {
                    HStack {
                        ProgressView().tint(Cd.inkMuted)
                        Spacer()
                    }
                }
            } else {
                ChatVoiceLiveTrack(recorder: recorder)
            }
        }
        .padding(.horizontal, locked && recorder.state == .paused ? 6 : 16)
        .frame(height: 44)
        // minWidth 0: the track never pushes the row wider than the screen (it did, and the bin
        // stuck out past the left edge); what doesn't fit is clipped by the capsule.
        .frame(minWidth: 0, maxWidth: .infinity)
        .clipShape(Capsule())
        .cdGlassCapsule(tint: locked ? nil : Cd.danger.opacity(0.18))
    }

    // MARK: Actions

    private func submit(silent: Bool = false) {
        // The field clears at once: no spring on its text or height.
        var clear = Transaction()
        clear.disablesAnimations = true
        withTransaction(clear) { store.submit(silent: silent) }
        sent()
    }

    private func sent() {
        sentTick += 1
        didSend()
    }

    /// The composer's video-message recorder sends what it recorded / tells when the camera failed.
    private func wireRoundRecorder() {
        guard let roundRecorder else { return }
        let store = self.store
        let app = self.app
        let didSend = self.didSend
        roundRecorder.onFinished = { file in
            let reply = store.replyTo
            store.replyTo = nil
            store.send(file: file, reply: reply)
            store.sendTyping(.cancel)
            didSend()
        }
        roundRecorder.onFailed = {
            app.showToast("Камера не включилась", error: true)
        }
    }

    /// A short tap on the mic: voice ⇄ video message (with the hint which one is on).
    private func toggleMode() {
        if roundRecorder != nil { roundMode.toggle() }
        flashHint(videoMode ? "Удерживайте, чтобы записать видеосообщение" : "Удерживайте, чтобы записать голосовое")
    }

    /// The hint above the composer for a moment.
    private func flashHint(_ text: String) {
        hintText = text
        hint = true
        hintTask?.cancel()
        hintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            hint = false
        }
    }

    private func begin() {
        gestureDone = false
        dragX = 0
        dragY = 0
        let video = videoMode
        if app.calls.hasActiveCall {
            gestureDone = true
            app.showToast(video ? "Во время звонка видеосообщения не записываются" : "Во время звонка голосовые не записываются", error: true)
            return
        }
        switch ChatVoiceRecorder.permission {
        case .granted:
            break
        case .undetermined:
            gestureDone = true
            Task { _ = await ChatVoiceRecorder.requestPermission() }
            return
        default:
            gestureDone = true
            app.showToast("Разрешите доступ к микрофону в Настройках", error: true)
            return
        }
        if video, let roundRecorder {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                break
            case .notDetermined:
                gestureDone = true
                Task { _ = await AVCaptureDevice.requestAccess(for: .video) }
                return
            default:
                gestureDone = true
                app.showToast("Разрешите доступ к камере в Настройках", error: true)
                return
            }
            // The camera and the microphone take over: the player stops (Android).
            MediaPlayer.shared.stop()
            roundRecorder.start()
            store.sendTyping(.upload)
            return
        }
        MediaPlayer.shared.pause()
        // The voice note goes up while it is recorded (only what is left is sent on «send»).
        let store = self.store
        recorder.streaming = { url in store.streamUpload(file: url, contentType: "audio/mp4", filename: "voice.m4a") }
        if recorder.start() {
            store.sendTyping(.recordVoice)
        } else {
            gestureDone = true
            app.showToast("Микрофон занят — запись не началась", error: true)
        }
    }

    /// The finger left the mic: a tap switches the mode; a hold sends (or explains a too-short one).
    private func released() {
        let wasHolding = holding
        started = false
        holding = false
        dragX = 0
        dragY = 0
        if !wasHolding {
            pressTask?.cancel()
            pressTask = nil
            gestureDone = false
            toggleMode()
            return
        }
        if gestureDone {
            gestureDone = false
            return
        }
        if rounding, !locked, let roundRecorder {
            // Let go within a second: nothing is sent, the hint explains (Telegram).
            if !roundRecorder.live || roundRecorder.elapsed < 1 {
                roundRecorder.cancel()
                store.sendTyping(.cancel)
                flashHint("Удерживайте для записи, отпустите для отправки")
                return
            }
            roundRecorder.send()
            return
        }
        guard recorder.isRecording, !locked else { return }
        if recorder.elapsed < 1 {
            recorder.cancel()
            store.sendTyping(.cancel)
            flashHint("Удерживайте для записи, отпустите для отправки")
            return
        }
        sendVoice()
    }

    /// The bin (locked): the recording is thrown away — nothing is sent, the stream is dropped.
    private func discardVoice() {
        pressTask?.cancel()
        pressTask = nil
        recorder.cancel()
        store.sendTyping(.cancel)
        locked = false
        started = false
        holding = false
        gestureDone = false
        dragX = 0
        dragY = 0
        cut = 0...1
        cancelTick += 1
    }

    private func pauseOrResume() {
        Task {
            if recorder.state == .recording {
                await recorder.pause()
                cut = 0...1
            } else {
                await applyCut()
                if !recorder.resume() {
                    app.showToast("Микрофон занят — запись не продолжилась", error: true)
                }
            }
        }
    }

    /// Paused with the handles moved: the cut is made before going on / sending.
    private func applyCut() async {
        if let p = recorder.preview, cut.lowerBound > 0 || cut.upperBound < 1 {
            await recorder.trim(
                fromMs: Int(cut.lowerBound * Double(p.durationMs)),
                toMs: Int(cut.upperBound * Double(p.durationMs))
            )
        }
        cut = 0...1
    }

    private func sendVoice() {
        let reply = store.replyTo
        Task {
            if recorder.state == .paused { await applyCut() }
            locked = false
            guard let file = await recorder.finish() else {
                store.sendTyping(.cancel)
                return
            }
            if store.replyTo?.id == reply?.id { store.replyTo = nil }
            store.send(file: file, reply: reply, stream: recorder.takeStream())
            sent()
        }
    }

    private func sendLocation(_ place: SharedLocation) {
        Task {
            do {
                try await store.sendLocation(place)
                sent()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func sendPicked(_ items: [ChatPickedItem], caption: String, compress: Bool) {
        let reply = store.replyTo
        store.replyTo = nil
        store.draft = ""
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            var files: [ChatOutgoingFile] = []
            for item in items {
                if item.isVideo {
                    files.append(await ChatMediaPrep.video(item, compress: compress))
                } else {
                    files.append(await Task.detached { ChatMediaPrep.photo(item, compress: compress) }.value)
                }
            }
            // Layer 20: photos and videos go as albums of up to ten; the caption and the reply on the first.
            var first = true
            for at in stride(from: 0, to: files.count, by: ChatAlbumLimits.max) {
                let part = Array(files[at..<min(files.count, at + ChatAlbumLimits.max)])
                store.sendAlbum(files: part, caption: first && !text.isEmpty ? text : nil, reply: first ? reply : nil)
                first = false
            }
            sent()
        }
    }
}

/// The photos / videos waiting in «Перед отправкой».
struct ChatPreSendBatch: Identifiable {
    let id = UUID()
    var items: [ChatPickedItem]
}

/// The system camera (photo or video) for «Камера».
struct ChatCameraPicker: UIViewControllerRepresentable {
    var done: (ChatPickedItem?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(done: done)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (ChatPickedItem?) -> Void

        init(done: @escaping (ChatPickedItem?) -> Void) {
            self.done = done
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL {
                let target = ChatMediaPrep.tempURL(ext: url.pathExtension.isEmpty ? "mov" : url.pathExtension)
                if (try? FileManager.default.copyItem(at: url, to: target)) != nil {
                    done(ChatPickedItem(url: target, isVideo: true))
                } else {
                    done(nil)
                }
            } else if let image = info[.originalImage] as? UIImage {
                // JPEG of a 12 MP photo: off the main thread.
                let done = done
                Task.detached {
                    let item = ChatMediaPrep.cameraPhoto(image)
                    await MainActor.run { done(item) }
                }
            } else {
                done(nil)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            done(nil)
        }
    }
}
