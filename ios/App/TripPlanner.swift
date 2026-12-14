import CoreLocation
import Foundation

/// One bus ride.
struct TripLeg: Hashable, Sendable {
    let line: String
    let board: StopInfo
    let alight: StopInfo
    let departure: Date
    /// Departure comes from a live bus rather than the timetable.
    let isLive: Bool
    let stops: Int
    let ride: Int

    var arrival: Date { departure.addingTimeInterval(TimeInterval(ride * 60)) }
}

/// Walk → one or two bus legs → walk.
struct TripOption: Hashable, Identifiable, Sendable {
    let legs: [TripLeg]
    let walkToBoard: Int
    let walkFromAlight: Int
    /// Walk between the two legs' stops (0 when both use the same stop).
    var transferWalk = 0
    /// False for same-named stops, which still need a distance check.
    var transferVerified = true
    /// Station entrance to use when the trip starts / ends at a rail station.
    var boardEntrance: StationEntrance?
    var alightEntrance: StationEntrance?

    var id: String { legs.map { "\($0.line)@\($0.board.number)>\($0.alight.number)" }.joined(separator: "|") }
    var departure: Date { legs[0].departure }
    var arrival: Date { legs[legs.count - 1].arrival.addingTimeInterval(TimeInterval(walkFromAlight * 60)) }
    var isTransfer: Bool { legs.count > 1 }
    /// Minutes between getting off the first bus and the second one leaving
    /// (includes `transferWalk`).
    var transferWait: Int? {
        guard legs.count == 2 else { return nil }
        return Int(legs[1].departure.timeIntervalSince(legs[0].arrival) / 60)
    }
}

struct TripPlan: Sendable {
    let options: [TripOption]
    /// Set when the destination is close enough that walking is worth showing.
    let walkOnly: Int?
}

/// Bus and rail trips between two points, direct or with one transfer.
///
/// 1. Stops and stations within `searchRadius` of both ends, with the lines serving them (`YakinDuraklar`).
/// 2. Each candidate line's ordered route and timetable (`DuraklardanGecisSaatleri`).
/// 3. Direct: board and alight on the same line, in route order.
///    Transfer: line A to a stop where line B can be boarded later on its route — the same stop,
///    a same-named stop (hub platforms) or a stop next to a rail station (`StationIndex`).
///    Timing: next departure after walking there, ride time from the timetable.
/// 4. The best few are re-timed with live ETAs at their first boarding stop (`Otobusler`).
enum TripPlanner {
    static let searchRadius = 600
    /// People walk further to a metro station than to a bus stop.
    static let stationRadius = 1500
    static let maxOptions = 5
    static let maxTransferOptions = 3
    /// Lines per end considered for transfers, nearest stop first.
    static let transferLinesPerEnd = 12
    /// Minimum time to change buses at the same stop.
    static let transferBuffer = 2
    /// Hubs give each direction its own stop number under the same name
    /// ("GÜVENPARK"); changing between those is a short walk.
    static let namedTransferWalk = 3
    /// Same-named stops further apart than this aren't the same hub.
    static let maxTransferDistance: Double = 400
    static let maxTransferWait = 30
    /// Only buses leaving within this many minutes are offered.
    static let maxLeadTime = 120
    /// A transfer is only worth showing if it beats the best direct bus by this much.
    static let transferGain = 5

    /// Walking straight-line distance × detour factor at 80 m/min.
    static func walkMinutes(_ metres: Int) -> Int {
        max(1, Int((Double(metres) * 1.3 / 80).rounded(.up)))
    }

    static func plan(from origin: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D, now: Date = .now) async throws -> TripPlan {
        let distance = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
        let walkOnly = distance < 1500 ? walkMinutes(Int(distance)) : nil

        async let originStops = EGOAPI.nearbyStops(
            latitude: origin.latitude, longitude: origin.longitude, radius: stationRadius, includeStations: true
        )
        async let destinationStops = EGOAPI.nearbyStops(
            latitude: destination.latitude, longitude: destination.longitude, radius: stationRadius, includeStations: true
        )
        let (originsNearby, destinationsNearby) = try await (walkable(originStops), walkable(destinationStops))
        // Walk to the nearest entrance rather than the station's centre point.
        let (origins, boardEntrances) = viaEntrances(originsNearby, from: origin)
        let (destinations, alightEntrances) = viaEntrances(destinationsNearby, from: destination)

        let fromLines = linesByProximity(origins)
        let toLines = linesByProximity(destinations)
        let direct = fromLines.filter(Set(toLines).contains)
        // Rail lines reach far, so they're always worth trying as a transfer leg.
        let transferFrom = Set(fromLines.prefix(transferLinesPerEnd)).union(fromLines.filter(Lines.isRail))
        let transferTo = Set(toLines.prefix(transferLinesPerEnd)).union(toLines.filter(Lines.isRail))
        let routes = await fetchRoutes(Array(Set(direct).union(transferFrom).union(transferTo)))

        let input = Input(origins: origins, destinations: destinations, routes: routes,
                          fromLines: transferFrom, toLines: transferTo)
        let scheduled = options(input, live: [:], now: now)

        // Live ETAs only for the boarding stops that matter.
        let boards = Set(scheduled.map(\.legs[0].board.number))
        let live = await fetchLive(Array(boards))
        let timed = options(input, live: live, now: now).map { option in
            var option = option
            option.boardEntrance = boardEntrances[option.legs[0].board.number]
            option.alightEntrance = alightEntrances[option.legs[option.legs.count - 1].alight.number]
            return option
        }
        return TripPlan(options: await droppingFarTransfers(timed), walkOnly: walkOnly)
    }

    /// Stations get their distance measured to the entrance nearest `point`;
    /// returns the adjusted stops and the chosen entrance per station.
    private static func viaEntrances(_ stops: [StopInfo], from point: CLLocationCoordinate2D) -> ([StopInfo], [String: StationEntrance]) {
        var entrances: [String: StationEntrance] = [:]
        let adjusted = stops.map { stop -> StopInfo in
            guard stop.isStation, let (entrance, metres) = StationIndex.nearestEntrance(of: stop.number, to: point) else { return stop }
            entrances[stop.number] = entrance
            var stop = stop
            stop.distance = metres
            return stop
        }
        return (adjusted, entrances)
    }

    /// Same-named transfer stops are checked against real coordinates; only
    /// the handful of shown options need the lookup.
    private static func droppingFarTransfers(_ options: [TripOption]) async -> [TripOption] {
        let pairs = options.compactMap { option -> (String, String)? in
            guard !option.transferVerified else { return nil }
            return (option.legs[0].alight.number, option.legs[1].board.number)
        }
        let numbers = Set(pairs.flatMap { [$0.0, $0.1] })
        let coordinates = await withTaskGroup(of: (String, CLLocation?).self) { group in
            for number in numbers {
                group.addTask {
                    let stop = try? await EGOAPI.stop(number: number)
                    return (number, stop?.coordinate.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) })
                }
            }
            var out: [String: CLLocation] = [:]
            for await (number, location) in group { out[number] = location }
            return out
        }
        return options.filter { option in
            guard !option.transferVerified else { return true }
            guard let from = coordinates[option.legs[0].alight.number],
                  let to = coordinates[option.legs[1].board.number] else { return false }
            return from.distance(from: to) <= maxTransferDistance
        }
    }

    struct Input {
        let origins: [StopInfo]
        let destinations: [StopInfo]
        let routes: [String: [RouteStop]]
        /// Lines allowed as the first / second leg of a transfer.
        let fromLines: Set<String>
        let toLines: Set<String>
    }

    /// Direct options plus transfers that beat them. Pure — all data passed in.
    static func options(_ input: Input, live: [String: [LineArrivals]], now: Date) -> [TripOption] {
        let indexed = input.routes.mapValues(IndexedRoute.init)
        let direct = directOptions(input, indexed, live: live, now: now)
        let transfers = transferOptions(input, indexed, live: live, now: now)

        let bestDirect = direct.first?.arrival ?? .distantFuture
        let worthwhile = transfers
            .filter { $0.arrival.addingTimeInterval(TimeInterval(transferGain * 60)) <= bestDirect }
            .prefix(maxTransferOptions)
        return Array((direct + worthwhile).sorted(by: earlier).prefix(maxOptions))
    }

    // MARK: - Direct

    private static func directOptions(_ input: Input, _ routes: [String: IndexedRoute], live: [String: [LineArrivals]], now: Date) -> [TripOption] {
        var best: [String: TripOption] = [:]
        for (line, route) in routes {
            for board in input.origins where board.lines.contains(line) {
                let walk = walkMinutes(board.distance ?? 0)
                for boardIndex in route.positions[board.number] ?? [] {
                    guard let (departure, isLive) = nextDeparture(
                        line: line, at: route.stops[boardIndex], live: live[board.number], after: walk, now: now
                    ) else { continue }
                    for alight in input.destinations where alight.lines.contains(line) {
                        guard let alightIndex = route.next(alight.number, after: boardIndex) else { continue }
                        let leg = makeLeg(line: line, route: route, from: boardIndex, to: alightIndex, board: board,
                                          alight: alight, departure: departure, isLive: isLive)
                        let option = TripOption(legs: [leg], walkToBoard: walk, walkFromAlight: walkMinutes(alight.distance ?? 0))
                        if best[line].map({ earlier(option, $0) }) ?? true { best[line] = option }
                    }
                }
            }
        }
        return best.values.sorted(by: earlier)
    }

    // MARK: - One transfer

    private static func transferOptions(_ input: Input, _ routes: [String: IndexedRoute], live: [String: [LineArrivals]], now: Date) -> [TripOption] {
        var best: [String: TripOption] = [:]
        let firstLines = routes.filter { input.fromLines.contains($0.key) }
        let secondLines = routes.filter { input.toLines.contains($0.key) }

        for (firstLine, first) in firstLines {
            for board in input.origins where board.lines.contains(firstLine) {
                let walk = walkMinutes(board.distance ?? 0)
                for boardIndex in first.positions[board.number] ?? [] {
                    guard let (departure, isLive) = nextDeparture(
                        line: firstLine, at: first.stops[boardIndex], live: live[board.number], after: walk, now: now
                    ) else { continue }

                    for transferIndex in (boardIndex + 1)..<first.stops.count {
                        let transferStop = first.stops[transferIndex]
                        let transferInfo = StopInfo(number: transferStop.number, name: transferStop.name)
                        var firstLeg: TripLeg?

                        for (secondLine, second) in secondLines where secondLine != firstLine {
                            for (changeIndex, changeWalk, verified) in second.changes(at: transferStop) {
                                for alight in input.destinations where alight.lines.contains(secondLine) {
                                    guard let alightIndex = second.next(alight.number, after: changeIndex) else { continue }

                                    let leg1 = firstLeg ?? makeLeg(line: firstLine, route: first, from: boardIndex, to: transferIndex,
                                                                   board: board, alight: transferInfo, departure: departure, isLive: isLive)
                                    firstLeg = leg1

                                    let changeStop = second.stops[changeIndex]
                                    let ready = serviceMinute(leg1.arrival) + transferBuffer + changeWalk
                                    guard let minute = changeStop.times.first(where: { $0 >= ready }),
                                          minute - ready <= maxTransferWait else { continue }
                                    let departure2 = now.addingTimeInterval(TimeInterval((minute - serviceMinute(now)) * 60))
                                    let leg2 = makeLeg(line: secondLine, route: second, from: changeIndex, to: alightIndex,
                                                       board: StopInfo(number: changeStop.number, name: changeStop.name),
                                                       alight: alight, departure: departure2, isLive: false)
                                    let option = TripOption(legs: [leg1, leg2], walkToBoard: walk,
                                                            walkFromAlight: walkMinutes(alight.distance ?? 0),
                                                            transferWalk: changeWalk, transferVerified: verified)
                                    let key = "\(firstLine)>\(secondLine)"
                                    if best[key].map({ earlier(option, $0) }) ?? true { best[key] = option }
                                }
                            }
                        }
                    }
                }
            }
        }
        return best.values.sorted(by: earlier)
    }

    // MARK: - Timing

    private static func makeLeg(line: String, route: IndexedRoute, from boardIndex: Int, to alightIndex: Int,
                                board: StopInfo, alight: StopInfo, departure: Date, isLive: Bool) -> TripLeg {
        let stops = alightIndex - boardIndex
        let ride = rideMinutes(to: route.stops[alightIndex], departure: departure, stops: stops)
        return TripLeg(line: line, board: board, alight: alight, departure: departure, isLive: isLive, stops: stops, ride: ride)
    }

    /// The first bus we can still catch after walking `walk` minutes: live if
    /// one is on the road, else the timetable.
    private static func nextDeparture(line: String, at stop: RouteStop, live: [LineArrivals]?, after walk: Int, now: Date) -> (Date, Bool)? {
        let ready = now.addingTimeInterval(TimeInterval(walk * 60))
        if let bus = live?.first(where: { $0.line == line })?.buses
            .first(where: { now.addingTimeInterval(TimeInterval($0.seconds)) >= ready }) {
            return (now.addingTimeInterval(TimeInterval(bus.seconds)), true)
        }
        let nowMinute = serviceMinute(now)
        guard let minute = stop.times.first(where: { $0 >= nowMinute + walk }),
              minute - nowMinute <= maxLeadTime else { return nil }
        return (now.addingTimeInterval(TimeInterval((minute - nowMinute) * 60)), false)
    }

    /// Timetable difference between the two stops for the same trip, i.e. the
    /// first pass at the alighting stop after departing. EGO's per-stop lists
    /// don't line up trip by trip, so anything outside a plausible city-bus
    /// pace (0.8–4 min per stop) falls back to ~1.2 min per stop.
    private static func rideMinutes(to alight: RouteStop, departure: Date, stops: Int) -> Int {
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

    private static func earlier(_ a: TripOption, _ b: TripOption) -> Bool {
        (a.arrival, a.legs.count, a.id) < (b.arrival, b.legs.count, b.id)
    }

    /// Bus stops within `searchRadius`, stations within `stationRadius`.
    private static func walkable(_ stops: [StopInfo]) -> [StopInfo] {
        stops.filter { ($0.distance ?? .max) <= ($0.isStation ? stationRadius : searchRadius) }
    }

    /// Unique lines at `stops`, nearest stop first.
    private static func linesByProximity(_ stops: [StopInfo]) -> [String] {
        var seen = Set<String>()
        return stops
            .sorted { ($0.distance ?? .max) < ($1.distance ?? .max) }
            .flatMap(\.lines)
            .filter { seen.insert($0).inserted }
    }

    // MARK: - Fetching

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

/// A route with stop-number / stop-name → positions lookups (ring lines visit a stop twice).
private struct IndexedRoute {
    let stops: [RouteStop]
    let positions: [String: [Int]]
    let byName: [String: [Int]]

    init(_ stops: [RouteStop]) {
        self.stops = stops
        var positions: [String: [Int]] = [:]
        var byName: [String: [Int]] = [:]
        for (index, stop) in stops.enumerated() {
            positions[stop.number, default: []].append(index)
            byName[stop.name, default: []].append(index)
        }
        self.positions = positions
        self.byName = byName
    }

    func next(_ number: String, after index: Int) -> Int? {
        positions[number]?.first { $0 > index }
    }

    /// Where this route can be boarded from `stop`, best first: the same stop,
    /// a same-named stop (unverified, short walk), or a stop next to a rail
    /// station on either side.
    func changes(at stop: RouteStop) -> [(index: Int, walk: Int, verified: Bool)] {
        if let same = positions[stop.number]?.first { return [(same, 0, true)] }
        if let named = byName[stop.name]?.first { return [(named, TripPlanner.namedTransferWalk, false)] }
        for neighbour in StationIndex.linked[stop.number] ?? [] {
            if let index = positions[neighbour]?.first { return [(index, StationIndex.walkMinutes, true)] }
        }
        return []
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
