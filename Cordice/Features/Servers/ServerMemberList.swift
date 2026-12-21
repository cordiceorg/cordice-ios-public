import CordiceKit
import SwiftUI
import UIKit

// Layer 15: the Discord-like member list — sections by hoisted role, then «В сети» / «Не в сети»;
// rows with the role-coloured (or gradient) name, the server tag chip, the custom status and the
// person's nameplate fading in from the right.

/// One section of the member list: «CONTENT CREATOR — 151», «В СЕТИ — 12», «НЕ В СЕТИ — 40».
struct SrvMemberSection: Identifiable {
    let id: String
    let title: String
    let members: [Cordice_V1_ServerMember]
}

@MainActor
enum SrvMemberGrouping {
    /// The name shown in the list: the server nick or the display name.
    static func name(_ m: Cordice_V1_ServerMember) -> String {
        m.hasNick && !m.nick.isEmpty ? m.nick : UserInfo(m.user).name
    }

    /// Online, idle and «не беспокоить» count as in the network.
    static func isOnline(_ status: Cordice_V1_PresenceStatus?) -> Bool {
        switch status {
        case .online?, .idle?, .dnd?: return true
        default: return false
        }
    }

    /// A section per hoisted role (highest `position` first; a member goes to their highest
    /// hoisted role), then the rest as «В сети» and «Не в сети». Inside a section: online first,
    /// then by name ignoring case.
    static func sections(
        _ members: [Cordice_V1_ServerMember],
        roles: [Cordice_V1_Role],
        online: (Int64) -> Bool
    ) -> [SrvMemberSection] {
        let hoisted = roles.filter { $0.hoist && !$0.isEveryone }.sorted { $0.position > $1.position }
        var onlineIDs: Set<Int64> = []
        for m in members where online(m.user.id) { onlineIDs.insert(m.user.id) }

        var byRole: [Int64: [Cordice_V1_ServerMember]] = [:]
        var on: [Cordice_V1_ServerMember] = []
        var off: [Cordice_V1_ServerMember] = []
        for m in members {
            if let role = hoisted.first(where: { m.roleIds.contains($0.id) }) {
                byRole[role.id, default: []].append(m)
            } else if onlineIDs.contains(m.user.id) {
                on.append(m)
            } else {
                off.append(m)
            }
        }

        func ordered(_ list: [Cordice_V1_ServerMember]) -> [Cordice_V1_ServerMember] {
            list
                .map { (m: $0, name: Self.name($0), on: onlineIDs.contains($0.user.id)) }
                .sorted { a, b in
                    if a.on != b.on { return a.on }
                    return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                }
                .map(\.m)
        }

        var out: [SrvMemberSection] = []
        for role in hoisted {
            if let list = byRole[role.id], !list.isEmpty {
                out.append(SrvMemberSection(id: "role-\(role.id)", title: role.name.uppercased(), members: ordered(list)))
            }
        }
        if !on.isEmpty { out.append(SrvMemberSection(id: "online", title: "В СЕТИ", members: ordered(on))) }
        if !off.isEmpty { out.append(SrvMemberSection(id: "offline", title: "НЕ В СЕТИ", members: ordered(off))) }
        return out
    }
}

/// The server tag next to a name: badge emoji + 2–4 letters on a translucent dark chip.
struct ServerTagChip: View {
    var tag: String
    var badge: String

    init(tag: String, badge: String) {
        self.tag = tag
        self.badge = badge
    }

    init(_ tag: UserTag) {
        self.init(tag: tag.tag, badge: tag.badge)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        HStack(spacing: 3) {
            if !badge.isEmpty {
                EmojiImage(badge, size: 13)
            }
            Text(verbatim: tag)
                .font(.onest(11.5, .bold, relativeTo: .caption2))
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Color.black.opacity(0.32), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Тег \(tag)")
    }
}

/// The nameplate art behind a row: fills the height, anchored right, the left part faded out
/// (transparent at 0 → ~55 % at 38 % → opaque at 70 %).
struct MemberNameplate: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            if let image, image.size.height > 0 {
                let h = geo.size.height
                let w = h * image.size.width / image.size.height
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: w, height: h)
                    .frame(width: geo.size.width, height: h, alignment: .trailing)
            }
        }
        .clipped()
        .mask {
            LinearGradient(
                stops: [
                    Gradient.Stop(color: Color.clear, location: 0),
                    Gradient.Stop(color: Color.black.opacity(0.55), location: 0.38),
                    Gradient.Stop(color: Color.black, location: 0.7),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            if let hit = RemoteImageCache.shared.cached(url, maxPixel: 960) {
                image = hit
                return
            }
            if let loaded = await RemoteImageCache.shared.image(url, maxPixel: 960) {
                withAnimation(Cd.Motion.base) { image = loaded }
            }
        }
    }
}

/// The row background: the list colour and, when the person wears one, their nameplate.
struct MemberRowBackground: View {
    var nameplate: URL?
    var online = true
    var base: Color = Cd.n1

    var body: some View {
        ZStack {
            base
            if let nameplate {
                MemberNameplate(url: nameplate)
                    .opacity(online ? 1 : 0.45)
            }
        }
    }
}

/// A member row's content (~58 pt): avatar with presence, the name in the role colour / gradient,
/// the tag chip; the custom status under it while online. Offline rows are dimmed.
struct MemberRowContent: View {
    var info: UserInfo
    var name: String
    var nameStyle: AnyShapeStyle?
    var presence: Cordice_V1_PresenceStatus?
    var online: Bool
    var status: String?
    var timedOut = false

    var body: some View {
        let plate = info.nameplateURL != nil
        HStack(spacing: 12) {
            Avatar(user: info, size: 40, presence: presence)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    emojiText(name, font: .cdHeadline)
                        .foregroundStyle(nameStyle ?? AnyShapeStyle(Cd.ink))
                        .lineLimit(1)
                    if let tag = info.tag {
                        ServerTagChip(tag)
                    }
                    if info.isBot {
                        Text("БОТ")
                            .font(.onest(10, .bold, relativeTo: .caption2))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Cd.accent, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    if timedOut {
                        Image(systemName: "clock.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Cd.warn)
                            .accessibilityLabel("Тайм-аут")
                    }
                }
                if online, let status {
                    emojiText(status, font: .cdFootnote)
                        .foregroundStyle(Cd.inkMuted)
                        .lineLimit(1)
                }
            }
            .shadow(color: plate ? Color.black.opacity(0.55) : .clear, radius: 2, x: 0, y: 1)
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 58)
        .opacity(online ? 1 : 0.45)
        .contentShape(Rectangle())
    }
}

/// A server member in the list (`members.getMembers` + the server's roles + presence).
struct ServerMemberListRow: View {
    @Environment(AppModel.self) private var app
    var member: Cordice_V1_ServerMember
    var roles: [Cordice_V1_Role]

    var body: some View {
        let info = UserInfo(member.user)
        let status = app.users.status(info.id)
        let online = SrvMemberGrouping.isOnline(status)
        let presence = app.users.presence[info.id]
        let custom = presence?.hasCustomStatus == true ? customStatusLine(presence?.customStatus) : nil
        MemberRowContent(
            info: info,
            name: SrvMemberGrouping.name(member),
            nameStyle: SrvRoleColor.nameStyle(member.roleIds, roles: roles),
            presence: status,
            online: online,
            status: custom,
            timedOut: member.hasTimeoutUntilMs && member.timeoutUntilMs > SrvFormat.nowMs
        )
    }
}
