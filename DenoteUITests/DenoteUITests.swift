import XCTest

/// Smoke tests. The app runs with `-uiTesting`: in-memory store, mock transcription, no Keychain or network.
/// They don't record audio (simulator microphones are unreliable in CI).
final class DenoteUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testOnboardingCanBeSkippedAndLibraryShowsEmptyState() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        let skip = app.buttons["skipOnboarding"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10))
        skip.tap()
        XCTAssertTrue(app.staticTexts["No Recordings Yet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["recordButton"].exists || app.buttons["emptyRecordButton"].exists)
    }

    func testSettingsOpenAndShowPrivacyDefaults() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-skipOnboarding"]
        app.launch()
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let toggle = app.switches["aiEnabledToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0", "AI processing must be off by default")
        app.buttons["providersLink"].tap()
        XCTAssertTrue(app.buttons["addProvider-cliProxyAPI"].waitForExistence(timeout: 5))
    }
}
