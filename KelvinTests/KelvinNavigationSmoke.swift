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
            tapVisible(app.buttons["I accept the Privacy Policy and Terms of Use"], label: "legal consent")
            tapVisible(app.buttons["Continue without an account"], label: "device-only account")
        }
        XCTAssertTrue(chat.waitForExistence(timeout: 30))
    }
    private func vaultReady() {
        tab("Vault")
        let passwords = find("kelvin.vault.Passwords")
        XCTAssertTrue(passwords.waitForExistence(timeout: 20), "Vault dashboard did not load")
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
        vaultReady()
        tapVisible(find("kelvin.vault.Passwords"), label: "passwords category")
        let stored = app.staticTexts["Smoke credential"]
        for _ in 0..<8 where !stored.isHittable { app.swipeUp() }
        XCTAssertTrue(stored.waitForExistence(timeout: 10), "Saved synthetic record not shown")

        tab("Kelvin ID")
        for route in ["My profile", "iCloud", "Kelvin Pass", "Devices", "Privacy", "Appearance", "Language", "More settings", "Kelvin Technologies", "About Kelvin", "Blog", "Privacy Policy", "Terms of Use", "Legal history"] {
            tapVisible(find("kelvin.id." + route), label: route)
            XCTAssertEqual(app.state, .runningForeground)
            let back = app.navigationBars.buttons["Kelvin ID"]
            if back.waitForExistence(timeout: 3) { back.tap() }
            else { app.navigationBars.buttons.firstMatch.tap() }
            XCTAssertTrue(find("kelvin.id.My profile").waitForExistence(timeout: 10), "Failed to return from \(route)")
        }
        tapVisible(find("kelvin.connectedMail.entry"), label: "mail settings")
        XCTAssertEqual(app.state, .runningForeground)
        app.navigationBars.buttons.firstMatch.tap()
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
