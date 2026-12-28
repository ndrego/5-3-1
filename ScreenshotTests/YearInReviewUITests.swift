import XCTest

final class YearInReviewUITests: XCTestCase {
    func testOpenSwipeShareAndClose() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-UITests"]
        app.launch()

        app.tabBars.buttons["History"].tap()
        let menu = app.buttons["year-review-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "in review")).firstMatch.tap()

        XCTAssertTrue(app.otherElements["year-review-volume"].waitForExistence(timeout: 5)
                      || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You moved")).firstMatch.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["year-review-share"].waitForExistence(timeout: 10), "Share button appears once cards are rendered")

        for i in 0..<7 {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "card-\(i)"
            shot.lifetime = .keepAlways
            add(shot)
            app.swipeLeft()
        }
        app.buttons["year-review-close"].tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5))
    }
}
