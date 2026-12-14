import Foundation
import Observation

enum Loadable<Value> {
    case loading
    case loaded(Value, at: Date)
    case failed
}

/// Saved stops (persisted) plus the latest arrivals per stop (in memory).
@Observable
@MainActor
final class StopStore {
    private static let key = "savedStops"
    private static let favoritesKey = "favoriteLines"

    private(set) var stops: [StopInfo]
    /// Lines the user starred; listed first at every stop.
    private(set) var favoriteLines: Set<String>
    private(set) var arrivals: [String: Loadable<[LineArrivals]>] = [:]
    let alerts = ArrivalAlerts()

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        stops = data.flatMap { try? JSONDecoder().decode([StopInfo].self, from: $0) } ?? []
        favoriteLines = Set(UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? [])
    }

    func toggleFavorite(line: String) {
        if favoriteLines.remove(line) == nil { favoriteLines.insert(line) }
        UserDefaults.standard.set(favoriteLines.sorted(), forKey: Self.favoritesKey)
    }

    /// Favourite lines first, otherwise keeping EGO's soonest-first order.
    func ordered(_ lines: [LineArrivals]) -> [LineArrivals] {
        lines.filter { favoriteLines.contains($0.line) } + lines.filter { !favoriteLines.contains($0.line) }
    }

    func isSaved(_ number: String) -> Bool {
        stops.contains { $0.number == number }
    }

    func toggleSaved(_ stop: StopInfo) {
        if isSaved(stop.number) {
            stops.removeAll { $0.number == stop.number }
        } else {
            // Search/nearby extras are per-query; keep only what identifies the stop.
            stops.append(StopInfo(number: stop.number, name: stop.name, latitude: stop.latitude, longitude: stop.longitude))
        }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        stops.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Refreshes every saved stop in parallel.
    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for stop in stops {
                group.addTask { await self.refresh(stop.number) }
            }
        }
    }

    /// Keeps showing the previous result while a refresh is in flight.
    func refresh(_ number: String) async {
        if arrivals[number] == nil { arrivals[number] = .loading }
        do {
            let lines = try await EGOAPI.arrivals(stop: number)
            arrivals[number] = .loaded(lines, at: .now)
            alerts.update(stop: number, buses: lines.flatMap(\.buses))
        } catch is CancellationError {
            return
        } catch {
            if case .loaded = arrivals[number] { return }
            arrivals[number] = .failed
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(stops), forKey: Self.key)
    }
}
