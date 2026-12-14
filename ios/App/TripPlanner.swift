import CoreLocation
import Foundation

/// One way to get there on a single bus: walk → ride → walk.
struct TripOption: Hashable, Identifiable, Sendable {
    let line: String
    /// `distance` is the walk from the origin, in metres.
    let board: StopInfo
    /// `distance` is the walk to the destination, in metres.
    let alight: StopInfo
    let walkToBoard: Int
    let departure: Date
    /// Departure comes from a live bus rather than the timetable.
    let isLive: Bool
    let stops: Int
    let ride: Int
    let walkFromAlight: Int

    var id: String { "\(line)|\(board.number)|\(alight.number)" }
    var arrival: Date { departure.addingTimeInterval(TimeInterval((ride + walkFromAlight) * 60)) }
}

struct TripPlan: Sendable {
    let options: [TripOption]
    /// Set when the destination is close enough that walking is worth showing.
    let walkOnly: Int?
}

/// Direct (no transfer) bus trips between two points.
///
/// 1. Stops within `searchRadius` of both ends, with the lines serving them (`YakinDuraklar`).
/// 2. Lines serving both ends; each line's ordered route and timetable (`DuraklardanGecisSaatleri`).
/// 3. For every boarding/alighting pair in route order: walk, next departure, ride time from the
///    timetable, walk. Best per line wins.
/// 4. The best few are re-timed with live ETAs at their boarding stop (`Otobusler`).
enum TripPlanner {
    static let searchRadius = 600
    static let maxLines = 30
    static let maxOptions = 5
    /// Walking straight-line distance × detour factor at 80 m/min.
    static func walkMinutes(_ metres: Int) -> Int {
        max(1, Int((Double(metres) * 1.3 / 80).rounded(.up)))
    }

    static func plan(from origin: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D, now: Date = .now) async throws -> TripPlan {
        let distance = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
        let walkOnly = distance < 1500 ? walkMinutes(Int(distance)) : nil

        async let originStops = EGOAPI.nearbyStops(latitude: origin.latitude, longitude: origin.longitude, radius: searchRadius)
        async let destinationStops = EGOAPI.nearbyStops(latitude: destination.latitude, longitude: destination.longitude, radius: searchRadius)
        let (origins, destinations) = try await (originStops, destinationStops)

        let lines = candidateLines(origins: origins, destinations: destinations)
        let routes = await fetchRoutes(lines)
        let scheduled = options(origins: origins, destinations: destinations, routes: routes, live: [:], now: now)

        // Live ETAs only for the boarding stops that matter.
        let boards = Set(scheduled.prefix(maxOptions).map(\.board.number))
        let live = await fetchLive(Array(boards))
        let timed = options(origins: origins, destinations: destinations, routes: routes, live: live, now: now)
        return TripPlan(options: Array(timed.prefix(maxOptions)), walkOnly: walkOnly)
    }

    /// Lines serving both ends, nearest boarding stop first.
    static func candidateLines(origins: [StopInfo], destinations: [StopInfo]) -> [String] {
        let destinationLines = Set(destinations.flatMap(\.lines))
        var seen = Set<String>()
        return origins
            .sorted { ($0.distance ?? .max) < ($1.distance ?? .max) }
            .flatMap(\.lines)
            .filter { destinationLines.contains($0) && seen.insert($0).inserted }
            .prefix(maxLines)
            .map { $0 }
    }

    /// Best option per line, earliest arrival first. Pure — all data passed in.
    static func options(
        origins: [StopInfo],
        destinations: [StopInfo],
        routes: [String: [RouteStop]],
        live: [String: [LineArrivals]],
        now: Date
    ) -> [TripOption] {
        let nowMinute = serviceMinute(now)
        var best: [String: TripOption] = [:]

        for (line, route) in routes {
            var positions: [String: [Int]] = [:]
            for (index, stop) in route.enumerated() { positions[stop.number, default: []].append(index) }

            for board in origins where board.lines.contains(line) {
                let walkToBoard = walkMinutes(board.distance ?? 0)
                let ready = now.addingTimeInterval(TimeInterval(walkToBoard * 60))
                for boardIndex in positions[board.number] ?? [] {
                    guard let (departure, isLive) = nextDeparture(
                        line: line, at: route[boardIndex], live: live[board.number],
                        ready: ready, readyMinute: nowMinute + walkToBoard, now: now
                    ) else { continue }

                    for alight in destinations where alight.lines.contains(line) {
                        guard let alightIndex = positions[alight.number]?.first(where: { $0 > boardIndex }) else { continue }
                        let stops = alightIndex - boardIndex
                        let ride = rideMinutes(from: route[boardIndex], to: route[alightIndex], departure: departure, stops: stops)
                        let option = TripOption(
                            line: line, board: board, alight: alight, walkToBoard: walkToBoard,
                            departure: departure, isLive: isLive, stops: stops, ride: ride,
                            walkFromAlight: walkMinutes(alight.distance ?? 0)
                        )
                        if best[line].map({ option.arrival < $0.arrival }) ?? true { best[line] = option }
                    }
                }
            }
        }
        return best.values.sorted { ($0.arrival, $0.line) < ($1.arrival, $1.line) }
    }

    /// The first bus we can still catch: live if one is on the road, else the timetable.
    private static func nextDeparture(
        line: String, at stop: RouteStop, live: [LineArrivals]?, ready: Date, readyMinute: Int, now: Date
    ) -> (Date, Bool)? {
        if let bus = live?.first(where: { $0.line == line })?.buses
            .first(where: { now.addingTimeInterval(TimeInterval($0.seconds)) >= ready }) {
            return (now.addingTimeInterval(TimeInterval(bus.seconds)), true)
        }
        guard let minute = stop.times.first(where: { $0 >= readyMinute }) else { return nil }
        return (now.addingTimeInterval(TimeInterval((minute - serviceMinute(now)) * 60)), false)
    }

    /// Timetable difference between the two stops for the same trip, i.e. the
    /// first pass at the alighting stop after departing. EGO's per-stop lists
    /// don't line up trip by trip, so anything outside a plausible city-bus
    /// pace (0.8–4 min per stop) falls back to ~1.2 min per stop.
    private static func rideMinutes(from board: RouteStop, to alight: RouteStop, departure: Date, stops: Int) -> Int {
        let departureMinute = serviceMinute(departure)
        let estimate = max(1, Int((Double(stops) * 1.2).rounded()))
        guard let arrival = alight.times.first(where: { $0 > departureMinute }) else { return estimate }
        let ride = arrival - departureMinute
        return (Double(stops) * 0.8...Double(stops) * 4).contains(Double(ride)) ? ride : estimate
    }

    /// Minutes since midnight in Ankara, shifted like `RouteStop.times`.
    private static func serviceMinute(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return minute < RouteStop.serviceDayStart ? minute + 24 * 60 : minute
    }

    private static func fetchRoutes(_ lines: [String]) async -> [String: [RouteStop]] {
        await withTaskGroup(of: (String, [RouteStop]?).self) { group in
            for line in lines {
                group.addTask { (line, try? await RouteCache.shared.route(line)) }
            }
            var out: [String: [RouteStop]] = [:]
            for await (line, route) in group { out[line] = route }
            return out
        }
    }

    private static func fetchLive(_ stops: [String]) async -> [String: [LineArrivals]] {
        await withTaskGroup(of: (String, [LineArrivals]?).self) { group in
            for stop in stops {
                group.addTask { (stop, try? await EGOAPI.arrivals(stop: stop)) }
            }
            var out: [String: [LineArrivals]] = [:]
            for await (stop, lines) in group { out[stop] = lines }
            return out
        }
    }
}

/// Routes change at most daily; repeated searches reuse them.
actor RouteCache {
    static let shared = RouteCache()
    private var routes: [String: (day: Date, stops: [RouteStop])] = [:]

    func route(_ line: String) async throws -> [RouteStop] {
        let today = Calendar.current.startOfDay(for: .now)
        if let cached = routes[line], cached.day == today { return cached.stops }
        let stops = try await EGOAPI.route(line: line)
        routes[line] = (today, stops)
        return stops
    }
}
