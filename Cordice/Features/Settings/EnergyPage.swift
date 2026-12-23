import SwiftUI

/// «Экономия заряда»: what plays by itself (`EnergySaver`, and the video messages' autoplay from
/// the player settings — the same switch as in «Голосовые и кружки»).
struct MeEnergyPage: View {
    var body: some View {
        @Bindable var energy = EnergySaver.shared
        @Bindable var prefs = MediaPlayer.shared.prefs
        List {
            Section {
                Toggle(isOn: $prefs.roundsAutoplay) {
                    MeValueLabel(title: "Кружки сами", subtitle: "Крутятся без звука, пока вы листаете чат")
                }
                Toggle(isOn: $energy.gifAutoplay) {
                    MeValueLabel(title: "GIF сами", subtitle: "Иначе GIF стоит на паузе, пока не нажмёте")
                }
                Toggle(isOn: $energy.animatedStickers) {
                    MeValueLabel(title: "Анимированные стикеры", subtitle: "Иначе стикер показывает первый кадр")
                }
            } header: {
                Text("Что играет само")
            } footer: {
                Text("Выключите, чтобы телефон дольше работал от батареи и тратил меньше трафика.")
            }
            .tint(Cd.accent)
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Экономия энергии")
        .navigationBarTitleDisplayMode(.inline)
    }
}
