import MapKit
import Observation

/// Address / place autocomplete limited to Ankara, via MapKit.
@Observable
@MainActor
final class AddressSearch: NSObject, MKLocalSearchCompleterDelegate {
    struct Destination: Hashable {
        let name: String
        let coordinate: CLLocationCoordinate2D
        let mapItem: MKMapItem

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.mapItem == rhs.mapItem }
        func hash(into hasher: inout Hasher) { hasher.combine(mapItem) }
    }

    private(set) var suggestions: [MKLocalSearchCompletion] = []

    private static let ankara = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 39.93, longitude: 32.85),
        latitudinalMeters: 60_000,
        longitudinalMeters: 60_000
    )

    @ObservationIgnored private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.region = Self.ankara
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func update(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            suggestions = []
        } else {
            completer.queryFragment = trimmed
        }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> Destination? {
        let request = MKLocalSearch.Request(completion: completion)
        request.region = Self.ankara
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        return Destination(name: completion.title, coordinate: item.placemark.coordinate, mapItem: item)
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated { suggestions = completer.results }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { suggestions = [] }
    }
}
