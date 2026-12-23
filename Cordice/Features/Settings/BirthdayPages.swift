import CordiceKit
import SwiftUI

// The birthday (layer 25): set in «Изменить профиль», seen by those the
// «День рождения» rule allows, and the proof of age for «18+» (`content.confirmAdult(birthday:)`).

enum MeBirthday {
    private static let months = ["января", "февраля", "марта", "апреля", "мая", "июня",
                                 "июля", "августа", "сентября", "октября", "ноября", "декабря"]

    /// «12 марта 1995» / «12 марта»; nil for an invalid date.
    static func text(_ b: Cordice_V1_Birthday) -> String? {
        guard (1...31).contains(b.day), (1...12).contains(b.month) else { return nil }
        let base = "\(b.day) \(months[Int(b.month) - 1])"
        return b.hasYear && b.year > 0 ? "\(base) \(b.year)" : base
    }

    static func make(_ date: Date) -> Cordice_V1_Birthday {
        let c = Calendar(identifier: .gregorian).dateComponents([.day, .month, .year], from: date)
        var b = Cordice_V1_Birthday()
        b.day = Int32(c.day ?? 1)
        b.month = Int32(c.month ?? 1)
        b.year = Int32(c.year ?? 2000)
        return b
    }

    static func date(_ b: Cordice_V1_Birthday) -> Date? {
        guard b.hasYear, b.year > 0 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: Int(b.year), month: Int(b.month), day: Int(b.day)))
    }

    static func age(_ date: Date, now: Date = Date()) -> Int {
        Calendar(identifier: .gregorian).dateComponents([.year], from: date, to: now).year ?? 0
    }

    /// The picker's range: up to 120 years back, not in the future.
    static var range: ClosedRange<Date> {
        let now = Date()
        let oldest = Calendar(identifier: .gregorian).date(byAdding: .year, value: -120, to: now) ?? now
        return oldest...now
    }

    /// A sensible start for the wheel: 20 years ago.
    static var defaultDate: Date {
        Calendar(identifier: .gregorian).date(byAdding: .year, value: -20, to: Date()) ?? Date()
    }
}

/// «День рождения» in «Изменить профиль»: the date (with the year — the server needs it for the
/// age), «Скрывать год», and removing it. Who sees it — «Приватность → День рождения».
struct MeBirthdayPage: View {
    let current: Cordice_V1_Birthday?
    let hideYear: Bool
    var onSaved: (Cordice_V1_Me) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var date = MeBirthday.defaultDate
    @State private var hide = false
    @State private var busy = false
    @State private var error: String?
    @State private var confirmRemove = false

    var body: some View {
        List {
            Section {
                DatePicker("Дата", selection: $date, in: MeBirthday.range, displayedComponents: .date)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.locale, Locale(identifier: "ru_RU"))
                    .frame(maxWidth: .infinity)
                    .onChange(of: date) { _, _ in error = nil }
            } header: {
                Text("Дата рождения")
            } footer: {
                if let error {
                    Text(error).foregroundStyle(Cd.danger)
                } else {
                    Text("Год нужен, чтобы знать возраст: от него зависит доступ к пространствам «18+». Менять дату можно не чаще трёх раз в год.")
                }
            }
            .meRow()

            Section {
                Toggle("Скрывать год", isOn: $hide)
                    .tint(Cd.accent)
            } footer: {
                Text("Остальные увидят только число и месяц. Кто вообще видит день рождения — в «Приватности».")
            }
            .meRow()

            if current != nil {
                Section {
                    Button { confirmRemove = true } label: {
                        Text("Убрать день рождения").foregroundStyle(Cd.danger)
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .disabled(busy)
        .navigationTitle("День рождения")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button("Готово") { save(MeBirthday.make(date)) }
                        .disabled(!changed)
                }
            }
        }
        .onAppear {
            if let current, let d = MeBirthday.date(current) { date = d }
            hide = hideYear
        }
        .confirmationDialog("Убрать день рождения?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Убрать", role: .destructive) { save(nil) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Подтверждение возраста 18+, если оно уже есть, останется.")
        }
    }

    private var changed: Bool {
        guard let current else { return true }
        let b = MeBirthday.make(date)
        return b.day != current.day || b.month != current.month || b.year != current.year || hide != hideYear
    }

    private func save(_ b: Cordice_V1_Birthday?) {
        busy = true
        let client = app.connection.client
        let hideValue = hide
        Task {
            do {
                let me = try await client.setBirthday(b, hideYear: hideValue)
                app.setMe(me.user)
                onSaved(me)
                app.showToast(b == nil ? "День рождения убран" : "День рождения сохранён")
                dismiss()
            } catch {
                self.error = userMessage(for: error)
            }
            busy = false
        }
    }
}

/// «Мне есть 18» (layer 25): the birthday instead of a bare promise. Saved like «День рождения»
/// and checked by the server (`content.confirmAdult(birthday:)`); under 18 it is refused here.
struct MeAdultBirthdaySheet: View {
    var onConfirmed: (Cordice_V1_ContentSettings) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var date = MeBirthday.defaultDate
    @State private var picked = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    DatePicker("Дата", selection: $date, in: MeBirthday.range, displayedComponents: .date)
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                        .frame(maxWidth: .infinity)
                        .onChange(of: date) { _, _ in
                            picked = true
                            error = nil
                        }
                } header: {
                    Text("Когда вы родились")
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(Cd.danger)
                    } else {
                        Text("Дата сохранится в профиле как день рождения: кто её видит — в «Приватности». Изменить её на взрослую потом нельзя.")
                    }
                }
                .meRow()
            }
            .meListStyle()
            .disabled(busy)
            .navigationTitle("Подтвердите возраст")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Подтвердить") { confirm() }
                            .disabled(!picked)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func confirm() {
        guard MeBirthday.age(date) >= 18 else {
            error = "Пространства «18+» открываются только с 18 лет."
            return
        }
        busy = true
        let client = app.connection.client
        let birthday = MeBirthday.make(date)
        Task {
            do {
                let settings = try await client.confirmAdult(birthday: birthday)
                onConfirmed(settings)
                app.showToast("Возраст подтверждён")
                dismiss()
            } catch {
                self.error = userMessage(for: error)
            }
            busy = false
        }
    }
}
