import CoreLocation
import MapKit
import SwiftUI

/// Stops and/or live buses within an adjustable radius of the map's centre,
/// optionally narrowed to one line.
struct NearbyMapView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case stops = "Duraklar"
        case buses = "Otobüsler"
        case all = "Hepsi"
        var id: Self { self }
    }

    /// A live bus and the stop whose feed reported it (used to open its line).
    private struct NearbyBus: Hashable, Identifiable {
        let bus: Bus
        let stop: StopInfo
        var id: String { bus.plate }
    }

    /// Buses close enough on screen to share one pin.
    private struct BusCluster: Identifiable {
        let buses: [NearbyBus]
        let coordinate: CLLocationCoordinate2D
        var id: String { buses.map(\.id).sorted().joined(separator: ",") }

        /// Largest distance of a member from the centre, in metres.
        var spread: CLLocationDistance {
            let centre = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            return buses.compactMap(\.bus.coordinate)
                .map { centre.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }
                .max() ?? 0
        }
    }

    private enum Sheet: Identifiable {
        case stop(StopInfo)
        case bus(NearbyBus)
        case buses([NearbyBus])

        var id: String {
            switch self {
            case .stop(let stop): "stop:\(stop.number)"
            case .bus(let bus): "bus:\(bus.id)"
            case .buses(let buses): "buses:" + buses.map(\.id).joined(separator: ",")
            }
        }
    }

    /// The circle being searched; stops reload when it changes.
    private struct Area: Equatable {
        let radius: Int
        let latitude: Int
        let longitude: Int
    }

    /// What the bus poll depends on; nil while buses aren't shown.
    private struct BusQuery: Equatable {
        let area: Area
        let line: String?
        let stops: [String]
    }

    /// Kızılay — used until (or unless) location is available.
    private static let fallback = CLLocationCoordinate2D(latitude: 39.920769, longitude: 32.854137)
    static let radii = [250, 500, 750, 1000, 1500]
    private static let maxStops = 80
    /// No endpoint lists buses by area; the nearest stops' feeds are merged instead.
    private static let busFeedStops = 10
    /// Zoomed out further than this, the circle is too small to be useful.
    private static let maxVisibleRadius = 8000

    @State private var position: MapCameraPosition = .userLocation(
        fallback: .region(MKCoordinateRegion(center: fallback, latitudinalMeters: 1400, longitudinalMeters: 1400))
    )
    @State private var mode: Mode = .stops
    @State private var radius = 500
    @State private var lineFilter: String?
    @State private var center: CLLocationCoordinate2D?
    /// Visible map height in metres; sets how close buses must be to merge.
    @State private var visibleMetres: CLLocationDistance = 1400
    @State private var tooFar = false
    @State private var stops: [StopInfo] = []
    @State private var buses: [NearbyBus] = []
    @State private var loadingBuses = false
    @State private var sheet: Sheet?
    @State private var locationManager = CLLocationManager()

    private var visibleStops: [StopInfo] {
        guard mode != .buses, !tooFar else { return [] }
        return stops.filter { stop in lineFilter.map { stop.lines.contains($0) } ?? true }
    }

    private var visibleBuses: [NearbyBus] {
        guard mode != .stops, !tooFar else { return [] }
        return buses.filter { lineFilter == nil || $0.bus.line == lineFilter }
    }

    private var lineOptions: [String] {
        Set(stops.flatMap(\.lines) + buses.map(\.bus.line)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var area: Area {
        Area(radius: radius, latitude: Int((center?.latitude ?? 0) * 10_000), longitude: Int((center?.longitude ?? 0) * 10_000))
    }

    /// Bus stops whose feeds are merged for live buses (station feeds only carry timetable rows).
    private var busFeeds: [StopInfo] {
        Array(stops
            .filter { stop in !stop.isStation && (lineFilter.map { stop.lines.contains($0) } ?? true) }
            .prefix(Self.busFeedStops))
    }

    private var busQuery: BusQuery? {
        guard mode != .stops, !tooFar else { return nil }
        return BusQuery(area: area, line: lineFilter, stops: busFeeds.map(\.number))
    }

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
            if let center, !tooFar {
                MapCircle(center: center, radius: CLLocationDistance(radius))
                    .foregroundStyle(Color.ego.opacity(0.06))
                    .stroke(Color.ego.opacity(0.5), lineWidth: 1)
            }
            ForEach(visibleStops) { stop in
                if let coordinate = stop.coordinate {
                    Annotation(stop.name, coordinate: coordinate) {
                        Button { sheet = .stop(stop) } label: { StopPin(stop: stop) }
                    }
                    .annotationTitles(.hidden)
                }
            }
            ForEach(busClusters) { cluster in
                Annotation(cluster.buses[0].bus.plate, coordinate: cluster.coordinate) {
                    Button { open(cluster) } label: {
                        if cluster.buses.count == 1 {
                            BusPin(line: cluster.buses[0].bus.line)
                        } else {
                            // "3 otobüs", not "3", which would read as line 3.
                            BusPin(line: "\(cluster.buses.count) otobüs")
                        }
                    }
                }
                .annotationTitles(.hidden)
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .safeAreaInset(edge: .top) { controls }
        .onMapCameraChange(frequency: .onEnd) { context in
            center = context.region.center
            visibleMetres = context.region.span.latitudeDelta * 111_000
            tooFar = Int(context.region.span.latitudeDelta * 111_000 / 2) > Self.maxVisibleRadius
        }
        .onChange(of: radius) { _, newRadius in zoom(to: newRadius) }
        .task(id: area) { await loadStops() }
        .polling(every: 15, id: busQuery) { await loadBuses() }
        .sheet(item: $sheet) { sheet in
            NavigationStack {
                switch sheet {
                case .stop(let stop): StopDetailView(stop: stop).routes()
                case .bus(let nearby): LineDetailView(line: nearby.bus.line, stop: nearby.stop).routes()
                case .buses(let buses): BusListView(buses: buses.map { ($0.bus, $0.stop) }).routes()
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            locationManager.requestWhenInUseAuthorization()
            // `.userLocation` can stay on the fallback region; centre on the last
            // known fix when there is one.
            if let location = locationManager.location {
                position = .region(region(around: location.coordinate, radius: radius))
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 8) {
            modePicker

            HStack {
                Menu {
                    Picker("Yarıçap", selection: $radius) {
                        ForEach(Self.radii, id: \.self) { Text("\($0) m").tag($0) }
                    }
                } label: {
                    Label("\(radius) m", systemImage: "circle.dashed")
                }

                Spacer()

                Menu {
                    Button("Tüm hatlar") { lineFilter = nil }
                    Divider()
                    ForEach(lineOptions, id: \.self) { line in
                        Button(line) { lineFilter = line }
                    }
                } label: {
                    Label(lineFilter ?? "Tüm hatlar", systemImage: "line.3.horizontal.decrease.circle")
                }

                Spacer()

                if loadingBuses && mode != .stops {
                    ProgressView().controlSize(.mini)
                }
                Text(tooFar ? "Yakınlaş" : summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        .padding(10)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .padding(.horizontal)
    }

    /// Plain buttons rather than a segmented `Picker`: over the map, taps on the
    /// picker's middle segment were dropped.
    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(Mode.allCases) { option in
                Button {
                    mode = option
                } label: {
                    Text(option.rawValue)
                        .font(.subheadline.weight(mode == option ? .semibold : .regular))
                        .foregroundStyle(mode == option ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(mode == option ? Color.primary.opacity(0.12) : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == option ? .isSelected : [])
                .accessibilityIdentifier("nearby-mode-\(option.rawValue)")
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: .capsule)
    }

    private var summary: String {
        switch mode {
        case .stops: "\(visibleStops.count) durak"
        case .buses: "\(visibleBuses.count) otobüs"
        case .all: "\(visibleStops.count) durak · \(visibleBuses.count) otobüs"
        }
    }

    // MARK: - Clustering

    /// Greedy grouping: a bus joins the first cluster whose centre is within
    /// ~40 pt on screen. Fine for the few dozen buses shown at once.
    private var busClusters: [BusCluster] {
        let threshold = visibleMetres / 20
        var groups: [(centre: CLLocation, members: [NearbyBus])] = []
        for bus in visibleBuses {
            guard let coordinate = bus.bus.coordinate else { continue }
            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            if let index = groups.firstIndex(where: { $0.centre.distance(from: location) <= threshold }) {
                groups[index].members.append(bus)
            } else {
                groups.append((location, [bus]))
            }
        }
        return groups.map { group in
            let coordinates = group.members.compactMap(\.bus.coordinate)
            let latitude = coordinates.map(\.latitude).reduce(0, +) / Double(coordinates.count)
            let longitude = coordinates.map(\.longitude).reduce(0, +) / Double(coordinates.count)
            return BusCluster(
                buses: group.members.sorted { $0.bus.line.localizedStandardCompare($1.bus.line) == .orderedAscending },
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            )
        }
    }

    /// One bus opens its line; a spread-out group zooms in; buses at the same
    /// spot (bunched at a stop) are listed.
    private func open(_ cluster: BusCluster) {
        if cluster.buses.count == 1 {
            sheet = .bus(cluster.buses[0])
        } else if cluster.spread > 25 {
            let span = max(cluster.spread * 4, 200)
            withAnimation {
                position = .region(MKCoordinateRegion(center: cluster.coordinate, latitudinalMeters: span, longitudinalMeters: span))
            }
        } else {
            sheet = .buses(cluster.buses)
        }
    }

    // MARK: - Loading

    private func loadStops() async {
        guard let center, !tooFar else { return }
        guard let found = try? await EGOAPI.nearbyStops(
            latitude: center.latitude, longitude: center.longitude, radius: radius, includeStations: true
        ), !Task.isCancelled else { return }
        stops = Array(found.prefix(Self.maxStops))
    }

    /// Live buses inside the circle, merged from the nearest stops' feeds.
    /// Keeps the previous buses on screen until the new set is in.
    private func loadBuses() async {
        guard busQuery != nil, let center else { return }
        let feeds = busFeeds
        guard !feeds.isEmpty else { return }
        loadingBuses = true
        defer { loadingBuses = false }
        let reported = await withTaskGroup(of: [NearbyBus].self) { group in
            for stop in feeds {
                group.addTask {
                    let lines = (try? await EGOAPI.arrivals(stop: stop.number)) ?? []
                    return lines.flatMap(\.buses).map { NearbyBus(bus: $0, stop: stop) }
                }
            }
            var all: [NearbyBus] = []
            for await batch in group { all += batch }
            return all
        }
        let here = CLLocation(latitude: center.latitude, longitude: center.longitude)
        var nearest: [String: NearbyBus] = [:]
        for candidate in reported {
            guard let coordinate = candidate.bus.coordinate,
                  here.distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) <= Double(radius)
            else { continue }
            // The same bus appears in several stops' feeds; keep the stop it reaches first.
            if nearest[candidate.id].map({ candidate.bus.seconds < $0.bus.seconds }) ?? true {
                nearest[candidate.id] = candidate
            }
        }
        // A newer query (mode, map move, filter) took over while this one was in flight.
        guard !Task.isCancelled else { return }
        buses = Array(nearest.values)
    }

    private func zoom(to radius: Int) {
        guard let center else { return }
        withAnimation { position = .region(region(around: center, radius: radius)) }
    }

    private func region(around center: CLLocationCoordinate2D, radius: Int) -> MKCoordinateRegion {
        let span = CLLocationDistance(radius) * 2.6
        return MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span)
    }
}
