import SwiftUI

/// First launch: three slides with Дайс, «Начать» / «У меня есть аккаунт» (board MF-Start).
struct AuthIntroView: View {
    var flow: AuthFlow
    @State private var page = 0

    private struct Slide {
        let title: String
        let text: String
        let art: [String]
    }

    private let slides = [
        Slide(title: "Мессенджер для своих", text: "Чаты, группы и серверы — в одном списке.\nБыстро, красиво и без лишнего.", art: ["wave"]),
        Slide(title: "Голос и серверы", text: "Заходите в голосовой одним тапом, собирайте сообщество со своими правилами.", art: ["pyramid", "crystal", "d20"]),
        Slide(title: "Истории и звонки", text: "Делитесь моментами на сутки и звоните друзьям в одно касание.", art: ["happy"]),
    ]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(slides.indices, id: \.self) { i in
                    slide(slides[i])
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            dots
                .padding(.bottom, 26)

            VStack(spacing: 6) {
                PrimaryButton(title: "Начать") { finish() }
                AuthLinkButton(title: "У меня есть аккаунт") { finish() }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .background {
            ZStack {
                Cd.n1
                RadialGradient(
                    colors: [Cd.accent.opacity(0.32), .clear],
                    center: UnitPoint(x: 0.5, y: 0.36), startRadius: 0, endRadius: 420
                )
            }
            .ignoresSafeArea()
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func finish() {
        withAnimation(.smooth(duration: 0.32)) { flow.introDone() }
    }

    private func slide(_ s: Slide) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(s.art.enumerated()), id: \.offset) { k, name in
                    AuthMascot(name: name, size: s.art.count == 1 ? 230 : 112, delay: Double(k) * 0.3)
                }
            }
            .frame(height: 230, alignment: .bottom)
            .accessibilityHidden(true)
            Text(s.title)
                .font(.onest(26, .bold, relativeTo: .largeTitle))
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 26)
                .accessibilityAddTraits(.isHeader)
            Text(s.text)
                .font(.onest(15, relativeTo: .body))
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 12)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .accessibilityElement(children: .combine)
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(slides.indices, id: \.self) { i in
                Capsule()
                    .fill(page == i ? Cd.accent : Cd.inkFaint.opacity(0.5))
                    .frame(width: page == i ? 20 : 6, height: 6)
            }
        }
        .animation(.easeOut(duration: 0.24), value: page)
        .accessibilityElement()
        .accessibilityLabel("Слайд \(page + 1) из \(slides.count)")
    }
}
