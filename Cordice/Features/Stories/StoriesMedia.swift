import AVFoundation
import CordiceKit
import SwiftUI
import UIKit

extension Cordice_V1_Story {
    var storiesIsVideo: Bool { media.kind == .video }

    /// The story's file as a message-style media reference (for `MediaCache`).
    var storiesMediaRef: MediaRef {
        MediaRef(
            kind: storiesIsVideo ? .video : .photo,
            fileID: media.fileID, reference: media.fileReference, contentType: media.contentType, size: media.size,
            width: Int(media.width), height: Int(media.height),
            durationMs: media.hasDurationMs ? Int(media.durationMs) : 0
        )
    }

    /// How long the segment runs: 6 s for a photo, the video's length (3–60 s).
    var storiesDuration: TimeInterval {
        if storiesIsVideo, media.hasDurationMs, media.durationMs > 0 {
            return min(60, max(3, Double(media.durationMs) / 1000))
        }
        return 6
    }

    /// «только что», «5 мин назад», «3 ч назад».
    var storiesAgo: String {
        let m = max(0, Int(Date().timeIntervalSince(Date(ms: createdAtMs)) / 60))
        if m < 1 { return "только что" }
        if m < 60 { return "\(m) мин назад" }
        return "\(m / 60) ч назад"
    }
}

/// The ring around a person with stories: a conic gradient while something is unseen, a thin
/// grey line once watched (`.st-r`).
struct StoriesRing<Content: View>: View {
    var unseen: Bool
    var size: CGFloat = 66
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            if unseen {
                Circle()
                    .strokeBorder(
                        AngularGradient(
                            colors: [Color(hex: 0x6462DC), Color(hex: 0xF27636), Color(hex: 0xE0A03A), Color(hex: 0x6462DC)],
                            center: .center
                        ),
                        lineWidth: 2.5
                    )
            } else {
                Circle().strokeBorder(Cd.n5, lineWidth: 1.25)
            }
            content
                .frame(width: size - 8, height: size - 8)
                .clipShape(Circle())
        }
        .frame(width: size, height: size)
    }
}

/// A story's photo or video, full bleed. Reports when it can start running (`onReady`).
struct StoriesMediaView: View {
    @Environment(AppModel.self) private var app
    let story: Cordice_V1_Story
    var paused: Bool
    var onReady: () -> Void = {}

    @State var image: UIImage?
    @State var player: AVPlayer?
    @State var failed = false

    var body: some View {
        ZStack {
            Color(hex: 0x121722)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let player {
                StoriesPlayerView(player: player)
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 26))
                    Text("История не загрузилась").font(.cdSubhead)
                }
                .foregroundStyle(.white.opacity(0.7))
            } else {
                ProgressView().tint(.white)
            }
        }
        .clipped()
        .task(id: story.id) { await load() }
        .onChange(of: paused) { _, p in
            if p { player?.pause() } else { player?.play() }
        }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        image = nil
        player?.pause()
        player = nil
        failed = false
        do {
            let url = try await source()
            if story.storiesIsVideo {
                let p = AVPlayer(url: url)
                p.actionAtItemEnd = .pause
                player = p
                if !paused { p.play() }
            } else {
                // Read and decoded off the main thread (a full-size story photo took a frame or more).
                let file: URL
                if url.isFileURL {
                    file = url
                } else {
                    let (tmp, _) = try await URLSession.shared.download(from: url)
                    file = tmp
                }
                guard let img = await MediaCache.decode(file) else { throw URLError(.cannotDecodeContentData) }
                if !url.isFileURL { try? FileManager.default.removeItem(at: file) }
                image = img
            }
            onReady()
        } catch {
            failed = true
            onReady()
        }
    }

    /// A public URL when the server gives one, otherwise the file by reference (cached).
    private func source() async throws -> URL {
        let m = story.media
        if m.hasURL, !m.url.isEmpty, let url = URL(string: m.url) { return url }
        return try await MediaCache.shared.file(story.storiesMediaRef, client: app.connection.client)
    }
}

/// AVPlayer in a layer that fills its frame.
struct StoriesPlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> StoriesPlayerLayerView {
        let view = StoriesPlayerLayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: StoriesPlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class StoriesPlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
