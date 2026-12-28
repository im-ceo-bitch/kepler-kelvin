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

    private func accountRow(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "kelvin.id." + title, title)
        ).firstMatch
    }

    private func visibleInContent(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        // iOS 26 sometimes reports a hit point of (-1,-1) for a visible
        // SwiftUI row. Restrict the gesture to the actual content viewport.
        let viewport = app.frame.insetBy(dx: 0, dy: 110)
        return !frame.isEmpty && viewport.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    // Keep gestures away from code and the leading-edge navigation zone.
    private func dragPage(down: Bool) {
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.29))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.72))
        (down ? top : bottom).press(forDuration: 0.08, thenDragTo: down ? bottom : top)
    }

    private func tapVisible(_ element: XCUIElement, label: String, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { element.tap(); return }
            if visibleInContent(element) {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return
            }
            dragPage(down: false)
        }
        for _ in 0..<8 {
            if element.exists && element.isHittable { element.tap(); return }
            if visibleInContent(element) {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return
            }
            dragPage(down: true)
        }
        XCTFail("Could not activate \(label)", file: file, line: line)
    }

    private func tab(_ name: String) {
        let button = app.tabBars.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing tab: \(name)")
        // iOS 26 can resolve a tab to its decorative SF Symbol. Tap the
        // center of the actual tab frame, independent of screen dimensions.
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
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
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.18)).tap()
            XCTAssertTrue(find("kelvin.composer.menu.files").waitForNonExistence(timeout: 10))
        }
        let sidebar = find("kelvin.sidebar.open")
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        sidebar.tap()
        let search = app.searchFields["kelvin.sidebar.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertLessThan(search.frame.height, app.frame.height / 5, "Search displaced the discussion list")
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

    func testPassLocalSearchAndDisconnectedDraft() {
        enterLocal()
        tab("Kelvin")
        let editor = app.textViews["kelvin.composer.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        let actions = find("kelvin.pass.actions")
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        actions.tap()
        let search = app.buttons["Search Vault"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap()
        let field = app.searchFields["Search on device"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("unmatched-72d14")
        XCTAssertTrue(app.staticTexts["No matching records."].waitForExistence(timeout: 8))
        capture("Vault search with no match")
        // The active system search bar can replace the confirmation toolbar.
        // Close by the sheet handle without depending on the keyboard language.
        let handle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.068))
        handle.press(forDuration: 0.12, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.90)))
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        editor.tap()
        let text = "Local unsent text"
        editor.typeText(text)
        capture("Draft before submit")
        XCTAssertEqual(editor.value as? String, text, "The typed draft changed before submit")
        let send = find("kelvin.composer.send")
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        send.tap()
        let connection = app.navigationBars["ChatGPT"]
        XCTAssertTrue(connection.waitForExistence(timeout: 8))
        capture("Disconnected provider sheet")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(connection.waitForNonExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, text)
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
        if app.frame.width > app.frame.height {
            XCTAssertLessThanOrEqual(editor.frame.height, 65, "Editor escaped the compact dock")
            if keyboard.exists { XCTAssertLessThanOrEqual(editor.frame.maxY, keyboard.frame.minY + 1) }
        }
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
        XCTAssertTrue(accountRow("My profile").waitForExistence(timeout: 10))
        capture("ID")
        tapVisible(accountRow("Appearance"), label: "Appearance")
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 6))
        capture("Appearance")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
        XCTAssertTrue(accountRow("My profile").waitForExistence(timeout: 6))
        // The dismiss target stays mounted when the drawer is closed.
        // Verify that the edge gesture popped Appearance and the next tab
        // tap reaches the underlying content without an intervening dismissal.
        XCTAssertTrue(app.navigationBars["Appearance"].waitForNonExistence(timeout: 6))
        capture("ID after interactive back")
        tab("Activity")
        XCTAssertTrue(find("kelvin.activity.new").waitForExistence(timeout: 10))
    }

    func testTranscriptPagingTopicsAndCode() {
        enterLocal()
        app.terminate()
        app.launchArguments.append("-KelvinUITestHistory")
        app.launch()
        tab("Kelvin")
        XCTAssertTrue(find("kelvin.transcript").waitForExistence(timeout: 15))
        let latest = app.staticTexts["Fixture question 79"]
        XCTAssertTrue(latest.waitForExistence(timeout: 20))
        capture("Transcript at latest turn")
        let menu = find("kelvin.sidebar.open")
        menu.tap()
        let search = app.searchFields["kelvin.sidebar.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Orchard")
        let topic = find("kelvin.topic.686E45BF-E2FD-4B10-8369-23E41D707AE8")
        XCTAssertTrue(topic.waitForExistence(timeout: 6))
        XCTAssertTrue(topic.isHittable, "The first match should be visible above the keyboard")
        tapVisible(topic, label: "matching local topic")
        XCTAssertTrue(app.staticTexts["Fixture question 40"].waitForExistence(timeout: 12))
        capture("Topic and long formatted response")
        let older = app.buttons["Load older items"]
        for _ in 0..<8 where !visibleInContent(older) { dragPage(down: true) }
        XCTAssertTrue(visibleInContent(older))
        capture("Before loading the preceding page")
        let bounds = app.frame
        let row = older.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: row.midX / bounds.width, dy: row.midY / bounds.height)).tap()
        let previous = app.staticTexts["Fixture question 38"]
        // Do not cancel the page load by dragging while the new slice is prepared.
        // A further page can expose another identically labelled button.
        // Verify the actual earlier record rather than the lifetime of a label.
        _ = older.waitForNonExistence(timeout: 10)
        capture("After loading the preceding page")
        for _ in 0..<5 where !visibleInContent(previous) { dragPage(down: true) }
        XCTAssertTrue(visibleInContent(previous), "The slice preceding question 39 was not loaded")
        let jump = app.buttons["Jump to latest message"]
        XCTAssertTrue(jump.waitForExistence(timeout: 8))
        jump.tap()
        XCTAssertTrue(latest.waitForExistence(timeout: 15))
        let copies = app.buttons.matching(identifier: "markdown.code.copy")
        XCTAssertTrue(copies.firstMatch.waitForExistence(timeout: 8))
        capture("Latest turn after paging")
        guard let copy = copies.allElementsBoundByIndex.last(where: { visibleInContent($0) && $0.isEnabled }) else {
            return XCTFail("No visible code block near the latest turn")
        }
        let target = copy.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: target.midX / bounds.width, dy: target.midY / bounds.height)).tap()
        let copied = app.buttons.matching(NSPredicate(format: "label == %@", "Code copied")).firstMatch
        XCTAssertTrue(copied.exists || copied.waitForExistence(timeout: 5))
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
        XCTAssertTrue(accountRow("My profile").waitForExistence(timeout: 10))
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
            XCTAssertTrue(accountRow("My profile").waitForExistence(timeout: 15))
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
