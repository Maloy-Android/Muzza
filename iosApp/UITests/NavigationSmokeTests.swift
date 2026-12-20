import XCTest

final class NavigationSmokeTests: XCTestCase {
    func testSearchAndLibraryDestinationsOpen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let search = app.buttons["muzza.header.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()

        let field = app.textFields["Search Muzza"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Muzza\n")
        XCTAssertTrue(app.buttons["Edit search"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["muzza.tab.2"].exists)

        app.buttons["Edit search"].tap()
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        app.buttons["muzza.tab.2"].tap()

        XCTAssertTrue(app.staticTexts["Also in your library"].waitForExistence(timeout: 30))
        let playlistLink = app.descendants(matching: .any)
            .matching(identifier: "muzza.library.playlists").firstMatch
        for _ in 0..<4 {
            if playlistLink.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(playlistLink.waitForExistence(timeout: 30))
        XCTAssertTrue(playlistLink.isHittable)
        playlistLink.tap()
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["muzza.tab.2"].exists)
    }
}
