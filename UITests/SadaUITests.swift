import XCTest

final class SadaUITests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-xcuitest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    @MainActor
    func testFullDictationAndNavigationFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--ui-test-dir", tempDir.path]
        app.launch()

        // 1. Verify Home screen loads cleanly with Start button
        let startButton = app.buttons["start-recording-button"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 6), "Start button should appear on Home")

        // 2. Start recording and verify the Stop button appears with a live ticking timer (> 0.0s)
        startButton.click()
        let stopButton = app.buttons["stop-recording-button"]
        XCTAssertTrue(stopButton.waitForExistence(timeout: 3), "Stop button should appear while recording")

        // Wait briefly so the live timer ticks past 0.0s
        Thread.sleep(forTimeInterval: 0.45)
        let stopLabel = stopButton.title.isEmpty ? stopButton.label : stopButton.title
        XCTAssertFalse(stopLabel.contains("0.0s"), "Recording timer should advance past 0.0s, got: '\(stopLabel)'")

        // 3. Stop recording and verify transcription appears in Home feed
        stopButton.click()
        let transcriptText = app.staticTexts["UI test dictation succeeded cleanly."]
        XCTAssertTrue(
            transcriptText.waitForExistence(timeout: 5), "Transcribed text should appear in TODAY'S DICTATIONS")

        // 4. Verify History tab shows the saved transcript
        app.buttons["tab-history"].click()
        XCTAssertTrue(app.staticTexts["History"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["UI test dictation succeeded cleanly."].waitForExistence(timeout: 3))

        // 5. Verify Dictionary tab allows adding a custom term
        app.buttons["tab-dictionary"].click()
        XCTAssertTrue(app.staticTexts["Dictionary"].waitForExistence(timeout: 3))
        let termField = app.textFields["dictionary-term-input"]
        XCTAssertTrue(termField.waitForExistence(timeout: 3))
        termField.click()
        termField.typeText("Supabase\n")
        XCTAssertTrue(app.staticTexts["Supabase"].waitForExistence(timeout: 3))

        // 6. Verify Settings tab renders models & permissions
        app.buttons["tab-settings"].click()
        XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["add-provider"].waitForExistence(timeout: 3))
        app.buttons["add-provider"].click()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].click()

        app.terminate()
    }

    @MainActor
    func testCustomProviderFromEmptyInstallation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--empty-providers", "--ui-test-dir", tempDir.path]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connect a transcription provider"].waitForExistence(timeout: 6))
        app.buttons["tab-settings"].click()
        app.buttons["add-provider"].click()
        let url = app.textFields["provider-url"]
        XCTAssertTrue(url.waitForExistence(timeout: 3))
        url.click()
        url.typeText("https://api.example.com/v1")
        let key = app.secureTextFields["provider-key"]
        key.click()
        key.typeText("testkey")
        app.buttons["connect-provider"].click()
        let save = app.buttons["save-provider"]
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: save)
        waitForExpectations(timeout: 5)
        let warmup = app.checkBoxes["provider-warmup"]
        XCTAssertTrue(warmup.waitForExistence(timeout: 3))
        warmup.click()
        let path = app.textFields["provider-warmup-path"]
        XCTAssertTrue(path.waitForExistence(timeout: 3))
        XCTAssertEqual(path.value as? String, "/warmup")
        save.click()
        XCTAssertTrue(app.staticTexts["api.example.com"].waitForExistence(timeout: 3))
        app.buttons["tab-home"].click()
        app.buttons["start-recording-button"].click()
        Thread.sleep(forTimeInterval: 0.5)
        app.buttons["stop-recording-button"].click()
        XCTAssertTrue(app.staticTexts["Custom transcription succeeded."].waitForExistence(timeout: 5))
        app.terminate()
    }
}
