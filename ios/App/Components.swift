import SwiftUI

enum Route: Hashable {
    case stop(StopInfo)
    case line(String, StopInfo)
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
            }
        }
    }
}

struct LineBadge: View {
    let line: String

    var body: some View {
        Text(line)
            .font(.subheadline.monospaced().weight(.bold))
            .foregroundStyle(.white)
            .frame(minWidth: 52)
            .padding(.vertical, 5)
            .background(Color.ego, in: .rect(cornerRadius: 6))
    }
}

/// One line at one stop: badge, route, next ETAs.
struct LineRow: View {
    let line: LineArrivals
    let fetchedAt: Date
    let watching: Bool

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
