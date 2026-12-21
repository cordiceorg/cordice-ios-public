import SwiftUI

/// The emoji picker, Discord-style (Android `ui/emoji/EmojiPicker.kt`): search (Russian and
/// English), skin tone, «Часто используемые», every category with a header, and the category bar
/// to jump between them. `selected` marks emoji already chosen (my reactions). With `onBackspace`
/// a «стёрка» sits at the end of the category bar (tap = one emoji or letter, hold = repeat).
/// The grid fills the width: as many columns of ~42 pt cells as fit, one cell size for every row
/// (recents, categories, search). `categoriesOnTop`: the category icons are a slim strip under the
/// search field (the chat's panel keeps a single bar at the bottom — its own tabs).
struct EmojiPicker: View {
    let onPick: (String) -> Void
    let onBackspace: (() -> Void)?
    let selected: Set<String>
    let categoriesOnTop: Bool

    init(onPick: @escaping (String) -> Void, onBackspace: (() -> Void)? = nil, selected: Set<String> = [], categoriesOnTop: Bool = false) {
        self.onPick = onPick
        self.onBackspace = onBackspace
        self.selected = selected
        self.categoriesOnTop = categoriesOnTop
    }

    /// The cell a grid aims for; the real one is the width shared out evenly.
    private static let targetCell: CGFloat = 42
    private static let toneSamples = ["👋", "👋🏻", "👋🏼", "👋🏽", "👋🏾", "👋🏿"]
    private static let icons: [String: String] = [
        "recent": "clock", "people": "face.smiling", "nature": "pawprint", "food": "fork.knife",
        "activities": "gamecontroller", "travel": "car", "objects": "lightbulb", "symbols": "heart",
        "flags": "flag",
    ]

    @State private var pack: EmojiPack?
    @State private var query = ""
    @State private var toneOpen = false
    @State private var tone = EmojiPack.storedTone
    @State private var recents = EmojiPack.storedRecents
    @State private var sections: [EmojiPickerSection] = []
    @State private var rows: [EmojiPickerRow] = []
    @State private var rowSection: [String: Int] = [:]
    @State private var found: [EmojiPickerRow]?
    @State private var position: String?
    @State private var picks = 0
    /// Columns and the cell's side, from the grid's width (`layout(width:)`).
    @State private var columns = 8
    @State private var cellSide: CGFloat = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.emojiSearchFocused) private var searchFocusBinding

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if categoriesOnTop && pack != nil && found == nil {
                categoryBar
            }
            ZStack {
                if pack == nil {
                    ProgressView()
                } else if let found {
                    if found.isEmpty {
                        Text("Ничего не нашлось")
                            .font(.cdSubhead)
                            .foregroundStyle(Cd.inkFaint)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(found) { row in rowView(row) }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                        }
                        .scrollDismissesKeyboard(.immediately)
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in rowView(row) }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 6)
                        .padding(.bottom, 4)
                    }
                    .scrollPosition(id: $position, anchor: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { layout(width: $0) }
            if !categoriesOnTop && pack != nil && found == nil {
                categoryBar
            }
        }
        .sensoryFeedback(.selection, trigger: picks)
        .task {
            if pack == nil {
                let loaded = await Task.detached(priority: .userInitiated) { EmojiPack.shared }.value
                pack = loaded
                rebuild()
            }
        }
        .onChange(of: tone) { _, _ in rebuild(); search() }
        .onChange(of: query) { _, _ in toneOpen = false; search() }
        .onChange(of: searchFocused) { _, now in searchFocusBinding?.wrappedValue = now }
        .onDisappear { if searchFocused { searchFocusBinding?.wrappedValue = false } }
    }

    // MARK: - Top bar: search + skin tone

    private var topBar: some View {
        HStack(spacing: 6) {
            if toneOpen {
                HStack(spacing: 0) {
                    ForEach(Array(Self.toneSamples.enumerated()), id: \.offset) { i, sample in
                        Button {
                            tone = i
                            EmojiPack.chooseTone(i)
                            withAnimation(Cd.Motion.base) { toneOpen = false }
                        } label: {
                            EmojiImage(sample, size: 24)
                                .frame(width: 38, height: 38)
                                .background(i == tone ? Cd.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(i == 0 ? "Без оттенка" : "Оттенок кожи \(i)")
                    }
                }
                .padding(.horizontal, 4)
                .background(Cd.n4, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Cd.inkFaint)
                    TextField("Найти эмодзи", text: $query)
                        .focused($searchFocused)
                        .font(.cdCallout)
                        .foregroundStyle(Cd.ink)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Cd.inkFaint)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Очистить")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Cd.n4, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button {
                    withAnimation(Cd.Motion.base) { toneOpen = true }
                } label: {
                    EmojiImage(Self.toneSamples[max(0, min(5, tone))], size: 24)
                        .frame(width: 38, height: 38)
                        .background(Cd.n4, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Оттенок кожи")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: - Grid rows

    @ViewBuilder
    private func rowView(_ row: EmojiPickerRow) -> some View {
        switch row.kind {
        case .header(let title):
            Text(title.uppercased())
                .font(.onest(11.5, .bold, relativeTo: .caption2))
                .tracking(0.5)
                .foregroundStyle(Cd.inkFaint)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 6)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
        case .cells(let cells):
            // Fixed cells from the left; a short last row (or a few recents) keeps the same size.
            HStack(spacing: 0) {
                ForEach(cells.indices, id: \.self) { i in
                    cell(cells[i])
                }
                Spacer(minLength: 0)
            }
            .frame(width: side * CGFloat(columns))
            .frame(maxWidth: .infinity)
        }
    }

    private var side: CGFloat { cellSide > 0 ? cellSide : Self.targetCell }

    private func cell(_ e: EmojiPickerCell) -> some View {
        Button {
            pick(e.text)
        } label: {
            EmojiImage(e.text, size: min(32, (side * 0.72).rounded()))
                .frame(width: side, height: side)
                .background(selected.contains(e.text) ? Cd.accentSoft : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous).inset(by: 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Columns that fill the grid's width (inside its 6 pt side padding) with ~42 pt cells.
    private func layout(width: CGFloat) {
        let usable = width - 12
        guard usable > 0 else { return }
        let cols = max(6, Int(usable / Self.targetCell))
        let fitted = (usable / CGFloat(cols) * 2).rounded(.down) / 2
        if fitted != cellSide { cellSide = fitted }
        if cols != columns {
            columns = cols
            rebuild()
            search()
        }
    }

    // MARK: - Category bar

    private var currentSection: Int {
        guard let position, let s = rowSection[position] else { return 0 }
        return s
    }

    private var categoryBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.element.key) { i, s in
                let on = i == currentSection
                Button {
                    withAnimation(Cd.Motion.panel) { position = s.headerRowID }
                } label: {
                    Image(systemName: Self.icons[s.key] ?? "circle")
                        .font(.system(size: categoriesOnTop ? 15 : 17, weight: .medium))
                        .foregroundStyle(on ? Cd.ink : Cd.inkFaint)
                        .frame(maxWidth: .infinity)
                        .frame(height: categoriesOnTop ? 30 : 36)
                        .background(on ? Cd.n5 : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            if let onBackspace {
                EmojiBackspaceKey(action: onBackspace)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, categoriesOnTop ? 0 : 4)
        .padding(.bottom, categoriesOnTop ? 2 : 0)
        .background(categoriesOnTop ? Color.clear : Cd.n3)
    }

    // MARK: - Data

    private func pick(_ e: String) {
        picks += 1
        EmojiPack.used(e)
        onPick(e)
        // The recents row updates the next time the picker opens (no jump under the finger).
    }

    private func rebuild() {
        guard let pack else { return }
        var list: [EmojiPickerSection] = []
        if !recents.isEmpty {
            let cells = recents.compactMap { e in pack.png(for: e).map { EmojiPickerCell(text: e, png: $0) } }
            if !cells.isEmpty { list.append(EmojiPickerSection(key: "recent", title: "Часто используемые", cells: cells)) }
        }
        let byCat = Dictionary(grouping: pack.items, by: \.category)
        for (key, title) in EmojiPack.categories {
            guard let items = byCat[key] else { continue }
            let cells = items.map { item -> EmojiPickerCell in
                let t = EmojiPack.withTone(item, tone: tone)
                return EmojiPickerCell(text: t.text, png: t.png)
            }
            list.append(EmojiPickerSection(key: key, title: title, cells: cells))
        }
        var out: [EmojiPickerRow] = []
        var owner: [String: Int] = [:]
        for (si, s) in list.enumerated() {
            out.append(EmojiPickerRow(id: s.headerRowID, kind: .header(s.title)))
            owner[s.headerRowID] = si
            var r = 0
            var i = 0
            while i < s.cells.count {
                let chunk = Array(s.cells[i..<min(i + columns, s.cells.count)])
                let id = "\(s.key):\(r)"
                out.append(EmojiPickerRow(id: id, kind: .cells(chunk)))
                owner[id] = si
                r += 1
                i += columns
            }
        }
        sections = list
        rows = out
        rowSection = owner
    }

    private func search() {
        let words = query.trimmingCharacters(in: .whitespaces).lowercased()
            .split(separator: " ").map(String.init)
        guard let pack, let first = words.first else { found = nil; return }
        let scored: [(Int, EmojiPack.Item)] = pack.items.compactMap { item in
            guard words.allSatisfy({ item.keywords.contains($0) }) else { return nil }
            // Exact word first, then a word that starts with the query, then anything containing it.
            let tokens = item.keywords.split(separator: " ")
            let score = tokens.contains(where: { $0 == first }) ? 0
                : tokens.contains(where: { $0.hasPrefix(first) }) ? 1 : 2
            return (score, item)
        }
        let cells = scored.enumerated()
            .sorted { a, b in a.element.0 != b.element.0 ? a.element.0 < b.element.0 : a.offset < b.offset }
            .prefix(240)
            .map { pair -> EmojiPickerCell in
                let t = EmojiPack.withTone(pair.element.1, tone: tone)
                return EmojiPickerCell(text: t.text, png: t.png)
            }
        var out: [EmojiPickerRow] = []
        var i = 0
        while i < cells.count {
            out.append(EmojiPickerRow(id: "f:\(i)", kind: .cells(Array(cells[i..<min(i + columns, cells.count)]))))
            i += columns
        }
        found = out
    }
}

extension EnvironmentValues {
    /// Set by a host that needs to know when the picker's search field has the keyboard (the chat's
    /// emoji panel shrinks to a strip above the keyboard then).
    @Entry var emojiSearchFocused: Binding<Bool>? = nil
}

struct EmojiPickerCell: Hashable {
    let text: String
    let png: String
}

private struct EmojiPickerSection {
    let key: String
    let title: String
    let cells: [EmojiPickerCell]
    var headerRowID: String { "h:\(key)" }
}

private struct EmojiPickerRow: Identifiable {
    enum Kind {
        case header(String)
        case cells([EmojiPickerCell])
    }

    let id: String
    let kind: Kind
}

/// The «стёрка»: one press deletes once; holding repeats, faster after a moment (like a keyboard key).
struct EmojiBackspaceKey: View {
    let action: () -> Void
    @State private var pressed = false
    @State private var repeater: Task<Void, Never>?
    @State private var ticks = 0

    var body: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(Cd.inkMuted)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(pressed ? Cd.n5 : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        fire()
                        repeater = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(420))
                            var step = 90
                            while !Task.isCancelled {
                                fire()
                                try? await Task.sleep(for: .milliseconds(step))
                                step = max(45, step - 6)
                            }
                        }
                    }
                    .onEnded { _ in stop() }
            )
            .onDisappear { stop() }
            .sensoryFeedback(.selection, trigger: ticks)
            .accessibilityElement()
            .accessibilityLabel("Стереть")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private func fire() {
        ticks += 1
        action()
    }

    private func stop() {
        repeater?.cancel()
        repeater = nil
        pressed = false
    }
}
