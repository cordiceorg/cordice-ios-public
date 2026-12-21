import SwiftUI

/// This version is no longer supported (cordice-docs/app-updates.md): over everything, only «Обновить», which
/// opens the App Store — iOS has no in-app installation.
struct RequiredUpdateView: View {
    let updates: AppUpdates

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(Cd.accent)
            Text("Нужно обновить Cordice")
                .font(.cdTitle)
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
            Text(lead)
                .font(.cdCallout)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
            if let notes = updates.verdict?.latest?.notes, !notes.isEmpty {
                Text(notes)
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkFaint)
                    .multilineTextAlignment(.center)
            }
            Spacer()
            if updates.verdict?.storeURL != nil {
                PrimaryButton(title: "Обновить в App Store") { updates.openStore() }
            } else {
                Text("Обновите Cordice в App Store.")
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Cd.n1.ignoresSafeArea())
    }

    private var lead: String {
        let need = updates.verdict?.latest.map { " — нужна \($0.name) или новее" } ?? ""
        return "Эта версия больше не поддерживается\(need). Переписка и настройки сохранятся."
    }
}

/// «Доступна версия …»: what is new, «Позже» and «Обновить».
struct RecommendedUpdateSheet: View {
    let updates: AppUpdates

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Cd.accent)
                        .padding(.top, 28)
                    Text(updates.verdict?.latest.map { "Доступна версия \($0.name)" } ?? "Доступно обновление")
                        .font(.cdTitle)
                        .foregroundStyle(Cd.ink)
                    let notes = updates.verdict?.latest?.notes ?? ""
                    Text(notes.isEmpty ? "Обновите Cordice, чтобы получить исправления и новые возможности." : notes)
                        .font(.cdCallout)
                        .foregroundStyle(Cd.inkMuted)
                    if let deadline = updates.verdict?.requiredFrom {
                        Text("С \(deadline.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "ru")))) без обновления Cordice работать не будет.")
                            .font(.cdCallout.weight(.semibold))
                            .foregroundStyle(Cd.ink)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if updates.verdict?.storeURL != nil {
                PrimaryButton(title: "Обновить") {
                    updates.openStore()
                    updates.later()
                }
                .padding(.horizontal, 20)
            }
            Button("Позже") { updates.later() }
                .font(.cdCallout.weight(.semibold))
                .foregroundStyle(Cd.inkMuted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.bottom, 8)
        }
        .background(Cd.n1.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}
