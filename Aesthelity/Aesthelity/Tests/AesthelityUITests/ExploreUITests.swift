import XCTest

/// Deterministic bundled-card acceptance coverage for EX-01/EX-02.
/// Only the native Read more browser presentation is checked; external page content is not asserted.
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

    @MainActor func testAADCardOpensOriginalArticleAndPreservesSearchOnReturn() {
        let app = openExplore()
        app.buttons["explore-scope-guides"].tap()
        let search = app.textFields["explore-search"]
        search.tap()
        search.typeText("face washing\n")
        let guide = app.buttons["explore-guide-C7335046-E459-5E81-93A3-05E702C590C0"]
        reveal(guide, in: app)
        XCTAssertTrue(guide.label.contains("Face washing 101"))
        XCTAssertTrue(guide.label.contains("American Academy of Dermatology"))
        XCTAssertTrue(guide.label.contains("Read more on AAD"))
        XCTAssertEqual(guide.value as? String,
                       "https://www.aad.org/public/everyday-care/skin-care-basics/care/face-washing-101")
        guide.tap()
        // Check native browser presentation, without depending on the external page's load time.
        let close = app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR identifier == %@", "Close", "Done")
        ).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "face washing")
        XCTAssertTrue(guide.exists)

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "AAD title and original article link"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor func testEmptySearchCanBeClearedAndGuideScopeBrowsesWithoutQuery() {
        let app = openExplore()
        app.buttons["explore-scope-guides"].tap()
        let search = app.textFields["explore-search"]
        let guide = app.buttons["explore-guide-E55A749F-259B-5FB7-F40E-814895AC0F26"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("no-such-topic-987\n")
        XCTAssertTrue(app.staticTexts["explore-empty-results"].waitForExistence(timeout: 5))
        app.buttons["explore-clear-search"].tap()
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["explore-empty-results"].exists)
    }
    @MainActor func testProductSearchOpensTheExactCatalogProductAndPreservesSearch() {
        let app = openExplore()
        app.buttons["explore-scope-products"].tap()
        let search = app.textFields["explore-search"]
        search.tap()
        search.typeText("niacinamide\n")
        let product = app.buttons["explore-product-serum_niacinamide"]
        reveal(product, in: app)
        XCTAssertTrue(product.label.contains("Fictional demo catalog"))
        product.tap()
        let title = app.staticTexts["detail.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Niacinamide Serum (Fictional)")
        app.buttons["detail.backButton"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "niacinamide")
        XCTAssertTrue(product.exists)

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Explore catalog product search"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor func testAllScopeShowsGuideAndCatalogResultsTogether() {
        let app = openExplore()
        XCTAssertFalse(app.buttons["explore-scope-ingredients"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Explore compact featured article spacing"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let search = app.textFields["explore-search"]
        search.tap()
        // Matches "the right moisturizer" and the bundled catalog's brand ("Aesthelity").
        search.typeText("the\n")
        XCTAssertTrue(app.staticTexts["explore-guides-heading"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["explore-products-heading"].exists)
        XCTAssertTrue(app.buttons["explore-product-cleanser_gel"].exists)
        XCTAssertFalse(app.staticTexts["explore-products-source"].exists)
        XCTAssertFalse(app.buttons["explore-products-refresh"].exists)
    }

    @MainActor func testExploreScrollsVerticallyWithoutHorizontalContentDrift() {
        let app = openExplore()
        let page = app.scrollViews["explore-scroll"]
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        let search = app.textFields["explore-search"]
        let originalX = search.frame.minX
        for topic in ["SPF", "Vitamin C", "Niacinamide", "Retinol", "Ceramides", "Cleanser"] {
            let chip = app.buttons["explore-topic-\(topic)"]
            XCTAssertTrue(chip.exists)
            XCTAssertGreaterThanOrEqual(chip.frame.minX, page.frame.minX - 1)
            XCTAssertLessThanOrEqual(chip.frame.maxX, page.frame.maxX + 1)
        }
        page.swipeLeft()
        XCTAssertEqual(search.frame.minX, originalX, accuracy: 1)
        page.swipeRight()
        XCTAssertEqual(search.frame.minX, originalX, accuracy: 1)

        let article = app.buttons["explore-guide-E55A749F-259B-5FB7-F40E-814895AC0F26"]
        let originalY = article.frame.minY
        let articleX = article.frame.minX
        page.swipeUp()
        XCTAssertLessThan(article.frame.minY, originalY - 20)
        XCTAssertEqual(article.frame.minX, articleX, accuracy: 1)
    }

}
