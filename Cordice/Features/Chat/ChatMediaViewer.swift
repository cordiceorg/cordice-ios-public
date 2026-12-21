import AVKit
import CordiceKit
import SwiftUI
import UIKit

/// The window's top inset (status bar / Dynamic Island). Full-screen media screens ignore the top
/// safe area and pad their bars by this themselves: whatever the pager or the picture under them
/// does with the safe area, «×» and the rest always sit below the clock and stay tappable.
enum ChatScreenInsets {
    @MainActor static var top: CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        return window?.safeAreaInsets.top ?? 47
    }

    /// The window's width (a bubble's limits are counted from it).
    @MainActor static var width: CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        return window?.bounds.width ?? 390
    }
}

/// A message video in the system player. Layer 22: a `streamable` one (moov first) plays from its
/// short-lived URL at once; another one is played from the cache when it is there, and a small one
/// is fetched whole first (with the moov at the end AVPlayer would read the tail before the first
/// frame anyway); a big one still streams (AVPlayer seeks to the moov with Range requests).
struct ChatRemoteVideo: View {
    @Environment(AppModel.self) private var app
    let media: MediaRef
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else if failed {
                Text("Видео не загрузилось").font(.cdSubhead).foregroundStyle(.white.opacity(0.8))
            } else {
                ProgressView().tint(.white)
            }
        }
        .task {
            let url: URL?
            let client = app.connection.client
            if let local = media.localFile {
                url = local
            } else if !media.streamable && media.size > 0 && media.size <= Self.wholeFirstBytes {
                url = try? await MediaCache.shared.file(media, client: client)
            } else {
                url = try? await client.fileURL(fileID: media.fileID, reference: media.reference)
            }
            guard let url else {
                failed = true
                return
            }
            // A running call owns the session (`.playAndRecord`): leave it alone then.
            if AVAudioSession.sharedInstance().category != .playAndRecord {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            }
            let p = AVPlayer(url: url)
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
    }

    /// A video without the moov first up to this size is downloaded before it plays.
    static let wholeFirstBytes: Int64 = 20 * 1024 * 1024
}

/// A local video (before sending) in the system player.
struct ChatInlineVideo: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else {
                Color.black
            }
        }
        .onAppear { if player == nil { player = AVPlayer(url: url) } }
        .onDisappear { player?.pause() }
    }
}
