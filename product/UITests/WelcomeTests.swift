import XCTest

/// The practice desk and the Simulator preview never create a remote session.
final class WelcomeTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func press(_ id: String) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), id)
        button.tap()
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func testSetupAndPractice() {
        app.launchArguments = ["-didFinishWelcome", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["welcome.continue"].waitForExistence(timeout: 10))
        press("welcome.continue")
        press("setup.practice")
        XCTAssertTrue(app.buttons["practice.done"].waitForExistence(timeout: 4))
        point(0.61, 0.56).press(forDuration: 0.045, thenDragTo: point(0.48, 0.49), withVelocity: .slow, thenHoldForDuration: 0)
        press("remote.click")
        point(0.50, 0.9).press(forDuration: 0.13, thenDragTo: point(0.50, 0.54), withVelocity: .slow, thenHoldForDuration: 0.2)
        point(0.50, 0.53).press(forDuration: 0.6, thenDragTo: point(0.65, 0.48), withVelocity: .slow, thenHoldForDuration: 0.2)
        press("remote.playPause")
        press("remote.keyboard")
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        app.typeText("Hello, Mac")
        press("remote.keyboard")
        press("practice.done")
        press("setup.continue")
        XCTAssertTrue(app.buttons["setup.discover"].waitForExistence(timeout: 5))
    }

    func testSkip() {
        app.launchArguments = ["-didFinishWelcome", "NO"]
        app.launch()
        if app.buttons["welcome.skip"].waitForExistence(timeout: 2) { press("welcome.skip") }
        press("welcome.continue")
        press("setup.continue")
        XCTAssertTrue(app.buttons["setup.discover"].waitForExistence(timeout: 3))
    }

    #if targetEnvironment(simulator)
    func testRemoteLayout() {
        app.launchArguments = ["-MagicWandPreview"]
        app.launch()
        XCTAssertTrue(app.buttons["remote.click"].waitForExistence(timeout: 5))
        press("remote.click")
        point(0.50, 0.9).press(forDuration: 0.3, thenDragTo: point(0.50, 0.23), withVelocity: .slow, thenHoldForDuration: 0.2)
        press("remote.playPause")
        press("remote.keyboard")
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        app.typeText("Hi")
        press("remote.keyboard")
        press("remote.more")
        XCTAssertTrue(app.buttons["remote.guide"].waitForExistence(timeout: 3))
    }
    #endif
}
