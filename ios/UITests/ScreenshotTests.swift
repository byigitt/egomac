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
