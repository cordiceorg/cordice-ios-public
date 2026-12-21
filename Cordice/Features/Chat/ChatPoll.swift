import CordiceKit
import SwiftUI

/// A poll inside a message: tap an option to vote; after voting — bars with shares; in a
/// public poll a tap on a result shows who chose it.
struct ChatPollContent: View {
    let message: ChatMessage
    let poll: Poll
    let store: ChatStore
    var onAccent: Bool
    var interactive = true
    var voters: (Int) -> Void = { _ in }
    @State private var picked: Set<Int> = []

    var body: some View {
        let ink: Color = onAccent ? .white : Cd.ink
        let faint: Color = onAccent ? Color.white.opacity(0.75) : Cd.inkFaint
        let voted = !(poll.chosen ?? []).isEmpty
        let results = voted || poll.closed
        VStack(alignment: .leading, spacing: 6) {
            emojiText(poll.question, font: .onest(15.5, .bold, relativeTo: .callout), size: 15.5)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(.onest(12.5, relativeTo: .caption))
                .foregroundStyle(faint)
                .padding(.bottom, 2)
            ForEach(Array(poll.options.enumerated()), id: \.offset) { i, option in
                optionRow(i, option, results: results, voted: voted, ink: ink, faint: faint)
            }
            if !results && poll.multiple && !picked.isEmpty {
                Button {
                    store.vote(message, options: picked.sorted())
                    picked = []
                } label: {
                    Text("Голосовать")
                        .font(.onest(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(onAccent ? Cd.accent : .white)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(onAccent ? Color.white : Cd.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            // Kept (inert) when not interactive: select mode must not change the bubble's height.
            if voted && !poll.closed {
                Button("Отменить голос") { store.vote(message, options: []) }
                    .font(.onest(13, .semibold, relativeTo: .footnote))
                    .foregroundStyle(faint)
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                    .allowsHitTesting(interactive)
            }
        }
        .frame(width: 240, alignment: .leading)
        .sensoryFeedback(.selection, trigger: poll.chosen ?? [])
    }

    private var subtitle: String {
        [
            poll.anonymous ? "Анонимный опрос" : "Опрос",
            poll.multiple ? "несколько ответов" : nil,
            "\(poll.voters) \(RuFormat.plural(poll.voters, "голос", "голоса", "голосов"))",
            poll.closed ? "завершён" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private func optionRow(_ i: Int, _ option: String, results: Bool, voted: Bool, ink: Color, faint: Color) -> some View {
        let count = poll.counts.indices.contains(i) ? poll.counts[i] : 0
        let share = poll.voters > 0 ? Double(count) / Double(poll.voters) : 0
        let mine = poll.chosen?.contains(i) == true
        let selected = picked.contains(i)
        return Button {
            guard interactive else { return }
            if results {
                if !poll.anonymous && count > 0 { voters(i) }
            } else if poll.multiple {
                if selected { picked.remove(i) } else { picked.insert(i) }
            } else {
                store.vote(message, options: [i])
            }
        } label: {
            HStack(spacing: 8) {
                    if !results && poll.multiple {
                        Image(systemName: selected ? "checkmark.square.fill" : "square")
                            // The empty mark stays an outline under «Иконки: Залитые» (root `.symbolVariant(.fill)`).
                            .symbolVariant(.none)
                            .font(.system(size: 16))
                            .foregroundStyle(selected ? (onAccent ? .white : Cd.accent) : faint)
                    }
                    emojiText(option, font: .onest(14.5, mine ? .bold : .medium, relativeTo: .subheadline), size: 14.5)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if mine {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(ink)
                    }
                    if results {
                        Text("\(Int((share * 100).rounded()))%")
                            .font(.onest(13.5, .bold, relativeTo: .footnote))
                            .monospacedDigit()
                            .foregroundStyle(ink)
                    }
                }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
            // The result share fills from the left, inside the option's own shape (no loose blob).
            .background(alignment: .leading) {
                if results && share > 0 {
                    Rectangle()
                        .fill(onAccent ? Color.white.opacity(0.22) : Cd.accentSoft)
                        .scaleEffect(x: CGFloat(share), y: 1, anchor: .leading)
                        .animation(.easeOut(duration: 0.5), value: share)
                }
            }
            .background(onAccent ? Color.white.opacity(0.12) : Cd.n4)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!interactive || (!results && poll.closed))
        .accessibilityLabel(results ? "\(option), \(Int((share * 100).rounded())) процентов" : option)
    }
}

/// «Новый опрос»: the question, 2–10 options, anonymous / several answers.
struct ChatPollCreateSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    @State private var question = ""
    @State private var options = ["", ""]
    @State private var anonymous = true
    @State private var multiple = false
    @State private var sending = false

    private var ready: Bool {
        !question.trimmingCharacters(in: .whitespaces).isEmpty
            && options.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count >= 2
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Вопрос") {
                    TextField("Вопрос", text: $question, axis: .vertical)
                        .lineLimit(1...3)
                        .onChange(of: question) { _, v in if v.count > 255 { question = String(v.prefix(255)) } }
                }
                Section("Варианты") {
                    ForEach(options.indices, id: \.self) { i in
                        TextField("Вариант \(i + 1)", text: Binding(
                            get: { options.indices.contains(i) ? options[i] : "" },
                            set: { v in
                                guard options.indices.contains(i) else { return }
                                options[i] = String(v.prefix(100))
                                if i == options.count - 1 && !v.trimmingCharacters(in: .whitespaces).isEmpty && options.count < 10 {
                                    options.append("")
                                }
                            }
                        ))
                    }
                }
                Section {
                    Toggle("Анонимный", isOn: $anonymous)
                    Toggle("Несколько ответов", isOn: $multiple)
                }
                .tint(Cd.accent)
            }
            .navigationTitle("Новый опрос")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Отправить") { send() }
                        .disabled(!ready || sending)
                }
            }
        }
    }

    private func send() {
        sending = true
        let list = options.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task {
            do {
                try await store.sendPoll(question: question, options: list, multiple: multiple, anonymous: anonymous)
                dismiss()
            } catch {
                sending = false
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// Who chose one option of a public poll.
struct ChatPollVotersSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    let message: ChatMessage
    let option: Int
    @State private var users: [Cordice_V1_User]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let users {
                    List(users, id: \.id) { u in
                        HStack(spacing: 12) {
                            Avatar(user: UserInfo(u), size: 40)
                            VStack(alignment: .leading, spacing: 1) {
                                emojiText(UserInfo(u).name, font: .cdHeadline).foregroundStyle(Cd.ink)
                                if !u.username.isEmpty {
                                    Text("@\(u.username)").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .overlay {
                        if users.isEmpty { EmptyStateView(symbol: "person.2", title: "Пока никто") }
                    }
                } else if let error {
                    EmptyStateView(symbol: "wifi.exclamationmark", title: "Не загрузилось", message: error)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(message.poll.flatMap { $0.options.indices.contains(option) ? $0.options[option] : nil } ?? "Голоса")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
        .task {
            do {
                users = try await store.pollVoters(message, option: option)
            } catch {
                self.error = userMessage(for: error)
            }
        }
    }
}
