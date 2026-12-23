import CordiceKit
import CoreLocation
import MapKit
import SwiftUI

/// Where I am, for «Локация» (when-in-use, best accuracy, only while the tab is open).
@MainActor @Observable
final class ChatLocator: NSObject, CLLocationManagerDelegate {
    private let manager: CLLocationManager
    private(set) var status: CLAuthorizationStatus = .notDetermined
    private(set) var location: CLLocation?

    var allowed: Bool { status == .authorizedWhenInUse || status == .authorizedAlways }
    var denied: Bool { status == .denied || status == .restricted }

    override init() {
        manager = CLLocationManager()
        super.init()
        status = manager.authorizationStatus
        location = manager.location
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    /// Asks the first time (the system dialog), then follows.
    func start() {
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if allowed {
            manager.startUpdatingLocation()
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in
            self.status = s
            if self.allowed { self.manager.startUpdatingLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.location = last }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// A found place: the pin goes there and the row sends its name and address.
private struct ChatFoundPlace: Hashable {
    var title: String?
    var address: String?
    var coordinate: CLLocationCoordinate2D

    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.address == b.address && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }

    func hash(into h: inout Hasher) {
        h.combine(title)
        h.combine(coordinate.latitude)
        h.combine(coordinate.longitude)
    }

    init(title: String?, address: String?, coordinate: CLLocationCoordinate2D) {
        self.title = title
        self.address = address
        self.coordinate = coordinate
    }

    init(_ item: MKMapItem) {
        self.init(title: item.name, address: ChatGeocoder.line(item), coordinate: item.location.coordinate)
    }
}

/// «Локация»: the map across the sheet with my avatar as the pin in the middle. Moving the map
/// moves the point under the pin; «тип карты» and «ко мне» on the right; under the map «Отправить
/// моё местоположение — точность N м» (or «Отправить эту точку» with its address) and the places
/// around. The header's search finds places and addresses.
struct ChatAttachLocation: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    var query: String
    var searching: Bool
    var onSend: (SharedLocation) -> Void
    var onSearchDone: () -> Void

    @State private var locator = ChatLocator()
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var center: CLLocationCoordinate2D?
    @State private var span: MKCoordinateSpan?
    /// The map was moved by hand (or to a found place): the pin picks that point.
    @State private var moved = false
    @State private var dragging = false
    @State private var satellite = false
    @State private var found: ChatFoundPlace?
    @State private var address: String?
    @State private var nearby: [MKMapItem] = []
    @State private var results: [MKMapItem] = []
    @State private var centeredOnce = false

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                map
                    .frame(height: max(160, geo.size.height * (searching ? 0.38 : 0.56)))
                list
            }
        }
        .onAppear { locator.start() }
        .onDisappear { locator.stop() }
        .onChange(of: locator.location) { _, loc in
            // Denied at first, allowed later (or the fix came late): go to me once.
            guard let loc, !centeredOnce, !moved else { return }
            centeredOnce = true
            position = .userLocation(fallback: .region(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 600, longitudinalMeters: 600)))
        }
        .task(id: query) { await search() }
        .task(id: geocodeKey) { await geocode() }
        .task(id: nearbyKey) { await loadNearby() }
    }

    // MARK: Map

    private var map: some View {
        Map(position: $position) {
            UserAnnotation()
        }
        .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic))
        .onMapCameraChange(frequency: .continuous) { _ in
            if position.positionedByUser && !dragging {
                withAnimation(Cd.Motion.base) { dragging = true }
            }
        }
        .onMapCameraChange(frequency: .onEnd) { ctx in
            center = ctx.region.center
            span = ctx.region.span
            withAnimation(Cd.Motion.bouncy) { dragging = false }
            if position.positionedByUser {
                moved = true
                if let f = found, ChatGeocoder.distance(f.coordinate, ctx.region.center) > 15 { found = nil }
            }
        }
        .overlay { pin.allowsHitTesting(false) }
        .overlay(alignment: .trailing) { mapButtons.padding(.trailing, 12) }
        .clipShape(Rectangle())
    }

    /// My avatar on a stem, its tip on the point; lifted while the map moves (Telegram).
    private var pin: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Color.white)
                if let me = app.meUser {
                    Avatar(user: UserInfo(me), size: 42)
                } else {
                    Image(systemName: "person.fill").foregroundStyle(Cd.inkFaint)
                }
            }
            .frame(width: 48, height: 48)
            .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            Rectangle().fill(Color.white).frame(width: 3, height: 12)
        }
        .offset(y: dragging ? -38 : -30)
        .overlay(alignment: .center) {
            // The point itself: a dot under the tip, with a shadow while lifted.
            Ellipse()
                .fill(Color.black.opacity(dragging ? 0.25 : 0.15))
                .frame(width: dragging ? 12 : 8, height: dragging ? 5 : 4)
        }
        .accessibilityHidden(true)
    }

    private var mapButtons: some View {
        VStack(spacing: 0) {
            Button {
                satellite.toggle()
            } label: {
                Image(systemName: satellite ? "map.fill" : "globe.europe.africa.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(satellite ? "Схема" : "Спутник")
            Rectangle().fill(Cd.line2).frame(width: 26, height: 0.5)
            Button {
                toMe()
            } label: {
                Image(systemName: moved ? "location" : "location.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("К моему местоположению")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Cd.accentInk)
        .cdGlass(RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if searching {
                    searchResults
                } else {
                    sendRows
                    if !nearby.isEmpty {
                        SectionLabel(text: "Места рядом")
                            .padding(.leading, 16)
                            .padding(.top, 16)
                            .padding(.bottom, 4)
                        ForEach(nearby, id: \.self) { item in
                            placeRow(item) {
                                let p = ChatFoundPlace(item)
                                onSend(SharedLocation(latitude: p.coordinate.latitude, longitude: p.coordinate.longitude, title: p.title, address: p.address))
                            }
                        }
                    }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private var sendRows: some View {
        if moved || found != nil, let point = found?.coordinate ?? center {
            actionRow(
                symbol: "mappin", tint: Cd.accent,
                title: found?.title.map { "Отправить: \($0)" } ?? "Отправить эту точку",
                subtitle: found?.address ?? address ?? (dragging ? "Определяем адрес…" : coordinates(point))
            ) {
                onSend(SharedLocation(latitude: point.latitude, longitude: point.longitude, title: found?.title, address: found?.address ?? address))
            }
        }
        if let me = locator.location {
            actionRow(
                symbol: "location.fill", tint: Color(hex: 0x2F7CF6),
                title: "Отправить моё местоположение",
                subtitle: accuracy(me.horizontalAccuracy)
            ) {
                onSend(SharedLocation(latitude: me.coordinate.latitude, longitude: me.coordinate.longitude, accuracy: max(0, me.horizontalAccuracy)))
            }
        } else if locator.denied {
            actionRow(
                symbol: "location.slash.fill", tint: Cd.ink4,
                title: "Геопозиция выключена",
                subtitle: "Разрешите её в настройках — или двигайте карту и отправьте точку"
            ) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        } else if !moved {
            actionRow(symbol: "location.fill", tint: Color(hex: 0x2F7CF6), title: "Ищем вас на карте…", subtitle: "Или двигайте карту и отправьте точку") {}
                .disabled(true)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if results.isEmpty {
            Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "Название места, улица или адрес" : "Ищем…")
                .font(.onest(14, relativeTo: .subheadline))
                .foregroundStyle(Cd.inkFaint)
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
        }
        ForEach(results, id: \.self) { item in
            placeRow(item) {
                let p = ChatFoundPlace(item)
                found = p
                moved = true
                withAnimation(Cd.Motion.panel) {
                    position = .region(MKCoordinateRegion(center: p.coordinate, latitudinalMeters: 500, longitudinalMeters: 500))
                }
                onSearchDone()
            }
        }
    }

    private func actionRow(symbol: String, tint: Color, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(tint, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.onest(16, .semibold, relativeTo: .body))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.onest(13.5, relativeTo: .footnote))
                        .foregroundStyle(Cd.inkFaint)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func placeRow(_ item: MKMapItem, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: ChatGeocoder.symbol(item))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Cd.accentInk)
                    .frame(width: 44, height: 44)
                    .background(Cd.accentSoft, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name ?? "Место")
                        .font(.onest(15.5, .semibold, relativeTo: .body))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    if let line = ChatGeocoder.line(item) {
                        Text(line)
                            .font(.onest(13, relativeTo: .footnote))
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let me = locator.location {
                    Text(ChatGeocoder.distanceText(ChatGeocoder.distance(me.coordinate, item.location.coordinate)))
                        .font(.onest(12.5, relativeTo: .caption))
                        .foregroundStyle(Cd.inkFaint)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Work

    private func toMe() {
        found = nil
        moved = false
        address = nil
        if locator.denied, let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
            return
        }
        locator.start()
        withAnimation(Cd.Motion.panel) {
            position = .userLocation(fallback: position.fallbackPosition ?? .automatic)
        }
    }

    /// The point under the pin, rounded to ~10 m, so tiny moves don't ask the geocoder again.
    private var geocodeKey: String {
        guard moved, found == nil, let c = center else { return "" }
        return String(format: "%.4f,%.4f", c.latitude, c.longitude)
    }

    private func geocode() async {
        address = nil
        guard !geocodeKey.isEmpty, let c = center else { return }
        try? await Task.sleep(for: .milliseconds(200))
        if Task.isCancelled { return }
        address = await ChatGeocoder.address(c)
    }

    /// The map's centre (or me) rounded to ~100 m: the places around are asked again past that.
    private var nearbyKey: String {
        guard let c = center ?? locator.location?.coordinate else { return "" }
        return String(format: "%.3f,%.3f", c.latitude, c.longitude)
    }

    private func loadNearby() async {
        guard let c = center ?? locator.location?.coordinate else { return }
        try? await Task.sleep(for: .milliseconds(300))
        if Task.isCancelled { return }
        let items = await ChatGeocoder.nearby(c)
        if !Task.isCancelled { nearby = items }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            results = []
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        if Task.isCancelled { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = q
        request.resultTypes = [.pointOfInterest, .address]
        if let c = center ?? locator.location?.coordinate {
            request.region = MKCoordinateRegion(center: c, span: span ?? MKCoordinateSpan(latitudeDelta: 0.3, longitudeDelta: 0.3))
        }
        let items = (try? await MKLocalSearch(request: request).start().mapItems) ?? []
        if !Task.isCancelled { results = Array(items.prefix(20)) }
    }

    private func accuracy(_ metres: CLLocationAccuracy) -> String {
        guard metres >= 0 else { return "Точность неизвестна" }
        return "Точность \(ChatGeocoder.distanceText(metres))"
    }

    private func coordinates(_ c: CLLocationCoordinate2D) -> String {
        SharedLocation(latitude: c.latitude, longitude: c.longitude).coordinates
    }
}

/// Addresses, places and distances (MapKit's iOS 26 geocoding; no CLGeocoder).
enum ChatGeocoder {
    static func address(_ c: CLLocationCoordinate2D) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: CLLocation(latitude: c.latitude, longitude: c.longitude)) else { return nil }
        guard let item = try? await request.mapItems.first else { return nil }
        return line(item) ?? item.name
    }

    static func nearby(_ c: CLLocationCoordinate2D) async -> [MKMapItem] {
        let request = MKLocalPointsOfInterestRequest(center: c, radius: 400)
        let items = (try? await MKLocalSearch(request: request).start().mapItems) ?? []
        return Array(items.sorted { distance(c, $0.location.coordinate) < distance(c, $1.location.coordinate) }.prefix(12))
    }

    /// «улица Навои, 30» — the short address, or the full one.
    static func line(_ item: MKMapItem) -> String? {
        let s = item.address?.shortAddress ?? item.address?.fullAddress
        return s.flatMap { $0.isEmpty ? nil : $0.replacingOccurrences(of: "\n", with: ", ") }
    }

    static func symbol(_ item: MKMapItem) -> String {
        guard let c = item.pointOfInterestCategory else { return "mappin" }
        switch c {
        case .cafe, .bakery: return "cup.and.saucer.fill"
        case .restaurant, .foodMarket: return "fork.knife"
        case .store: return "bag.fill"
        case .hotel: return "bed.double.fill"
        case .park, .nationalPark: return "tree.fill"
        case .museum, .theater: return "building.columns.fill"
        case .publicTransport, .airport: return "tram.fill"
        case .hospital, .pharmacy: return "cross.case.fill"
        case .school, .university: return "graduationcap.fill"
        default: return "mappin"
        }
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// «15 м», «1,2 км», «34 км».
    static func distanceText(_ metres: CLLocationDistance) -> String {
        if metres < 1000 { return "\(Int(metres.rounded())) м" }
        let km = metres / 1000
        return km < 10 ? String(format: "%.1f км", km).replacingOccurrences(of: ".", with: ",") : "\(Int(km.rounded())) км"
    }
}
