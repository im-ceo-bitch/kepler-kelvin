import XCTest

/// Installed only in a new disposable simulator, under the same identifier in
/// both builds. There is no real account, credential, network call or secret.
final class KelvinNavigationSmoke: XCTestCase {
    private let app = XCUIApplication()

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func activate(_ element: XCUIElement) {
        _ = element.waitForExistence(timeout: 6)
        for _ in 0..<8 {
            if element.exists && element.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
        element.tap()
    }
    private func capture(_ name: String, ready: XCUIElement) {
        XCTAssertTrue(ready.waitForExistence(timeout: 18))
        XCTAssertEqual(app.state, .runningForeground)
        let frame = XCTAttachment(uniformTypeIdentifier: "public.png",
                                  name: "KelvinReview_" + name,
                                  payload: XCUIScreen.main.screenshot().pngRepresentation,
                                  userInfo: nil)
        frame.lifetime = .keepAlways
        add(frame)
    }

    func testReviewSurfaces() {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let newConsent = item("kelvin.entry.consent")
        let oldConsent = app.buttons["I accept the Privacy Policy and Terms of Use"]
        let current = newConsent.waitForExistence(timeout: 6)
        let consent = current ? newConsent : oldConsent
        capture("01_Entry", ready: consent)
        activate(consent)
        activate(current ? item("kelvin.entry.local") : app.buttons["Continue without an account"])
        let tab = app.tabBars.buttons[current ? "Kelvin Pass" : "Kelvin"]
        XCTAssertTrue(tab.waitForExistence(timeout: 35))
        let editor = app.textViews["kelvin.composer.editor"]
        capture("02_Pass", ready: editor)
        activate(app.tabBars.buttons["Vault"])
        capture("03_Vault", ready: item("kelvin.vault.add"))
        activate(app.tabBars.buttons["Kelvin ID"])
        capture("04_ID", ready: item("kelvin.id.My profile"))
        activate(item("kelvin.id.Appearance"))
        capture("05_Appearance", ready: app.navigationBars["Appearance"])
        activate(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Kelvin ID"].waitForExistence(timeout: 10))
        activate(tab)
        activate(editor)
        let sample = "Review the attached documents.\nCompare the two options and summarize the main differences."
        editor.typeText(sample)
        XCTAssertEqual(editor.value as? String, sample)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8), "Enable the simulator software keyboard")
        XCTAssertLessThanOrEqual(editor.frame.maxY, keyboard.frame.minY + 1)
        capture("06_Keyboard", ready: editor)
    }
}
