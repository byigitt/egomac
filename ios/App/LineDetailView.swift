import MapKit
import SwiftUI

/// One line relative to one stop: live buses on a map and in a list, today's
/// pass times at the stop, and the "notify me" bell.
struct LineDetailView: View {
    @Environment(StopStore.self) private var store
    let line: String
    let stop: StopInfo

    @State private var buses: Loadable<[Bus]> = .loading
    @State private var passTimes: [String] = []
    @State private var notificationsDenied = false

    private var upcoming: [Bus] {
        guard case .loaded(let all, _) = buses else { return [] }
        return all.filter { !$0.passed }
    }

    var body: some View {
        List {
            Section { map }
                .listRowInsets(EdgeInsets())

            Section("Otobüsler") { busRows }

            if !passTimes.isEmpty {
                Section("Bugün \(stop.name) durağından geçiş") {
                    PassTimesGrid(times: passTimes)
                }
            }
        }
        .navigationTitle(line)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    store.toggleFavorite(line: line)
                } label: {
                    Image(systemName: store.favoriteLines.contains(line) ? "star.fill" : "star")
                }
                .accessibilityLabel(store.favoriteLines.contains(line) ? "Favorilerden çıkar" : "Favorilere ekle")
                alertMenu
            }
        }
        .refreshable { await loadBuses() }
        .polling(every: 15) { await loadBuses() }
        .task { passTimes = (try? await EGOAPI.passTimes(line: line, stop: stop.number)) ?? [] }
        .alert("Bildirim izni yok", isPresented: $notificationsDenied) {
            Button("Ayarlar") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            Button("Tamam", role: .cancel) {}
        } message: {
            Text("Otobüs yaklaşınca haber verebilmem için Ayarlar'dan bildirimlere izin ver.")
        }
    }

    // MARK: - Map

    private var map: some View {
        Map(initialPosition: .automatic) {
            if let coordinate = stop.coordinate {
                Annotation(stop.name, coordinate: coordinate) { StopPin(stop: stop) }
            }
            ForEach(upcoming) { bus in
                if let coordinate = bus.coordinate {
                    Annotation(bus.plate, coordinate: coordinate) { BusPin(line: bus.line) }
                }
            }
        }
        .frame(height: 240)
    }

    // MARK: - Buses

    @ViewBuilder
    private var busRows: some View {
        switch buses {
        case .loading:
            ProgressView().frame(maxWidth: .infinity)
        case .failed:
            Label("EGO'ya ulaşılamadı", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
        case .loaded(let all, _) where all.isEmpty:
            Text("Yolda otobüs yok").foregroundStyle(.secondary)
        case .loaded(let all, let fetchedAt):
            ForEach(all) { bus in
                BusRow(bus: bus, fetchedAt: fetchedAt)
            }
        }
    }

    private func loadBuses() async {
        do {
            let fresh = try await EGOAPI.buses(line: line, stop: stop.number)
            buses = .loaded(fresh, at: .now)
            store.alerts.update(stop: stop.number, buses: fresh)
        } catch is CancellationError {
            return
        } catch {
            if case .loaded = buses { return }
            buses = .failed
        }
    }

    // MARK: - Alerts

    private var alertMenu: some View {
        let watch = store.alerts.watch(line: line, at: stop.number)
        return Menu {
            if let watch {
                Text("\(watch.plate) için \(watch.leadMinutes) dk önce")
                Button("Bildirimi kapat", systemImage: "bell.slash", role: .destructive) {
                    store.alerts.stop(line: line, at: stop.number)
                }
            } else if let next = upcoming.first {
                Section("Sıradaki otobüs \(next.plate)") {
                    ForEach([2, 5, 10], id: \.self) { minutes in
                        Button("\(minutes) dk kala haber ver") {
                            Task {
                                notificationsDenied = !(await store.alerts.start(bus: next, stop: stop, leadMinutes: minutes))
                            }
                        }
                    }
                }
            } else {
                Text("Yolda otobüs yok")
            }
        } label: {
            Image(systemName: watch == nil ? "bell" : "bell.fill")
        }
        .accessibilityLabel("Yaklaşınca haber ver")
    }
}

private struct BusRow: View {
    let bus: Bus
    let fetchedAt: Date

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(bus.plate).font(.body.monospaced())
                HStack(spacing: 6) {
                    if let away = bus.stopsAway, !bus.passed {
                        Text(away > 0 ? "\(away) durak" : "durakta")
                    }
                    if let occupancy = bus.occupancy {
                        Text(occupancy).foregroundStyle(Color.occupancy(occupancy))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text(bus.passed ? "geçti" : ETA.text(ETA.remaining(bus.seconds, since: fetchedAt)))
                .font(.headline.monospacedDigit())
                .foregroundStyle(bus.passed ? .secondary : .primary)
        }
    }
}

/// Today's times in a grid; past ones dimmed, the next one highlighted.
private struct PassTimesGrid: View {
    let times: [String]

    var body: some View {
        let now = Date.now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let next = times.firstIndex { $0 >= now } ?? times.count
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 8) {
            ForEach(Array(times.enumerated()), id: \.offset) { index, time in
                Text(time)
                    .font(.callout.monospacedDigit().weight(index == next ? .bold : .regular))
                    .foregroundStyle(index == next ? Color.ego : index < next ? .secondary : .primary)
            }
        }
        .padding(.vertical, 4)
    }
}
