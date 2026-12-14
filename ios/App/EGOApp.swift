import SwiftUI

@main
struct EGOApp: App {
    @State private var store = StopStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(.ego)
        }
    }
}

struct RootView: View {
    @Environment(StopStore.self) private var store
    /// Stop opened from the widget.
    @State private var linkedStop: StopInfo?

    var body: some View {
        TabView {
            StopsView()
                .tabItem { Label("Duraklar", systemImage: "bus.fill") }
            TripView()
                .tabItem { Label("Git", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
            NearbyMapView()
                .tabItem { Label("Yakınımda", systemImage: "map.fill") }
        }
        .onOpenURL { url in
            guard let number = DeepLink.stopNumber(from: url) else { return }
            linkedStop = store.stops.first { $0.number == number } ?? StopInfo(number: number, name: "Durak \(number)")
        }
        .sheet(item: $linkedStop) { stop in
            NavigationStack { StopDetailView(stop: stop).routes() }
        }
    }
}
