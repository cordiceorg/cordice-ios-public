import CordiceKit
import SwiftUI

/// «Архив» (layer 25, `dialogs.setArchived`): the chats I moved out of the list — pinned ones first,
/// then the newest. Swipe — back to the list or pin; a new message brings a chat with sound back by
/// itself (the server does the same).
struct ChatsArchiveView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let pinned = app.chats.pinned(archived: true)
        let rest = app.chats.chats.filter { $0.archived && !$0.isPinned }.sorted { $0.sortDate > $1.sortDate }
        List {
            if pinned.isEmpty && rest.isEmpty {
                EmptyStateView(mascot: "calm", title: "Архив пуст", message: "Смахните чат влево в списке и выберите «В архив»")
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(pinned + rest) { chat in
                Button {
                    app.open(ChatRoute(conversationID: chat.id, title: chat.title, kind: chat.kind, serverID: nil))
                } label: {
                    ChatsChatRow(chat: chat)
                }
                .chatsRowStyle()
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        run { try await app.chats.setPinned(chat.id, !chat.isPinned) }
                    } label: {
                        Label(chat.isPinned ? "Открепить" : "Закрепить", systemImage: chat.isPinned ? "pin.slash.fill" : "pin.fill")
                    }
                    .tint(Cd.success)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button {
                        run {
                            try await app.chats.setArchived([chat.id], false)
                            app.showToast("Чат вернулся из архива", symbol: "archivebox.fill")
                        }
                    } label: {
                        Label("Вернуть", systemImage: "tray.and.arrow.up.fill")
                    }
                    .tint(Cd.accent)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Cd.n1)
        .navigationTitle("Архив")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.chats.reload() }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await operation()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
