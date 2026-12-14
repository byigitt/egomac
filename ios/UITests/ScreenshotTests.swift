import XCTest

/// Walks the main screens against the live EGO API and attaches a screenshot
/// of each. Run with `ios/screenshots.sh`; images land in `ios/screenshots/`.
/// Read-only: never taps ★, so it's safe on a phone with real saved stops.
final class ScreenshotTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
    }

    func testScreens() {
        sleep(3)
        snap("1-duraklar")

        // Search and open a stop.
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("kızılay")
        let result = app.staticTexts["KIZILAY"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        sleep(1)
        snap("2-arama")

        result.tap()
        let firstLine = firstHittableRow()
        sleep(2)
        snap("3-durak")

        firstLine.tap()
        sleep(5)
        snap("4-hat")

        app.tabBars.buttons["Yakınımda"].tap()
        sleep(6)
        snap("5-yakinimda")
        tapMode("Otobüsler")
        sleep(6)
        snap("5b-yakinimda-otobus")

        // Trip planning from the current location.
        app.tabBars.buttons["Git"].tap()
        let destination = app.searchFields.firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        destination.tap()
        // `TRIP_DESTINATION=... bash ios/screenshots.sh` (xcodebuild forwards TEST_RUNNER_*).
        let target = ProcessInfo.processInfo.environment["TRIP_DESTINATION"].flatMap { $0.isEmpty ? nil : $0 }
        destination.typeText(target ?? "Ulus Meydanı")
        sleep(2)
        let suggestion = firstHittableRow()
        snap("6-git-arama")
        suggestion.tap()
        XCTAssertTrue(waitForTripResults())
        snap("7-git-sonuc")

        let option = firstHittableRow()
        option.tap()
        sleep(2)
        snap("8-git-detay")
    }

    /// 🔔 on the soonest line at Kızılay: grants permission if asked, then expects the
    /// banner. With the bus under 10 minutes away the notification fires within seconds.
    func testArrivalAlert() {
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("kızılay")
        let stop = app.staticTexts["KIZILAY"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 15))
        stop.tap()
        firstHittableRow().tap()
        sleep(3)

        app.buttons["Yaklaşınca haber ver"].firstMatch.tap()
        let tenMinutes = app.buttons["10 dk kala haber ver"]
        XCTAssertTrue(tenMinutes.waitForExistence(timeout: 5), "no bus on the road for this line")
        tenMinutes.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.firstMatch
        if permission.waitForExistence(timeout: 3) {
            snap("n0-izin")
            permission.buttons.matching(NSPredicate(format: "label IN %@", ["İzin Ver", "Allow"])).firstMatch.tap()
        }
        sleep(1)
        snap("n1-zil-acik")

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "yaklaşıyor")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "notification banner didn't appear")
        snap("n2-bildirim")

        // Leave no alert behind.
        sleep(5)
        app.buttons["Yaklaşınca haber ver"].firstMatch.tap()
        let off = app.buttons["Bildirimi kapat"]
        if off.waitForExistence(timeout: 3) { off.tap() }
    }

    /// Needs an EGO "Durak" widget on the home screen page last shown. Screenshots it,
    /// taps it, and expects the app to open that stop (`egoapp://stop/…`).
    func testWidget() {
        XCUIDevice.shared.press(.home)
        sleep(3)
        snap("w1-ana-ekran")

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let tree = XCTAttachment(string: springboard.debugDescription)
        tree.name = "w-springboard-tree"
        tree.lifetime = .keepAlways
        add(tree)

        let widget = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "SK.", "Durak")).firstMatch
        XCTAssertTrue(widget.waitForExistence(timeout: 5), "EGO widget not found on this home screen page")
        widget.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(3)
        snap("w2-widgettan-acilan")
    }

    /// Frames right after switching "Yakınımda" to buses, to see how the switch settles.
    func testNearbyBusesTimeline() {
        app.tabBars.buttons["Yakınımda"].tap()
        sleep(5)
        snap("t0-duraklar")
        tapMode("Otobüsler")
        for (index, delay) in [0.3, 0.7, 1.0, 1.0, 2.0, 3.0, 4.0].enumerated() {
            Thread.sleep(forTimeInterval: delay)
            snap("t\(index + 1)-otobus")
        }
        tapMode("Hepsi")
        sleep(4)
        snap("t9-hepsi")
        tapMode("Duraklar")
        sleep(2)
        snap("t10-duraklar")
    }

    /// Taps a "Yakınımda" mode button by its identifier: labels like "Otobüsler" and
    /// "Duraklar" also exist in the tab bar and in other tabs' pushed screens.
    private func tapMode(_ title: String) {
        let button = app.buttons["nearby-mode-\(title)"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "mode button \(title) not found")
        button.tap()
    }

    /// Results are in once the "Rota aranıyor…" row is gone.
    private func waitForTripResults(timeout: TimeInterval = 20) -> Bool {
        let loading = app.staticTexts["Rota aranıyor…"]
        let deadline = Date().addingTimeInterval(timeout)
        sleep(2)
        while Date() < deadline {
            if !loading.exists { sleep(1); return true }
            sleep(1)
        }
        return false
    }

    /// First NavigationLink row on screen (loading spinners aren't buttons;
    /// pushed-over screens stay in the tree but aren't hittable).
    private func firstHittableRow(timeout: TimeInterval = 15) -> XCUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let row = app.collectionViews.buttons.allElementsBoundByIndex.first(where: { $0.isHittable }) {
                return row
            }
            sleep(1)
        }
        XCTFail("no tappable row within \(timeout)s")
        return app.collectionViews.buttons.firstMatch
    }

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
