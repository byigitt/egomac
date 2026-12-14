import AppIntents
import SwiftUI
import WidgetKit

/// The widget asks for a stop number in its own settings and fetches EGO
/// itself, so it works without an App Group (unavailable on free Apple ID
/// signing).
struct StopWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Durak"
    static let description = IntentDescription("Bir duraktaki sıradaki otobüsleri gösterir.")

    @Parameter(title: "Durak numarası", default: "")
    var stopNumber: String
}

struct StopEntry: TimelineEntry {
    let date: Date
    let stopNumber: String
    let stopName: String?
    let lines: [LineArrivals]
    let fetchedAt: Date
    let failed: Bool

    static let placeholder = StopEntry(
        date: .now,
        stopNumber: "10940",
        stopName: "Ev",
        lines: [
            LineArrivals(line: "481", route: "", buses: [.sample(seconds: 180), .sample(seconds: 1620)], note: nil),
            LineArrivals(line: "263-7", route: "", buses: [.sample(seconds: 540)], note: nil),
        ],
        fetchedAt: .now,
        failed: false
    )
}

struct StopProvider: AppIntentTimelineProvider {
    /// One entry per minute so ETAs count down between fetches.
    private static let minutes = 15

    func placeholder(in context: Context) -> StopEntry { .placeholder }

    func snapshot(for configuration: StopWidgetIntent, in context: Context) async -> StopEntry {
        context.isPreview ? .placeholder : await fetch(configuration.stopNumber, at: .now)
    }

    func timeline(for configuration: StopWidgetIntent, in context: Context) async -> Timeline<StopEntry> {
        let now = Date.now
        let first = await fetch(configuration.stopNumber, at: now)
        let entries = (0..<Self.minutes).map { minute in
            StopEntry(
                date: now.addingTimeInterval(TimeInterval(minute * 60)),
                stopNumber: first.stopNumber,
                stopName: first.stopName,
                lines: first.lines,
                fetchedAt: first.fetchedAt,
                failed: first.failed
            )
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(TimeInterval(Self.minutes * 60))))
    }

    private func fetch(_ rawNumber: String, at now: Date) async -> StopEntry {
        let number = rawNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !number.isEmpty else {
            return StopEntry(date: now, stopNumber: "", stopName: nil, lines: [], fetchedAt: now, failed: false)
        }
        async let lines = EGOAPI.arrivals(stop: number)
        async let info = EGOAPI.stop(number: number)
        do {
            let fetched = try await lines
            let name = (try? await info)?.name
            return StopEntry(date: now, stopNumber: number, stopName: name, lines: fetched, fetchedAt: now, failed: false)
        } catch {
            return StopEntry(date: now, stopNumber: number, stopName: nil, lines: [], fetchedAt: now, failed: true)
        }
    }
}

struct StopWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StopEntry

    private var lineLimit: Int {
        switch family {
        case .systemSmall, .accessoryRectangular: return 3
        default: return 4
        }
    }

    var body: some View {
        content
            .containerBackground(.fill.tertiary, for: .widget)
            .widgetURL(entry.stopNumber.isEmpty ? nil : DeepLink.stop(entry.stopNumber))
    }

    @ViewBuilder
    private var content: some View {
        if entry.stopNumber.isEmpty {
            Text("Widget'ı düzenleyip durak numarası gir")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: family == .accessoryRectangular ? 0 : 6) {
                if family != .accessoryRectangular {
                    Text(entry.stopName ?? "Durak \(entry.stopNumber)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if entry.failed {
                    Text("EGO'ya ulaşılamadı").font(.footnote)
                } else if entry.lines.isEmpty {
                    Text("Şu an sefer yok").font(.footnote)
                } else {
                    ForEach(entry.lines.prefix(lineLimit)) { line in
                        row(line)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ line: LineArrivals) -> some View {
        HStack(spacing: 6) {
            Text(line.line)
                .font(.subheadline.monospaced().weight(.bold))
                .foregroundStyle(family == .accessoryRectangular ? Color.primary : Color.ego)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(times(line))
                .font(.subheadline.monospacedDigit())
                .lineLimit(1)
        }
    }

    /// "3 dk" on small widgets; "3 · 27 · 47 dk" on medium. Without a bus on the road,
    /// the departure note — just its time ("00:01") where space is tight.
    private func times(_ line: LineArrivals) -> String {
        guard !line.buses.isEmpty else {
            guard let note = line.note else { return "—" }
            if family == .systemMedium { return note }
            return note.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression).map { String(note[$0]) } ?? note
        }
        let remaining = line.buses.map { ETA.remaining($0.seconds, since: entry.fetchedAt, now: entry.date) }
        if family == .systemMedium {
            return ETA.list(Array(remaining.prefix(3)))
        }
        return ETA.text(remaining[0])
    }
}

struct StopWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "StopWidget", intent: StopWidgetIntent.self, provider: StopProvider()) { entry in
            StopWidgetView(entry: entry)
        }
        .configurationDisplayName("Durak")
        .description("Seçtiğin duraktaki sıradaki otobüsler.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main
struct EGOWidgetBundle: WidgetBundle {
    var body: some Widget {
        StopWidget()
    }
}

private extension Bus {
    static func sample(seconds: Int) -> Bus {
        Bus(line: "", plate: "06 ABC \(seconds)", seconds: seconds, passed: false, latitude: nil, longitude: nil,
            busSequence: nil, stopSequence: nil, occupancy: nil)
    }
}
