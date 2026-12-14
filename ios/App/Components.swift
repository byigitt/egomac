import SwiftUI

enum Route: Hashable {
    case stop(StopInfo)
    case line(String, StopInfo)
    case trip(TripOption)
}

extension View {
    /// Runs `action` now and then every `seconds` while the view is on screen.
    func polling(every seconds: Double, id: some Equatable = 0, _ action: @escaping () async -> Void) -> some View {
        task(id: id) {
            while !Task.isCancelled {
                await action()
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    func routes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .stop(let stop): StopDetailView(stop: stop)
            case .line(let line, let stop): LineDetailView(line: line, stop: stop)
            case .trip(let option): TripDetailView(option: option)
            }
        }
    }
}

/// Map pin for a stop: its number, so it can be matched with the sign at the stop.
/// Rail stations get the rail colour and a train glyph.
struct StopPin: View {
    let stop: StopInfo

    var body: some View {
        let colour = stop.isStation ? Color.rail : Color.ego
        HStack(spacing: 2) {
            if stop.isStation { Image(systemName: "tram.fill") }
            Text(stop.number).monospacedDigit()
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(colour)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(.white, in: .capsule)
        .overlay(Capsule().stroke(colour, lineWidth: 1.5))
    }
}

/// Buses picked from a map cluster; each opens its line from the stop that reported it.
struct BusListView: View {
    let buses: [(bus: Bus, stop: StopInfo)]

    var body: some View {
        List(buses, id: \.bus.id) { item in
            NavigationLink(value: Route.line(item.bus.line, item.stop)) {
                HStack(spacing: 12) {
                    LineBadge(line: item.bus.line)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.bus.plate).font(.body.monospaced())
                        Text("\(item.stop.name) durağına \(ETA.text(item.bus.seconds))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("\(buses.count) otobüs")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Map pin for a live bus: its line (or how many buses a cluster holds).
struct BusPin: View {
    let line: String

    var body: some View {
        Label(line, systemImage: "bus.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.ego, in: .capsule)
            .overlay(Capsule().stroke(.white, lineWidth: 1))
    }
}

struct LineBadge: View {
    let line: String

    var body: some View {
        let rail = Lines.isRail(line)
        HStack(spacing: 3) {
            if rail { Image(systemName: "tram.fill").font(.caption2) }
            Text(line).font(.subheadline.monospaced().weight(.bold))
        }
        .foregroundStyle(.white)
        .frame(minWidth: 52)
        .padding(.horizontal, rail ? 4 : 0)
        .padding(.vertical, 5)
        .background(rail ? Color.rail : Color.ego, in: .rect(cornerRadius: 6))
    }
}

/// One line at one stop: badge, route, next ETAs.
struct LineRow: View {
    let line: LineArrivals
    let fetchedAt: Date
    let watching: Bool
    let favorite: Bool

    var body: some View {
        HStack(spacing: 12) {
            LineBadge(line: line.line)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.route)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let note = line.note, line.buses.isEmpty {
                    Text(note).font(.footnote)
                }
            }
            Spacer(minLength: 8)
            if favorite {
                Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
            }
            if watching {
                Image(systemName: "bell.fill").font(.caption).foregroundStyle(Color.ego)
            }
            etas
        }
    }

    @ViewBuilder
    private var etas: some View {
        if let first = line.buses.first {
            VStack(alignment: .trailing, spacing: 1) {
                Text(ETA.text(ETA.remaining(first.seconds, since: fetchedAt)))
                    .font(.headline.monospacedDigit())
                let later = line.buses.dropFirst().prefix(2)
                if !later.isEmpty {
                    // "sonra": buses often run bunched, and a bare "19 dk · 29 dk" under
                    // a big "19 dk" reads like a duplicate.
                    Text("sonra " + ETA.list(later.map { ETA.remaining($0.seconds, since: fetchedAt) }))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct StopListRow: View {
    let stop: StopInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stop.name).font(.body)
            HStack(spacing: 6) {
                if let distance = stop.distance { Text("\(distance) m") }
                Text(stop.number).monospacedDigit()
                if !stop.lines.isEmpty {
                    Text(stop.lines.joined(separator: ", ")).lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
