import CoreLocation
import MapKit
import SwiftUI

/// Stops around the map's centre; follows the user's location when allowed.
struct NearbyMapView: View {
    /// Kızılay — used until (or unless) location is available.
    private static let fallback = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 39.920769, longitude: 32.854137),
        latitudinalMeters: 1200,
        longitudinalMeters: 1200
    )
    /// Search radius around the map centre. Central Ankara has ~70 stops per
    /// 500 m, so a wider radius just stacks markers.
    private static let radius = 300...600
    private static let maxMarkers = 40
    /// Zoomed out further than this, markers would only cover the centre.
    private static let maxVisibleRadius = 5000

    @State private var position: MapCameraPosition = .userLocation(fallback: .region(fallback))
    @State private var stops: [StopInfo] = []
    @State private var selectedNumber: String?
    @State private var sheetStop: StopInfo?
    @State private var tooFar = false
    @State private var locationManager = CLLocationManager()
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        Map(position: $position, selection: $selectedNumber) {
            UserAnnotation()
            ForEach(stops) { stop in
                if let coordinate = stop.coordinate {
                    Marker(stop.name, systemImage: "bus.fill", coordinate: coordinate)
                        .tint(Color.ego)
                        .tag(stop.number)
                }
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .overlay(alignment: .top) {
            if tooFar {
                Text("Durakları görmek için yakınlaş")
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.top, 8)
            }
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            loadTask?.cancel()
            loadTask = Task { await load(region: context.region) }
        }
        .onChange(of: selectedNumber) { _, number in
            sheetStop = stops.first { $0.number == number }
        }
        .sheet(item: $sheetStop, onDismiss: { selectedNumber = nil }) { stop in
            NavigationStack { StopDetailView(stop: stop).routes() }
                .presentationDetents([.medium, .large])
        }
        .onAppear {
            locationManager.requestWhenInUseAuthorization()
            // `.userLocation` can stay on the fallback region; centre on the last
            // known fix when there is one.
            if let location = locationManager.location {
                position = .region(MKCoordinateRegion(
                    center: location.coordinate, latitudinalMeters: 800, longitudinalMeters: 800
                ))
            }
        }
    }

    private func load(region: MKCoordinateRegion) async {
        let visibleRadius = Int(region.span.latitudeDelta * 111_000 / 2)
        tooFar = visibleRadius > Self.maxVisibleRadius
        guard !tooFar else {
            stops = []
            return
        }
        let found = try? await EGOAPI.nearbyStops(
            latitude: region.center.latitude,
            longitude: region.center.longitude,
            radius: min(max(visibleRadius, Self.radius.lowerBound), Self.radius.upperBound)
        )
        // Nearest first, so the cap keeps the ones around the centre.
        if let found, !Task.isCancelled { stops = Array(found.prefix(Self.maxMarkers)) }
    }
}
