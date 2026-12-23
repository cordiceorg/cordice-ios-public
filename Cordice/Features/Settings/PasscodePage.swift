import SwiftUI

/// «Код-пароль»: turn the PIN on, change it, Face ID / Touch ID,
/// when to lock, turn it off. Only on this iPhone (`PasscodeLock`).
struct MePasscodePage: View {
    private enum Flow: Identifiable {
        case create
        case change
        case turnOff
        var id: Int {
            switch self {
            case .create: return 0
            case .change: return 1
            case .turnOff: return 2
            }
        }
    }

    @Environment(AppModel.self) private var app
    @State private var flow: Flow?

    var body: some View {
        @Bindable var lock = PasscodeLock.shared
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Cd.accentInk)
                        .frame(width: 64, height: 64)
                        .background(Cd.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Text("Код спрашивается, когда вы открываете Cordice на этом iPhone. Он хранится только здесь — если забудете, придётся выйти из аккаунта и войти снова.")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            if lock.isSet {
                Section {
                    Button { flow = .change } label: {
                        Text("Сменить код-пароль").foregroundStyle(Cd.accentInk)
                    }
                    if let kind = PasscodeLock.biometryKind {
                        Toggle("Разблокировка по \(kind)", isOn: $lock.biometrics)
                            .tint(Cd.accent)
                    }
                }
                .meRow()

                Section {
                    ForEach(PasscodeLock.autoLockChoices, id: \.0) { choice in
                        MeCheckRow(title: choice.1, selected: lock.autoLock == choice.0) {
                            lock.autoLock = choice.0
                        }
                    }
                } header: {
                    Text("Блокировать, если меня нет")
                } footer: {
                    Text("Сколько Cordice может пробыть в фоне, прежде чем снова спросит код. После перезапуска код спрашивается всегда.")
                }
                .meRow()

                Section {
                    Button { flow = .turnOff } label: {
                        Text("Выключить код-пароль").foregroundStyle(Cd.danger)
                    }
                }
                .meRow()
            } else {
                Section {
                    Button { flow = .create } label: {
                        Text("Включить код-пароль").foregroundStyle(Cd.accentInk)
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Код-пароль")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $flow) { f in
            MePasscodeFlowSheet(needsCurrent: f != .create, setsNew: f != .turnOff) { pin in
                if let pin {
                    PasscodeLock.shared.set(pin: pin)
                    app.showToast(f == .create ? "Код-пароль включён" : "Код-пароль изменён", symbol: "lock.fill")
                } else {
                    PasscodeLock.shared.clear()
                    app.showToast("Код-пароль выключен", symbol: "lock.open.fill")
                }
            }
        }
    }
}

/// The current PIN (when changing or turning off), then the new one twice (when setting).
/// `onDone(pin)` — the new PIN, or nil after turning off.
private struct MePasscodeFlowSheet: View {
    private enum Step {
        case current
        case new
        case repeatNew(String)
    }

    var needsCurrent: Bool
    var setsNew: Bool
    var onDone: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var step: Step
    @State private var error: String?
    @State private var round = 0

    init(needsCurrent: Bool, setsNew: Bool, onDone: @escaping (String?) -> Void) {
        self.needsCurrent = needsCurrent
        self.setsNew = setsNew
        self.onDone = onDone
        _step = State(initialValue: needsCurrent ? .current : .new)
    }

    var body: some View {
        NavigationStack {
            PasscodePad(title: title, error: error) { pin in
                handle(pin)
            }
            // A fresh pad (empty dots) for every step.
            .id(round)
            .background(Cd.n1.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var title: String {
        switch step {
        case .current: return "Текущий код-пароль"
        case .new: return "Новый код-пароль"
        case .repeatNew: return "Повторите код-пароль"
        }
    }

    private func handle(_ pin: String) -> Bool {
        switch step {
        case .current:
            guard PasscodeLock.shared.check(pin) else {
                error = "Неверный код"
                return false
            }
            error = nil
            if setsNew {
                next(.new)
            } else {
                onDone(nil)
                dismiss()
            }
            return true
        case .new:
            error = nil
            next(.repeatNew(pin))
            return true
        case .repeatNew(let first):
            guard pin == first else {
                error = "Коды не совпали — введите новый ещё раз"
                next(.new)
                return false
            }
            onDone(pin)
            dismiss()
            return true
        }
    }

    private func next(_ s: Step) {
        step = s
        round += 1
    }
}
