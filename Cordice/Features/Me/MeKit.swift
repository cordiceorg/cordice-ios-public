import CordiceKit
import SwiftUI
import UIKit

// Shared pieces of «Я» and its settings pages (Android `ui/settings/Kit.kt`): coloured SF Symbol
// tiles like the iOS Settings app, list styling on Cordice tokens, presence words and colours.

/// Tile colours of the Android settings kit (`Tile.*`).
enum MeTile {
    static let violet = Color(hex: 0x7B61E8)
    static let green = Color(hex: 0x2FA85F)
    static let blue = Color(hex: 0x3B82F6)
    static let gray = Color(hex: 0x7A7F8C)
    static let teal = Color(hex: 0x14A3A3)
    static let red = Color(hex: 0xE5484D)
    static let pink = Color(hex: 0xD9558F)
    static let sky = Color(hex: 0x2E8BE6)
    static let orange = Color(hex: 0xF08A24)
    static let amber = Color(hex: 0xE6A23C)
    static let lime = Color(hex: 0x59A84B)
}

/// A white SF Symbol on a rounded coloured square (29 pt, like Settings.app).
struct MeIconTile: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 29

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A settings row: tile, title, optional value on the right (used inside NavigationLink / Button).
struct MeRowLabel: View {
    var title: String
    var symbol: String
    var tint: Color
    var value: String? = nil
    var subtitle: String? = nil

    var body: some View {
        LabeledContent {
            if let value {
                Text(value)
                    .font(.cdCallout)
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(1)
            }
        } label: {
            HStack(spacing: 12) {
                MeIconTile(symbol: symbol, color: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.cdBody)
                        .foregroundStyle(Cd.ink)
                    if let subtitle {
                        Text(subtitle)
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
            }
        }
    }
}

/// A value row without a tile (inside a section): the title, the value in grey on the right
/// (`NavigationLink` adds the chevron). `subtitle` is a short hint under the title.
struct MeValueLabel: View {
    var title: String
    var value: String? = nil
    var subtitle: String? = nil
    var titleColor: Color = Cd.ink

    var body: some View {
        LabeledContent {
            if let value {
                Text(value)
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(1)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle)
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                }
            }
        }
    }
}

/// One choice of several, like iOS Settings: the title (and a hint), a tick in the accent on the
/// chosen one. Used instead of `Picker(.inline)` / `.menu` for settings choices.
struct MeCheckRow: View {
    var title: String
    var subtitle: String? = nil
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Cd.ink)
                    if let subtitle {
                        Text(subtitle)
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Cd.accentInk)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selected) { _, now in now }
    }
}

/// The spinner row a section shows while its values load.
struct MeLoadingRow: View {
    var body: some View {
        HStack { Spacer(); ProgressView(); Spacer() }
    }
}

/// A value that failed to load: «—», and a tap tries again (spec §5.5).
struct MeRetryRow: View {
    var title: String
    var retry: () -> Void

    var body: some View {
        Button(action: retry) {
            MeValueLabel(title: title, value: "—", subtitle: "Не загрузилось — нажмите, чтобы повторить")
        }
    }
}

extension View {
    /// Inset-grouped list on Cordice neutrals (rows are `meRow()`).
    func meListStyle() -> some View {
        self
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Cd.n1)
            .font(.cdBody)
            // Discord / the web: section headers in sentence case.
            .textCase(nil)
    }

    /// The raised row colour of grouped lists.
    func meRow() -> some View {
        listRowBackground(Cd.n2)
    }
}

/// My presence: the four statuses I can pick.
enum MePresence {
    static let options: [Cordice_V1_PresenceStatus] = [.online, .idle, .dnd, .invisible]

    static func title(_ s: Cordice_V1_PresenceStatus) -> String {
        switch s {
        case .idle: return "Отошёл"
        case .dnd: return "Не беспокоить"
        case .invisible: return "Невидимка"
        default: return "В сети"
        }
    }

    /// «@nick · в сети».
    static func word(_ s: Cordice_V1_PresenceStatus) -> String {
        switch s {
        case .idle: return "отошёл"
        case .dnd: return "не беспокоить"
        case .invisible: return "невидимка"
        default: return "в сети"
        }
    }

    static func color(_ s: Cordice_V1_PresenceStatus) -> Color {
        switch s {
        case .online: return Cd.success
        case .idle: return Cd.warn
        case .dnd: return Cd.danger
        default: return Cd.inkFaint
        }
    }

    static func symbol(_ s: Cordice_V1_PresenceStatus) -> String {
        switch s {
        case .idle: return "moon.fill"
        case .dnd: return "minus.circle.fill"
        case .invisible: return "eye.slash.fill"
        default: return "circle.fill"
        }
    }
}

/// «4 сеанса», «12,4 МБ», «Тихо 23:00–08:00».
enum MeFormat {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func minutes(_ m: Int32) -> String {
        String(format: "%02d:%02d", Int(m) / 60, Int(m) % 60)
    }

    /// Settings «Последняя активность»: «Сегодня в 14:20», «12 сентября в 09:01».
    static func when(_ ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(ms: ms)
        return "\(RuFormat.day(date)) в \(RuFormat.time(date))"
    }

    /// The link to a profile: the server's template (`https://crdc.xyz/alina`), see `CordiceLinks`.
    static func profileLink(_ username: String) -> String {
        CordiceLinks.profileURL(username)
    }

    /// «Системная», «Светлая», «Тёмная», «AMOLED».
    @MainActor
    static func themeName(_ app: AppModel) -> String {
        if app.appearance == .dark && Appearance.amoled { return "AMOLED" }
        switch app.appearance {
        case .system: return "Системная"
        case .dark: return "Тёмная"
        case .light: return "Светлая"
        }
    }

    /// «22:00–8:00» (the end without a leading zero, like the board).
    static func hours(_ n: Cordice_V1_NotifySettings) -> String {
        let end = Int(n.dndEndMinute)
        return "\(minutes(n.dndStartMinute))–\(end / 60):\(String(format: "%02d", end % 60))"
    }

    /// «Тихо ночью» for an over-midnight schedule, otherwise «Тихо …» with the hours; nil when off.
    static func quietWord(_ n: Cordice_V1_NotifySettings) -> String? {
        guard n.dndEnabled else { return nil }
        if n.dndEndMinute < n.dndStartMinute { return "Тихо ночью" }
        return "Тихо \(hours(n))"
    }

    /// «+998 90 123-45-67» for an Uzbek / Russian number; anything else as is.
    static func phone(_ v: String) -> String {
        let d = Array(v.filter(\.isNumber))
        func part(_ a: Int, _ b: Int) -> String { String(d[a..<b]) }
        if v.hasPrefix("+998") && d.count == 12 {
            return "+998 \(part(3, 5)) \(part(5, 8))-\(part(8, 10))-\(part(10, 12))"
        }
        if v.hasPrefix("+7") && d.count == 11 {
            return "+7 \(part(1, 4)) \(part(4, 7))-\(part(7, 9))-\(part(9, 11))"
        }
        return v
    }
}

/// My current profile (raw user when the connection told us, else the cached one).
struct MeIdentity {
    var id: Int64
    var name: String
    var username: String
    var tone: AvatarTone
    var avatarURL: URL?
    var coverURL: URL?
    var bio: String

    @MainActor
    init?(_ app: AppModel) {
        if let u = app.meUser {
            let info = UserInfo(u)
            id = u.id
            name = info.name
            username = u.username
            tone = info.tone
            avatarURL = info.avatarURL
            coverURL = u.hasCoverURL ? URL(string: u.coverURL) : nil
            bio = u.hasBio ? u.bio : ""
        } else if let p = app.me {
            id = p.id
            name = p.name
            username = p.username
            tone = AvatarTone(paletteIndex: p.palette)
            avatarURL = nil
            coverURL = nil
            bio = ""
        } else {
            return nil
        }
    }

    var initials: String { RuFormat.initials(name) }
}

/// The cover strip: the person's colours as a gradient, the photo on top when there is one.
struct MeCover: View {
    var url: URL?
    var tone: AvatarTone
    var height: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(colors: [Cd.accent, Color(hex: 0xD9558F), Cd.color(tone)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// Copies to the clipboard with a toast.
@MainActor
func meCopy(_ text: String, app: AppModel, toast: String = "Скопировано") {
    UIPasteboard.general.string = text
    app.showToast(toast, symbol: "doc.on.doc.fill")
}
