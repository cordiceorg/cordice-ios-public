import SwiftUI

/// «Сервер»: long-press on the logo of the login screen.
struct ServerAddressSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = AppSettings.serverURLString
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(AppSettings.defaultServerURL, text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Адрес сервера")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let error { Text(error).foregroundStyle(Cd.danger) }
                        Text("По умолчанию — \(AppSettings.defaultServerURL). Для локального сервера: ws://<IP компьютера>:8080/rpc")
                    }
                }
                Section {
                    Button("Сбросить на стандартный") {
                        address = AppSettings.defaultServerURL
                    }
                }
            }
            .navigationTitle("Сервер")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { save() }
                }
            }
        }
    }

    private func save() {
        guard AppSettings.validServerURL(address) != nil else {
            error = "Нужен адрес вида wss://host/rpc или ws://host:8080/rpc"
            return
        }
        app.changeServer(to: address)
        dismiss()
    }
}
