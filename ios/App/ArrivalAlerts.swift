import Foundation
import Observation
import UserNotifications

/// "Notify me N minutes before this bus arrives". Uses local notifications
/// scheduled from the ETA, so no server or background mode is needed. While
/// the app is open, every refresh reschedules the alert with the bus's newer
/// ETA (matched by plate); once that bus has passed the alert is dropped.
@Observable
@MainActor
final class ArrivalAlerts {
    struct Watch: Hashable {
        let stop: String
        let stopName: String
        let line: String
        let plate: String
        let leadMinutes: Int
    }

    private(set) var watches: [String: Watch] = [:]
    private let center = UNUserNotificationCenter.current()
    private let presenter = ForegroundPresenter()

    init() {
        center.delegate = presenter
    }

    func watch(line: String, at stop: String) -> Watch? {
        watches[Self.key(stop: stop, line: line)]
    }

    /// Returns false when notifications aren't allowed.
    func start(bus: Bus, stop: StopInfo, leadMinutes: Int) async -> Bool {
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return false }
        let watch = Watch(stop: stop.number, stopName: stop.name, line: bus.line, plate: bus.plate, leadMinutes: leadMinutes)
        watches[Self.key(stop: stop.number, line: bus.line)] = watch
        schedule(watch, seconds: bus.seconds)
        return true
    }

    func stop(line: String, at stop: String) {
        let key = Self.key(stop: stop, line: line)
        watches[key] = nil
        center.removePendingNotificationRequests(withIdentifiers: [key])
    }

    /// Re-aims each watch on `stop` at its bus's latest ETA.
    func update(stop: String, buses: [Bus]) {
        for watch in watches.values where watch.stop == stop {
            let bus = buses.first { $0.line == watch.line && $0.plate == watch.plate }
            if let bus, !bus.passed {
                schedule(watch, seconds: bus.seconds)
            } else {
                // Bus passed or left the feed; a scheduled notification may still be pending.
                watches[Self.key(stop: watch.stop, line: watch.line)] = nil
            }
        }
    }

    private func schedule(_ watch: Watch, seconds: Int) {
        let content = UNMutableNotificationContent()
        content.title = "\(watch.line) yaklaşıyor"
        // Fires `leadMinutes` before arrival, or right away when the bus is already closer.
        let remaining = min(seconds, watch.leadMinutes * 60)
        content.body = remaining < 60
            ? "\(watch.plate) · \(watch.stopName) durağına geliyor"
            : "\(watch.plate) · \(watch.stopName) durağına yaklaşık \(remaining / 60) dk"
        content.sound = .default
        let delay = max(1, TimeInterval(seconds - watch.leadMinutes * 60))
        let request = UNNotificationRequest(
            identifier: Self.key(stop: watch.stop, line: watch.line),
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        )
        center.add(request)
    }

    private static func key(stop: String, line: String) -> String {
        "\(stop)|\(line)"
    }
}

/// Shows the banner even while the app is in the foreground.
private final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
