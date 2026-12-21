import CordiceKit
import SwiftUI

// Layer 19: one reply to several messages (web `ReplyDeck.tsx`, Android `QuoteDeck`). Over the composer
// the quotes are a deck: the counter flips through them, the chevron spreads them into a list where
// each one can be dropped. In a bubble the same deck: the counter flips, a quote jumps to its original.

struct ChatComposerReplyDeck: View {
    @Environment(AppModel.self) private var app
    let store: ChatStore
    @State private var at = 0
    @State private var open = false

    var body: some View {
        let all = [store.replyTo].compactMap { $0 } + store.replyMore
        let i = min(at, max(0, all.count - 1))
        HStack(alignment: open ? .top : .center, spacing: 10) {
            Image(systemName: "arrowshape.turn.up.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
            RoundedRectangle(cornerRadius: 1.5).fill(Cd.accent).frame(width: 3, height: open ? nil : 32)
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(all) { m in
                        HStack(spacing: 6) {
                            line(m)
                            Spacer(minLength: 0)
                            Button {
                                withAnimation(Cd.Motion.base) { store.removeReplyQuote(m) }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Cd.inkFaint)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Убрать цитату")
                        }
                    }
                }
            } else if all.indices.contains(i) {
                line(all[i], prefix: "Ответ ")
                Spacer(minLength: 0)
                Button {
                    withAnimation(Cd.Motion.base) { at = (i + 1) % all.count }
                } label: {
                    Text("\(i + 1)/\(all.count)")
                        .font(.onest(12, .bold, relativeTo: .caption))
                        .monospacedDigit()
                        .foregroundStyle(Cd.accentInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Cd.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Цитата \(i + 1) из \(all.count), следующая")
            }
            Button {
                withAnimation(Cd.Motion.base) { open.toggle() }
            } label: {
                Image(systemName: open ? "chevron.down" : "chevron.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Cd.inkMuted)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Свернуть цитаты" : "Все цитаты")
            Button {
                store.cancelComposerMode()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Cd.inkMuted)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Отменить ответ")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func line(_ m: ChatMessage, prefix: String = "") -> some View {
        VStack(alignment: .leading, spacing: 1) {
            let name = app.users.name(m.authorID)
            Text(prefix.isEmpty ? name : prefix + (store.isMine(m) ? "себе" : ChatFormat.nameDat(ChatFormat.firstName(name))))
                .font(.onest(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(Cd.accentInk)
                .lineLimit(1)
            Text(m.preview.isEmpty ? "Сообщение" : m.preview)
                .font(.onest(13, relativeTo: .footnote))
                .foregroundStyle(Cd.inkMuted)
                .lineLimit(1)
        }
    }
}

struct ChatQuoteDeck: View {
    @Environment(AppModel.self) private var app
    let quotes: [ReplyPreview]
    var onAccent: Bool
    var jump: (Int64) -> Void
    @State private var at = 0

    var body: some View {
        let i = at % max(1, quotes.count)
        let q = quotes[i]
        ZStack(alignment: .topTrailing) {
            ChatQuote(
                author: q.authorID.map { app.users.name($0) } ?? "Сообщение",
                text: q.deleted ? "Сообщение удалено" : (q.text.isEmpty ? "Сообщение" : q.text),
                onAccent: onAccent,
                trailingInset: 44
            )
            .id(i)
            .transition(.opacity.combined(with: .move(edge: .top)))
            .onTapGesture { jump(q.messageID) }
            Button {
                withAnimation(Cd.Motion.base) { at += 1 }
            } label: {
                Text("\(i + 1)/\(quotes.count)")
                    .font(.onest(11, .bold, relativeTo: .caption2))
                    .monospacedDigit()
                    .foregroundStyle(onAccent ? Color.white : Cd.accentInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(onAccent ? Color.white.opacity(0.22) : Cd.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(5)
            .accessibilityLabel("Цитата \(i + 1) из \(quotes.count), следующая")
        }
        // The cards under it: a deck, not one quote.
        .background(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(onAccent ? Color.white.opacity(0.08) : Cd.ink.opacity(0.04))
                .padding(.horizontal, 6)
                .offset(y: 4)
        }
        .padding(.bottom, 4)
    }
}
