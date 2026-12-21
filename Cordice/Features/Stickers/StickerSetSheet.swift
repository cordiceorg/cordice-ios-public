import CordiceKit
import SwiftUI

/// A sticker / custom-emoji set as a sheet (Telegram): its title, the grid, «Добавить N стикеров» or
/// «Убрать набор», «Поделиться» its link. Opened by tapping a sticker in a chat (then a tap on a
/// sticker sends it there), from the picker, the settings page and `crdc.xyz/addstickers/<name>`.
struct StickerSetSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var setID: Int64?
    /// Already loaded (a link's target, a search result): shown at once, refreshed if it lacks stickers.
    var initial: StickerSetItem?
    /// Sends a tapped sticker to the chat the sheet was opened from; nil — no sending.
    var onSend: ((StickerItem) -> Void)?

    @State private var set: StickerSetItem?
    @State private var failed = false
    @State private var busy = false

    init(setID: Int64? = nil, initial: StickerSetItem? = nil, onSend: ((StickerItem) -> Void)? = nil) {
        self.setID = setID
        self.initial = initial
        self.onSend = onSend
    }

    var body: some View {
        NavigationStack {
            Group {
                if let set {
                    grid(set)
                } else if failed {
                    ContentUnavailableView("Набор не найден", systemImage: "questionmark.square.dashed", description: Text("Возможно, его удалили"))
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(set?.title ?? "Стикеры")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Закрыть")
                }
                if let set, let url = URL(string: set.link), !set.link.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Поделиться")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let set {
                    action(set)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }
            .background(Cd.n1)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
    }

    private func grid(_ set: StickerSetItem) -> some View {
        let side: CGFloat = set.isEmoji ? 40 : 76
        let columns = [GridItem(.adaptive(minimum: side + 8), spacing: 6)]
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(set.countText + (set.official ? " · Cordice" : ""))
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)
                    .padding(.horizontal, 4)
                if set.stickers.isEmpty {
                    Text("В наборе пока пусто")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkFaint)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(set.stickers) { s in
                        Button {
                            tapped(s, in: set)
                        } label: {
                            StickerImage(sticker: s, side: side)
                                .frame(maxWidth: .infinity)
                                .frame(height: side + 8)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(onSend == nil || set.isEmoji)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func action(_ set: StickerSetItem) -> some View {
        let installed = app.stickers.loaded ? app.stickers.isInstalled(set.id) : set.installed
        if installed {
            SecondaryButton(title: "Убрать набор", role: .destructive) { toggle(set, install: false) }
                .disabled(busy)
        } else {
            PrimaryButton(title: set.addTitle, isLoading: busy) { toggle(set, install: true) }
        }
    }

    private func tapped(_ s: StickerItem, in set: StickerSetItem) {
        guard let onSend, !set.isEmoji else { return }
        onSend(s)
        dismiss()
    }

    private func load() async {
        app.stickers.loadIfNeeded()
        if let initial {
            set = initial
            if !initial.stickers.isEmpty || initial.count == 0 { return }
        }
        guard let id = setID ?? initial?.id else {
            if set == nil { failed = true }
            return
        }
        do {
            set = try await app.connection.client.stickerSet(id: id)
        } catch {
            if set == nil { failed = true }
        }
    }

    private func toggle(_ set: StickerSetItem, install: Bool) {
        busy = true
        Task {
            do {
                if install {
                    try await app.stickers.install(set)
                    app.showToast(set.isEmoji ? "Эмодзи «\(set.title)» добавлены" : "Набор «\(set.title)» добавлен")
                } else {
                    try await app.stickers.uninstall(set.id)
                    app.showToast("Набор «\(set.title)» убран", symbol: "trash")
                }
                self.set?.installed = install
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            busy = false
        }
    }
}
