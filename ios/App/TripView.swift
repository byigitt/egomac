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
                    Text("Buradan oraya direkt otobüs yok. Aktarmalı rotalar için Haritalar'ı dene.")
                        .foregroundStyle(.secondary)
                }
                ForEach(plan.options) { option in
                    NavigationLink(value: Route.line(option.line, option.board)) {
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

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            LineBadge(line: option.line)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if option.isLive {
                        Circle().fill(.green).frame(width: 6, height: 6)
                    }
                    Text("\(option.departure.formatted(date: .omitted, time: .shortened)) · \(option.board.name)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                }
                Text("\(Image(systemName: "figure.walk")) \(option.walkToBoard) dk · \(option.stops) durak · \(Image(systemName: "figure.walk")) \(option.walkFromAlight) dk")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(option.alight.name) durağında in")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
}
