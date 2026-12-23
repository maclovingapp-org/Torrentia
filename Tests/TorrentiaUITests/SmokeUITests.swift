import XCTest

final class SmokeUITests: XCTestCase {
    func testLaunchShowsOnboarding() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--uitest", "--reset-state"]
        app.launch()
        XCTAssertTrue(app.windows["Welcome to Torrentia"].waitForExistence(timeout: 20))
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }
}
