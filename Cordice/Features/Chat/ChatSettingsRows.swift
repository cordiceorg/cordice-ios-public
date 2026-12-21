import CordiceKit
import SwiftUI

// A chat's profile screen speaks one visual language for its rows (the web's 0dbd006 / 288d916 /
// a711315, `ChatInfoPanel`): the look says what a tap does —
//   • a switch — the whole row toggles;
//   • a value + ⌃⌄ — a small menu of choices in place (Уведомления, Без звука);
//   • a value + › — a dialog (here a sheet) with the choice and its conditions, for what affects the
//     other side or can't be undone: Автоудаление, Запрет пересылки, Заблокировать;
//   • red text — an action (Заблокировать, Пожаловаться, Удалить чат).
// People who can't change a setting get the same dialog read-only («Понятно»).

/// One row of a chat's profile: a Phosphor icon without a tile, the label, an optional value and what
/// a tap does at the end. 48 pt like the web's grouped cards.
struct ChatPanelRow: View {
    enum Trailing {
        case none
        /// › — opens a dialog or another screen.
        case chevron
        /// ⌃⌄ — a menu of choices in place.
        case menu
    }

    var icon: String
    var title: String
    var value: String?
    var trailing: Trailing = .chevron
    var danger = false

    var body: some View {
        HStack(spacing: 14) {
            PhIcon(icon, size: 20)
                .foregroundStyle(danger ? Cd.danger : Cd.inkMuted)
                .frame(width: 24)
            Text(title)
                .font(.cdBody)
                .foregroundStyle(danger ? Cd.danger : Cd.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.cdBody)
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(1)
            }
            switch trailing {
            case .none:
                EmptyView()
            case .chevron:
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Cd.ink4)
            case .menu:
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Cd.ink4)
            }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The conditions under a consequential choice: one quiet line each, with an icon (the web's `Terms`).
struct ConsequenceTerms: View {
    struct Item: Hashable {
        var icon: String
        var text: String
    }

    var items: [Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    PhIcon(item.icon, size: 18)
                        .foregroundStyle(Cd.inkFaint)
                        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 4 }
                    Text(item.text)
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The frame of every such dialog: title and description on top, the body, then the buttons
/// (secondary «Отмена» / primary, or a single «Понятно» when read-only). A sheet that hugs its content.
struct ConsequenceSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    var title: String
    var description: String?
    var primary: String?
    var primaryRole: ButtonRole?
    var busy = false
    var primaryDisabled = false
    var onPrimary: () -> Void = {}
    @ViewBuilder var content: Content

    @State private var height: CGFloat = 420

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.cdTitle3)
                    .foregroundStyle(Cd.ink)
                if let description {
                    Text(description)
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
            HStack(spacing: 10) {
                if let primary {
                    SecondaryButton(title: "Отмена") { dismiss() }
                    Button(role: primaryRole) {
                        onPrimary()
                    } label: {
                        Text(busy ? "Сохраняем…" : primary)
                            .font(.onest(16, .semibold, relativeTo: .headline))
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(primaryRole == .destructive ? Cd.danger : Cd.accent)
                    .disabled(busy || primaryDisabled)
                } else {
                    SecondaryButton(title: "Понятно") { dismiss() }
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 + 24 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Cd.n2)
    }
}

// MARK: - Автоудаление

enum ChatTTL {
    static let steps = [0, 86_400, 604_800, 2_592_000]

    static func label(_ sec: Int) -> String {
        switch sec {
        case 0: return "Выкл"
        case 86_400: return "1 день"
        case 604_800: return "1 неделя"
        case 2_592_000: return "1 месяц"
        default: return after(sec)
        }
    }

    /// «через неделю»; an unknown value (an older / newer server) in hours or days.
    static func after(_ sec: Int) -> String {
        switch sec {
        case 86_400: return "через день"
        case 604_800: return "через неделю"
        case 2_592_000: return "через месяц"
        default: return sec < 86_400 ? "через \(max(1, Int((Double(sec) / 3600).rounded()))) ч" : "через \(Int((Double(sec) / 86_400).rounded())) дн."
        }
    }

    static func hint(_ sec: Int) -> String {
        switch sec {
        case 0: return "Сообщения хранятся, пока их не удалят"
        case 86_400: return "Для быстрых договорённостей"
        case 604_800: return "Неделя на то, чтобы прочитать и сохранить нужное"
        case 2_592_000: return "Месяц переписки, потом чат очищается сам"
        default: return ""
        }
    }
}

/// «Автоудаление»: the current period and › — the period is chosen in a sheet that spells out what
/// happens (for everyone, it covers messages already sent, gone for good) and applies on «Сохранить».
/// Hidden when it's off and I can't change it.
struct ChatAutoDeleteRow: View {
    @Environment(AppModel.self) private var app
    let conversationID: Int64
    var ttl: Int
    var canChange: Bool
    var onSaved: (Int) -> Void = { _ in }

    @State private var open = false

    var body: some View {
        if canChange || ttl != 0 {
            Button {
                open = true
            } label: {
                ChatPanelRow(icon: "timer", title: "Автоудаление", value: ChatTTL.label(ttl))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Открыть настройку")
            .sheet(isPresented: $open) {
                ChatAutoDeleteSheet(conversationID: conversationID, ttl: ttl, canChange: canChange, onSaved: onSaved)
            }
        }
    }
}

private struct ChatAutoDeleteSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationID: Int64
    let ttl: Int
    var canChange: Bool
    var onSaved: (Int) -> Void

    @State private var pick = 0
    @State private var busy = false

    var body: some View {
        ConsequenceSheet(
            title: "Автоудаление",
            description: canChange
                ? "Каждое сообщение в этом чате исчезнет само, когда станет старше выбранного срока."
                : "В этом чате сообщения исчезают сами. Изменить срок могут только администраторы.",
            primary: canChange ? "Сохранить" : nil,
            busy: busy,
            primaryDisabled: pick == ttl,
            onPrimary: save
        ) {
            if canChange {
                VStack(spacing: 0) {
                    ForEach(ChatTTL.steps, id: \.self) { step in
                        if step != ChatTTL.steps.first {
                            Rectangle().fill(Cd.line).frame(height: 1).padding(.leading, 14)
                        }
                        option(step)
                    }
                }
                .background(Cd.n3, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .sensoryFeedback(.selection, trigger: pick)
            }
            ConsequenceTerms(items: [
                .init(icon: "users", text: "Сообщения исчезают у всех участников чата, не только у тебя"),
                .init(icon: "clock", text: "Касается и уже отправленных: всё, что старше срока, исчезнет почти сразу после включения"),
                .init(icon: "arrow-u-up-left", text: "Исчезнувшие сообщения не вернуть — сохрани важное заранее"),
            ])
        }
        .onAppear { pick = ttl }
    }

    private func option(_ step: Int) -> some View {
        let on = pick == step
        return Button {
            pick = step
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(ChatTTL.label(step))
                        .font(.onest(15, .medium, relativeTo: .body))
                        .foregroundStyle(Cd.ink)
                    Text(ChatTTL.hint(step))
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                }
                Spacer(minLength: 8)
                ZStack {
                    Circle()
                        .strokeBorder(Cd.inkFaint, lineWidth: 2)
                        .opacity(on ? 0 : 1)
                    if on {
                        Circle().fill(Cd.accent)
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 20, height: 20)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }

    private func save() {
        guard pick != ttl, !busy else { return dismiss() }
        let client = app.connection.client
        let value = pick
        busy = true
        Task {
            defer { busy = false }
            do {
                try await client.setChatOptions(conversationID: conversationID, messageTTL: value)
                await app.chats.reload()
                onSaved(value)
                app.showToast(value == 0 ? "Автоудаление выключено" : "Сообщения исчезают у всех \(ChatTTL.after(value))", symbol: "timer")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

// MARK: - Запрет пересылки

/// «Запрет пересылки»: Вкл / Выкл and › — the sheet lists what it blocks (forwarding, copying text,
/// saving media), that it applies to everyone including me, then «Запретить» / «Разрешить пересылку».
/// Hidden when it's off and I can't change it.
struct ChatNoForwardsRow: View {
    let conversationID: Int64
    var on: Bool
    var canChange: Bool
    var onSaved: (Bool) -> Void = { _ in }

    @State private var open = false

    var body: some View {
        if canChange || on {
            Button {
                open = true
            } label: {
                ChatPanelRow(icon: "copy-simple", title: "Запрет пересылки", value: on ? "Вкл" : "Выкл")
            }
            .buttonStyle(.plain)
            .accessibilityHint("Открыть настройку")
            .sheet(isPresented: $open) {
                ChatNoForwardsSheet(conversationID: conversationID, on: on, canChange: canChange, onSaved: onSaved)
            }
        }
    }
}

private struct ChatNoForwardsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationID: Int64
    let on: Bool
    var canChange: Bool
    var onSaved: (Bool) -> Void

    @State private var busy = false

    var body: some View {
        ConsequenceSheet(
            title: on ? "Пересылка запрещена" : "Запретить пересылку",
            description: on
                ? "Сообщения из этого чата нельзя вынести за его пределы."
                : "Сообщения из этого чата нельзя будет вынести за его пределы.",
            primary: canChange ? (on ? "Разрешить пересылку" : "Запретить") : nil,
            busy: busy,
            onPrimary: { set(!on) }
        ) {
            ConsequenceTerms(items: [
                .init(icon: "arrow-bend-up-right", text: "Нельзя переслать сообщения в другие чаты"),
                .init(icon: "copy", text: "Нельзя скопировать текст сообщений"),
                .init(icon: "download-simple", text: "Нельзя сохранить фото, видео и файлы из чата"),
                .init(icon: "users", text: canChange
                    ? "Действует для всех в чате, включая тебя; снять запрет можно в любой момент"
                    : "Действует для всех в чате; изменить могут только администраторы"),
            ])
        }
    }

    private func set(_ value: Bool) {
        let client = app.connection.client
        busy = true
        Task {
            defer { busy = false }
            do {
                try await client.setNoForwards(conversationID: conversationID, enabled: value)
                await app.chats.reload()
                onSaved(value)
                app.showToast(value ? "Пересылка запрещена" : "Пересылка разрешена", symbol: value ? "lock.fill" : "lock.open.fill")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

// MARK: - Заблокировать

/// «Заблокировать X?» as a sheet: what blocking does, then the red action (the web's `BlockDialog`).
struct BlockUserSheet: View {
    var name: String
    var onBlock: () -> Void

    var body: some View {
        ConsequenceSheet(
            title: "Заблокировать \(name)?",
            primary: "Заблокировать",
            primaryRole: .destructive,
            onPrimary: onBlock
        ) {
            ConsequenceTerms(items: [
                .init(icon: "prohibit", text: "\(name) не сможет писать и звонить тебе"),
                .init(icon: "eye-slash", text: "Его сообщения на общих серверах и заявки в друзья скроются"),
                .init(icon: "bell-slash", text: "\(name) не узнает о блокировке"),
                .init(icon: "arrow-u-up-left", text: "Разблокировать можно в любой момент — в профиле или в чате"),
            ])
        }
    }
}
