import CoreLocation

/// One-shot "where am I" for the nearby-stops list. Asks for permission on
/// first use; macOS remembers the answer per app bundle, so this only works
/// from the packaged `.app` (see `build.sh` for the usage-description keys).
@MainActor
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    static let shared = LocationProvider()

    private let manager = CLLocationManager()
    /// Callers that arrive while a fix is in flight share its result.
    private var waiters: [CheckedContinuation<CLLocation, Error>] = []

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func currentLocation() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            waiters.append(continuation)
            if waiters.count == 1 { advance() }
        }
    }

    /// Ask for permission while undetermined, otherwise request a single fix.
    /// Re-entered from the authorization callback once the user answers.
    private func advance() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            finish(.failure(LocationError.denied))
        default:
            manager.requestLocation()
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume(with: result) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if !self.waiters.isEmpty { self.advance() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in self.finish(.success(location)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let mapped: Error = (error as? CLError)?.code == .denied ? LocationError.denied : LocationError.unavailable
        Task { @MainActor in self.finish(.failure(mapped)) }
    }
}

enum LocationError: Error, LocalizedError {
    case denied
    case unavailable

    var errorDescription: String? {
        switch self {
        case .denied:
            return "Konum izni yok. Sistem Ayarları › Gizlilik ve Güvenlik › Konum Servisleri'nden EGO Mac'e izin verin."
        case .unavailable:
            return "Konum alınamadı. Wi-Fi açık mı?"
        }
    }
}
