import CordiceKit
import Foundation
import Observation

/// A story being published: how far, or that it failed.
struct StoriesPosting: Equatable {
    var progress: Double
    var failed = false
}

/// Stories (layer 7), like Android `data/Stories.kt`: the feed of people with active stories
/// (mine first, unseen next), live updates, publishing (upload with `story: true`, then
/// `stories.post`), view marks, reactions and deleting.
@MainActor
@Observable
final class StoriesStore {
    private(set) var feed: [Cordice_V1_UserStories] = []
    private(set) var posting: StoriesPosting?
    /// The server answered `stories.getFeed` (layer 7 is there).
    private(set) var supported = false

    private let connection: Connection
    private let users: UserDirectory
    @ObservationIgnored private var reload: Task<Void, Never>?

    init(connection: Connection, users: UserDirectory) {
        self.connection = connection
        self.users = users
    }

    func hasStories(_ userID: Int64) -> Bool {
        feed.contains { $0.user.id == userID && !$0.stories.isEmpty }
    }

    func hasUnseen(_ userID: Int64) -> Bool {
        feed.first { $0.user.id == userID }.map { $0.hasUnseen_p || $0.stories.contains { !$0.seen } } ?? false
    }

    func stories(of userID: Int64) -> Cordice_V1_UserStories? {
        feed.first { $0.user.id == userID }
    }

    /// For the strip: me first, then people with unseen stories, then the rest (server order kept).
    var ordered: [Cordice_V1_UserStories] {
        let me = connection.myUserID
        let list = feed.filter { !$0.stories.isEmpty }
        let mine = list.filter { $0.user.id == me }
        let others = list.filter { $0.user.id != me }
        return mine + others.filter(\.hasUnseen_p) + others.filter { !$0.hasUnseen_p }
    }

    // MARK: Lifecycle

    func onAuthorized() {
        Task { await refresh() }
    }

    func apply(_ update: Cordice_V1_Update) {
        switch update.kind {
        case .story(let u)?:
            if u.deleted {
                remove(storyID: u.storyID)
            }
            refreshSoon()
        case .storyViews(let u)?:
            change(storyID: u.storyID) { s in
                s.viewCount = u.viewCount
                s.reactionCount = u.reactionCount
            }
        default:
            break
        }
    }

    func reset() {
        reload?.cancel()
        feed = []
        posting = nil
        supported = false
    }

    func refresh() async {
        // The launch build has no stories: the feed is never asked.
        guard !Launch.mvp else { return }
        do {
            let list = try await connection.client.storiesFeed()
            for us in list { users.remember(us.user) }
            feed = list
            supported = true
        } catch {}
    }

    private func refreshSoon() {
        reload?.cancel()
        reload = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    // MARK: Viewing

    /// Seen locally at once; the server gets `stories.markViewed`.
    func markViewed(_ story: Cordice_V1_Story) {
        guard !story.seen, story.ownerID != connection.myUserID else { return }
        change(storyID: story.id) { $0.seen = true }
        let client = connection.client
        Task { try? await client.markStoriesViewed([story.id]) }
    }

    /// ❤️ and friends; an empty emoji takes the reaction back.
    func react(_ story: Cordice_V1_Story, emoji: String) {
        change(storyID: story.id) { s in
            if emoji.isEmpty { s.clearMyReaction() } else { s.myReaction = emoji }
        }
        let client = connection.client
        Task { try? await client.reactStory(story.id, emoji: emoji) }
    }

    func delete(_ story: Cordice_V1_Story) async throws {
        try await connection.client.deleteStory(story.id)
        remove(storyID: story.id)
        refreshSoon()
    }

    func viewers(_ storyID: Int64) async throws -> Cordice_V1_StoryViewerList {
        let list = try await connection.client.storyViewers(storyID)
        for v in list.viewers { users.remember(v.user) }
        return list
    }

    /// Stories of someone not in the feed (opened from a profile).
    func load(userID: Int64) async -> Cordice_V1_UserStories? {
        guard let us = try? await connection.client.userStories(userID) else { return nil }
        users.remember(us.user)
        if !us.stories.isEmpty {
            if let i = feed.firstIndex(where: { $0.user.id == userID }) { feed[i] = us } else { feed.append(us) }
        }
        return us
    }

    // MARK: Publishing

    /// Uploads the file (`story: true`) and posts it; the strip shows the progress ring on «Моя».
    func post(
        file: URL, contentType: String, video: Bool, width: Int32, height: Int32, durationMs: Int32,
        caption: String?, audience: Cordice_V1_StoryAudience, periodHours: Int32, selected: [Int64]
    ) {
        posting = StoriesPosting(progress: 0)
        let client = connection.client
        Task {
            do {
                let uploader = Uploader(client: client)
                let meta = Uploader.Meta(
                    width: width > 0 ? width : nil,
                    height: height > 0 ? height : nil,
                    durationMs: video && durationMs > 0 ? durationMs : nil
                )
                let fileID = try await uploader.upload(
                    conversationID: 0, file: file, contentType: contentType, filename: file.lastPathComponent,
                    meta: meta, story: true
                ) { [weak self] p in
                    Task { @MainActor in
                        if self?.posting?.failed == false { self?.posting = StoriesPosting(progress: p * 0.95) }
                    }
                }
                var media = Cordice_V1_InputMedia()
                media.fileID = fileID
                if width > 0 { media.width = width }
                if height > 0 { media.height = height }
                if video && durationMs > 0 { media.durationMs = durationMs }
                _ = try await client.postStory(media: media, caption: caption, audience: audience, periodHours: periodHours, selected: selected)
                posting = nil
                try? FileManager.default.removeItem(at: file)
                await refresh()
            } catch {
                posting = StoriesPosting(progress: 0, failed: true)
            }
        }
    }

    func dismissFailed() {
        posting = nil
    }

    // MARK: Local edits

    private func change(storyID: Int64, _ edit: (inout Cordice_V1_Story) -> Void) {
        for i in feed.indices {
            if let j = feed[i].stories.firstIndex(where: { $0.id == storyID }) {
                edit(&feed[i].stories[j])
                feed[i].hasUnseen_p = feed[i].stories.contains { !$0.seen }
                return
            }
        }
    }

    private func remove(storyID: Int64) {
        var next = feed
        for i in next.indices {
            next[i].stories.removeAll { $0.id == storyID }
        }
        feed = next.filter { !$0.stories.isEmpty }
    }
}
