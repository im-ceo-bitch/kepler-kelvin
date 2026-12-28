import XCTest

/// Runs only against a disposable simulator made by run_native_smoke.py.
/// Uses normal onboarding and a synthetic local credential; never uses real accounts.
final class KelvinNavigationSmoke: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }

    private func capture(_ title: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func find(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func tapVisible(_ element: XCUIElement, label: String, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { element.tap(); return }
            app.swipeUp()
        }
        for _ in 0..<8 {
            if element.exists && element.isHittable { element.tap(); return }
            app.swipeDown()
        }
        XCTFail("Could not activate \(label)", file: file, line: line)
    }

    private func tab(_ name: String) {
        let button = app.tabBars.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing tab: \(name)")
        button.tap()
        XCTAssertEqual(app.state, .runningForeground)
    }
    private func enterLocal() {
        let chat = app.tabBars.buttons["Kelvin"]
        if !chat.waitForExistence(timeout: 5) {
            capture("First launch")
            tapVisible(app.buttons["I accept the Privacy Policy and Terms of Use"], label: "legal consent")
            tapVisible(app.buttons["Continue without an account"], label: "device-only account")
        }
        XCTAssertTrue(chat.waitForExistence(timeout: 30))
    }
    private func vaultReady() {
        tab("Vault")
        let add = find("kelvin.vault.add")
        XCTAssertTrue(add.waitForExistence(timeout: 20), "Vault dashboard did not load")
    }

    func testAttachmentMenuAndSidebar() {
        enterLocal()
        tab("Kelvin")
        let attach = find("kelvin.composer.attach")
        XCTAssertTrue(attach.waitForExistence(timeout: 15))
        capture("Pass")
        for iteration in 0..<3 {
            attach.tap()
            for item in ["camera", "photos", "files", "password"] {
                let button = find("kelvin.composer.menu." + item)
                XCTAssertTrue(button.waitForExistence(timeout: 4), item)
            }
            if iteration == 0 { capture("Attachment menu") }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.22)).tap()
            XCTAssertTrue(find("kelvin.composer.menu.files").waitForNonExistence(timeout: 4))
        }
        let sidebar = find("kelvin.sidebar.open")
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        sidebar.tap()
        let search = find("kelvin.sidebar.search")
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("local synthetic search")
        let cancel = find("kelvin.sidebar.cancelSearch")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        capture("Search in drawer")
        cancel.tap()
        let close = find("overlayDismissArea")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    }

    func testMultilineLayoutAndRotation() {
        enterLocal()
        tab("Kelvin")
        let editor = app.textViews["kelvin.composer.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        let short = editor.frame.height
        let draft = "First line\nSecond line\nThird line\nFourth line\nFifth line"
        editor.typeText(draft)
        XCTAssertEqual(editor.value as? String, draft)
        XCTAssertGreaterThan(editor.frame.height, short)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists { XCTAssertLessThanOrEqual(editor.frame.maxY, keyboard.frame.minY + 1) }
        capture("Expanded editor")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        XCTAssertEqual(editor.value as? String, draft)
        XCTAssertTrue(app.frame.contains(editor.frame))
        capture("Landscape editor")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertEqual(editor.value as? String, draft)
        // No submit or real account. Restore an empty composer for the next test.
        editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        XCTAssertFalse((editor.value as? String ?? "").contains("First line"))
    }

    func testRootScreenCaptures() {
        enterLocal()
        tab("Activity")
        XCTAssertTrue(find("kelvin.activity.new").waitForExistence(timeout: 10))
        capture("Activity")
        vaultReady()
        capture("Vault")
        tab("Kelvin ID")
        XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 10))
        capture("ID")
        tapVisible(find("kelvin.id.Appearance"), label: "Appearance")
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 6))
        capture("Appearance")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
        XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 6))
        XCTAssertFalse(find("overlayDismissArea").exists)
    }

    func testTranscriptPagingTopicsAndCode() {
        enterLocal()
        app.terminate()
        app.launchArguments.append("-KelvinUITestHistory")
        app.launch()
        tab("Kelvin")
        let scroll = find("kelvin.transcript")
        let latest = app.staticTexts["Fixture question 79"]
        XCTAssertTrue(latest.waitForExistence(timeout: 20))
        capture("Transcript at latest turn")
        let menu = find("kelvin.sidebar.open")
        menu.tap()
        let search = find("kelvin.sidebar.search")
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Orchard")
        let topic = find("kelvin.topic.686E45BF-E2FD-4B10-8369-23E41D707AE8")
        XCTAssertTrue(topic.waitForExistence(timeout: 6))
        tapVisible(topic, label: "matching local topic")
        XCTAssertTrue(app.staticTexts["Fixture question 40"].waitForExistence(timeout: 12))
        capture("Topic and long formatted response")
        let older = app.buttons["Load older items"]
        for _ in 0..<8 where !older.isHittable { scroll.swipeDown() }
        XCTAssertTrue(older.isHittable)
        older.tap()
        let previous = app.staticTexts["Fixture question 38"]
        // Do not cancel the page load by dragging while the new slice is prepared.
        XCTAssertTrue(older.waitForNonExistence(timeout: 10) || !older.isHittable)
        for _ in 0..<5 where !previous.isHittable { scroll.swipeDown() }
        XCTAssertTrue(previous.isHittable, "The slice preceding question 39 was not loaded")
        let jump = app.buttons["Jump to latest message"]
        XCTAssertTrue(jump.waitForExistence(timeout: 8))
        jump.tap()
        XCTAssertTrue(latest.waitForExistence(timeout: 15))
        let copies = app.buttons.matching(identifier: "markdown.code.copy")
        XCTAssertTrue(copies.firstMatch.waitForExistence(timeout: 8))
        guard let copy = copies.allElementsBoundByIndex.last(where: { $0.isHittable }) else {
            return XCTFail("No visible code block near the latest turn")
        }
        copy.tap()
        let copied = app.buttons.matching(NSPredicate(format: "label == %@", "Code copied")).firstMatch
        XCTAssertTrue(copied.waitForExistence(timeout: 5))
        capture("Confirmed local code copy")
    }

    func testLaunchMeasurement() {
        enterLocal()
        app.terminate()
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) { app.launch() }
        XCTAssertTrue(app.tabBars.buttons["Kelvin"].waitForExistence(timeout: 15))
    }

    func testSettingsScrollMeasurement() {
        enterLocal()
        tab("Kelvin ID")
        XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 10))
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTMemoryMetric(application: app)],
                options: options) {
            app.swipeUp()
            app.swipeDown()
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testComposerFocusAndDraftAcrossTabs() {
        enterLocal()
        tab("Kelvin")
        let editor = app.textViews["kelvin.composer.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        editor.typeText("Synthetic draft")
        XCTAssertTrue((editor.value as? String ?? "").contains("Synthetic draft"))
        // This does not send any data to a provider.
        for _ in 0..<5 {
            app.swipeDown()
            let bar = app.tabBars.buttons["Vault"]
            XCTAssertTrue(bar.waitForExistence(timeout: 8), "Tab bar did not return after keyboard dismissal")
            XCTAssertTrue(bar.isHittable, "Tab bar blocked by keyboard or overlay")
            tab("Vault"); tab("Kelvin")
            XCTAssertTrue(editor.waitForExistence(timeout: 10))
            XCTAssertTrue((editor.value as? String ?? "").contains("Synthetic draft"))
            editor.tap()
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testLocalDraftPersistenceAndRemoval() {
        enterLocal()
        tab("Activity")
        let create = find("kelvin.activity.new")
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let input = find("kelvin.draft.text")
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        let text = "Device-only draft " + String(UUID().uuidString.prefix(8))
        input.typeText(text)
        let save = find("kelvin.draft.save")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let filter = NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                 "kelvin.activity.draft.", text)
        XCTAssertTrue(app.buttons.matching(filter).firstMatch.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        tab("Activity")
        let row = app.buttons.matching(filter).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let erase = find("kelvin.draft.delete")
        XCTAssertTrue(erase.waitForExistence(timeout: 8))
        tapVisible(erase, label: "delete task draft")
        let confirm = app.alerts.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        tab("Kelvin")
    }

    func testTabRoutesCredentialAndRelaunch() {
        enterLocal()
        for _ in 0..<15 {
            tab("Activity")
            vaultReady()
            tab("Kelvin ID")
            XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 15))
            tab("Kelvin")
        }
        vaultReady()
        for name in ["Passwords", "Access keys", "Documents", "Secure notes", "Photos", "All files", "Favorites", "Recent items"] {
            tapVisible(find("kelvin.vault." + name), label: name)
            XCTAssertEqual(app.state, .runningForeground)
        }
        // Normal native credential form: synthetic values on the disposable device.
        tapVisible(find("kelvin.vault.add"), label: "Vault add menu")
        tapVisible(app.buttons["Password"], label: "password action")
        let title = app.textFields["Name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Smoke credential")
        let secret = app.secureTextFields["Secret"]
        XCTAssertTrue(secret.exists)
        secret.tap(); secret.typeText("LocalSmokeOnly-123")
        app.buttons["Save"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 15), "Credential sheet is still open")
        tapVisible(find("kelvin.vault.Passwords"), label: "passwords category")
        let stored = app.staticTexts["Smoke credential"]
        for _ in 0..<8 where !stored.isHittable { app.swipeUp() }
        XCTAssertTrue(stored.waitForExistence(timeout: 10), "Saved synthetic record not shown")

        tab("Kelvin ID")
        for route in ["My profile", "iCloud", "Kelvin Pass", "Devices", "Privacy", "Appearance", "Language", "More settings", "Kelvin Technologies", "About Kelvin", "Blog", "Privacy Policy", "Terms of Use", "Legal history"] {
            tapVisible(find("kelvin.id." + route), label: route)
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertTrue(app.navigationBars[route].waitForExistence(timeout: 8), "Missing destination " + route)
            let back = app.navigationBars.buttons["Kelvin ID"]
            if back.waitForExistence(timeout: 3) { back.tap() }
            else { app.navigationBars.buttons.firstMatch.tap() }
            XCTAssertTrue(app.navigationBars["Kelvin ID"].waitForExistence(timeout: 10), "Failed to return from \(route)")
        }
        tapVisible(find("kelvin.connectedMail.entry"), label: "mail settings")
        XCTAssertTrue(app.navigationBars["Connected Mail"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.state, .runningForeground)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Kelvin ID"].waitForExistence(timeout: 8))
        tab("Kelvin")
        XCUIDevice.shared.press(.home)
        app.activate()
        vaultReady()
        app.terminate()
        app.launch()
        vaultReady()
        tapVisible(find("kelvin.vault.Passwords"), label: "passwords after relaunch")
        for _ in 0..<8 where !stored.isHittable { app.swipeUp() }
        XCTAssertTrue(stored.waitForExistence(timeout: 10), "Credential lost after relaunch")
    }
}
