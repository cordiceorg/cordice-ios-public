import CordiceKit
import SwiftUI
import UIKit

/// «Перед отправкой» (MF-Chat-2, Android `PreSend.kt`): the picked photos / videos large, a strip
/// of thumbnails, «Сжать · 1,2 МБ» (off = send the originals as files), a caption, send.
struct ChatPreSendView: View {
    @Environment(\.dismiss) private var dismiss
    let batch: ChatPreSendBatch
    var initialCaption: String
    var onSend: ([ChatPickedItem], String, Bool) -> Void

    @State private var items: [ChatPickedItem] = []
    @State private var current: UUID?
    @State private var caption = ""
    @State private var compress = true
    @State private var previews: [UUID: UIImage] = [:]
    @FocusState private var captionFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Below the clock: the window's inset, not whatever safe area the pager leaves.
            topBar
                .padding(.top, ChatScreenInsets.top + 6)
            pager
                // The caption, the toggle and the strip ride on the keyboard, like the chat composer.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) {
                        if items.count > 1 { strip }
                        compressToggle
                            .padding(.vertical, 8)
                        captionRow
                            .padding(.horizontal, 10)
                            .padding(.bottom, 8)
                    }
                }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            if items.isEmpty {
                items = batch.items
                current = batch.items.first?.id
                caption = initialCaption
            }
        }
        .task {
            for item in batch.items where previews[item.id] == nil {
                if let image = await ChatMediaPrep.preview(item) { previews[item.id] = image }
            }
        }
    }

    private var index: Int {
        items.firstIndex { $0.id == current } ?? 0
    }

    private var topBar: some View {
        HStack {
            GlassIconButton(symbol: "xmark", label: "Закрыть", foreground: .white) { dismiss() }
            Spacer()
            if items.count > 1 {
                Text("\(index + 1) из \(items.count)")
                    .font(.onest(15, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }
            Spacer()
            GlassIconButton(symbol: "trash", label: "Убрать", foreground: .white) {
                guard items.count > 1 else {
                    dismiss()
                    return
                }
                let i = index
                items.remove(at: i)
                current = items[min(i, items.count - 1)].id
            }
        }
        .padding(.horizontal, 12)
    }

    /// The picked items one per page. A paging scroll view with pages of exactly the visible size
    /// (a page-style `TabView` reached under the bars, so a photo was fitted into a taller box and
    /// its top hid under «×»; it also didn't shrink for the keyboard).
    private var pager: some View {
        GeometryReader { geo in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(items) { item in
                        page(item)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .id(item.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            .scrollDisabled(items.count < 2)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private func page(_ item: ChatPickedItem) -> some View {
        if item.isVideo {
            ChatInlineVideo(url: item.url)
        } else if let image = previews[item.id] {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().tint(.white)
        }
    }

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    Button {
                        withAnimation { current = item.id }
                    } label: {
                        ZStack {
                            Color.white.opacity(0.1)
                            if let image = previews[item.id] {
                                Image(uiImage: image).resizable().scaledToFill()
                            }
                            if item.isVideo {
                                Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(.white)
                            }
                        }
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(current == item.id ? Color.white : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 10)
    }

    private var compressToggle: some View {
        let total = items.reduce(Int64(0)) { $0 + $1.size }
        return Button {
            compress.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: compress ? "photo" : "doc")
                    .font(.system(size: 13, weight: .semibold))
                Text(compress ? "Сжать · \(ChatFormat.size(total))" : "Оригиналом · \(ChatFormat.size(total))")
                    .font(.onest(13, .semibold, relativeTo: .footnote))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .cdGlassCapsule(tint: compress ? nil : Cd.accent, interactive: true)
        .sensoryFeedback(.selection, trigger: compress)
        .accessibilityHint("Без сжатия фото уйдут файлами")
    }

    private var captionRow: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Подпись", text: $caption, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.cdBody)
                    .foregroundStyle(.white)
                    .tint(Cd.accent)
                    .focused($captionFocused)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .cdGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
                Button {
                    onSend(items, caption, compress)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .cdGlass(Circle(), tint: Cd.accent, interactive: true)
                .accessibilityLabel("Отправить")
            }
        }
    }
}
