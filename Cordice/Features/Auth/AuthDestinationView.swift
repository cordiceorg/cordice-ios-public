import CordiceKit
import SwiftUI

/// «Ваш номер» (country picker + masked number) or «Ваша почта». Long-press on the title opens
/// the server address (for testing on a dev server).
struct AuthDestinationView: View {
    @Bindable var flow: AuthFlow
    @Binding var showServer: Bool
    @State private var showCountries = false
    @State private var showOtherWays = false
    @FocusState private var focused: Bool

    var body: some View {
        AuthPage {
            AuthHeading(
                title: flow.emailMode ? "Ваша почта" : "Ваш номер",
                subtitle: flow.emailMode
                    ? "Пришлём код на неё или в Cordice на другом устройстве"
                    : "Пришлём код в SMS или в Cordice на другом устройстве"
            )
            .contentShape(Rectangle())
            .modifier(ServerPickerGesture(show: $showServer))
            .padding(.top, 12)
            .padding(.bottom, 22)

            if flow.emailMode {
                emailField
            } else {
                phoneRow
            }

            Text("\(flow.emailMode ? "Почта нужна" : "Номер нужен") только для входа. Кто \(flow.emailMode ? "её" : "его") видит — решаете в настройках приватности.")
                .font(.onest(12.5, relativeTo: .caption))
                .foregroundStyle(Cd.inkFaint)
                .padding(.top, 10)
                .padding(.leading, 4)

            // E-mail (how accounts are made now): the consent comes before the code (§2.5).
            if flow.emailMode {
                LegalConsentCheckbox(accepted: $flow.termsAccepted)
                    .padding(.top, 14)
            }

            if let error = flow.error {
                AuthErrorLine(text: error)
            }

            AuthLinkButton(title: !AuthFlow.phoneSignIn ? "Войти по QR-коду" : flow.emailMode ? "Войти по QR-коду или номеру" : "Войти по QR-коду или почте") {
                showOtherWays = true
            }
            .padding(.top, 18)

            if AppSettings.serverURLString != AppSettings.defaultServerURL {
                Label("Сервер: \(AppSettings.serverURLString)", systemImage: "server.rack")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
        } bottom: {
            PrimaryButton(title: "Получить код", isLoading: flow.busy, isEnabled: flow.canRequestCode) {
                flow.requestCode()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { await flow.loadCountries() }
        .sheet(isPresented: $showCountries) {
            AuthCountrySheet(current: flow.country, all: flow.countries) { country in
                flow.pick(country)
                showCountries = false
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showOtherWays) {
            AuthOtherWaysSheet(email: flow.emailMode) {
                showOtherWays = false
                flow.error = nil
                flow.path.append(.qr)
            } onSwitch: {
                showOtherWays = false
                flow.error = nil
                withAnimation(Cd.Motion.panel) { flow.emailMode.toggle() }
            }
            .presentationDetents([.height(250)])
        }
        .onChange(of: flow.emailMode) { _, _ in focused = true }
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            focused = true
        }
    }

    private var phoneRow: some View {
        HStack(spacing: 8) {
            Button {
                showCountries = true
            } label: {
                HStack(spacing: 6) {
                    EmojiImage(flow.country.flag, size: 20)
                    Text("+\(flow.country.dial)")
                        .font(.onest(17, .semibold, relativeTo: .body))
                        .foregroundStyle(Cd.ink)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Cd.inkFaint)
                }
                .padding(.horizontal, 12)
                .frame(height: 56)
                .background(Cd.n3, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Страна: \(flow.country.name), +\(flow.country.dial)")
            .accessibilityHint("Выбрать другую страну")

            TextField(
                "",
                text: Binding(get: { flow.country.format(flow.phoneDigits) }, set: { flow.setPhone($0) }),
                prompt: Text(flow.country.mask).foregroundStyle(Cd.inkFaint)
            )
            .font(.onest(19, .semibold, relativeTo: .title3))
            .tracking(0.5)
            .foregroundStyle(Cd.ink)
            .keyboardType(.phonePad)
            .textContentType(.telephoneNumber)
            .focused($focused)
            .submitLabel(.continue)
            .onSubmit { flow.requestCode() }
            .accessibilityLabel("Номер телефона")
            .authInput(focused: focused)
        }
    }

    private var emailField: some View {
        TextField("", text: $flow.email, prompt: Text("you@mail.com").foregroundStyle(Cd.inkFaint))
            .font(.onest(17, relativeTo: .body))
            .foregroundStyle(Cd.ink)
            .keyboardType(.emailAddress)
            .textContentType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.continue)
            .focused($focused)
            .onSubmit { flow.requestCode() }
            .accessibilityLabel("Почта")
            .authInput(focused: focused)
    }
}

/// «Страна»: searchable list of the supported countries.
private struct AuthCountrySheet: View {
    var current: AuthCountry
    var all: [AuthCountry]
    var onPick: (AuthCountry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var list: [AuthCountry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) || "+\($0.dial)".contains(q) }
    }

    var body: some View {
        NavigationStack {
            List(list) { country in
                Button {
                    onPick(country)
                } label: {
                    HStack(spacing: 12) {
                        EmojiImage(country.flag, size: 22)
                        Text(country.name)
                            .font(.onest(15, .medium, relativeTo: .body))
                            .foregroundStyle(Cd.ink)
                        Spacer()
                        Text("+\(country.dial)")
                            .font(.onest(14, relativeTo: .callout))
                            .foregroundStyle(Cd.inkFaint)
                        if country == current {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Cd.accentInk)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(country == current ? .isSelected : [])
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Страна или код")
            .navigationTitle("Страна")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}

extension AuthCountry {
    /// «🇺🇿» from «UZ» (regional indicators), drawn by the Twemoji pack.
    var flag: String {
        var out = ""
        for u in iso.uppercased().unicodeScalars where u.value >= 65 && u.value <= 90 {
            if let s = Unicode.Scalar(0x1F1E6 + u.value - 65) { out.unicodeScalars.append(s) }
        }
        return out
    }
}

/// «Войти иначе»: QR from a signed-in device, or the other kind of address. Passkeys have no
/// backend yet and are not offered.
private struct AuthOtherWaysSheet: View {
    var email: Bool
    var onQR: () -> Void
    var onSwitch: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Войти иначе")
                .font(.onest(17, .bold, relativeTo: .headline))
                .foregroundStyle(Cd.ink)
                .padding(.top, 22)
            VStack(spacing: 0) {
                row(symbol: "qrcode", tile: Cd.accent, title: "QR-код", sub: "С телефона или компьютера, где вы уже вошли", action: onQR)
                if AuthFlow.phoneSignIn || !email {
                    Divider().overlay(Cd.line).padding(.leading, 58)
                }
                if email {
                    if AuthFlow.phoneSignIn {
                        row(symbol: "phone.fill", tile: Color(hex: 0x2FA85F), title: "Номер телефона", sub: "Код придёт в SMS или в Cordice", action: onSwitch)
                    }
                } else {
                    row(symbol: "envelope.fill", tile: Color(hex: 0x3B82F6), title: "Почта", sub: "Если привязал её в настройках", action: onSwitch)
                }
            }
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(Cd.n2)
    }

    private func row(symbol: String, tile: Color, title: String, sub: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(tile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.onest(15.5, .semibold, relativeTo: .body))
                        .foregroundStyle(Cd.ink)
                    Text(sub)
                        .font(.onest(12.5, relativeTo: .caption))
                        .foregroundStyle(Cd.inkFaint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Cd.inkFaint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The server address sheet by a long press on the heading: development builds only. A release build has
/// no hidden switches (App Store 2.3.1) and always talks to Cordice's own servers.
private struct ServerPickerGesture: ViewModifier {
    @Binding var show: Bool

    func body(content: Content) -> some View {
        #if DEBUG
        content
            .onLongPressGesture(minimumDuration: 0.6) { show = true }
            .accessibilityAction(named: "Адрес сервера") { show = true }
        #else
        content
        #endif
    }
}
