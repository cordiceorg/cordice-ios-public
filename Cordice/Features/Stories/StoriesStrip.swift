import CordiceKit
import SwiftUI

/// The row at the top of «Чаты»: «Моя» with «+» (and the publishing ring), then people with
/// stories — unseen first, in the gradient ring.
struct StoriesStrip: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let stories = app.stories
        let me = app.connection.myUserID
        let others = stories.ordered.filter { $0.user.id != me }
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                StoriesMine()
                ForEach(others, id: \.user.id) { us in
                    StoriesPerson(stories: us)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
    }
}

private struct StoriesMine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let stories = app.stories
        let me = app.meUser.map(UserInfo.init)
        let hasMine = app.connection.myUserID.map { stories.hasStories($0) } ?? false
        let posting = stories.posting
        VStack(spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                StoriesRing(unseen: false) {
                    if let me {
                        Avatar(user: me, size: 58)
                    } else {
                        Avatar(initials: "Я", tone: AvatarTone(paletteIndex: 7), size: 58)
                    }
                }
                .overlay {
                    if let posting, !posting.failed {
                        Circle()
                            .trim(from: 0, to: max(0.05, posting.progress))
                            .stroke(Cd.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(Cd.Motion.base, value: posting.progress)
                    }
                }
                Button {
                    if posting?.failed == true {
                        stories.dismissFailed()
                    } else {
                        app.showStoryComposer = true
                    }
                } label: {
                    Image(systemName: posting?.failed == true ? "xmark" : "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(posting?.failed == true ? Cd.danger : Cd.accent, in: Circle())
                        .padding(3)
                        .background(Cd.n1, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(posting?.failed == true ? "Убрать неудачную публикацию" : "Новая история")
            }
            Text(posting?.failed == true ? "Ошибка" : (posting != nil ? "Публикуем…" : "Моя"))
                .font(.onest(12, .medium, relativeTo: .caption))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(posting?.failed == true ? Cd.danger : Cd.inkMuted)
        }
        .frame(width: 66)
        .contentShape(Rectangle())
        .onTapGesture {
            if hasMine, let id = app.connection.myUserID {
                app.storyViewerUser = id
            } else {
                app.showStoryComposer = true
            }
        }
        .contextMenu {
            Button {
                app.showStoryComposer = true
            } label: {
                Label("Новая история", systemImage: "plus.circle")
            }
            if hasMine, let id = app.connection.myUserID {
                Button {
                    app.storyViewerUser = id
                } label: {
                    Label("Смотреть мою историю", systemImage: "play.circle")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Моя история")
    }
}

private struct StoriesPerson: View {
    @Environment(AppModel.self) private var app
    let stories: Cordice_V1_UserStories

    var body: some View {
        let user = UserInfo(stories.user)
        let unseen = stories.hasUnseen_p
        Button {
            app.storyViewerUser = user.id
        } label: {
            VStack(spacing: 5) {
                StoriesRing(unseen: unseen) {
                    Avatar(user: user, size: 58)
                }
                emojiText(user.name.split(separator: " ").first.map(String.init) ?? user.name, font: .onest(12, unseen ? .semibold : .medium, relativeTo: .caption), size: 12)
                    .foregroundStyle(unseen ? Cd.ink : Cd.inkMuted)
                    .lineLimit(1)
            }
            .frame(width: 66)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("История: \(user.name)" + (unseen ? ", новая" : ""))
    }
}
