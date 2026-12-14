import CoreLocation
import Foundation

/// A station entrance from OpenStreetMap ("Meşrutiyet çıkışı").
struct StationEntrance: Hashable, Sendable {
    let name: String?
    let latitude: Double
    let longitude: Double

    /// "Meşrutiyet çıkışı" / "Karanfil Caddesi çıkışı"; nil when OSM has no name.
    var label: String? {
        guard let name else { return nil }
        return name.localizedCaseInsensitiveContains("çıkış") ? name : "\(name) çıkışı"
    }

    /// "Meşrutiyet çıkışından gir" / "en yakın çıkıştan çık".
    func instruction(entering: Bool) -> String {
        let verb = entering ? "gir" : "çık"
        guard let label else { return entering ? "En yakın girişten gir" : "En yakın çıkıştan çık" }
        let via = label.hasSuffix("çıkışı") ? String(label.dropLast()) + "ından" : "\(label) üzerinden"
        return "\(via) \(verb)"
    }
}

/// Rail stations from the bundled `Stations.json` (regenerate with
/// `ios/station-index.sh`): the stops within walking distance of each station
/// and its entrances. Rail station names never match bus stop names, so this
/// is how the planner knows where a bus and a train meet.
enum StationIndex {
    /// Walk between a station and an adjacent stop or platform.
    static let walkMinutes = 4

    private struct Station: Decodable {
        let lat: Double
        let lng: Double
        let neighbours: [String]
        let entrances: [Entrance]

        struct Entrance: Decodable {
            let name: String?
            let lat: Double
            let lng: Double
        }
    }

    private static let stations: [String: Station] = {
        guard let url = Bundle.main.url(forResource: "Stations", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let stations = try? JSONDecoder().decode([String: Station].self, from: data)
        else { return [:] }
        return stations
    }()

    /// Stop code → codes it connects to on foot. Symmetric: station → bus
    /// stops and bus stop → stations.
    static let linked: [String: [String]] = {
        var linked = stations.mapValues(\.neighbours)
        for (station, value) in stations {
            for stop in value.neighbours { linked[stop, default: []].append(station) }
        }
        return linked
    }()

    /// The entrance of `station` closest to `point`, and how far it is in metres.
    static func nearestEntrance(of station: String, to point: CLLocationCoordinate2D) -> (entrance: StationEntrance, metres: Int)? {
        let here = CLLocation(latitude: point.latitude, longitude: point.longitude)
        return stations[station]?.entrances
            .map { entrance -> (StationEntrance, Int) in
                let metres = here.distance(from: CLLocation(latitude: entrance.lat, longitude: entrance.lng))
                return (StationEntrance(name: entrance.name, latitude: entrance.lat, longitude: entrance.lng), Int(metres))
            }
            .min { $0.1 < $1.1 }
    }
}
