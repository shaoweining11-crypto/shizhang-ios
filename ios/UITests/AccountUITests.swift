import XCTest

final class AccountUITests: XCTestCase {
    @MainActor private func fixtureApp() async throws -> XCUIApplication {
        guard (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18897/health")!)) != nil else {
            throw XCTSkip("Run ledger-server/ui_fixture.py first")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-test-account-ui"]
        return app
    }

    @MainActor private func login(_ app: XCUIApplication) {
        app.launch()
        XCTAssertTrue(app.buttons["Log In"].waitForExistence(timeout: 12))
        app.buttons["Log In"].tap()
        let name = app.textFields["Username"]
        name.tap()
        name.typeText("fixture")
        let password = app.secureTextFields.firstMatch
        password.tap()
        password.typeText("fixture-only")
        app.buttons["Log In to Ledger"].tap()
        XCTAssertTrue(app.buttons["home-settings"].waitForExistence(timeout: 15))
    }

    @MainActor func testEnteredBudgetPersists() async throws {
        let app = try await fixtureApp()
        login(app)
        app.tabBars.buttons["Statistics"].tap()
        let currency = app.buttons["statistics-currency"]
        XCTAssertTrue(currency.waitForExistence(timeout: 5))
        if currency.value as? String != "CNY" {
            currency.tap()
            app.buttons["Chinese Yuan · CNY"].tap()
        }
        app.buttons["budget-edit"].tap()
        let row = app.buttons["budget-row-Dining"]
        if row.exists {
            if !row.isHittable { app.swipeUp() }
            row.tap()
            app.buttons["budget-remove"].tap()
            app.buttons["budget-edit"].tap()
        }
        app.buttons["budget-scope"].tap()
        app.buttons["Dining"].firstMatch.tap()
        let amount = app.textFields["budget-amount"]
        amount.tap()
        amount.typeText("1500")
        app.buttons["budget-save"].tap()
        XCTAssertFalse(row.exists)
        app.buttons["budget-edit"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        XCTAssertTrue(row.label.contains("1,500.00"))
        XCTAssertFalse(app.descendants(matching: .any)["budget-handle-Dining"].exists)
        app.terminate()
        login(app)
        app.tabBars.buttons["Statistics"].tap()
        app.buttons["budget-edit"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("1,500.00"), row.label)
        let restored = XCTAttachment(screenshot: app.screenshot())
        restored.name = "Dining budget 1500 after restart"
        restored.lifetime = .keepAlways
        add(restored)
    }

    @MainActor func testPaymentSettingsPersist() async throws {
        let app = try await fixtureApp()
        func addMethod(_ name: String) {
            app.buttons["payment-add"].tap()
            let field = app.alerts.textFields.firstMatch
            field.tap()
            field.typeText(name)
            app.alerts.buttons["Add"].tap()
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 4))
        }

        login(app)
        app.buttons["home-settings"].tap()
        let settings = app.buttons["payment-settings"]
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        if !settings.exists || !settings.isHittable { app.swipeUp() }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["payment-add"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["None"].exists)
        XCTAssertFalse(app.buttons["Cash"].exists)
        let suffix = String(UUID().uuidString.prefix(4))
        let first = "Card" + suffix
        let second = "Bank" + suffix
        addMethod(first)
        addMethod(second)
        app.buttons[second].tap()
        let rename = app.alerts.textFields.firstMatch
        rename.tap()
        rename.typeText("X")
        app.alerts.buttons["OK"].tap()
        let renamed = second + "X"
        XCTAssertTrue(app.buttons[renamed].waitForExistence(timeout: 4))
        app.buttons[renamed].press(forDuration: 0.8, thenDragTo: app.buttons[first])
        XCTAssertLessThan(app.buttons[renamed].frame.midY, app.buttons[first].frame.midY)
        let removed = "Temp" + suffix
        addMethod(removed)
        app.buttons[removed].swipeLeft()
        if app.buttons[removed].exists { app.buttons["Delete"].firstMatch.tap() }
        XCTAssertTrue(app.buttons[removed].waitForNonExistence(timeout: 4))

        app.terminate()
        login(app)
        app.buttons["new-entry"].tap()
        app.buttons["entry-payment"].tap()
        XCTAssertTrue(app.buttons[renamed].waitForExistence(timeout: 4))
        XCTAssertLessThan(app.buttons[renamed].frame.midY, app.buttons[first].frame.midY)
        XCTAssertFalse(app.buttons[second].exists)
        XCTAssertFalse(app.buttons[removed].exists)
    }

    @MainActor func testSettingsRoles() async throws {
        guard (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18897/health")!)) != nil else {
            throw XCTSkip("Run ledger-server/ui_fixture.py first")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        for user in ["fixture", "admin"] {
            app.launchArguments = ["-test-account-ui"]
            app.launch()
            let login = app.buttons["Log In"]
            XCTAssertTrue(login.waitForExistence(timeout: 12))
            login.tap()
            let name = app.textFields["Username"]
            name.tap()
            name.typeText(user)
            let pwd = app.secureTextFields.firstMatch
            pwd.tap()
            pwd.typeText("fixture-only")
            app.buttons["Log In to Ledger"].tap()
            let ledger = app.tabBars.buttons["Transactions"]
            XCTAssertTrue(ledger.waitForExistence(timeout: 15))
            XCTAssertFalse(app.tabBars.buttons["Settings"].exists)
            ledger.tap()
            XCTAssertTrue(app.navigationBars["Transactions"].waitForExistence(timeout: 6))
            XCTAssertTrue(app.textFields["ledger-search-field"].exists)
            app.tabBars.buttons["Home"].tap()
            app.buttons["home-settings"].tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.debugDescription.contains(user))
            XCTAssertTrue(app.debugDescription.contains("My Tokens"))
            let link = app.buttons["admin-console"]
            if user == "fixture" {
                XCTAssertFalse(link.exists)
                XCTAssertFalse(app.staticTexts["Admin Console"].exists)
            } else {
                XCTAssertTrue(link.exists)
                link.tap()
                XCTAssertTrue(app.buttons["Generate Invite Code"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.buttons["Full Backup"].exists)
                let ordinary = app.buttons["member-fixture"]
                XCTAssertTrue(ordinary.waitForExistence(timeout: 8))
                ordinary.tap()
                XCTAssertTrue(app.buttons["View Ledger"].waitForExistence(timeout: 6))
                XCTAssertTrue(app.buttons["Reset Tokens"].exists)
                XCTAssertTrue(app.buttons["Reset Password"].exists)
                XCTAssertTrue(app.buttons["Disable Account"].exists)
                app.buttons["View Ledger"].tap()
                XCTAssertTrue(app.staticTexts["No Transactions"].waitForExistence(timeout: 8))
            }
            app.terminate()
        }
    }
}
