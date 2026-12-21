import CordiceKit
import MapKit
import SwiftUI

/// A shared place in a bubble: a still of the map with the pin (the sender's avatar for «моё
/// местоположение», a pin for a picked point), the name or «Геопозиция» and the address under it.
/// A tap opens the map.
struct ChatLocationContent: View {
    @Environment(\.colorScheme) private var scheme
    let message: ChatMessage
    let place: SharedLocation
    var onAccent: Bool
    var radius: CGFloat
    var interactive: Bool

    @State private var snapshot: UIImage?
    @State private var open = false

    static let size = CGSize(width: 250, height: 150)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Rectangle().fill(Cd.n4)
                if let snapshot {
                    Image(uiImage: snapshot)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
                ChatLocationPin(authorID: place.accuracy != nil ? message.authorID : nil, size: 34)
                    .offset(y: -20)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(place.title ?? "Геопозиция")
                    .font(.onest(14.5, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(onAccent ? .white : Cd.ink)
                    .lineLimit(1)
                Text(place.address ?? place.coordinates)
                    .font(.onest(12.5, relativeTo: .caption))
                    .foregroundStyle(onAccent ? Color.white.opacity(0.75) : Cd.inkFaint)
                    .lineLimit(2)
            }
            .frame(width: Self.size.width - 8, alignment: .leading)
            .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .onTapGesture { if interactive { open = true } }
        .task(id: scheme) {
            let image = await ChatMapSnapshots.shared.image(for: place, size: Self.size, dark: scheme == .dark)
            withAnimation(Cd.Motion.base) { snapshot = image }
        }
        .sheet(isPresented: $open) {
            ChatLocationViewer(place: place, authorID: message.authorID, sentAt: message.createdAt)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Геопозиция: \(place.title ?? place.address ?? place.coordinates)")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Открыть карту")
    }
}

/// The pin of a place: a person's avatar on a white ring with a stem (their own location), or a
/// round accent pin (a point picked on the map).
struct ChatLocationPin: View {
    @Environment(AppModel.self) private var app
    var authorID: Int64?
    var size: CGFloat = 40

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Color.white)
                if let id = authorID, let user = app.users.user(id) {
                    Avatar(user: user, size: size - 5)
                } else {
                    Circle().fill(Cd.accent).padding(2.5)
                    Image(systemName: "mappin")
                        .font(.system(size: size * 0.42, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1.5)
            Rectangle().fill(Color.white).frame(width: 2.5, height: size * 0.22)
        }
        .onAppear { if let authorID { app.users.ensure([authorID]) } }
    }
}

/// Stills of the map for bubbles, kept in memory (a chat scrolls back and forth over the same ones).
@MainActor
final class ChatMapSnapshots {
    static let shared = ChatMapSnapshots()
    private let cache = NSCache<NSString, UIImage>()

    func image(for place: SharedLocation, size: CGSize, dark: Bool) async -> UIImage? {
        let key = "\(place.latitude),\(place.longitude),\(Int(size.width))x\(Int(size.height)),\(dark)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
            latitudinalMeters: 700, longitudinalMeters: 700
        )
        options.size = size
        options.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat)
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        guard let shot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        cache.setObject(shot.image, forKey: key)
        return shot.image
    }
}

/// The map of a shared place: the pin, me, «Открыть в Картах», «Маршрут» and sharing; how far it is.
struct ChatLocationViewer: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let place: SharedLocation
    var authorID: Int64?
    var sentAt: Date

    @State private var position: MapCameraPosition
    @State private var locator = ChatLocator()
    @State private var satellite = false

    init(place: SharedLocation, authorID: Int64?, sentAt: Date) {
        self.place = place
        self.authorID = authorID
        self.sentAt = sentAt
        _position = State(initialValue: .region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 800, longitudinalMeters: 800)))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Map(position: $position) {
                    Annotation(place.title ?? "", coordinate: place.coordinate, anchor: .bottom) {
                        ChatLocationPin(authorID: place.accuracy != nil ? authorID : nil, size: 44)
                    }
                    UserAnnotation()
                }
                .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic))
                .ignoresSafeArea(edges: .top)
                HStack {
                    GlassIconButton(symbol: "xmark", label: "Закрыть", size: 40) { dismiss() }
                    Spacer()
                    GlassIconButton(symbol: satellite ? "map.fill" : "globe.europe.africa.fill", label: satellite ? "Схема" : "Спутник", size: 40) {
                        satellite.toggle()
                    }
                    GlassIconButton(symbol: "scope", label: "К точке", size: 40) {
                        withAnimation(Cd.Motion.panel) {
                            position = .region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 800, longitudinalMeters: 800))
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
            }
            card
        }
        .background(Cd.n1)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear { if locator.allowed { locator.start() } }
        .onDisappear { locator.stop() }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(place.title ?? (place.accuracy != nil ? app.users.name(authorID) : "Геопозиция"))
                        .font(.onest(18, .semibold, relativeTo: .headline))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.onest(13.5, relativeTo: .footnote))
                        .foregroundStyle(Cd.inkFaint)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                ShareLink(item: mapsURL, subject: Text(place.title ?? "Геопозиция")) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Cd.accentInk)
                        .frame(width: 44, height: 44)
                        .background(Cd.accentSoft, in: Circle())
                }
                .accessibilityLabel("Поделиться")
            }
            HStack(spacing: 10) {
                Button {
                    openInMaps(directions: true)
                } label: {
                    Label("Маршрут", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.glass)
                Button {
                    openInMaps(directions: false)
                } label: {
                    Label("Открыть в Картах", systemImage: "map.fill")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.glassProminent)
                .tint(Cd.accent)
            }
            .font(.onest(15, .semibold, relativeTo: .subheadline))
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    /// «ул. Навои, 30 · 1,2 км от тебя · 14:03».
    private var subtitle: String {
        var parts = [place.address ?? place.coordinates]
        if let me = locator.location {
            parts.append("\(ChatGeocoder.distanceText(ChatGeocoder.distance(me.coordinate, place.coordinate))) от тебя")
        }
        if let a = place.accuracy, a > 0 { parts.append("точность \(ChatGeocoder.distanceText(a))") }
        parts.append(RuFormat.time(sentAt))
        return parts.joined(separator: " · ")
    }

    private var mapsURL: URL {
        var c = URLComponents(string: "https://maps.apple.com/")!
        c.queryItems = [URLQueryItem(name: "ll", value: "\(place.latitude),\(place.longitude)")]
        if let t = place.title { c.queryItems?.append(URLQueryItem(name: "q", value: t)) }
        return c.url!
    }

    private func openInMaps(directions: Bool) {
        let item = MKMapItem(location: CLLocation(latitude: place.latitude, longitude: place.longitude), address: nil)
        item.name = place.title ?? (place.accuracy != nil ? app.users.name(authorID) : "Геопозиция")
        item.openInMaps(launchOptions: directions ? [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault] : nil)
    }
}

extension SharedLocation {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
