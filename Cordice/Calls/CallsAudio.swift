import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// The audio session and the microphone permission for calls.
///
/// The category is set by the app (LiveKit's automatic session configuration is off, see
/// `CallsMedia.useManualAudioSession()`) — before the CallKit transaction, so the session CallKit
/// activates is already right. CallKit activates / deactivates it; only a call without CallKit
/// (refused by the system) is activated and deactivated here (`activateManually`).
enum CallsAudio {
    /// `.playAndRecord` with `.voiceChat` (audio) or `.videoChat` (video: the speaker by default,
    /// tuned echo cancellation); the earpiece unless `speaker`.
    static func configure(speaker: Bool, video: Bool = false) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: video ? .videoChat : .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
        route(speaker: speaker)
    }

    /// Динамик ↔ трубка (headphones / AirPods keep the sound when they are connected).
    static func route(speaker: Bool) {
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(speaker ? .speaker : .none)
    }

    /// The sound goes to the built-in speaker now (the real route, not what was asked for).
    static var routeIsSpeaker: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }

    /// The sound goes to the earpiece (no speaker, headset or Bluetooth).
    static var routeIsReceiver: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInReceiver }
    }

    /// No CallKit for this call: the app activates the session and lets LiveKit's engine run.
    static func activateManually(speaker: Bool, video: Bool) {
        configure(speaker: speaker, video: video)
        try? AVAudioSession.sharedInstance().setActive(true)
        CallsMedia.audioSessionActivated()
    }

    /// The end of a call without CallKit (with CallKit the system deactivates the session).
    static func deactivateManually() {
        CallsMedia.audioSessionDeactivated()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    static var micAllowed: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    /// Asks once; false when the person said no (the call still goes on, «Нет доступа к микрофону»).
    static func requestMic() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// The ring-back tone for the caller while it rings and nobody joined (CallKit does not play one):
/// 425 Hz, 1 s on / 3 s off (the Russian / European tone), quiet, in the call's own session.
@MainActor
final class CallsRingback {
    private var player: AVAudioPlayer?

    var isPlaying: Bool { player != nil }

    func start() {
        guard player == nil, let p = try? AVAudioPlayer(data: Self.tone) else { return }
        p.numberOfLoops = -1
        p.volume = 0.35
        guard p.play() else { return }
        player = p
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// 4 s of 16-bit mono PCM at 8 kHz in a WAV container: 1 s of 425 Hz (soft edges), 3 s of silence.
    private static let tone: Data = {
        let rate = 8000
        let total = rate * 4
        let on = rate
        var samples = [Int16](repeating: 0, count: total)
        for i in 0..<on {
            let edge = min(1.0, Double(min(i, on - i)) / 200.0)
            samples[i] = Int16(sin(2 * Double.pi * 425 * Double(i) / Double(rate)) * 9000 * edge)
        }
        var data = Data()
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(total * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put32(36 + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); put32(16); put16(1); put16(1)
        put32(UInt32(rate)); put32(UInt32(rate * 2)); put16(2); put16(16)
        data.append(contentsOf: Array("data".utf8)); put32(bytes)
        for s in samples { put16(UInt16(bitPattern: s)) }
        return data
    }()
}

/// «Куда звук»: the system route picker (iPhone, AirPods, speaker…).
struct CallsRoutePicker: UIViewRepresentable {
    var tint: UIColor = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = tint
        view.activeTintColor = tint
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
