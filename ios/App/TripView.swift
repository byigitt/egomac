import MapKit
import SwiftUI

/// "Nereye?" — pick a destination, get direct bus options from the current location.
struct TripView: View {
    private enum Phase {
        case idle
        case loading
        case done(TripPlan)
        case failed(String)
    }

    @State private var search = AddressSearch()
    @State private var query = ""
    @State private var searchActive = false
    @State private var destination: AddressSearch.Destination?
    @State private var phase: Phase = .idle

    var body: some View {
        NavigationStack {
            List {
                if searchActive || destination == nil {
                    suggestions
                } else if let destination {
                    results(for: destination)
                }
            }
            .overlay { placeholder }
            .navigationTitle("Nasıl giderim?")
            .searchable(text: $query, isPresented: $searchActive, placement: .navigationBarDrawer(displayMode: .always), prompt: "Nereye? Adres ya da yer")
            .onChange(of: query) { _, text in search.update(text) }
            .refreshable { await plan() }
            .routes()
        }
    }

    // MARK: - Suggestions

    private var suggestions: some View {
        ForEach(search.suggestions, id: \.self) { completion in
            Button {
                Task { await choose(completion) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(completion.title).foregroundStyle(.primary)
                    if !completion.subtitle.isEmpty {
                        Text(completion.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .tint(.primary)
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if destination == nil && search.suggestions.isEmpty {
            ContentUnavailableView(
                "Nereye gidiyorsun?",
                systemImage: "arrow.triangle.turn.up.right.diamond",
                description: Text("Adres ya da yer yaz; bulunduğun yerden gidebileceğin otobüsleri göstereyim.")
            )
        }
    }

    // MARK: - Results

    @ViewBuilder
    private func results(for destination: AddressSearch.Destination) -> some View {
        Section {
            switch phase {
            case .idle, .loading:
                HStack {
                    ProgressView()
                    Text("Rota aranıyor…").foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            case .done(let plan):
                if let walk = plan.walkOnly {
                    Label("Yürüyerek yaklaşık \(walk) dk", systemImage: "figure.walk")
                }
                if plan.options.isEmpty {
                    Text("Tek aktarmayla gidilebilen bir otobüs bulamadım. Metro dahil rotalar için Haritalar'ı dene.")
                        .foregroundStyle(.secondary)
                }
                ForEach(plan.options) { option in
                    NavigationLink(value: Route.trip(option)) {
                        TripOptionRow(option: option)
                    }
                }
            }
        } header: {
            Text(destination.name)
        } footer: {
            Text("Varış saatleri tarifeden tahmin edilir; bekleme süresi canlı veriden gelir (●).")
        }

        Section {
            Button("Apple Haritalar'da aç", systemImage: "map") {
                destination.mapItem.openInMaps(launchOptions: [
                    MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeTransit,
                ])
            }
        }
    }

    // MARK: - Actions

    private func choose(_ completion: MKLocalSearchCompletion) async {
        guard let resolved = await search.resolve(completion) else { return }
        destination = resolved
        searchActive = false
        query = ""
        await plan()
    }

    private func plan() async {
        guard let destination else { return }
        phase = .loading
        do {
            let here = try await LocationProvider.shared.current()
            phase = .done(try await TripPlanner.plan(from: here.coordinate, to: destination.coordinate))
        } catch let error as LocationError {
            phase = .failed(error.localizedDescription)
        } catch {
            phase = .failed("EGO'ya ulaşılamadı.")
        }
    }
}

private struct TripOptionRow: View {
    let option: TripOption

    private var first: TripLeg { option.legs[0] }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    ForEach(Array(option.legs.enumerated()), id: \.offset) { index, leg in
                        if index > 0 {
                            Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                        }
                        LineBadge(line: leg.line)
                    }
                }
                HStack(spacing: 4) {
                    if first.isLive {
                        Circle().fill(.green).frame(width: 6, height: 6)
                    }
                    Text("\(first.departure.formatted(date: .omitted, time: .shortened)) · \(first.board.name)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                }
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(option.arrival.formatted(date: .omitted, time: .shortened))
                    .font(.headline.monospacedDigit())
                Text("~\(total) dk")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var total: Int {
        max(1, Int(option.arrival.timeIntervalSinceNow / 60))
    }

    /// "🚶 6 dk · 10 durak · 🚶 9 dk" / "🚶 4 dk · 19 durak · aktarma KIZILAY · 31 durak · 🚶 4 dk"
    private var summary: String {
        var parts = ["🚶 \(option.walkToBoard) dk" + (option.boardEntrance?.label.map { " (\($0))" } ?? "")]
        for (index, leg) in option.legs.enumerated() {
            if index > 0 { parts.append("aktarma \(leg.board.name)") }
            parts.append("\(leg.stops) durak")
        }
        parts.append("🚶 \(option.walkFromAlight) dk" + (option.alightEntrance?.label.map { " (\($0))" } ?? ""))
        return parts.joined(separator: " · ")
    }
}

/// Step-by-step instructions for one option; each bus leg opens its line.
struct TripDetailView: View {
    let option: TripOption

    var body: some View {
        List {
            Section {
                if let entrance = option.boardEntrance {
                    step("figure.walk", "\(option.walkToBoard) dk yürü",
                         detail: "\(option.legs[0].board.name): \(entrance.instruction(entering: true))")
                } else {
                    step("figure.walk", "\(option.walkToBoard) dk yürü", to: option.legs[0].board)
                }
                ForEach(Array(option.legs.enumerated()), id: \.offset) { index, leg in
                    if index > 0 { transferStep(into: leg) }
                    NavigationLink(value: Route.line(leg.line, leg.board)) { legRow(leg) }
                }
                if let entrance = option.alightEntrance {
                    step("figure.walk", "\(entrance.instruction(entering: false)), \(option.walkFromAlight) dk yürü",
                         detail: "Varış ~\(time(option.arrival))")
                } else {
                    step("figure.walk", "\(option.walkFromAlight) dk yürü", detail: "Varış ~\(time(option.arrival))")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Varış saatleri tarifeden tahmin edilir; ● canlı veri.")
                    if option.boardEntrance != nil || option.alightEntrance != nil {
                        Text("İstasyon çıkışları © OpenStreetMap katkıcıları")
                    }
                }
            }
        }
        .navigationTitle(option.legs.map(\.line).joined(separator: " › "))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func legRow(_ leg: TripLeg) -> some View {
        HStack(alignment: .top, spacing: 12) {
            LineBadge(line: leg.line)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if leg.isLive { Circle().fill(.green).frame(width: 6, height: 6) }
                    Text("\(time(leg.departure)) bin → \(time(leg.arrival)) in").font(.subheadline.weight(.semibold))
                }
                Text("\(leg.board.name) (\(leg.board.number))").font(.caption)
                Text("\(leg.stops) durak · ~\(leg.ride) dk → \(leg.alight.name) (\(leg.alight.number))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func transferStep(into leg: TripLeg) -> some View {
        let wait = option.transferWait ?? 0
        if option.transferWalk > 0 {
            step("arrow.triangle.swap", "Aktarma · \(wait) dk",
                 detail: "\(option.transferWalk) dk yürü: \(leg.board.name) (\(leg.board.number)) durağına geç")
        } else {
            step("arrow.triangle.swap", "Aktarma · \(wait) dk", detail: "Aynı durakta bekle: \(leg.board.name) (\(leg.board.number))")
        }
    }

    private func step(_ symbol: String, _ title: String, to stop: StopInfo) -> some View {
        step(symbol, title, detail: "\(stop.name) (\(stop.number)) durağına")
    }

    private func step(_ symbol: String, _ title: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
