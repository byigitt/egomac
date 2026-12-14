import Foundation

/// EGO endpoints used by the app and the widget. Wire format and quirks:
/// `docs/api-discovery.md`. Rows declare only the fields we read and decode
/// them leniently, so a field changing type (as `doluluk` did in Dec 2026)
/// can't empty a whole response.
enum EGOAPI {
    private static let host = "https://egocptsrvand.ego.gov.tr"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": "EGO Cepte/8 CFNetwork/1568.300.101 Darwin/24.0.0"]
        return URLSession(configuration: config)
    }()

    /// Every line serving a stop, soonest first.
    static func arrivals(stop: String) async throws -> [LineArrivals] {
        let rows: [BusRow] = try await get(service, fnc: "Otobusler", ["VER": "3.1.0", "LAN": "tr", "DURAK": stop])
        return LineArrivals.group(rows)
    }

    /// Every bus on `line` (passed ones included), ETAs against `stop`.
    static func buses(line: String, stop: String) async throws -> [Bus] {
        let rows: [BusRow] = try await get(service, fnc: "Otobus", ["VER": "3.1.0", "LAN": "tr", "HAT": line, "DURAK": stop])
        return rows.compactMap(\.bus).sorted { ($0.passed ? 1 : 0, $0.seconds) < ($1.passed ? 1 : 0, $1.seconds) }
    }

    static func stop(number: String) async throws -> StopInfo? {
        let rows: [StopRow] = try await get(hibrit, fnc: "Durak", ["KOD": number])
        return rows.lazy.compactMap { $0.info(includeStations: true) }.first
    }

    /// Name or number search; EGO caps it at 30 rows.
    static func searchStops(_ query: String) async throws -> [StopInfo] {
        let rows: [StopRow] = try await get(hibrit, fnc: "Duraklar", ["QUERY": query])
        return rows.compactMap { $0.info(includeStations: false) }
    }

    /// Bus stops (and, with `includeStations`, rail stations) around a point, nearest first.
    static func nearbyStops(latitude: Double, longitude: Double, radius: Int, includeStations: Bool = false) async throws -> [StopInfo] {
        let rows: [StopRow] = try await get(hibrit, fnc: "YakinDuraklar", [
            "LAT": String(latitude), "LNG": String(longitude), "MSF": String(radius),
        ])
        return rows.compactMap { $0.info(includeStations: includeStations) }
            .sorted { ($0.distance ?? .max) < ($1.distance ?? .max) }
    }

    /// A line's stops in route order, each with today's scheduled pass times.
    /// Ring lines start and end at the same stop.
    static func route(line: String) async throws -> [RouteStop] {
        let rows: [RouteRow] = try await get(hibrit, fnc: "DuraklardanGecisSaatleri", ["HAT": line])
        return rows.compactMap(\.stop).sorted { $0.sequence < $1.sequence }
    }

    /// Today's scheduled pass times ("06:40") of `line` at `stop`. EGO only
    /// serves the current day type.
    static func passTimes(line: String, stop: String) async throws -> [String] {
        let rows: [PassRow] = try await get(hibrit, fnc: "DuraktanGecisSaatleri", ["HAT": line, "DURAK": stop])
        return rows.compactMap(\.time)
    }

    // MARK: - Transport

    private static let service = "/mblSrv14/service.asp"
    private static let hibrit = "/hibrit/action.asp"

    private static func get<Row: Decodable>(_ path: String, fnc: String, _ params: [String: String]) async throws -> [Row] {
        var comps = URLComponents(string: host + path)!
        comps.queryItems = [URLQueryItem(name: "FNC", value: fnc)]
            + params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        let (data, response) = try await session.data(from: comps.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Envelope<Row>.self, from: data).table ?? []
    }
}

// MARK: - Wire format

private struct Envelope<Row: Decodable>: Decodable {
    let table: [Row]?
}

/// A field EGO normally sends as a string. Numbers are accepted too; anything
/// else becomes nil instead of failing the row.
private struct Lenient: Decodable {
    let string: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            string = trimmed.isEmpty ? nil : trimmed
        } else if let number = try? container.decode(Double.self) {
            string = number == number.rounded() ? String(Int(number)) : String(number)
        } else {
            string = nil
        }
    }

    var int: Int? { string.flatMap { Int($0) } }
    var double: Double? { string.flatMap { Double($0) } }
}

/// `doluluk`: a label string until Dec 2026, now `{ "densityLevel": "yoğun" }`,
/// `{ "message": "no data" }` or `{}`.
private struct Occupancy: Decodable {
    let label: String?

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            label = text.isEmpty ? nil : text
            return
        }
        struct Density: Decodable { let densityLevel: String? }
        label = (try? Density(from: decoder))?.densityLevel
    }
}

fileprivate struct BusRow: Decodable {
    let hat_no: Lenient?
    let hat_kisa_kod: Lenient?
    let hat_ad: Lenient?
    let plaka_no: Lenient?
    let saniye: Lenient?
    let sure: Lenient?
    let lat: Lenient?
    let lng: Lenient?
    let durak_sira_no: Lenient?
    let secili_durak_sira_no: Lenient?
    let doluluk: Occupancy?

    var line: String { hat_kisa_kod?.string ?? hat_no?.string ?? "?" }

    /// nil for scheduled rows (no bus on the road yet).
    var bus: Bus? {
        guard let plate = plaka_no?.string, let seconds = saniye?.int else { return nil }
        // EGO marks buses that already passed the stop with saniye=999999.
        let passed = seconds >= 999_999
        return Bus(
            line: line,
            plate: plate,
            seconds: passed ? 0 : seconds,
            passed: passed,
            latitude: lat?.double,
            longitude: lng?.double,
            busSequence: durak_sira_no?.int,
            stopSequence: secili_durak_sira_no?.int,
            occupancy: doluluk?.label
        )
    }

    /// "Sonraki Hareket Saati İlk Duraktan\n15:40 / 14 dk Sonra" → "kalkış 15:40",
    /// "Bugün İçin Son Hareket Saati …" → "son sefer 23:30",
    /// "Hattın Bugün İçin Başka Servisi Yok" → "bugün sefer yok".
    var departureNote: String? {
        guard let raw = sure?.string else { return nil }
        if raw.localizedCaseInsensitiveContains("servisi yok") { return "bugün sefer yok" }
        guard let range = raw.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression) else {
            return raw.components(separatedBy: .newlines).first
        }
        let prefix = raw.localizedCaseInsensitiveContains("son hareket") ? "son sefer" : "kalkış"
        return "\(prefix) \(raw[range])"
    }
}

private extension LineArrivals {
    static func group(_ rows: [BusRow]) -> [LineArrivals] {
        var order: [String] = []
        var byLine: [String: LineArrivals] = [:]
        for row in rows {
            let line = row.line
            if byLine[line] == nil {
                order.append(line)
                byLine[line] = LineArrivals(line: line, route: row.hat_ad?.string ?? "", buses: [], note: nil)
            }
            if let bus = row.bus {
                if !bus.passed { byLine[line]!.buses.append(bus) }
            } else if byLine[line]!.note == nil {
                byLine[line]!.note = row.departureNote
            }
        }
        return order
            .compactMap { line in byLine[line].map { var l = $0; l.buses.sort { $0.seconds < $1.seconds }; return l } }
            .sorted { ($0.soonest ?? .max, $0.line) < ($1.soonest ?? .max, $1.line) }
    }
}

private struct StopRow: Decodable {
    let kod: Lenient?
    let ad: Lenient?
    let lat: Lenient?
    let lng: Lenient?
    let msf: Lenient?
    let hatlar: Lenient?

    /// Rail stations come back with codes like "M1". The live bus endpoints
    /// only have timetable rows for them, so only the trip planner wants them.
    func info(includeStations: Bool) -> StopInfo? {
        guard let number = kod?.string, includeStations || number.allSatisfy(\.isNumber),
              let name = ad?.string else { return nil }
        return StopInfo(
            number: number,
            name: name,
            latitude: lat?.double,
            longitude: lng?.double,
            distance: msf?.int,
            lines: hatlar?.string?
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty } ?? []
        )
    }
}

private struct RouteRow: Decodable {
    let sira: Lenient?
    let kod: Lenient?
    let ad: Lenient?
    let saat: Lenient?

    var stop: RouteStop? {
        guard let sequence = sira?.int, let number = kod?.string else { return nil }
        // "06:20   06:35   06:50   " → minutes since midnight.
        let times = (saat?.string ?? "")
            .split(whereSeparator: \.isWhitespace)
            .compactMap { RouteStop.minutes(String($0)) }
        return RouteStop(sequence: sequence, number: number, name: ad?.string ?? number, times: times)
    }
}

private struct PassRow: Decodable {
    let saat: Lenient?
    let dakika: Lenient?

    var time: String? {
        guard let hour = saat?.int, let minute = dakika?.int else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }
}
