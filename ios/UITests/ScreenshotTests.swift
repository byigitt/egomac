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
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "yakinimda-tree"
        tree.lifetime = .keepAlways
        add(tree)
        tapBusesSegment()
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

    /// Taps the "Otobüsler" (middle) segment by position: iOS 26 doesn't expose SwiftUI's
    /// segmented picker as a segmentedControl, and other tabs' screens stay in the tree with
    /// same-named elements that still report as hittable.
    private func tapBusesSegment() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.087)).tap()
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
