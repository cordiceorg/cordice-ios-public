import SwiftUI

/// One chip of a `NavChips` row: a title, an optional count, or a bare / counted «@» (mentions).
struct NavChip: Identifiable {
    var id: Int
    var title: String
    var count = 0
    var mention = false
}

/// The folder chips (`.mo-chips`, Android `FolderChips`): the selected one in ink, a count after the
/// name (accent on the selected chip), «@» in pulse orange for mentions. Scrolls instead of squeezing.
struct NavChips: View {
    var items: [NavChip]
    @Binding var selected: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    let on = item.id == selected
                    Button {
                        withAnimation(Cd.Motion.base) { selected = item.id }
                    } label: {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(.onest(13.5, .semibold, relativeTo: .subheadline))
                            if item.count > 0 || item.mention {
                                Text((item.mention ? "@" : "") + (item.count > 0 ? (item.count > 99 ? "99+" : "\(item.count)") : ""))
                                    .font(.onest(11, .bold, relativeTo: .caption))
                                    .monospacedDigit()
                                    .foregroundStyle(item.mention || on ? Color.white : Cd.ink)
                                    .padding(.horizontal, 5)
                                    .frame(minWidth: 18, minHeight: 18)
                                    .background(item.mention ? Cd.pulse : (on ? Cd.accent : Cd.n5), in: Capsule())
                            }
                        }
                        .foregroundStyle(on ? Cd.n1 : Cd.inkMuted)
                        .padding(.horizontal, 13)
                        .frame(height: 34)
                        .background(on ? Cd.ink : Cd.n3, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityLabel(item.count > 0 ? "\(item.title), \(item.count)" : (item.mention ? "\(item.title), упоминания" : item.title))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
        .sensoryFeedback(.selection, trigger: selected)
    }
}
