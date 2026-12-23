import CordiceKit
import Foundation
import Observation
import SwiftUI

// Consent to the legal documents: the sign-up checkbox, the same checkbox again when the documents
// changed (`account.getTerms` → `needs_acceptance`), and «О приложении → Правовая информация».

/// «Мне есть 16 лет, я принимаю …» with links to the documents. Off until the person ticks it.
struct LegalConsentCheckbox: View {
    @Binding var accepted: Bool

    private static let text: AttributedString = {
        let markdown = "Мне есть 16 лет, я принимаю [Условия использования](\(CordiceLegal.terms.absoluteString)) "
            + "и [Правила сообщества](\(CordiceLegal.communityGuidelines.absoluteString)) и даю "
            + "[согласие на обработку персональных данных](\(CordiceLegal.consent.absoluteString)) в соответствии "
            + "с [Политикой конфиденциальности](\(CordiceLegal.privacy.absoluteString))."
        // Links take the accent from `.tint` below.
        return (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                accepted.toggle()
            } label: {
                Image(systemName: accepted ? "checkmark.square.fill" : "square")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(accepted ? Cd.accent : Cd.inkFaint)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Мне есть 16 лет, я принимаю Условия использования и Правила сообщества и даю согласие на обработку персональных данных")
            .accessibilityAddTraits(accepted ? .isSelected : [])
            Text(Self.text)
                .font(.onest(13, relativeTo: .footnote))
                .foregroundStyle(Cd.inkMuted)
                .tint(Cd.accentInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sensoryFeedback(.selection, trigger: accepted)
    }
}

/// The documents changed since I accepted them (or I never did): the checkbox again, nothing else
/// until «Продолжить». Errors are swallowed by `AppModel.acceptTerms` (older servers lack the method).
struct TermsAcceptSheet: View {
    var onAccept: () -> Void
    @State private var accepted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Cd.accent)
                        .padding(.top, 28)
                    Text("Мы обновили документы")
                        .font(.cdTitle)
                        .foregroundStyle(Cd.ink)
                    Text("Чтобы пользоваться Cordice дальше, примите новые условия.")
                        .font(.cdCallout)
                        .foregroundStyle(Cd.inkMuted)
                    LegalConsentCheckbox(accepted: $accepted)
                        .padding(.top, 12)
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            PrimaryButton(title: "Продолжить", isEnabled: accepted) { onAccept() }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
        }
        .background(Cd.n1.ignoresSafeArea())
        .interactiveDismissDisabled()
    }
}

// MARK: - «Правовая информация»

/// «О приложении → Правовая информация»: the documents on cordice.org and the licences.
struct MeLegalPage: View {
    var body: some View {
        List {
            Section {
                row("Условия использования", "doc.text.fill", MeTile.blue, CordiceLegal.terms)
                row("Политика конфиденциальности", "lock.fill", MeTile.gray, CordiceLegal.privacy)
                row("Правила сообщества", "person.3.fill", MeTile.green, CordiceLegal.communityGuidelines)
                row("Согласие на обработку данных", "checkmark.seal.fill", MeTile.teal, CordiceLegal.consent)
            }
            .meRow()
            Section {
                NavigationLink(value: AppRoute.settings(.licenses)) {
                    MeRowLabel(title: "Лицензии", symbol: "shippingbox.fill", tint: MeTile.amber, subtitle: "Открытый код в приложении")
                }
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Правовая информация")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, _ symbol: String, _ tint: Color, _ url: URL) -> some View {
        Link(destination: url) {
            HStack {
                MeRowLabel(title: title, symbol: symbol, tint: tint)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Cd.inkFaint)
            }
            .foregroundStyle(Cd.ink)
        }
    }
}

/// Third-party code and assets inside the app, with their licences.
struct MeLicensesPage: View {
    private struct Item: Identifiable {
        var id: String { name }
        var name: String
        var license: String
        var url: String
    }

    private static let items: [Item] = [
        Item(name: "SwiftProtobuf", license: "Apache License 2.0", url: "https://github.com/apple/swift-protobuf"),
        Item(name: "LiveKit Swift SDK", license: "Apache License 2.0", url: "https://github.com/livekit/client-sdk-swift"),
        Item(name: "WebRTC", license: "BSD 3-Clause", url: "https://webrtc.org"),
        Item(name: "Twemoji", license: "CC BY 4.0 (графика), MIT (код)", url: "https://github.com/jdecked/twemoji"),
        Item(name: "Unicode CLDR (список эмодзи, ключевые слова)", license: "Unicode License v3", url: "https://www.unicode.org/license.txt"),
        Item(name: "Phosphor Icons", license: "MIT", url: "https://phosphoricons.com"),
        Item(name: "Onest", license: "SIL Open Font License 1.1", url: "https://github.com/simpals/onest"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(Self.items) { item in
                    if let url = URL(string: item.url) {
                        Link(destination: url) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.cdBody)
                                    .foregroundStyle(Cd.ink)
                                Text(item.license)
                                    .font(.cdFootnote)
                                    .foregroundStyle(Cd.inkFaint)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } footer: {
                Text("Спасибо авторам открытого кода.")
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Лицензии")
        .navigationBarTitleDisplayMode(.inline)
    }
}
