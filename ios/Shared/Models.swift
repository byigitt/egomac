import CoreLocation
import SwiftUI

struct StopInfo: Codable, Hashable, Identifiable, Sendable {
    let number: String
    let name: String
    var latitude: Double?
    var longitude: Double?
    /// Metres from the search point (nearby search only).
    var distance: Int?
    /// Lines serving the stop (nearby search only).
    var lines: [String] = []

    var id: String { number }

    /// Rail stations have codes like "M1" / "A14"; bus stops are numeric.
    var isStation: Bool { !number.allSatisfy(\.isNumber) }

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct Bus: Hashable, Identifiable, Sendable {
    let line: String
    let plate: String
    /// Seconds until the bus reaches the stop; 0 once it has passed.
    let seconds: Int
    let passed: Bool
    let latitude: Double?
    let longitude: Double?
    let busSequence: Int?
    let stopSequence: Int?
    /// "boş" / "az yoğun" / "yoğun".
    let occupancy: String?

    var id: String { plate }

    var stopsAway: Int? {
        guard let busSequence, let stopSequence else { return nil }
        return stopSequence - busSequence
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Live buses (soonest first) for one line at one stop, or the next
/// departure note while no bus is on the road.
struct LineArrivals: Hashable, Identifiable, Sendable {
    let line: String
    let route: String
    var buses: [Bus]
    var note: String?

    var id: String { line }
    var soonest: Int? { buses.first?.seconds }
}

/// One stop on a line's route with today's scheduled pass times.
struct RouteStop: Hashable, Sendable {
    let sequence: Int
    let number: String
    let name: String
    /// Minutes since midnight, ascending. Night services after midnight are
    /// shifted past 24:00 so the list stays ordered.
    let times: [Int]

    init(sequence: Int, number: String, name: String, times: [Int]) {
        self.sequence = sequence
        self.number = number
        self.name = name
        self.times = times.map { $0 < Self.serviceDayStart ? $0 + 24 * 60 : $0 }.sorted()
    }

    /// EGO's service day ends after the last night bus (~03:00).
    static let serviceDayStart = 4 * 60

    /// "06:40" → 400.
    static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute)
        else { return nil }
        return hour * 60 + minute
    }
}

enum ETA {
    static func text(_ seconds: Int) -> String {
        seconds < 60 ? "şimdi" : "\(seconds / 60) dk"
    }

    /// "19 · 26 dk" — one unit for the whole list so it fits on one line.
    static func list(_ seconds: [Int]) -> String {
        guard seconds.contains(where: { $0 >= 60 }) else { return "şimdi" }
        return seconds.map { $0 < 60 ? "şimdi" : "\($0 / 60)" }.joined(separator: " · ") + " dk"
    }

    /// Seconds left after `elapsed` has passed since the data was fetched.
    static func remaining(_ seconds: Int, since fetchedAt: Date, now: Date = .now) -> Int {
        max(0, seconds - Int(now.timeIntervalSince(fetchedAt)))
    }
}

enum Lines {
    /// Metro (M1, M4), Ankaray (A1) and Başkentray (B1); EGO codes each
    /// direction separately: "M1-D" / "M1-G".
    static func isRail(_ line: String) -> Bool {
        line.range(of: #"^[MAB]\d+-[DG]$"#, options: .regularExpression) != nil
    }
}

extension Color {
    static let ego = Color(red: 0.84, green: 0.12, blue: 0.16)
    static let rail = Color(red: 0.11, green: 0.36, blue: 0.72)

    static func occupancy(_ label: String) -> Color {
        let value = label.lowercased()
        if value.contains("az yoğun") || value.contains("orta") { return .orange }
        if value.contains("yoğun") || value.contains("dolu") { return .red }
        return .green
    }
}

/// Deep link the widget opens: `egoapp://stop/10940`.
enum DeepLink {
    static func stop(_ number: String) -> URL {
        URL(string: "egoapp://stop/\(number)")!
    }

    static func stopNumber(from url: URL) -> String? {
        guard url.scheme == "egoapp", url.host() == "stop" else { return nil }
        let number = url.lastPathComponent
        return number.allSatisfy(\.isNumber) && !number.isEmpty ? number : nil
    }
}
