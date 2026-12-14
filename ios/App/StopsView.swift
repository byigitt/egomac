import SwiftUI

/// Saved stops with live arrivals; the search field finds stops on the EGO server.
struct StopsView: View {
    @Environment(StopStore.self) private var store
    @State private var query = ""
    @State private var results: [StopInfo] = []
    @State private var searching = false

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                if trimmedQuery.isEmpty {
                    ForEach(store.stops) { stop in
                        StopSection(stop: stop)
                    }
                } else {
                    searchResults
                }
            }
            .overlay { emptyState }
            .navigationTitle("Duraklar")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Durak adı veya numarası")
            .task(id: trimmedQuery) { await search() }
            .refreshable { await store.refreshAll() }
            .polling(every: 20) { await store.refreshAll() }
            .toolbar {
                if store.stops.count > 1 && trimmedQuery.isEmpty {
                    NavigationLink { ReorderStopsView() } label: { Image(systemName: "arrow.up.arrow.down") }
                }
            }
            .routes()
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        ForEach(results) { stop in
            NavigationLink(value: Route.stop(stop)) {
                HStack {
                    StopListRow(stop: stop)
                    Spacer()
                    if store.isSaved(stop.number) {
                        Image(systemName: "star.fill").foregroundStyle(Color.ego)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if trimmedQuery.isEmpty && store.stops.isEmpty {
            ContentUnavailableView(
                "Henüz durak yok",
                systemImage: "bus",
                description: Text("Yukarıdan durak adı ya da numarası ara, ★ ile kaydet.")
            )
        } else if !trimmedQuery.isEmpty && results.isEmpty && !searching {
            ContentUnavailableView.search(text: trimmedQuery)
        }
    }

    private func search() async {
        guard !trimmedQuery.isEmpty else {
            results = []
            return
        }
        searching = true
        defer { searching = false }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        if let found = try? await EGOAPI.searchStops(trimmedQuery), !Task.isCancelled {
            results = found
        }
    }
}

/// One saved stop and its lines.
private struct StopSection: View {
    @Environment(StopStore.self) private var store
    let stop: StopInfo

    var body: some View {
        Section {
            switch store.arrivals[stop.number] {
            case nil, .loading:
                ProgressView().frame(maxWidth: .infinity)
            case .failed:
                Label("EGO'ya ulaşılamadı", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
            case .loaded(let lines, _) where lines.isEmpty:
                Text("Şu an sefer yok").foregroundStyle(.secondary)
            case .loaded(let lines, let fetchedAt):
                ForEach(store.ordered(lines)) { line in
                    NavigationLink(value: Route.line(line.line, stop)) {
                        LineRow(
                            line: line,
                            fetchedAt: fetchedAt,
                            watching: store.alerts.watch(line: line.line, at: stop.number) != nil,
                            favorite: store.favoriteLines.contains(line.line)
                        )
                    }
                }
            }
        } header: {
            NavigationLink(value: Route.stop(stop)) {
                HStack {
                    Text(stop.name)
                    Spacer()
                    Text(stop.number).monospacedDigit()
                }
            }
            .foregroundStyle(.secondary)
        }
    }
}

private struct ReorderStopsView: View {
    @Environment(StopStore.self) private var store

    var body: some View {
        List {
            ForEach(store.stops) { stop in
                StopListRow(stop: stop)
            }
            .onMove { store.move(from: $0, to: $1) }
            .onDelete { offsets in
                for index in offsets { store.toggleSaved(store.stops[index]) }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Durakları düzenle")
    }
}
