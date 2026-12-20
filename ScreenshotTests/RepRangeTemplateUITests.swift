import XCTest

/// Rep-range (double progression) templates: install from the + menu and open one.
final class RepRangeTemplateUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-UITests"]
        app.launch()
    }

    func testAddRepRangeTemplatesAndOpenOne() {
        app.tabBars.buttons["Workout"].tap()

        let menu = app.buttons["add-template-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let addTemplates = app.buttons["Add Rep-Range Templates"]
        XCTAssertTrue(addTemplates.waitForExistence(timeout: 3))
        addTemplates.tap()

        XCTAssertTrue(app.staticTexts["template-section-5/3/1"].waitForExistence(timeout: 3))
        let repsHeader = app.staticTexts["template-section-Rep Ranges"]
        if !repsHeader.exists { app.swipeUp() }
        XCTAssertTrue(repsHeader.waitForExistence(timeout: 3), "rep-range templates get their own section")

        let template = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Squat + OHP (Reps)")).firstMatch
        if !template.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(template.waitForExistence(timeout: 3), "rep-range template should be listed")
        template.tap()

        // Squat is an ordinary exercise here (no 5/3/1 badge) with a 6–8 range.
        let squat = app.buttons.matching(NSPredicate(format: "label == %@", "Squat")).firstMatch
        XCTAssertTrue(squat.waitForExistence(timeout: 5), "workout should open with Squat first")
        XCTAssertTrue(app.staticTexts["Rep range 6 to 8"].waitForExistence(timeout: 3), "rep range should show for Squat")
        XCTAssertFalse(app.staticTexts["5/3/1"].exists, "rep-range template has no 5/3/1 main lifts")

        // First time: starting weight from the template (225), not the demo 5/3/1 squat history.
        // (Warm-up rows push the last working sets below the fold, so check what's
        // loaded and scroll for the rest.)
        var seen225 = app.textFields.matching(NSPredicate(format: "value == %@", "225")).count
        XCTAssertGreaterThanOrEqual(seen225, 1, "squat should start at the template weight")
        app.swipeUp()
        seen225 = max(seen225, app.textFields.matching(NSPredicate(format: "value == %@", "225")).count)
        XCTAssertGreaterThanOrEqual(seen225, 2)
        app.swipeDown()

        // Warm-ups ramp up to 225: 90 × 8, 135 × 5, 180 × 3, labelled W.
        for warmup in ["90", "135", "180"] {
            XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == %@", warmup)).firstMatch.exists,
                          "missing \(warmup) warm-up")
        }
        XCTAssertGreaterThanOrEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "W")).count, 3)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "rep-range-workout"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTurningOff531HidesProgramUI() {
        app.tabBars.buttons["Workout"].tap()
        XCTAssertTrue(app.buttons["5/5/5+"].waitForExistence(timeout: 5), "week picker shown by default")
        XCTAssertTrue(app.tabBars.buttons["Program"].exists)

        app.tabBars.buttons["Settings"].tap()
        let toggle = app.switches["toggle-531"]
        for _ in 0..<6 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()

        XCTAssertFalse(app.tabBars.buttons["Program"].waitForExistence(timeout: 2), "Program tab hidden")
        app.tabBars.buttons["Workout"].tap()
        XCTAssertFalse(app.buttons["5/5/5+"].waitForExistence(timeout: 2), "week picker hidden")
    }
}
