import CordiceKit
import SwiftUI
import UIKit

// Pieces shared by the server screens: dates, role colours, the colour picker, the invite and
// notification sheets.

enum SrvFormat {
    private static let ru = Locale(identifier: "ru_RU")

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = ru
        f.dateFormat = format
        return f
    }

    private static let monthYearF = formatter("MMMM yyyy")
    private static let dayMonthF = formatter("d MMM")
    private static let dayTimeF = formatter("d MMM, HH:mm")

    /// «марта 2025» — for «С марта 2025».
    static func monthYear(_ ms: Int64) -> String { monthYearF.string(from: Date(ms: ms)) }
    /// «12 сент.»
    static func dayMonth(_ ms: Int64) -> String { dayMonthF.string(from: Date(ms: ms)) }
    /// «12 сент., 21:14»
    static func dayTime(_ ms: Int64) -> String { dayTimeF.string(from: Date(ms: ms)) }

    static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// Time left of an invite: «6 дней», «12 часов», «40 мин», «навсегда», «истекла».
    static func left(_ invite: Cordice_V1_Invite) -> String {
        guard invite.hasExpiresAtMs, invite.expiresAtMs > 0 else { return "навсегда" }
        let ms = invite.expiresAtMs - nowMs
        if ms <= 0 { return "истекла" }
        let h = Int(ms / 3_600_000)
        if h >= 24 { return "\(h / 24) \(RuFormat.plural(h / 24, "день", "дня", "дней"))" }
        if h >= 1 { return "\(h) \(RuFormat.plural(h, "час", "часа", "часов"))" }
        return "\(max(1, Int(ms / 60_000))) мин"
    }

    static func members(_ n: Int) -> String {
        "\(n) \(RuFormat.plural(n, "участник", "участника", "участников"))"
    }

    /// The invite link to share (older servers may leave `url` empty).
    static func link(_ invite: Cordice_V1_Invite) -> String {
        invite.url.isEmpty ? "https://app.cordice.org/i/\(invite.code)" : invite.url
    }

    static func shortLink(_ invite: Cordice_V1_Invite) -> String {
        let l = link(invite)
        return l.hasPrefix("https://") ? String(l.dropFirst(8)) : l
    }
}

enum SrvRoleColor {
    /// Role colour presets (0 = no colour).
    static let presets: [Int32] = [0, 0xE5484D, 0xF08A24, 0xE0A526, 0x2FA85F, 0x14A3A3, 0x2F80ED, 0x7B61E8, 0xD8569A, 0x99AAB5]

    /// 0 — no colour; 1…8 — the avatar palette (older web clients wrote those); else 0xRRGGBB.
    static func color(_ value: Int32) -> Color? {
        if (1...8).contains(value) { return Cd.color(AvatarTone(serverColor: value)) }
        let rgb = UInt32(bitPattern: value) & 0xFFFFFF
        return rgb == 0 ? nil : Color(hex: rgb)
    }

    static func color(_ role: Cordice_V1_Role, fallback: Color = Cd.inkFaint) -> Color {
        color(role.color) ?? fallback
    }

    /// The role's name style: its colour, or (layer 15) a left-to-right gradient `color` → `color2`.
    static func style(_ role: Cordice_V1_Role) -> AnyShapeStyle? {
        style(color: role.color, color2: role.hasColor2 ? role.color2 : 0)
    }

    static func style(color: Int32, color2: Int32) -> AnyShapeStyle? {
        guard let c1 = Self.color(color) else { return nil }
        if let c2 = Self.color(color2) {
            return AnyShapeStyle(LinearGradient(colors: [c1, c2], startPoint: .leading, endPoint: .trailing))
        }
        return AnyShapeStyle(c1)
    }

    /// The member's highest role (by `position`) that has a colour.
    static func topColored(_ roleIDs: [Int64], roles: [Cordice_V1_Role]) -> Cordice_V1_Role? {
        roles
            .filter { !$0.isEveryone && $0.color != 0 && roleIDs.contains($0.id) }
            .max { $0.position < $1.position }
    }

    /// How the member's name is painted (nil — no coloured role: the plain ink).
    static func nameStyle(_ roleIDs: [Int64], roles: [Cordice_V1_Role]) -> AnyShapeStyle? {
        topColored(roleIDs, roles: roles).flatMap { style($0) }
    }
}

/// A role as a small coloured chip («● Модератор»).
struct ServerRoleChip: View {
    var role: Cordice_V1_Role

    var body: some View {
        let c = SrvRoleColor.color(role)
        HStack(spacing: 4) {
            Circle().fill(c).frame(width: 6, height: 6)
            Text(role.name).lineLimit(1)
        }
        .font(.onest(11, .semibold, relativeTo: .caption2))
        .foregroundStyle(c)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(c.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// The eight server colours (`avatar_color` 1…8).
struct ServerColorPicker: View {
    @Binding var selection: Int32

    var body: some View {
        HStack(spacing: 10) {
            ForEach(1...8, id: \.self) { (i: Int) in
                let value = Int32(i)
                let on = value == selection
                Button {
                    selection = value
                } label: {
                    Circle()
                        .fill(Cd.color(AvatarTone(serverColor: value)))
                        .frame(width: 30, height: 30)
                        .overlay(Circle().stroke(Cd.ink, lineWidth: on ? 2.5 : 0).padding(-3))
                        .scaleEffect(on ? 1.08 : 1)
                        .animation(Cd.Motion.base, value: on)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Цвет \(i)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// «Пригласить»: makes a 7-day link and shows it with QR, copy and the share sheet.
struct ServerInviteSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    let serverName: String
    @State private var invite: Cordice_V1_Invite?
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let invite {
                    let link = SrvFormat.link(invite)
                    QRCodeView(text: link)
                        .frame(maxWidth: 220)
                    Text(SrvFormat.shortLink(invite))
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .foregroundStyle(Cd.ink)
                        .textSelection(.enabled)
                    HStack(spacing: 10) {
                        Button {
                            UIPasteboard.general.string = link
                            copied = true
                        } label: {
                            Label(copied ? "Скопировано" : "Копировать", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                        if let url = URL(string: link) {
                            ShareLink(item: url, message: Text("Заходите на «\(serverName)» в Cordice")) {
                                Label("Поделиться", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.glassProminent)
                            .tint(Cd.accent)
                        }
                    }
                    .font(.cdHeadline)
                    Text("Ссылка действует 7 дней")
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                } else if let error {
                    EmptyStateView(symbol: "link.badge.plus", title: "Ссылка не создалась", message: error, actionTitle: "Повторить") {
                        Task { await make() }
                    }
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle("Пригласить")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
            .sensoryFeedback(.success, trigger: copied)
        }
        .task { if invite == nil { await make() } }
    }

    private func make() async {
        error = nil
        do {
            invite = try await app.connection.client.createInvite(serverID: serverID)
        } catch {
            self.error = userMessage(for: error)
        }
    }
}

/// Report reasons for people and servers (`moderation.report`).
enum ReportReasons {
    static let all: [Cordice_V1_ReportReason] = [.spam, .abuse, .porn, .sensitive, .impersonation, .illegal, .csam, .other]

    static func title(_ r: Cordice_V1_ReportReason) -> String {
        switch r {
        case .spam: return "Спам"
        case .abuse: return "Оскорбления и травля"
        case .impersonation: return "Выдаёт себя за другого"
        case .illegal: return "Незаконный контент"
        case .csam: return "Насилие над детьми"
        case .porn: return "Порнография"
        case .sensitive: return "Шокирующее без пометки"
        default: return "Другое"
        }
    }
}
