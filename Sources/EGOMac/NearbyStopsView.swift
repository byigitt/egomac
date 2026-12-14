import SwiftUI

/// "Yakınımdaki duraklar" block shown on the search screen while the query is
/// empty. Location is only requested when the user taps the button.
struct NearbyStopsView: View {
    var onOpenStop: (StopSearchResult) -> Void

    private enum Phase {
        case idle
        case loading
        case loaded([StopSearchResult])
        case failed(String)
    }

    private static let radiusMeters = 500

    @State private var phase: Phase = .idle

    var body: some View {
        VStack(spacing: 8) {
            findButton
            switch phase {
            case .idle:
                EmptyHint(text: "Hat numarası, hat adı veya durak ismi yazın")
            case .loading:
                EmptyHint(text: "Konum alınıyor…")
            case .failed(let message):
                EmptyHint(text: message)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            case .loaded(let stops) where stops.isEmpty:
                EmptyHint(text: "\(Self.radiusMeters) m içinde durak yok")
            case .loaded(let stops):
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Section(header: SectionLabel(symbol: "location", text: "YAKINDAKİ DURAKLAR")) {
                            ForEach(stops) { stop in
                                StopHitRow(hit: stop) { onOpenStop(stop) }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private var isLoading: Bool {
        if case .loading = phase { return true }
        return false
    }

    private var findButton: some View {
        Button(action: { Task { await load() } }) {
            HStack(spacing: 6) {
                Image(systemName: "location.fill")
                Text("Yakınımdaki duraklar")
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(EGOTheme.red)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(EGOTheme.red.opacity(0.08))
            )
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .padding(.horizontal, 12)
    }

    private func load() async {
        phase = .loading
        do {
            let location = try await LocationProvider.shared.currentLocation()
            let stops = try await EGOClient().nearbyStops(
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                radiusMeters: Self.radiusMeters
            )
            phase = .loaded(stops)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}
