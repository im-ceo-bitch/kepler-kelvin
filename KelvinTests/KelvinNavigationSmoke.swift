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
        let chat = app.tabBars.buttons["Kelvin Pass"]
        if !chat.waitForExistence(timeout: 5) {
            capture("First launch")
            tapVisible(find("kelvin.entry.consent"), label: "legal consent")
            tapVisible(find("kelvin.entry.local"), label: "Continue without an account")
        }
        XCTAssertTrue(chat.waitForExistence(timeout: 30))
        assertRootTabs()
    }
    private func assertRootTabs() {
        let tabs = app.tabBars.buttons
        for name in ["Kelvin Pass", "Vault", "Kelvin ID"] {
            XCTAssertTrue(tabs[name].waitForExistence(timeout: 5), "Missing root tab: \(name)")
        }
        XCTAssertFalse(tabs["Activity"].exists)
        XCTAssertEqual(tabs.count, 3)
    }
    private func openActivity() {
        let open = find("kelvin.sidebar.open")
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let activity = find("kelvin.sidebar.activity")
        XCTAssertTrue(activity.waitForExistence(timeout: 8))
        tapVisible(activity, label: "Activity in drawer")
        XCTAssertTrue(find("kelvin.activity.close").waitForExistence(timeout: 8))
        XCTAssertTrue(find("kelvin.activity.new").waitForExistence(timeout: 15))
        XCTAssertTrue(find("kelvin.activity.workstations").exists)
    }
    private func closeActivity(returningTo name: String = "Kelvin Pass") {
        let close = find("kelvin.activity.close")
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        let origin = app.tabBars.buttons[name]
        XCTAssertTrue(origin.waitForExistence(timeout: 8))
        XCTAssertTrue(origin.isSelected, "Activity changed the selected tab")
        XCTAssertFalse(find("overlayDismissArea").exists)
    }
    private func vaultReady() {
        tab("Vault")
        let add = find("kelvin.vault.add")
        XCTAssertTrue(add.waitForExistence(timeout: 20), "Vault dashboard did not load")
    }

    func testAttachmentMenuAndSidebar() {
        enterLocal()
        tab("Kelvin Pass")
        let attach = find("kelvin.composer.attach")
        XCTAssertTrue(attach.waitForExistence(timeout: 15))
        capture("Pass")
        for iteration in 0..<3 {
            attach.tap()
            for item in ["camera", "photos", "files", "password", "documents", "newDraft"] {
                let button = find("kelvin.composer.menu." + item)
                XCTAssertTrue(button.waitForExistence(timeout: 4), item)
            }
            if iteration == 0 { capture("Attachment menu") }
            let sheetClose = find("kelvin.composer.menu.close")
            if sheetClose.exists { sheetClose.tap() }
            else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.22)).tap() }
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

    /// Use the application to type after a return. Calling editor.tap() at
    /// that point would make the test pass even if we had lost first responder.
    func testPassFocusAfterDrawerSearchAndDraft() {
        enterLocal()
        tab("Kelvin Pass")
        let editor = app.textViews["kelvin.composer.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        editor.typeText("Local")
        let keyboard = app.keyboards.firstMatch
        let softwareKeyboard = keyboard.exists
        func verifyReturn(_ suffix: String) {
            XCTAssertTrue(editor.waitForExistence(timeout: 10))
            if softwareKeyboard { XCTAssertTrue(keyboard.waitForExistence(timeout: 5)) }
            app.typeText(suffix)
            XCTAssertTrue((editor.value as? String ?? "").hasSuffix(suffix))
        }
        let open = find("kelvin.sidebar.open")
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let backdrop = find("overlayDismissArea")
        XCTAssertTrue(backdrop.waitForExistence(timeout: 8))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        backdrop.tap()
        XCTAssertTrue(backdrop.waitForNonExistence(timeout: 8))
        verifyReturn(" one")
        let actions = find("kelvin.chat.actions")
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        actions.tap()
        let search = find("kelvin.chat.searchVault")
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap()
        let done = find("kelvin.chat.searchDone")
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 8))
        verifyReturn(" two")
        actions.tap()
        let draft = find("kelvin.chat.newDraft")
        XCTAssertTrue(draft.waitForExistence(timeout: 6))
        draft.tap()
        let field = find("kelvin.draft.text")
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        verifyReturn(" three")
        XCTAssertTrue((editor.value as? String ?? "").contains("Local one two three"))
        // Never send the synthetic text. Delete only what the test typed.
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Local one two three".count))
    }

    func testPassPlusPreservesLocalDraft() {
        enterLocal()
        tab("Kelvin Pass")
        let editor = app.textViews["kelvin.composer.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        editor.tap()
        editor.typeText("Notes for tomorrow")
        let submit = find("kelvin.composer.send")
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertFalse(submit.isEnabled, "Ordinary chat should require a provider")
        let keyboardWasVisible = app.keyboards.firstMatch.exists
        for (action, target, close) in [
            ("documents", "Kelvin Documents", "Done"),
            ("newDraft", "", "Cancel"),
            ("password", "Add password", "Cancel")
        ] {
            let attach = find("kelvin.composer.attach")
            XCTAssertTrue(attach.waitForExistence(timeout: 8))
            attach.tap()
            let item = find("kelvin.composer.menu." + action)
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            tapVisible(item, label: action)
            let surface = target.isEmpty ? find("kelvin.draft.text") : app.navigationBars[target]
            XCTAssertTrue(surface.waitForExistence(timeout: 12))
            let button = app.navigationBars.buttons[close].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
            XCTAssertTrue(surface.waitForNonExistence(timeout: 10))
            if keyboardWasVisible { XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5)) }
            XCTAssertEqual(editor.value as? String, "Notes for tomorrow")
        }
        app.typeText(" and Friday")
        XCTAssertEqual(editor.value as? String, "Notes for tomorrow and Friday")
        let transcript = find("kelvin.transcript")
        if !app.tabBars.buttons["Vault"].isHittable { transcript.swipeDown() }
        vaultReady()
        tab("Kelvin Pass")
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, "Notes for tomorrow and Friday")
        capture("Local draft after Vault")
    }

    func testDrawerDoesNotAcquireFocusOnItsOwn() {
        enterLocal()
        tab("Kelvin Pass")
        let open = find("kelvin.sidebar.open")
        let backdrop = find("overlayDismissArea")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        for _ in 0..<3 {
            XCTAssertTrue(open.waitForExistence(timeout: 8))
            open.tap()
            XCTAssertTrue(backdrop.waitForExistence(timeout: 8))
            backdrop.tap()
            XCTAssertTrue(backdrop.waitForNonExistence(timeout: 8))
            XCTAssertTrue(app.tabBars.buttons["Vault"].waitForExistence(timeout: 8))
            XCTAssertFalse(keyboard.exists)
        }
        tab("Vault")
        XCTAssertFalse(backdrop.exists)
        XCTAssertFalse(keyboard.exists)
    }

    func testNewDraftFromPassAndCancel() {
        enterLocal()
        tab("Kelvin Pass")
        let actions = find("kelvin.chat.actions")
        XCTAssertTrue(actions.waitForExistence(timeout: 15))
        actions.tap()
        let shortcut = find("kelvin.chat.newDraft")
        XCTAssertTrue(shortcut.waitForExistence(timeout: 6))
        XCTAssertTrue(shortcut.isEnabled)
        shortcut.tap()
        let input = find("kelvin.draft.text")
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertFalse(find("kelvin.activity.close").exists)
        XCTAssertFalse(find("kelvin.draft.save").isEnabled)
        input.tap()
        input.typeText("Disposable draft")
        let usingKeyboard = app.keyboards.firstMatch.exists
        XCTAssertTrue(find("kelvin.draft.save").isEnabled)
        let cancel = app.navigationBars.buttons["Cancel"]
        cancel.tap()
        let keep = app.alerts.buttons["Keep editing"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        if usingKeyboard { XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5)) }
        XCTAssertTrue((input.value as? String ?? "").contains("Disposable draft"))
        cancel.tap()
        let discard = app.alerts.buttons["Discard changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 8))
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Kelvin Pass"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Kelvin Pass"].isSelected)
    }

    func testActivityPreservesOrigin() {
        enterLocal()
        vaultReady()
        openActivity()
        closeActivity(returningTo: "Vault")
        XCTAssertTrue(find("kelvin.vault.add").waitForExistence(timeout: 10))
        tab("Kelvin ID")
        XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 10))
        openActivity()
        closeActivity(returningTo: "Kelvin ID")
        assertRootTabs()
    }

    // Do not invoke LocalAuthentication or inspect a real credential. This only
    // covers the protected entry surface in the disposable UI-test simulator.
    func testDeviceLoginsStartsLocked() {
        enterLocal()
        vaultReady()
        let entry = find("kelvin.vault.autofill")
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        tapVisible(entry, label: "Device logins")
        let unlock = find("kelvin.autofill.unlock")
        XCTAssertTrue(unlock.waitForExistence(timeout: 8))
        XCTAssertFalse(find("kelvin.autofill.add").exists)
        XCTAssertFalse(find("kelvin.autofill.search").exists)
        XCTAssertFalse(find("kelvin.autofill.password").exists)
        capture("AutoFill locked")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 8))
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Vault"].isSelected)
    }

    func testPrivacyRoutesToLockedAutoFillAndBack() {
        enterLocal()
        vaultReady()
        tab("Kelvin ID")
        tapVisible(find("kelvin.id.Privacy"), label: "Privacy")
        let route = find("kelvin.id.autofill")
        for _ in 0..<2 {
            tapVisible(route, label: "Passwords & AutoFill")
            let unlock = find("kelvin.autofill.unlock")
            XCTAssertTrue(unlock.waitForExistence(timeout: 8))
            XCTAssertFalse(find("kelvin.autofill.restore").exists)
            XCTAssertFalse(find("kelvin.autofill.add").exists)
            XCTAssertFalse(find("kelvin.autofill.password").exists)
            XCTAssertFalse(find("kelvin.autofill.search").exists)
            app.navigationBars.buttons["Done"].tap()
            XCTAssertTrue(unlock.waitForNonExistence(timeout: 8))
            XCTAssertTrue(route.waitForExistence(timeout: 8))
            XCTAssertTrue(app.tabBars.buttons["Kelvin ID"].isSelected)
        }
    }

    func testMultilineLayoutAndRotation() {
        enterLocal()
        tab("Kelvin Pass")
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

    // Deliberately no exclusions. Keep each surface independent so that an
    // issue on one does not prevent collection on the remaining surfaces.
    func testPassAccessibility() throws {
        enterLocal()
        XCTAssertTrue(find("kelvin.sidebar.open").waitForExistence(timeout: 10))
        try app.performAccessibilityAudit()
    }

    func testVaultAccessibility() throws {
        enterLocal()
        vaultReady()
        try app.performAccessibilityAudit()
    }

    func testLockedLoginsAccessibility() throws {
        enterLocal()
        vaultReady()
        tapVisible(find("kelvin.vault.autofill"), label: "Device logins")
        XCTAssertTrue(find("kelvin.autofill.unlock").waitForExistence(timeout: 8))
        XCTAssertFalse(find("kelvin.autofill.password").exists)
        try app.performAccessibilityAudit()
    }

    // The host may discard the sheet or remount the locked entry on return.
    // Neither outcome may restore a search, a detail or a password value.
    func testBackgroundReturnsToLockedCredentials() {
        enterLocal()
        vaultReady()
        let entry = find("kelvin.vault.autofill")
        tapVisible(entry, label: "Vault logins")
        let unlock = find("kelvin.autofill.unlock")
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                      app.wait(for: .runningBackgroundSuspended, timeout: 5))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        if !unlock.waitForExistence(timeout: 3) {
            vaultReady()
            tapVisible(entry, label: "Reopen Vault logins")
        }
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        XCTAssertFalse(find("kelvin.autofill.search").exists)
        XCTAssertFalse(find("kelvin.autofill.add").exists)
        XCTAssertFalse(find("kelvin.autofill.password").exists)
        capture("Locked on return")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 10))
    }

    func testProfileAccessibility() throws {
        enterLocal()
        tab("Kelvin ID")
        XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 10))
        try app.performAccessibilityAudit()
    }

    func testRootScreenCaptures() {
        enterLocal()
        openActivity()
        capture("Activity")
        closeActivity()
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
        // Profile may be offscreen after returning to a scrolled ID list.
        XCTAssertTrue(app.navigationBars["Kelvin ID"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.tabBars.buttons["Kelvin ID"].isSelected)
        XCTAssertFalse(find("overlayDismissArea").exists)
    }

    // Launch arguments override the app's language for one process only.
    // Capture real SwiftUI screens, including an RTL navigation stack.
    func testLocalizedPrimaryScreens() {
        enterLocal()
        let original = app.launchArguments
        defer { app.terminate(); app.launchArguments = original }
        let samples = [
            ("ru", "ru_RU", "Сейф", "Кошелёк"),
            ("ar", "ar_SA", "الخزنة", "المحفظة"),
            ("de", "de_DE", "Tresor", "Wallet")
        ]
        for (language, locale, vaultTitle, walletTitle) in samples {
            app.terminate()
            app.launchArguments = ["-AppleLanguages", "(" + language + ")", "-AppleLocale", locale,
                                   "-kelvin.ui.language.selection.v1", language]
            app.launch()
            tab("Kelvin Pass")
            XCTAssertTrue(app.textViews["kelvin.composer.editor"].waitForExistence(timeout: 15))
            capture(language + " Pass")
            tab(vaultTitle)
            XCTAssertTrue(find("kelvin.vault.autofill").waitForExistence(timeout: 18))
            capture(language + " Vault")
            tab("Kelvin ID")
            XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 10))
            capture(language + " ID")
            tapVisible(find("kelvin.id.Wallet"), label: walletTitle)
            XCTAssertTrue(app.navigationBars[walletTitle].waitForExistence(timeout: 10))
            capture(language + " Wallet")
        }
    }

    func testTranscriptPagingTopicsAndCode() {
        enterLocal()
        app.terminate()
        app.launchArguments.append("-KelvinUITestHistory")
        app.launch()
        tab("Kelvin Pass")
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
        let reading = app.staticTexts["Fixture question 40"]
        let visible = NSPredicate(format: "hittable == YES")
        let before = XCTNSPredicateExpectation(predicate: visible, object: reading)
        XCTAssertEqual(XCTWaiter.wait(for: [before], timeout: 8), .completed)
        let y = reading.frame.minY
        vaultReady()
        tab("Kelvin Pass")
        let after = XCTNSPredicateExpectation(predicate: visible, object: reading)
        XCTAssertEqual(XCTWaiter.wait(for: [after], timeout: 8), .completed)
        XCTAssertEqual(reading.frame.minY, y, accuracy: 12, "Returning to Pass lost the reading position")
        capture("Topic after Vault")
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
        let menus = app.buttons.matching(identifier: "kelvin.answer.more")
        guard let actions = menus.allElementsBoundByIndex.last(where: { $0.isHittable }) else {
            return XCTFail("No accessible actions near the latest answer")
        }
        actions.tap()
        let select = find("kelvin.answer.select")
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        let finish = find("kelvin.answer.selection.done")
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        capture("Continuous answer selection")
        finish.tap()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 6))
        XCTAssertTrue(latest.exists)
    }

    func testLaunchMeasurement() {
        enterLocal()
        app.terminate()
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) { app.launch() }
        XCTAssertTrue(app.tabBars.buttons["Kelvin Pass"].waitForExistence(timeout: 15))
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
        tab("Kelvin Pass")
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
            tab("Vault"); tab("Kelvin Pass")
            XCTAssertTrue(editor.waitForExistence(timeout: 10))
            XCTAssertTrue((editor.value as? String ?? "").contains("Synthetic draft"))
            editor.tap()
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testLocalDraftPersistenceAndRemoval() {
        enterLocal()
        openActivity()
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
        openActivity()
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
        closeActivity()
    }

    private func visitIDRoute(_ title: String, identifier: String, parent: String) {
        tapVisible(find(identifier), label: title)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), "Missing destination " + title)
        if title == "Wallet" { capture("Wallet actions") }
        returnToIDPage(parent)
    }

    private func returnToIDPage(_ title: String) {
        let back = app.navigationBars.buttons[title]
        if back.exists && back.isHittable { back.tap() }
        else { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), "Failed to return to " + title)
    }

    func testTabRoutesCredentialAndRelaunch() {
        enterLocal()
        for _ in 0..<15 {
            openActivity()
            closeActivity()
            vaultReady()
            tab("Kelvin ID")
            XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 15))
            tab("Kelvin Pass")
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

        // Exercise the general entry point after a credential exists. Nothing
        // should be preselected or exported. Never reveal the synthetic value.
        tapVisible(find("kelvin.vault.add"), label: "Vault add menu")
        tapVisible(app.buttons["Create Kelvin Pass"], label: "Create document")
        let selection = find("kelvin.document.selection")
        tapVisible(selection, label: "Review selection")
        let clear = app.buttons["Clear selection"]
        let select = app.buttons["Select shown records"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        XCTAssertFalse(clear.isEnabled, "General creation must be opt-in")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: select)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        tapVisible(select, label: "Select synthetic records")
        XCTAssertTrue(clear.isEnabled)
        tapVisible(clear, label: "Clear selection")
        XCTAssertFalse(clear.isEnabled)
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 8))
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 8))

        tab("Kelvin ID")
        for route in ["My profile", "Wallet", "ChatGPT", "Connected Mail", "Memory", "Contexts",
                      "Privacy", "Devices", "iCloud", "Appearance", "Language"] {
            let id = route == "Connected Mail" ? "kelvin.connectedMail.entry" : "kelvin.id." + route
            visitIDRoute(route, identifier: id, parent: "Kelvin ID")
        }
        tapVisible(find("kelvin.id.More settings"), label: "More settings")
        XCTAssertTrue(app.navigationBars["More settings"].waitForExistence(timeout: 8))
        for route in ["Notifications and sounds", "Help", "Kelvin Technologies", "About Kelvin",
                      "Blog", "Privacy Policy", "Terms of Use", "Legal history"] {
            visitIDRoute(route, identifier: "kelvin.id." + route, parent: "More settings")
        }
        returnToIDPage("Kelvin ID")
        tab("Kelvin Pass")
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
