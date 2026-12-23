import CordiceKit
import SwiftUI

/// Layer 21 (cordice-docs/security/sensitive-content.md): photos under the sender's spoiler or a sensitive
/// label — blurred with the label on top until tapped. The first tap only reveals.
struct ChatVeil<Content: View>: View {
    var active: Bool
    var label: String?
    var radius: CGFloat
    @ViewBuilder var content: () -> Content
    @State private var revealed = false

    var body: some View {
        if active && !revealed {
            content()
                .blur(radius: 28, opaque: true)
                .overlay {
                    ZStack {
                        Color.black.opacity(0.35)
                        Label(label ?? "Спойлер", systemImage: "eye.slash")
                            .font(.onest(13, .semibold, relativeTo: .footnote))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { revealed = true }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(label ?? "Спойлер"). Нажмите, чтобы открыть")
                .accessibilityAddTraits(.isButton)
        } else {
            content()
        }
    }
}

/// Layer 21: a message Cordice withheld — only the reason.
struct ChatWithheld: View {
    var text: String
    var tint: Color

    var body: some View {
        Label(text, systemImage: "eye.slash")
            .font(.onest(14, relativeTo: .subheadline).italic())
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.top, 4)
    }
}
