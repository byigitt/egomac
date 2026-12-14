import SwiftUI

/// One stop's live board, reachable from saved stops, search, the map and the widget.
struct StopDetailView: View {
    @Environment(StopStore.self) private var store
    let stop: StopInfo

    var body: some View {
        List {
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
        }
        .navigationTitle(stop.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refresh(stop.number) }
        .polling(every: 20) { await store.refresh(stop.number) }
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(stop.name).font(.headline).lineLimit(1)
                    Text("Durak \(stop.number)").font(.caption).foregroundStyle(.secondary)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.toggleSaved(stop)
                } label: {
                    Image(systemName: store.isSaved(stop.number) ? "star.fill" : "star")
                }
                .accessibilityLabel(store.isSaved(stop.number) ? "Kayıttan çıkar" : "Kaydet")
            }
        }
    }
}
