import SwiftUI

/// «Голосовые и кружки» (Android `PlayerPage`): how the app's player behaves — the same switches as
/// Telegram. Saved at once (`PlayerPrefs`, UserDefaults).
struct MePlayerPage: View {
    var body: some View {
        @Bindable var prefs = MediaPlayer.shared.prefs
        List {
            Section {
                Toggle(isOn: $prefs.autoplayNext) {
                    MePlayerToggleLabel(title: "Подряд", hint: "Когда одно закончится, играет следующее (более новое) голосовое или кружок в чате")
                }
                Toggle(isOn: $prefs.keepPlaying) {
                    MePlayerToggleLabel(title: "Продолжать при выходе из чата", hint: "Плеер остаётся внизу экрана")
                }
                Toggle(isOn: $prefs.raiseToEar) {
                    MePlayerToggleLabel(title: "Поднести к уху", hint: "Голосовое играет в разговорный динамик, когда подносите телефон к уху; опустите — пауза")
                }
                Toggle(isOn: $prefs.inSettings) {
                    MePlayerToggleLabel(title: "Плеер в настройках", hint: "Показывать плеер и на экранах настроек")
                }
            } header: {
                Text("Воспроизведение")
            }
            .tint(Cd.accent)
            .meRow()

            Section {
                Picker("Скорость", selection: Binding(
                    get: { prefs.speed },
                    set: { MediaPlayer.shared.setSpeed($0) }
                )) {
                    Text("1×").tag(Float(1))
                    Text("1,5×").tag(Float(1.5))
                    Text("2×").tag(Float(2))
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } header: {
                Text("Скорость")
            } footer: {
                Text("Скорость меняется и в самом плеере — кнопкой «1×».")
            }

            Section {
                Toggle(isOn: $prefs.roundsAutoplay) {
                    MePlayerToggleLabel(title: "Автозапуск без звука", hint: "Кружки на экране крутятся без звука, пока вы листаете чат")
                }
                Toggle(isOn: $prefs.roundPip) {
                    MePlayerToggleLabel(title: "Мини-кружок поверх приложения", hint: "Если кружок со звуком ушёл с экрана, он продолжит играть в маленьком круге")
                }
            } header: {
                Text("Кружки")
            } footer: {
                Text("Тап по мини-кружку — пауза, удержание — открыть сообщение, перетащите — чтобы убрать в угол.")
            }
            .tint(Cd.accent)
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Голосовые и кружки")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: prefs.speed)
        .onChange(of: prefs.raiseToEar) { _, _ in MediaPlayer.shared.raiseToEarChanged() }
    }
}

/// A switch's title with its explanation under it.
private struct MePlayerToggleLabel: View {
    var title: String
    var hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .foregroundStyle(Cd.ink)
            Text(hint)
                .font(.cdFootnote)
                .foregroundStyle(Cd.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
