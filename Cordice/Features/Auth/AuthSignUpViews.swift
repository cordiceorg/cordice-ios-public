import CordiceKit
import PhotosUI
import SwiftUI
import UIKit

/// Sign-up 1/3: «Как вас зовут?» — photo (optional), first name, last name (optional).
struct AuthNameView: View {
    @Bindable var flow: AuthFlow
    @State private var pickerItem: PhotosPickerItem?
    @State private var showPicker = false
    @FocusState private var field: Field?

    private enum Field: Hashable {
        case first
        case last
    }

    private var ok: Bool { !flow.firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && flow.termsAccepted }

    var body: some View {
        AuthPage {
            AuthProgress(step: 1)
            AuthHeading(title: "Как вас зовут?", subtitle: "Имя видят все. Фамилия — по желанию.")

            photo
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)

            AuthFieldLabel(text: "Имя")
            TextField("", text: Binding(get: { flow.firstName }, set: { flow.firstName = String($0.prefix(48)) }),
                      prompt: Text("Имя").foregroundStyle(Cd.inkFaint))
                .font(.onest(17, relativeTo: .body))
                .foregroundStyle(Cd.ink)
                .textContentType(.givenName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($field, equals: .first)
                .onSubmit { field = .last }
                .accessibilityLabel("Имя")
                .authInput(focused: field == .first, height: 54)

            AuthFieldLabel(text: "Фамилия")
                .padding(.top, 16)
            TextField("", text: Binding(get: { flow.lastName }, set: { flow.lastName = String($0.prefix(48)) }),
                      prompt: Text("Необязательно").foregroundStyle(Cd.inkFaint))
                .font(.onest(17, relativeTo: .body))
                .foregroundStyle(Cd.ink)
                .textContentType(.familyName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($field, equals: .last)
                .onSubmit { if ok { flow.nameDone() } }
                .accessibilityLabel("Фамилия, необязательно")
                .authInput(focused: field == .last, height: 54)
        } bottom: {
            PrimaryButton(title: "Далее", isEnabled: ok) { flow.nameDone() }
            // Ticked on the address screen already (e-mail): not asked twice.
            if !flow.consentSent {
                LegalConsentCheckbox(accepted: $flow.termsAccepted)
                    .padding(.top, 4)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = Self.squash(data) {
                    flow.photo = jpeg
                }
                pickerItem = nil
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if flow.firstName.isEmpty { field = .first }
        }
    }

    private var photo: some View {
        Button {
            showPicker = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let data = flow.photo, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        VStack(spacing: 3) {
                            Image(systemName: "camera")
                                .font(.system(size: 22))
                            Text("Фото")
                                .font(.cdCaption)
                        }
                        .foregroundStyle(Cd.inkMuted)
                    }
                }
                .frame(width: 96, height: 96)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Cd.inkFaint, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])).opacity(flow.photo == nil ? 1 : 0))

                Image(systemName: flow.photo == nil ? "plus" : "pencil")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Cd.accent, in: Circle())
                    .offset(x: 2, y: -2)
            }
            .frame(width: 100, height: 100)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if flow.photo != nil {
                Button("Убрать фото", systemImage: "trash", role: .destructive) { flow.photo = nil }
            }
        }
        .accessibilityLabel(flow.photo == nil ? "Добавить фото" : "Сменить фото")
    }

    /// A square-ish JPEG up to 1024 pt on the long side.
    private static func squash(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let side = max(image.size.width, image.size.height)
        let scale = min(1, 1024 / max(side, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}

/// Sign-up 2/3: «Придумайте юзернейм» with the live check and free variants.
struct AuthUsernameView: View {
    var flow: AuthFlow
    @State private var name = ""
    @State private var check: Cordice_V1_UsernameCheck?
    @State private var checking = false
    @State private var variants: [String] = []
    @FocusState private var focused: Bool

    private var free: Bool { check.map { $0.hasAvailable && $0.available && !($0.hasProblem && !$0.problem.isEmpty) } ?? false }

    private var problem: String? {
        guard let check else { return nil }
        if check.hasProblem, !check.problem.isEmpty { return check.problem }
        return free ? nil : "Занят"
    }

    var body: some View {
        AuthPage {
            AuthProgress(step: 2)
            AuthHeading(title: "Придумайте юзернейм", subtitle: "По нему вас найдут без номера: \(CordiceLinks.profileLabel("имя"))")
                .padding(.bottom, 22)

            AuthFieldLabel(text: "Юзернейм")
            HStack(spacing: 2) {
                Text("@")
                    .font(.onest(17, relativeTo: .body))
                    .foregroundStyle(Cd.inkMuted)
                TextField("", text: Binding(get: { name }, set: { name = UsernameRules.sanitize($0) }),
                          prompt: Text("username").foregroundStyle(Cd.inkFaint))
                    .font(.onest(17, relativeTo: .body))
                    .foregroundStyle(Cd.ink)
                    .keyboardType(.asciiCapable)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focused)
                    .onSubmit { if free { flow.register(username: name) } }
                    .accessibilityLabel("Юзернейм")
                if checking {
                    ProgressView()
                        .controlSize(.small)
                } else if free {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Cd.success)
                        .accessibilityHidden(true)
                }
            }
            .authInput(focused: focused, error: problem != nil, height: 54)

            Text(note)
                .font(.onest(13, .medium, relativeTo: .footnote))
                .foregroundStyle(free ? Cd.success : (problem != nil ? Cd.danger : Cd.inkFaint))
                .padding(.top, 7)
                .padding(.leading, 4)
                .accessibilityHidden(note == " ")

            if !variants.isEmpty {
                AuthFieldLabel(text: "Свободны")
                    .padding(.top, 18)
                AuthChipsLayout(spacing: 6) {
                    ForEach(variants, id: \.self) { v in
                        let on = v == name
                        Button {
                            name = v
                        } label: {
                            Text(v)
                                .font(.onest(13.5, .semibold, relativeTo: .subheadline))
                                .foregroundStyle(on ? .white : Cd.inkMuted)
                                .padding(.horizontal, 13)
                                .frame(height: 34)
                                .background(on ? Cd.accent : Cd.n3, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("@\(v)")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }

            if let error = flow.error {
                AuthErrorLine(text: error)
            }
        } bottom: {
            PrimaryButton(title: "Далее", isLoading: flow.busy, isEnabled: free) {
                flow.register(username: name)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard name.isEmpty else { return }
            variants = Array(flow.suggestions.prefix(4))
            name = flow.suggestions.first ?? UsernameRules.slug(fromName: flow.fullName)
        }
        // Debounced availability check.
        .task(id: name) {
            check = nil
            guard name.count >= 3 else {
                checking = false
                return
            }
            checking = true
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let result = await flow.checkUsername(name)
            guard !Task.isCancelled else { return }
            check = result
            checking = false
            for s in result?.suggestions ?? [] where !variants.contains(s) && variants.count < 6 {
                variants.append(s)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            focused = true
        }
    }

    private var note: String {
        if free { return "Свободен" }
        if let problem { return problem }
        if (1...2).contains(name.count) { return "Минимум 3 символа" }
        return " "
    }
}

/// Chips that wrap onto the next line.
private struct AuthChipsLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        var widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
