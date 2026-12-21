import CordiceKit
import SwiftUI
import UIKit

// The Telegram-like top of every profile (person, group, server): a cover, a perfect-circle (or
// rounded-square) avatar overlapping the cover's lower edge inside a ring of the card colour, the
// name with Twemoji, a subtitle and whatever goes under it (status chip…), then a row of equal
// action tiles.

/// The profile card. The avatar always keeps its own size (never squeezed into a pill).
struct ProfileHeaderCard<Extra: View>: View {
    var name: String
    var initials: String
    var tone: AvatarTone
    var avatarURL: URL?
    var coverURL: URL?
    var square: Bool
    var presence: Cordice_V1_PresenceStatus?
    var subtitle: String?
    var subtitleColor: Color
    /// A just-picked photo shown before the server has it.
    var localAvatar: UIImage?
    /// Story ring: nil = none, false = watched, true = something unseen.
    var storyUnseen: Bool?
    var avatarBusy: Bool
    var onAvatarTap: (() -> Void)?
    var extra: Extra

    private let coverHeight: CGFloat = 112
    private let avatarSize: CGFloat = 92
    private let ringWidth: CGFloat = 5
    private var outer: CGFloat { avatarSize + ringWidth * 2 }

    init(
        name: String,
        initials: String,
        tone: AvatarTone,
        avatarURL: URL?,
        coverURL: URL? = nil,
        square: Bool = false,
        presence: Cordice_V1_PresenceStatus? = nil,
        subtitle: String? = nil,
        subtitleColor: Color = Cd.inkFaint,
        localAvatar: UIImage? = nil,
        storyUnseen: Bool? = nil,
        avatarBusy: Bool = false,
        onAvatarTap: (() -> Void)? = nil,
        @ViewBuilder extra: () -> Extra
    ) {
        self.name = name
        self.initials = initials
        self.tone = tone
        self.avatarURL = avatarURL
        self.coverURL = coverURL
        self.square = square
        self.presence = presence
        self.subtitle = subtitle
        self.subtitleColor = subtitleColor
        self.localAvatar = localAvatar
        self.storyUnseen = storyUnseen
        self.avatarBusy = avatarBusy
        self.onAvatarTap = onAvatarTap
        self.extra = extra()
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                cover
                avatar
                    .padding(.top, coverHeight - outer / 2)
            }
            emojiText(name, font: .cdTitle)
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.top, 10)
                .padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.cdSubhead)
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
                    .padding(.horizontal, 16)
            }
            extra
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 16)
        .background(Cd.n2)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var cover: some View {
        LinearGradient(colors: [Cd.color(tone), Cd.accent], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(height: coverHeight)
            .frame(maxWidth: .infinity)
            .overlay {
                if let coverURL {
                    AsyncImage(url: coverURL, transaction: Transaction(animation: Cd.Motion.base)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        }
                    }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private var ringShape: AnyShape {
        square
            ? AnyShape(RoundedRectangle(cornerRadius: outer * 0.32, style: .continuous))
            : AnyShape(Circle())
    }

    @ViewBuilder
    private var avatarCore: some View {
        ZStack {
            if let localAvatar {
                Image(uiImage: localAvatar)
                    .resizable()
                    .scaledToFill()
                    .frame(width: avatarSize, height: avatarSize)
                    .clipShape(RoundedRectangle(cornerRadius: square ? avatarSize * 0.32 : avatarSize / 2, style: .continuous))
            } else {
                Avatar(initials: initials, tone: tone, size: avatarSize, square: square, url: avatarURL, presence: presence)
            }
            if avatarBusy {
                RoundedRectangle(cornerRadius: square ? avatarSize * 0.32 : avatarSize / 2, style: .continuous)
                    .fill(.black.opacity(0.35))
                    .frame(width: avatarSize, height: avatarSize)
                ProgressView().tint(.white)
            }
        }
        .frame(width: avatarSize, height: avatarSize)
        .padding(ringWidth)
        .background(Cd.n2, in: ringShape)
        .overlay {
            if let unseen = storyUnseen {
                let style = unseen
                    ? AnyShapeStyle(AngularGradient(colors: [Color(hex: 0x6462DC), Color(hex: 0xF27636), Color(hex: 0xE0A03A), Color(hex: 0x6462DC)], center: .center))
                    : AnyShapeStyle(Cd.n6)
                if square {
                    RoundedRectangle(cornerRadius: outer * 0.32, style: .continuous).strokeBorder(style, lineWidth: 3)
                } else {
                    Circle().strokeBorder(style, lineWidth: 3)
                }
            }
        }
        .frame(width: outer, height: outer)
        .fixedSize()
    }

    @ViewBuilder
    private var avatar: some View {
        if let onAvatarTap {
            Button(action: onAvatarTap) { avatarCore }
                .buttonStyle(.plain)
                .accessibilityLabel(storyUnseen != nil ? "Открыть истории" : name)
        } else {
            avatarCore
        }
    }
}

extension ProfileHeaderCard where Extra == EmptyView {
    init(
        name: String,
        initials: String,
        tone: AvatarTone,
        avatarURL: URL?,
        coverURL: URL? = nil,
        square: Bool = false,
        presence: Cordice_V1_PresenceStatus? = nil,
        subtitle: String? = nil,
        subtitleColor: Color = Cd.inkFaint,
        localAvatar: UIImage? = nil,
        storyUnseen: Bool? = nil,
        avatarBusy: Bool = false,
        onAvatarTap: (() -> Void)? = nil
    ) {
        self.init(
            name: name, initials: initials, tone: tone, avatarURL: avatarURL, coverURL: coverURL, square: square,
            presence: presence, subtitle: subtitle, subtitleColor: subtitleColor, localAvatar: localAvatar,
            storyUnseen: storyUnseen, avatarBusy: avatarBusy, onAvatarTap: onAvatarTap
        ) { EmptyView() }
    }
}

/// A custom status under the name: «🎧 Слушаю музыку» as a chip.
struct ProfileStatusChip: View {
    var emoji: String?
    var text: String?

    var body: some View {
        HStack(spacing: 6) {
            if let emoji, !emoji.isEmpty {
                EmojiImage(emoji, size: 16)
            }
            if let text, !text.isEmpty {
                emojiText(text, font: .cdSubhead)
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Cd.n3, in: Capsule())
        .padding(.top, 8)
        .padding(.horizontal, 16)
    }
}

/// One action of a profile row: what it shows and does.
struct ProfileAction: Identifiable {
    var symbol: String
    var title: String
    var action: () -> Void
    var id: String { title }
}

/// Написать · Звонок · Ещё — equal tiles: a fixed-size symbol and a one-line label that shrinks
/// to fit instead of wrapping, so every tile in the row has the same size at any text size.
struct ProfileActionRow: View {
    var actions: [ProfileAction]

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(actions) { a in
                    ProfileActionTile(symbol: a.symbol, title: a.title, action: a.action)
                }
            }
        }
    }
}

/// A single equal-width action tile.
struct ProfileActionTile: View {
    var symbol: String
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ProfileTileLabel(symbol: symbol, title: title)
        }
        .buttonStyle(.plain)
        .cdGlass(RoundedRectangle(cornerRadius: Cd.Radius.lg, style: .continuous), interactive: true)
        .accessibilityLabel(title)
    }
}

/// An equal-width tile that opens a menu («Ещё», «Без звука» → for how long).
struct ProfileMenuTile<Content: View>: View {
    var symbol: String
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        Menu {
            content
        } label: {
            ProfileTileLabel(symbol: symbol, title: title)
        }
        .buttonStyle(.plain)
        .cdGlass(RoundedRectangle(cornerRadius: Cd.Radius.lg, style: .continuous), interactive: true)
        .accessibilityLabel(title)
    }
}

/// Symbol over a one-line label that shrinks to fit (never wraps, never stretches the tile).
struct ProfileTileLabel: View {
    var symbol: String
    var title: String

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 24, height: 24)
            Text(title)
                .font(.onest(12.5, .semibold, relativeTo: .caption))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)
        }
        .foregroundStyle(Cd.accentInk)
        .padding(.horizontal, 4)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 62)
        .contentShape(RoundedRectangle(cornerRadius: Cd.Radius.lg, style: .continuous))
    }
}
