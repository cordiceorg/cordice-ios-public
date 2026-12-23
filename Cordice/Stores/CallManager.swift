import AVFoundation
import CallKit
import CordiceKit
import Foundation
import Observation
import UIKit

/// I am in a room: a DM / group call or a server voice channel.
struct CallsActive: Equatable {
    var conversationID: Int64
    /// nil for a voice channel.
    var callID: Int64?
    /// Set for a voice channel.
    var serverID: Int64?
    var title: String
    /// A 1:1 call (the full screen shows the person, not a grid).
    var isDirect: Bool
    var peerUserID: Int64?
    var video: Bool
    /// Getting the token / connecting to the media server.
    var connecting: Bool
    /// I called and nobody answered yet.
    var ringing: Bool
    var since: Date
    var muted = false
    var deafened = false
    var speaker: Bool
    var camera: Bool
    /// The token allows publishing video.
    var canVideo = false
    /// LiveKit lost the media connection and is getting it back («Переподключаемся…»).
    var reconnecting = false

    var isVoiceChannel: Bool { serverID != nil }
}

/// What the call UI shows.
enum CallsPhase: Equatable {
    case idle
    /// Someone calls me: Принять / Отклонить / Ответить текстом.
    case incoming(Cordice_V1_Call)
    case active(CallsActive)
}

/// «Звонок завершён · 12:48» with Написать / Перезвонить.
struct CallsEnded: Identifiable, Equatable {
    let id = UUID()
    var conversationID: Int64
    var title: String
    var peerUserID: Int64?
    var duration: TimeInterval
    var video: Bool
}

/// What the chat list knows about a conversation (set by `CallOverlay`: titles for CallKit / UI).
struct CallsChatInfo {
    var title: String
    var isDirect: Bool
    var peerUserID: Int64?
    /// A one-to-one chat (a DM or a secret chat): the only calls of the launch build.
    var personal = false
}

/// Calls and voice rooms over LiveKit, the way web and Android do it (Android `data/CallManager.kt`):
/// `voice.getToken` → connect → microphone on → `voice.join` (the others see me in the room);
/// leaving disconnects and calls `voice.leave`. DM / group calls also go through
/// `calls.start / accept / decline / hangup` and follow `UpdateCall`. CallKit mirrors the call in the
/// system UI; PushKit rings it when the app is not running. Also the call history («Звонки»,
/// `calls.getHistory`) and who is in voice on my servers (`voiceStates`).
///
/// Every join / accept / start carries an attempt number (`attempt`), checked after every await:
/// a hangup, an end or a second tap that comes while it connects wins over it. After every RPC
/// reconnect the state is compared with `calls.getActive` (`reconcile()`).
@MainActor
@Observable
final class CallManager {
    private(set) var phase: CallsPhase = .idle
    /// People in my room (from LiveKit), me first.
    private(set) var peers: [CallsPeer] = []
    /// «Звонки»: newest first.
    private(set) var history: [Cordice_V1_CallHistoryEntry] = []
    private(set) var historyLoaded = false
    /// The red badge on the tab.
    private(set) var missedUnseen = 0
    /// Who is in voice, by channel / conversation id.
    private(set) var voiceStates: [Int64: [Cordice_V1_VoiceState]] = [:]
    /// The microphone permission was refused («Нет доступа к микрофону»).
    private(set) var micDenied = false

    // Presentation (the overlay and the tab bar accessory share it).
    /// DM / group call on the whole screen (otherwise minimised to the accessory).
    var isFullScreen = false
    /// The voice room sheet (server voice channels).
    var showRoomSheet = false
    var ended: CallsEnded?
    /// An error for the toast (`CallOverlay` shows it and clears it).
    var errorText: String?
    /// The camera permission is refused: `CallOverlay` offers the Settings.
    var cameraDenied = false

    /// Titles of conversations (set by `CallOverlay` from the chat list and servers).
    @ObservationIgnored var describe: ((Int64) -> CallsChatInfo?)?
    /// A decrypted data message from someone in my room (payload, sender id). Packets that do
    /// not open with an epoch key are dropped before this — there is no plaintext path.
    @ObservationIgnored var onRoomData: ((Data, Int64) -> Void)?

    let media = CallsMedia()
    /// End-to-end keys of the room I am in (epoch + emoji for the lock in the call UI).
    let keys: CallKeys
    private let kit = CallsKitBridge()
    private let voip = CallsVoIP()
    private let ringback = CallsRingback()
    private let connection: Connection
    private let users: UserDirectory
    /// Bumped by every join / accept / start and every leave: a join that finds another number stops.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var historyReload: Task<Void, Never>?
    /// Nobody answered in time (incoming or «Вызов…»).
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var registeredVoIPToken: String?
    /// This call runs without CallKit: the app activated the audio session and deactivates it.
    @ObservationIgnored private var manualAudio = false
    /// Connected to the media room this time (so leaving tells the server `voice.leave`).
    @ObservationIgnored private var inRoom = false
    /// Calls known to be over (a late VoIP push for one is reported and ended at once).
    @ObservationIgnored private var endedIDs: [Int64] = []

    init(connection: Connection, users: UserDirectory) {
        self.connection = connection
        self.users = users
        self.keys = CallKeys(connection: connection)
        CallsMedia.useManualAudioSession()
        kit.onAnswer = { [weak self] in self?.performAccept() }
        kit.onEnd = { [weak self] in self?.performEnd() }
        kit.onMute = { [weak self] muted in self?.applyMuted(muted) }
        kit.onUnavailable = { [weak self] in self?.audioWithoutCallKit() }
        kit.onAudioActivated = { [weak self] in self?.audioActivated() }
        media.onChange = { [weak self] in self?.refreshPeers() }
        media.onReconnecting = { [weak self] on in self?.setReconnecting(on) }
        keys.onKey = { [weak self] passphrase, index in self?.media.setKey(passphrase: passphrase, index: index) }
        media.onData = { [weak self] packet, identity in
            guard let self, let sender = Int64(identity),
                  let payload = self.keys.openData(packet, identity: identity) else { return }
            self.onRoomData?(payload, sender)
        }
        media.onDisconnected = { [weak self] theirs in
            guard let self, self.active != nil else { return }
            // Removed by the server / the room deleted / my identity joined elsewhere: leave quietly.
            Task { await self.leaveRoom(quiet: theirs, showEnded: true) }
        }
        voip.onToken = { [weak self] _ in self?.registerVoIPIfPossible() }
        voip.onIncoming = { [weak self] call, completion in
            guard let self else { return completion() }
            self.onVoIPPush(call, completion: completion)
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated { self?.routeChanged(reason) }
        }
    }

    // MARK: State

    var active: CallsActive? {
        if case .active(let a) = phase { return a }
        return nil
    }

    var incoming: Cordice_V1_Call? {
        if case .incoming(let c) = phase { return c }
        return nil
    }

    var hasActiveCall: Bool { active != nil }

    var activeConversationID: Int64? { active?.conversationID }

    private var myID: Int64 { connection.myUserID ?? 0 }

    /// Every phase change goes through here: the ring-back and the screen lock follow it.
    private func setPhase(_ next: CallsPhase) {
        phase = next
        updateAlerts()
    }

    private func nextAttempt() -> Int {
        attempt += 1
        return attempt
    }

    // MARK: Lifecycle

    /// Every (re)connect: history; then compare with what the server says (`reconcile`).
    func onAuthorized() {
        Task { await reloadHistory() }
        Task { await reconcile() }
        registerVoIPIfPossible()
    }

    /// After every reconnect: tell the server again where I am, and compare with `calls.getActive` —
    /// a call that ended while I was offline is left, a ringing one that is gone stops ringing,
    /// one that rings for me shows up.
    private func reconcile() async {
        let client = connection.client
        guard let calls = try? await client.activeCalls() else {
            // Could not ask: at least be in the room I am in.
            if let a = active, !a.connecting {
                _ = try? await client.voiceJoin(conversationID: a.conversationID, selfMute: a.muted || a.deafened, selfDeaf: a.deafened)
            }
            return
        }
        let me = myID
        switch phase {
        case .active(let a):
            guard !a.connecting else { return }
            if let id = a.callID, !calls.contains(where: { $0.id == id && $0.state != .ended }) {
                rememberEnded(id)
                await leaveRoom(quiet: false, showEnded: true)
                return
            }
            _ = try? await client.voiceJoin(conversationID: a.conversationID, selfMute: a.muted || a.deafened, selfDeaf: a.deafened)
            await republishCallKey(conversationID: a.conversationID)
            if a.camera { try? await client.voiceUpdate(video: true) }
        case .incoming(let c):
            if let fresh = calls.first(where: { $0.id == c.id && $0.state == .ringing }) {
                // A call that rang from a VoIP push gets its real data (group, declined…).
                if fresh != c { setPhase(.incoming(fresh)) }
                users.ensure([fresh.callerID])
            } else {
                dropIncoming(c.id, reason: .remoteEnded)
            }
        case .idle:
            if let c = calls.first(where: { $0.state == .ringing && $0.callerID != me && !$0.declinedBy.contains(me) && !endedIDs.contains($0.id) && allowed($0.conversationID) }) {
                ring(c)
            }
        }
    }

    /// PushKit: starts the registry (call as early as possible after launch, also signed out —
    /// a push that woke the app is delivered once it exists) and registers the token when signed in.
    func registerVoIP() {
        voip.start()
        registerVoIPIfPossible()
    }

    private func registerVoIPIfPossible() {
        guard connection.myUserID != nil, let token = voip.token, token != registeredVoIPToken else { return }
        registeredVoIPToken = token
        let client = connection.client
        Task {
            do {
                try await client.registerPush(kind: .apnsVoip, token: token, sandbox: PushRegistrar.sandbox)
            } catch {
                if registeredVoIPToken == token { registeredVoIPToken = nil }
            }
        }
    }

    /// Signing out: the server forgets the VoIP token (no more calls ring here).
    func unregisterVoIP() async {
        if let token = voip.token { try? await connection.client.unregisterPush(token: token) }
        registeredVoIPToken = nil
    }

    func apply(_ update: Cordice_V1_Update, meta: UpdateMeta) {
        switch update.kind {
        case .call(let u)?:
            onCall(u.call)
        case .voiceState(let u)?:
            applyVoice(u.state, left: u.left)
            if keys.conversationID == u.state.conversationID {
                keys.setMembers(voiceStates[u.state.conversationID] ?? [])
            }
        case .callKeyShare(let u)?:
            keys.receive(u)
        case .callRekey(let u)?:
            keys.rekey(u)
        default:
            break
        }
    }

    /// The app came to the foreground: a microphone allowed in the Settings meanwhile is turned on.
    func recheckMic() {
        guard micDenied, CallsAudio.micAllowed, let a = active, !a.connecting else { return }
        micDenied = false
        let micOn = !(a.muted || a.deafened)
        let media = self.media
        let client = connection.client
        Task {
            await media.setMicrophone(micOn)
            try? await client.voiceUpdate(selfMute: !micOn)
        }
    }

    /// The regular push `call_end` (answered elsewhere / declined / over) reached the running app:
    /// a call still ringing here stops.
    func callStoppedRinging(conversationID: Int64?, callID: Int64?) {
        if let callID { rememberEnded(callID) }
        if let c = incoming, callID.map({ $0 == c.id }) ?? (c.conversationID == conversationID) {
            dropIncoming(c.id, reason: .answeredElsewhere)
        } else if let callID, active?.callID != callID {
            kit.end(callID: callID, reason: .remoteEnded)
        }
    }

    /// Signed out: drop the room without telling the server (the session is gone).
    func reset() {
        attempt += 1
        stopPolling()
        timeout?.cancel()
        timeout = nil
        kit.endCurrent(reason: .remoteEnded)
        let media = self.media
        keys.stop()
        Task { await media.disconnect() }
        if manualAudio {
            manualAudio = false
            CallsAudio.deactivateManually()
        }
        inRoom = false
        setPhase(.idle)
        peers = []
        history = []
        historyLoaded = false
        missedUnseen = 0
        voiceStates = [:]
        isFullScreen = false
        showRoomSheet = false
        ended = nil
        errorText = nil
        cameraDenied = false
        micDenied = false
        registeredVoIPToken = nil
        historyReload?.cancel()
        updateAlerts()
    }

    // MARK: History

    func reloadHistory() async {
        do {
            let h = try await connection.client.callHistory(limit: 100)
            history = h.entries
            missedUnseen = Int(h.missedUnseen)
            historyLoaded = true
        } catch {
            historyLoaded = true
        }
    }

    private func reloadHistorySoon() {
        historyReload?.cancel()
        historyReload = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            await reloadHistory()
        }
    }

    /// The tab was opened: the red badge goes out.
    func markSeen() {
        guard missedUnseen > 0 else { return }
        missedUnseen = 0
        let client = connection.client
        Task { try? await client.markCallHistorySeen() }
    }

    // MARK: Voice presence

    func loadVoiceStates(serverID: Int64) {
        let client = connection.client
        Task {
            guard let list = try? await client.voiceStates(serverID: serverID) else { return }
            var next = voiceStates.compactMapValues { states -> [Cordice_V1_VoiceState]? in
                let kept = states.filter { !($0.hasServerID && $0.serverID == serverID) }
                return kept.isEmpty ? nil : kept
            }
            for s in list { next[s.conversationID, default: []].append(s) }
            voiceStates = next
            users.ensure(list.map(\.userID))
        }
    }

    private func applyVoice(_ state: Cordice_V1_VoiceState, left: Bool) {
        var next = voiceStates.compactMapValues { states -> [Cordice_V1_VoiceState]? in
            let kept = states.filter { $0.userID != state.userID }
            return kept.isEmpty ? nil : kept
        }
        if !left {
            next[state.conversationID, default: []].append(state)
            users.ensure([state.userID])
        }
        voiceStates = next
    }

    /// My own voice state in the room I am in (mute / deafen as the server sees it).
    func voiceState(of userID: Int64, in conversationID: Int64) -> Cordice_V1_VoiceState? {
        voiceStates[conversationID]?.first { $0.userID == userID }
    }

    // MARK: Calls (UpdateCall, VoIP push)

    private func onCall(_ c: Cordice_V1_Call) {
        let me = myID
        switch c.state {
        case .ringing:
            if case .idle = phase, c.callerID != me, !c.declinedBy.contains(me), !endedIDs.contains(c.id), allowed(c.conversationID) {
                ring(c)
            } else if let inc = incoming, inc.id == c.id {
                // Declined on another device of mine: stop; otherwise newer data (group declines).
                if c.declinedBy.contains(me) { dropIncoming(c.id, reason: .declinedElsewhere) } else { setPhase(.incoming(c)) }
            }
        case .active:
            if var a = active, a.callID == c.id, a.ringing {
                timeout?.cancel()
                a.ringing = false
                a.since = c.hasAnsweredAtMs ? Date(ms: c.answeredAtMs) : Date()
                setPhase(.active(a))
                kit.reportConnected()
            }
            // Answered (by me on another device, or by someone else in a group), or I declined:
            // stop ringing here, like the web.
            if let inc = incoming, inc.id == c.id {
                dropIncoming(c.id, reason: c.declinedBy.contains(me) ? .declinedElsewhere : .answeredElsewhere)
            }
        case .ended:
            rememberEnded(c.id)
            if let inc = incoming, inc.id == c.id {
                dropIncoming(c.id, reason: c.endReason == .missed ? .unanswered : .remoteEnded)
            }
            if let a = active, a.callID == c.id {
                // The caller learns why nobody talked: declined, no answer, busy.
                if a.ringing, c.callerID == me, let text = Self.endedText(c.endReason) { errorText = text }
                Task { await leaveRoom(quiet: false, showEnded: true) }
            }
            reloadHistorySoon()
        default:
            break
        }
    }

    /// What the caller hears when the call ends without them (web `ENDED_TEXT`).
    private static func endedText(_ reason: Cordice_V1_CallEndReason) -> String? {
        switch reason {
        case .declined: return "Звонок отклонён"
        case .busy: return "Занято — уже в другом звонке"
        case .missed: return "Не ответили"
        default: return nil
        }
    }

    private func rememberEnded(_ id: Int64) {
        guard !endedIDs.contains(id) else { return }
        endedIDs.append(id)
        if endedIDs.count > 32 { endedIDs.removeFirst(endedIDs.count - 32) }
    }

    /// The incoming call stops ringing here (in the app and in CallKit).
    private func dropIncoming(_ callID: Int64, reason: CXCallEndedReason) {
        if let c = incoming, c.id == callID {
            timeout?.cancel()
            setPhase(.idle)
        }
        kit.end(callID: callID, reason: reason)
    }

    private func ring(_ c: Cordice_V1_Call) {
        setPhase(.incoming(c))
        armTimeout(callID: c.id)
        users.ensure([c.callerID])
        // The category before CallKit activates the session for the answer.
        CallsAudio.configure(speaker: false, video: c.video)
        let client = connection.client
        Task {
            if users.user(c.callerID) == nil, let u = try? await client.getUser(c.callerID) { users.remember(u) }
            guard incoming?.id == c.id else { return }
            if kit.has(callID: c.id) {
                kit.updateTitle(incomingTitle(c), video: c.video)
            } else {
                kit.reportIncoming(callID: c.id, title: incomingTitle(c), video: c.video)
            }
        }
    }

    /// A VoIP push: CallKit must hear about it right now (iOS ends apps that don't report), then the
    /// call is checked against the server (`reconcile`, after the connection is up).
    private func onVoIPPush(_ push: CallsVoIPCall?, completion: @escaping () -> Void) {
        guard let push else {
            kit.reportEndedAtOnce(callID: nil, title: "Cordice", completion: completion)
            return
        }
        let title = describe?(push.conversationID).flatMap { $0.isDirect ? nil : $0.title }
            ?? push.callerName ?? users.user(push.callerID)?.name ?? "Cordice"
        if let c = incoming, c.id == push.callID {
            // Already ringing (UpdateCall came first): the same CallKit call is reported again.
            kit.reportIncoming(callID: c.id, title: incomingTitle(c), video: c.video, completion: completion)
            return
        }
        let me = myID
        if active != nil || incoming != nil || endedIDs.contains(push.callID) || (me != 0 && push.callerID == me)
            || !allowed(push.conversationID) {
            // Busy here, the call is already over, or (the launch build) a group call: report it and end it at once.
            kit.reportEndedAtOnce(callID: push.callID, title: title, completion: completion)
            return
        }
        var c = Cordice_V1_Call()
        c.id = push.callID
        c.conversationID = push.conversationID
        c.callerID = push.callerID
        c.video = push.video
        c.state = .ringing
        setPhase(.incoming(c))
        armTimeout(callID: c.id)
        CallsAudio.configure(speaker: false, video: c.video)
        kit.reportIncoming(callID: c.id, title: title, video: c.video, completion: completion)
        if push.callerID != 0 { users.ensure([push.callerID]) }
        Task { await reconcile() }
    }

    /// The launch build has calls one to one only: a call in a chat known to be a group, a channel
    /// or a server's doesn't ring (Android `allowed`). A chat the list doesn't know yet still rings.
    private func allowed(_ conversationID: Int64) -> Bool {
        !Launch.mvp || describe?(conversationID)?.personal != false
    }

    /// The person, or the group title for a group call.
    func incomingTitle(_ c: Cordice_V1_Call) -> String {
        if let info = describe?(c.conversationID), !info.isDirect { return info.title }
        return users.user(c.callerID)?.name ?? describe?(c.conversationID)?.title ?? "Cordice"
    }

    /// Nobody answers in time: the server ends it at 45 s; locally after 50 s in case that update is lost.
    private func armTimeout(callID: Int64) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000_000)
            guard !Task.isCancelled, let self else { return }
            switch self.phase {
            case .incoming(let c) where c.id == callID:
                self.dropIncoming(callID, reason: .unanswered)
            case .active(let a) where a.callID == callID && a.ringing:
                self.errorText = "Не ответили"
                let client = self.connection.client
                _ = try? await client.hangupCall(callID)
                await self.leaveRoom(quiet: false, showEnded: false)
            default:
                break
            }
        }
    }

    // MARK: Actions

    /// Calls someone in a DM / everyone in a group (from a voice channel: leaves it first).
    func startCall(conversationID: Int64, video: Bool) {
        let previous = active
        if let previous {
            if previous.conversationID == conversationID { openActive() }
            guard previous.isVoiceChannel, previous.conversationID != conversationID else { return }
        }
        guard incoming == nil else { return }
        ended = nil
        let my = nextAttempt()
        let info = describe?(conversationID)
        let title = info?.title ?? "Звонок"
        // At once: a second tap finds a call going and does nothing.
        setPhase(.active(CallsActive(
            conversationID: conversationID, callID: nil, serverID: nil, title: title,
            isDirect: info?.isDirect ?? false, peerUserID: info?.peerUserID,
            video: video, connecting: true, ringing: true, since: Date(),
            speaker: video, camera: false
        )))
        peers = [CallsPeer(userID: myID, isMe: true, speaking: false, hasVideo: false)]
        isFullScreen = true
        showRoomSheet = false
        manualAudio = false
        inRoom = false
        stopPolling()
        // The category first: CallKit activates the session with it.
        CallsAudio.configure(speaker: video, video: video)
        kit.startOutgoing(callID: nil, title: title, video: video)
        let client = connection.client
        let media = self.media
        Task {
            if let previous {
                // Moving out of the voice channel (the new join moves me on the server).
                if let id = previous.callID { _ = try? await client.hangupCall(id) }
                await media.disconnect()
            }
            micDenied = !(await CallsAudio.requestMic())
            guard attempt == my else { return }
            let c: Cordice_V1_Call
            do {
                c = try await client.startCall(conversationID: conversationID, video: video)
            } catch {
                guard attempt == my else { return }
                errorText = Self.message(error, fallback: "Не получилось позвонить", calls: true)
                await leaveRoom(quiet: true, showEnded: false)
                return
            }
            guard attempt == my else { return }
            // Busy (the other person is in another call) or ended at once: say why, no empty room.
            if c.state == .ended {
                rememberEnded(c.id)
                errorText = Self.endedText(c.endReason) ?? "Звонок завершён"
                await leaveRoom(quiet: true, showEnded: false)
                reloadHistorySoon()
                return
            }
            let ringing = c.state == .ringing
            if var a = active {
                a.callID = c.id
                a.ringing = ringing
                if !ringing { a.since = Date() }
                setPhase(.active(a))
            }
            if ringing { armTimeout(callID: c.id) }
            await join(my, conversationID: conversationID, serverID: nil)
        }
    }

    /// Joins a server voice channel (leaving the current room first).
    func joinVoiceChannel(serverID: Int64, channelID: Int64, name: String) {
        // The launch build has no voice channels.
        guard !Launch.mvp else { return }
        if let a = active, a.conversationID == channelID {
            showRoomSheet = true
            return
        }
        guard incoming == nil else { return }
        let previous = active
        let my = nextAttempt()
        timeout?.cancel()
        setPhase(.active(CallsActive(
            conversationID: channelID, callID: nil, serverID: serverID, title: name,
            isDirect: false, peerUserID: nil, video: false, connecting: true, ringing: false, since: Date(),
            speaker: false, camera: false
        )))
        peers = [CallsPeer(userID: myID, isMe: true, speaking: false, hasVideo: false)]
        isFullScreen = false
        manualAudio = false
        inRoom = false
        stopPolling()
        CallsAudio.configure(speaker: false)
        kit.startOutgoing(callID: nil, title: name, video: false)
        let client = connection.client
        let media = self.media
        Task {
            if let previous {
                if let id = previous.callID { _ = try? await client.hangupCall(id) }
                await media.disconnect()
            }
            micDenied = !(await CallsAudio.requestMic())
            guard attempt == my else { return }
            await join(my, conversationID: channelID, serverID: serverID)
        }
    }

    func accept() {
        guard incoming != nil else { return }
        kit.requestAnswer { [weak self] in self?.performAccept() }
    }

    func decline() {
        guard incoming != nil else { return }
        kit.requestEnd { [weak self] in self?.performEnd() }
    }

    /// «Завершить» / «Отмена» / «Выйти».
    func hangup() {
        guard active != nil else { return }
        kit.requestEnd { [weak self] in self?.performEnd() }
    }

    /// Decline and open the chat to answer with text (the view opens the chat).
    func declineWithText() -> Int64? {
        guard let c = incoming else { return nil }
        decline()
        return c.conversationID
    }

    func setMuted(_ muted: Bool) {
        guard active != nil else { return }
        kit.requestMute(muted) { [weak self] in self?.applyMuted(muted) }
    }

    func setDeafened(_ deaf: Bool) {
        guard var a = active else { return }
        a.deafened = deaf
        setPhase(.active(a))
        let media = self.media
        let client = connection.client
        let micOn = !(a.muted || deaf)
        Task {
            await media.setDeafened(deaf)
            await media.setMicrophone(micOn)
            try? await client.voiceUpdate(selfMute: a.muted || deaf, selfDeaf: deaf)
        }
    }

    func setSpeaker(_ on: Bool) {
        guard var a = active else { return }
        a.speaker = on
        setPhase(.active(a))
        CallsAudio.route(speaker: on)
    }

    /// Camera on / off in any call (also one that started as audio). A refused permission opens
    /// the «Нет доступа к камере» alert with the way to the Settings.
    func setCamera(_ on: Bool) {
        guard var a = active, !a.connecting, a.camera != on, !on || a.canVideo else { return }
        if on {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                break
            case .notDetermined:
                Task {
                    if await AVCaptureDevice.requestAccess(for: .video) {
                        setCamera(true)
                    } else {
                        cameraDenied = true
                    }
                }
                return
            default:
                cameraDenied = true
                return
            }
        }
        a.camera = on
        // Video goes to the speaker unless a headset / Bluetooth carries the sound.
        if on && !a.speaker && CallsAudio.routeIsReceiver {
            a.speaker = true
            CallsAudio.route(speaker: true)
        }
        setPhase(.active(a))
        let media = self.media
        let client = connection.client
        let my = attempt
        Task {
            do {
                try await media.setCamera(on)
                guard attempt == my else { return }
                try? await client.voiceUpdate(video: on)
            } catch {
                guard attempt == my else { return }
                if var now = active {
                    now.camera = false
                    setPhase(.active(now))
                }
                if AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
                    cameraDenied = true
                } else {
                    errorText = "Камера не включилась"
                }
            }
            refreshPeers()
        }
    }

    func flipCamera() {
        guard active?.camera == true else { return }
        let media = self.media
        Task { await media.flipCamera() }
    }

    /// The accessory / pill was tapped: the full call or the voice room sheet.
    func openActive() {
        guard let a = active else { return }
        if a.isVoiceChannel { showRoomSheet = true } else { isFullScreen = true }
    }

    // MARK: Performing (after CallKit, or directly)

    private func performAccept() {
        guard let c = incoming else { return }
        ended = nil
        timeout?.cancel()
        let my = nextAttempt()
        let info = describe?(c.conversationID)
        // Not known yet (a cold start from a VoIP push): drawn as a 1:1 call with the caller.
        let peer: Int64? = info == nil ? c.callerID : info?.peerUserID
        setPhase(.active(CallsActive(
            conversationID: c.conversationID, callID: c.id, serverID: nil, title: info?.title ?? incomingTitle(c),
            isDirect: info?.isDirect ?? true, peerUserID: peer,
            video: c.video, connecting: true, ringing: false, since: Date(),
            speaker: c.video, camera: false
        )))
        peers = [CallsPeer(userID: myID, isMe: true, speaking: false, hasVideo: false)]
        isFullScreen = true
        manualAudio = false
        inRoom = false
        // No CallKit call for it (the system refused the report): the app runs the audio itself.
        if !kit.has(callID: c.id) { audioWithoutCallKit() }
        let client = connection.client
        Task {
            // The microphone permission first: connecting without it publishes nothing.
            micDenied = !(await CallsAudio.requestMic())
            guard attempt == my else { return }
            do {
                let r = try await client.acceptCall(c.id)
                guard attempt == my else { return }
                if r.state == .ended {
                    rememberEnded(c.id)
                    errorText = "Звонок уже закончился"
                    await leaveRoom(quiet: true, showEnded: false)
                    return
                }
            } catch {
                guard attempt == my else { return }
                errorText = Self.message(error, fallback: "Звонок уже закончился", calls: false)
                kit.endCurrent(reason: .failed)
                await leaveRoom(quiet: true, showEnded: false)
                return
            }
            await join(my, conversationID: c.conversationID, serverID: nil)
        }
    }

    /// The system / in-app «Отклонить» or «Завершить».
    private func performEnd() {
        switch phase {
        case .incoming(let c):
            timeout?.cancel()
            setPhase(.idle)
            rememberEnded(c.id)
            let client = connection.client
            Task { _ = try? await client.declineCall(c.id) }
        case .active(let a):
            let client = connection.client
            Task {
                if let id = a.callID { _ = try? await client.hangupCall(id) }
                await leaveRoom(quiet: false, showEnded: true)
            }
        case .idle:
            break
        }
    }

    private func applyMuted(_ muted: Bool) {
        guard var a = active else { return }
        a.muted = muted
        setPhase(.active(a))
        let media = self.media
        let client = connection.client
        let micOn = !(muted || a.deafened)
        Task {
            await media.setMicrophone(micOn)
            try? await client.voiceUpdate(selfMute: muted || a.deafened)
        }
    }

    // MARK: Audio

    /// CallKit refused the call (or there is none for it): the app activates the session itself.
    private func audioWithoutCallKit() {
        guard let a = active else { return }
        manualAudio = true
        CallsAudio.activateManually(speaker: a.speaker, video: a.video)
        updateAlerts()
    }

    /// CallKit activated the session: the chosen output, the ring-back if it is time for it.
    private func audioActivated() {
        if let a = active { CallsAudio.route(speaker: a.speaker) }
        updateAlerts()
    }

    /// The speaker flag follows the real route (AirPods connected, the system picker, a headset).
    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
        guard var a = active else { return }
        if reason == .categoryChange {
            // Something re-set the category (it drops the override): keep the chosen output.
            CallsAudio.route(speaker: a.speaker)
            return
        }
        let speaker = CallsAudio.routeIsSpeaker
        guard a.speaker != speaker else { return }
        a.speaker = speaker
        setPhase(.active(a))
    }

    /// The ring-back while I call and nobody joined; the screen stays on while anyone shows video.
    private func updateAlerts() {
        var calling = false
        if let a = active, a.ringing, a.callID != nil, !a.connecting, !peers.contains(where: { !$0.isMe }) {
            calling = kit.audioActive || manualAudio
        }
        if calling { ringback.start() } else { ringback.stop() }
        let video = active.map { a in a.camera || peers.contains { !$0.isMe && $0.hasVideo } } ?? false
        if UIApplication.shared.isIdleTimerDisabled != video {
            UIApplication.shared.isIdleTimerDisabled = video
        }
    }

    // MARK: The room

    /// Connects the room for the active state set by start / accept / joinVoiceChannel (attempt `my`).
    private func join(_ my: Int, conversationID: Int64, serverID: Int64?) async {
        let client = connection.client
        let media = self.media
        do {
            let token = try await client.voiceToken(conversationID: conversationID)
            guard attempt == my, let before = active else { return }
            // A fresh X25519 pair for this connection; the room starts with E2EE on and stays
            // silent until the first epoch key arrives.
            let pubkey = keys.start(conversationID: conversationID, room: token.room, myUserID: myID)
            let cameraAllowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            let camera = before.video && token.canPublishVideo && cameraAllowed
            // A mute pressed while connecting stays.
            let micOn = !(before.muted || before.deafened) && !micDenied
            try await media.connect(url: token.url, token: token.token, microphone: micOn, camera: camera)
            guard attempt == my, var now = active else { return }
            inRoom = true
            now.connecting = false
            now.canVideo = token.canPublishVideo
            now.camera = camera
            if !now.ringing { now.since = Date() }
            setPhase(.active(now))
            if (now.muted || now.deafened) && micOn { await media.setMicrophone(false) }
            CallsAudio.route(speaker: now.speaker)
            if !now.ringing || serverID != nil { kit.reportConnected() }
            refreshPeers()
            startPolling()
            _ = try? await client.voiceJoin(conversationID: conversationID, selfMute: now.muted || now.deafened, selfDeaf: now.deafened)
            guard attempt == my else { return }
            // Without my key nobody can hand me the call key: no sound either way, so give up.
            guard await publishCallKey(conversationID: conversationID, pubkey: pubkey, attempt: my) else {
                guard attempt == my else { return }
                errorText = "Не получилось включить шифрование звонка"
                if let a = active, let id = a.callID, a.ringing { _ = try? await client.hangupCall(id) }
                kit.endCurrent(reason: .failed)
                await leaveRoom(quiet: false, showEnded: false)
                return
            }
            await loadRoomStates(conversationID: conversationID)
            guard attempt == my else { return }
            if camera { try? await client.voiceUpdate(video: true) }
            // A video call whose camera is not allowed yet: ask now (the call goes on as audio meanwhile).
            if before.video && token.canPublishVideo && !cameraAllowed { setCamera(true) }
        } catch {
            guard attempt == my else { return }
            errorText = Self.message(error, fallback: "Не получилось подключиться к звонку", calls: false)
            if let a = active, let id = a.callID, a.ringing { _ = try? await client.hangupCall(id) }
            kit.endCurrent(reason: .failed)
            await leaveRoom(quiet: true, showEnded: false)
        }
    }

    /// LiveKit lost / got back the media connection. A full reconnect: LiveKit told the server I
    /// left — I'm back (`voice.join` again).
    private func setReconnecting(_ on: Bool) {
        guard var a = active, a.reconnecting != on else { return }
        a.reconnecting = on
        setPhase(.active(a))
        guard !on else { return }
        let client = connection.client
        Task {
            _ = try? await client.voiceJoin(conversationID: a.conversationID, selfMute: a.muted || a.deafened, selfDeaf: a.deafened)
            await republishCallKey(conversationID: a.conversationID)
            if a.camera { try? await client.voiceUpdate(video: true) }
        }
    }

    // MARK: End-to-end keys

    /// `voice.publishCallKey` after `voice.join`, with a couple of retries. false: it never went through.
    private func publishCallKey(conversationID: Int64, pubkey: Data, attempt my: Int) async -> Bool {
        let client = connection.client
        for n in 0..<3 {
            do {
                try await client.publishCallKey(conversationID: conversationID, pubkey: pubkey)
                return true
            } catch {
                guard attempt == my, n < 2 else { return false }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard attempt == my else { return false }
            }
        }
        return false
    }

    /// After a reconnect the server may have lost my key (another node, a restart): same key again.
    private func republishCallKey(conversationID: Int64) async {
        guard keys.conversationID == conversationID, let pubkey = keys.pubkey else { return }
        try? await connection.client.publishCallKey(conversationID: conversationID, pubkey: pubkey)
        await loadRoomStates(conversationID: conversationID)
    }

    /// Everyone in my room as the server sees it now (with their call keys) → the key leader logic.
    private func loadRoomStates(conversationID: Int64) async {
        guard let list = try? await connection.client.voiceStates(conversationID: conversationID),
              keys.conversationID == conversationID else { return }
        var next = voiceStates.compactMapValues { states -> [Cordice_V1_VoiceState]? in
            let kept = states.filter { s in !list.contains { $0.userID == s.userID } && s.conversationID != conversationID }
            return kept.isEmpty ? nil : kept
        }
        if !list.isEmpty { next[conversationID] = list }
        voiceStates = next
        users.ensure(list.map(\.userID))
        keys.setMembers(list)
    }

    /// Sends a data message to everyone in my room, sealed with the current epoch key. Before
    /// the first key nothing is sent (there is no plaintext fallback).
    func sendRoomData(_ payload: Data, reliable: Bool = true) async -> Bool {
        guard let packet = keys.sealData(payload) else { return false }
        do {
            try await media.publish(sealed: packet, reliable: reliable)
            return true
        } catch {
            return false
        }
    }

    /// Leaves the room. `quiet`: no `voice.leave` (never joined, switching rooms, or the server
    /// removed me / my identity joined elsewhere).
    private func leaveRoom(quiet: Bool, showEnded: Bool) async {
        guard let a = active else { return }
        attempt += 1
        timeout?.cancel()
        stopPolling()
        let wasInRoom = inRoom
        inRoom = false
        kit.endCurrent(reason: .remoteEnded)
        setPhase(.idle)
        peers = []
        isFullScreen = false
        showRoomSheet = false
        updateAlerts()
        if showEnded && !a.isVoiceChannel && !a.ringing && !a.connecting {
            ended = CallsEnded(
                conversationID: a.conversationID, title: a.title, peerUserID: a.peerUserID,
                duration: Date().timeIntervalSince(a.since), video: a.video
            )
        }
        keys.stop()
        await media.disconnect()
        // With CallKit the system deactivates the session (didDeactivate); without it — here.
        if manualAudio {
            manualAudio = false
            CallsAudio.deactivateManually()
        }
        if !quiet && wasInRoom { try? await connection.client.voiceLeave() }
        if !a.isVoiceChannel { reloadHistorySoon() }
    }

    private func refreshPeers() {
        guard active != nil else { return }
        let next = media.peers(myID: myID)
        guard !next.isEmpty, next != peers else { return }
        let hadRemoteVideo = peers.contains { !$0.isMe && $0.hasVideo }
        peers = next
        users.ensure(next.filter { !$0.isMe }.map(\.userID))
        // The other side turned the camera on: the sound leaves the earpiece for the speaker once
        // (a headset / Bluetooth stays), like Telegram.
        if !hadRemoteVideo, next.contains(where: { !$0.isMe && $0.hasVideo }), var a = active, !a.speaker, CallsAudio.routeIsReceiver {
            a.speaker = true
            setPhase(.active(a))
            CallsAudio.route(speaker: true)
        }
        updateAlerts()
    }

    /// Speakers and tracks also come from LiveKit's delegate; polling keeps the ring honest
    /// if a delegate callback is missed.
    private func startPolling() {
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                self.refreshPeers()
            }
        }
    }

    private func stopPolling() {
        poller?.cancel()
        poller = nil
    }

    private static func message(_ error: Error, fallback: String, calls: Bool) -> String {
        if let e = error as? RpcError {
            if e.isConnectivity { return "Нет связи с сервером" }
            if e.isUpgradeRequired { return e.message.isEmpty ? "Обновите Cordice, чтобы звонить" : e.message }
            if calls && e.type == "FORBIDDEN" { return "Звонки этому человеку закрыты его настройками" }
            if e.type == "UNAVAILABLE" || e.code == 503 { return "Звонки сейчас недоступны" }
            if !e.message.isEmpty { return e.message }
        }
        return fallback
    }
}

#if DEBUG
extension CallManager {
    /// Demo mode (screenshots): a call screen without a media server.
    func demoPhase(_ p: CallsPhase) { phase = p }
}
#endif
