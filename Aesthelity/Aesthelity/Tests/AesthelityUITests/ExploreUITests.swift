import XCTest

/// Offline acceptance coverage for EX-01/EX-02. Uses the same guest entry flow as the demo suite.
final class ExploreUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor private func openExplore() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--pf01-ui-testing", "--pf01-reset-profile", "--reset-routines"]
        app.launch()
        let guest = app.buttons["Explore without an account"]
        XCTAssertTrue(guest.waitForExistence(timeout: 10))
        guest.tap()
        let explore = app.buttons["tab.explore"]
        XCTAssertTrue(explore.waitForExistence(timeout: 10))
        explore.tap()
        XCTAssertTrue(app.textFields["explore-search"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, upwards: Bool = false) {
        for _ in 0..<12 {
            if element.exists && element.isHittable { return }
            if upwards { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable, "Expected a reachable element: \(element)")
    }

    @MainActor func testGuideSearchOpensExactGuideProductAndReturnsToResults() {
        let app = openExplore()
        app.buttons["explore-scope-guides"].tap()
        let search = app.textFields["explore-search"]
        search.tap()
        search.typeText("Vitamin C & Sun Protection\n")
        let guide = app.buttons["explore-guide-EBA31D3A-EDE8-4F52-9BF1-3FE41F3D4F79"]
        reveal(guide, in: app)
        guide.tap()
        let title = app.staticTexts["explore-guide-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Vitamin C & Sun Protection")
        let content = app.staticTexts["explore-guide-content"]
        XCTAssertTrue(content.exists)
        XCTAssertTrue(content.label.contains("L-ascorbic acid"))

        let product = app.buttons["explore-product-F6A1B2C3-D4E5-4F5A-3B4C-5D6E7F8A9B0C"]
        reveal(product, in: app)
        product.tap()
        XCTAssertTrue(app.staticTexts["Daily UV Defense SPF 50"].waitForExistence(timeout: 5))
        let backToGuide = app.buttons["Guide"]
        reveal(backToGuide, in: app, upwards: true)
        backToGuide.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        reveal(app.buttons["explore-guide-back"], in: app, upwards: true)
        app.buttons["explore-guide-back"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Vitamin C & Sun Protection")

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Explore guide search results"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor func testEmptySearchCanBeClearedAndGuideScopeBrowsesWithoutQuery() {
        let app = openExplore()
        app.buttons["explore-scope-guides"].tap()
        let search = app.textFields["explore-search"]
        let guide = app.buttons["explore-guide-2E7E6107-9AF0-431B-8214-DB07992408DF"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("no-such-topic-987\n")
        XCTAssertTrue(app.staticTexts["explore-empty-results"].waitForExistence(timeout: 5))
        app.buttons["explore-clear-search"].tap()
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["explore-empty-results"].exists)
    }
}
