import XCTest

final class NavigationTests: XCTestCase {
    private func launch(dark: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        if dark { app.launchArguments.append("-demo-dark") }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testExpenseShortcutAndHomeTotal() {
        let app = launch()
        let today = app.staticTexts["home-today-spending"]
        XCTAssertEqual(today.label, "Today's Spending ¥305.30")
        capture(app, "Home today's spending")
        app.buttons["new-entry"].tap()
        let currency = app.buttons["entry-currency"]
        let payment = app.buttons["entry-payment"]
        XCTAssertTrue(payment.waitForExistence(timeout: 5))
        XCTAssertEqual(payment.frame.width, currency.frame.width, accuracy: 1)
        XCTAssertEqual(payment.frame.height, currency.frame.height, accuracy: 1)
        capture(app, "Expense payment method")
        for kind in ["Income", "Transfer", "Refund", "Adjust"] {
            app.segmentedControls.buttons[kind].tap()
            XCTAssertFalse(payment.exists)
        }
        app.segmentedControls.buttons["Expense"].tap()
        payment.tap()
        app.buttons["Cash"].tap()
        XCTAssertEqual(payment.value as? String, "Cash")
        app.buttons["cash-key-1"].tap()
        app.buttons["cash-next"].tap()
        XCTAssertEqual(app.buttons["payment-method"].value as? String, "Cash")
        XCTAssertEqual(payment.value as? String, "Cash")
        capture(app, "Cash selected")
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertEqual(today.label, "Today's Spending ¥306.30")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Cash'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["edit-Payment Method"].label.contains("Cash"))
    }

    func testPaymentMethods() {
        let app = launch()
        app.buttons["new-entry"].tap()
        app.buttons["cash-key-1"].tap()
        app.buttons["cash-next"].tap()
        let method = app.buttons["payment-method"]
        XCTAssertTrue(method.waitForExistence(timeout: 5))
        XCTAssertEqual(method.value as? String, "None")
        method.tap()
        app.buttons["payment-add"].tap()
        let name = app.alerts.textFields.firstMatch
        name.tap()
        let card = "Everyday Spending Card 1234"
        name.typeText(card)
        app.alerts.buttons["Add and Select"].tap()
        XCTAssertTrue(method.waitForExistence(timeout: 5))
        XCTAssertEqual(method.value as? String, card)
        let shortcut = app.buttons["entry-payment"]
        XCTAssertEqual(shortcut.value as? String, card)
        XCTAssertEqual(shortcut.frame.width, app.buttons["entry-currency"].frame.width, accuracy: 1)
        capture(app, "Long payment method name")
        method.tap()
        XCTAssertTrue(app.buttons["Cash"].waitForExistence(timeout: 5))
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Custom payment method"
        image.lifetime = .keepAlways
        add(image)
        app.buttons["Cash"].tap()
        XCTAssertTrue(method.waitForExistence(timeout: 5))
        XCTAssertEqual(method.value as? String, "Cash")
        app.buttons["Cancel"].firstMatch.tap()
        app.tabBars.buttons["Transactions"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Daylight Coffee'")).firstMatch.tap()
        let edit = app.buttons["edit-Payment Method"]
        edit.tap()
        app.buttons[card].firstMatch.tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertTrue(edit.label.contains(card))
        edit.tap()
        app.buttons["None"].firstMatch.tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertTrue(edit.label.contains("None"))
    }

    func testDailySpendingAndCategory() {
        let app = launch()
        app.tabBars.buttons["Transactions"].tap()
        let header = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'ledger-day-' AND label CONTAINS 'Today'")).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 6))
        XCTAssertTrue(header.label.contains("305.30"), header.label)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Ledger daily spending"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Hide Amounts"].firstMatch.tap()
        XCTAssertFalse(header.label.contains("305.30"))
        app.buttons["Show Amounts"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Daylight Coffee'")).firstMatch.tap()
        app.buttons["edit-Category"].tap()
        app.buttons["Transport"].firstMatch.tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.buttons["edit-Category"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["edit-Category"].label.contains("Transport"))
        let edited = XCTAttachment(screenshot: app.screenshot())
        edited.name = "Icon after category edit"
        edited.lifetime = .keepAlways
        add(edited)
    }

    func testDarkGlassAndRefundSheet() {
        let app = launch(dark: true)
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        XCTAssertTrue(app.buttons["spending-current"].isHittable)
        capture("Dark home")
        app.swipeUp()
        capture("Dark home scrolled")
        app.buttons["all-transactions"].tap()
        XCTAssertTrue(app.navigationBars["Transactions"].exists)
        capture("Dark ledger")
        app.swipeUp()
        capture("Dark ledger scrolled")
        app.navigationBars["Transactions"].buttons.firstMatch.tap()
        app.buttons["Statistics"].tap()
        XCTAssertTrue(app.navigationBars["Statistics"].exists)
        capture("Dark charts")
        app.buttons["open-books"].tap()
        XCTAssertTrue(app.navigationBars["Ledger"].exists)
        capture("Dark books")
        app.buttons["Home"].tap()
        app.buttons["home-settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        capture("Dark settings")
        app.buttons["Server Connection Settings"].tap()
        XCTAssertTrue(app.navigationBars["Server Settings"].waitForExistence(timeout: 5))
        capture("Dark connection")
        app.buttons["Done"].firstMatch.tap()
        app.buttons["Home"].tap()
        XCTAssertTrue(app.navigationBars["Shizhang"].waitForExistence(timeout: 5))
        app.buttons["new-entry"].tap()
        XCTAssertTrue(app.buttons["cash-key-0"].waitForExistence(timeout: 5))
        capture("Dark keypad")
        app.buttons["cash-key-1"].tap()
        app.buttons["cash-next"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
        capture("Dark entry")
        app.buttons["Cancel"].firstMatch.tap()
        app.launchArguments = ["-demo", "-demo-dark", "-detail"]
        app.launch()
        XCTAssertTrue(app.buttons["Record Refund"].waitForExistence(timeout: 5))
        capture("Dark detail")
        app.buttons["Record Refund"].tap()
        XCTAssertTrue(app.navigationBars["Record Refund"].waitForExistence(timeout: 5))
        capture("Dark refund")
        XCTAssertTrue(app.buttons["Refund All"].isHittable)
    }

    func testRepeatedTabSelectionAndStateRetention() {
        let app = launch()
        app.buttons["Home"].press(forDuration: 0.15, thenDragTo: app.tabBars.buttons["Transactions"])
        XCTAssertTrue(app.navigationBars["Transactions"].waitForExistence(timeout: 4))
        app.buttons["Home"].tap()
        for _ in 0..<3 {
            for (tab, title) in [("Statistics", "Statistics"), ("Home", "Shizhang")] {
                let button = app.buttons[tab]
                button.tap()
                XCTAssertTrue(button.isSelected, "Selection failed: \(tab)")
                XCTAssertTrue(app.navigationBars[title].exists, "Wrong page: \(tab)")
            }
        }
        app.buttons["Statistics"].tap()
        app.segmentedControls.buttons["Cumulative"].tap()
        app.buttons["open-books"].tap()
        app.navigationBars["Ledger"].buttons.firstMatch.tap()
        app.buttons["Home"].tap()
        app.buttons["Statistics"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["Cumulative"].isSelected)
        app.buttons["Home"].tap()
        app.buttons["all-transactions"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.navigationBars["Transactions"].exists)
        XCUIDevice.shared.orientation = .portrait
        app.navigationBars["Transactions"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Shizhang"].exists)
    }

    func testInlineSearchAndTimeMenu() {
        let app = launch()
        let plus = app.buttons["new-entry"]
        let home = app.buttons["Home"]
        XCTAssertGreaterThan(plus.frame.height, home.frame.height)
        XCTAssertEqual(plus.frame.midY, home.frame.midY, accuracy: 3)
        XCTAssertGreaterThan(plus.frame.midY, app.frame.midY)
        XCTAssertTrue(app.tabBars.buttons["Transactions"].exists)
        XCTAssertFalse(app.tabBars.buttons["Settings"].exists)
        XCTAssertFalse(app.tabBars.buttons["Ledger"].exists)
        app.buttons["home-search"].tap()
        let field = app.textFields["ledger-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ledger-kind"].exists)
        XCTAssertFalse(app.buttons["ledger-time"].exists)
        capture(app, "Home search")
        field.typeText("CNY")
        XCTAssertFalse(app.buttons["ledger-kind"].exists)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["home-search"].waitForExistence(timeout: 4))
        app.buttons["home-search"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        app.buttons["home-search"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.typeText("32.5\n")
        XCTAssertTrue(app.buttons["ledger-kind"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Daylight Coffee'")).firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'City Bookstore'")).firstMatch.exists)
        app.buttons["Cancel"].firstMatch.tap()
        app.buttons["all-transactions"].tap()
        XCTAssertTrue(app.navigationBars["Transactions"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["ledger-kind"].exists)
        app.buttons["ledger-time"].tap()
        XCTAssertTrue(app.buttons["Day"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Month"].exists)
        app.buttons["Year"].tap()
        let year = String(Calendar(identifier: .gregorian).component(.year, from: Date()))
        app.buttons[year].firstMatch.tap()
        XCTAssertTrue(app.buttons["ledger-time"].label.contains(year))
    }

    func testNestedDatesAndReset() {
        let app = launch()
        app.buttons["all-transactions"].tap()
        let time = app.buttons["ledger-time"]
        let year = String(Calendar(identifier: .gregorian).component(.year, from: Date()))
        func choose(_ titles: [String]) {
            time.tap()
            for title in titles { app.buttons[title].firstMatch.tap() }
        }
        choose(["Day", year, "1", "1"])
        XCTAssertTrue(time.label.contains(year + "/1/1"))
        choose(["Month", year, "2"])
        XCTAssertTrue(time.label.contains(year + "/2"))
        choose(["All Time"])
        XCTAssertTrue(time.label.contains("All Time"))
        XCTAssertTrue(app.staticTexts["Daylight Coffee"].waitForExistence(timeout: 4))
    }

    func testDetailEditingAndSwipe() {
        let app = launch()
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-'")).firstMatch
        first.tap()
        app.buttons["edit-Transaction Date"].tap()
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        app.buttons["edit-Category"].tap()
        app.buttons["custom-category"].tap()
        app.textFields["category-name"].tap()
        app.textFields["category-name"].typeText("Cafe")
        app.buttons["Add"].tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.buttons["edit-Category"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["edit-Category"].label.contains("Cafe"))
        app.buttons["Close"].firstMatch.tap()
        first.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Delete Entry"].waitForExistence(timeout: 5))
        app.buttons["Delete Entry"].tap()
        XCTAssertTrue(app.staticTexts["Daylight Coffee"].waitForNonExistence(timeout: 5))
    }

    func testInlineSpendingBudget() {
        let app = launch()
        app.buttons["Statistics"].tap()
        let edit = app.buttons["budget-edit"]
        let amount = app.textFields["budget-amount"]
        let monthly = app.buttons["budget-row-month"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertTrue(edit.isHittable)
        capture(app, "Statistics and spending budget")
        edit.tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Statistics"].exists)
        XCTAssertFalse(app.sheets.firstMatch.exists)
        amount.tap()
        amount.typeText("100")
        app.buttons["budget-save"].tap()
        XCTAssertTrue(monthly.waitForExistence(timeout: 4))
        XCTAssertTrue(monthly.label.contains("Over"))
        XCTAssertFalse(app.descendants(matching: .any)["budget-handle-month"].exists)
        XCTAssertTrue(monthly.label.contains("¥100.00"), monthly.label)
        capture(app, "Whole-month budget progress")
        app.buttons["Hide Amounts"].firstMatch.tap()
        XCTAssertFalse(monthly.exists)
        app.buttons["Show Amounts"].firstMatch.tap()
        XCTAssertTrue(monthly.waitForExistence(timeout: 4))
        app.buttons["statistics-currency"].tap()
        app.buttons["US Dollar · USD"].tap()
        XCTAssertEqual(app.buttons["statistics-currency"].value as? String, "USD")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'US$'")).firstMatch.exists)
        capture(app, "All statistics in USD")
        XCTAssertFalse(monthly.exists)
        XCTAssertTrue(app.buttons["budget-row-month-CNY"].label.contains("¥100.00"))
        app.buttons["statistics-currency"].tap()
        app.buttons["Chinese Yuan · CNY"].tap()
        XCTAssertEqual(app.buttons["statistics-currency"].value as? String, "CNY")
        XCTAssertTrue(monthly.waitForExistence(timeout: 4))
        monthly.tap()
        app.buttons["budget-remove"].tap()
        XCTAssertFalse(monthly.exists)
        XCTAssertTrue(edit.exists)
        XCTAssertTrue(app.navigationBars["Statistics"].exists)
        app.buttons["Last 6 Months Trend"].tap()
        XCTAssertFalse(app.staticTexts["Category Share"].exists)
        XCTAssertTrue(app.staticTexts["Net Spending — Last 6 Months"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Statistics"].exists)
    }

    func testCategoryBudgetEditor() {
        let app = launch()
        app.buttons["Statistics"].tap()
        let edit = app.buttons["budget-edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        app.buttons["budget-scope"].tap()
        app.buttons["Dining"].firstMatch.tap()
        let amount = app.textFields["budget-amount"]
        amount.tap()
        amount.typeText("1500")
        app.buttons["budget-save"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        let row = app.buttons["budget-row-Dining"]
        XCTAssertFalse(row.exists)
        XCTAssertTrue(app.buttons["category-Dining"].exists)
        edit.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        if !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.label.contains("1,500.00"))
        XCTAssertFalse(app.descendants(matching: .any)["budget-handle-Dining"].exists)
        capture(app, "Category budget editor")
        row.tap()
        XCTAssertTrue(app.buttons["budget-remove"].waitForExistence(timeout: 4))
        app.buttons["budget-remove"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
        edit.tap()
        XCTAssertFalse(row.exists)
    }

    func testStatisticsWheels() {
        let app = launch()
        app.buttons["Statistics"].tap()
        app.buttons["statistics-date"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(app.pickerWheels.count, 3)
        app.pickerWheels.element(boundBy: 1).adjust(toPickerWheelValue: "———")
        XCTAssertTrue(app.staticTexts["Full Year"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.pickerWheels.count, 2)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.segmentedControls.buttons["By Month"].waitForExistence(timeout: 4))
        let expand = app.buttons["toggle-categories"]
        let categories = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'category-'"))
        XCTAssertTrue(app.buttons["budget-edit"].exists)
        XCTAssertTrue(app.staticTexts["Full-Year Category Net Spending"].exists)
        app.swipeUp()
        capture(app, "Collapsed ranking")
        // Early in a calendar year the demo may have fewer than six categories.
        if expand.exists {
            XCTAssertEqual(categories.count, 5)
            expand.tap()
            XCTAssertEqual(expand.label, "Collapse")
            XCTAssertGreaterThan(categories.count, 5)
            capture(app, "Expanded ranking")
            expand.tap()
            XCTAssertEqual(categories.count, 5)
            XCTAssertTrue(expand.label.contains("Show"))
        } else {
            XCTAssertLessThanOrEqual(categories.count, 5)
        }
        XCTAssertGreaterThan(categories.count, 0)
        categories.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Transactions"].waitForExistence(timeout: 5))
    }

    func testGeneratedCards() {
        let app = launch(dark: true)
        let amount = app.buttons["spending-current"]
        let initial = amount.label
        XCTAssertTrue(app.buttons["home-refresh"].isHittable)
        XCTAssertTrue(app.buttons["home-settings"].isHittable)
        app.buttons["home-refresh"].tap()
        capture(app, "Dark cards")
        app.buttons["new-entry"].tap()
        XCTAssertTrue(app.buttons["cash-key-9"].waitForExistence(timeout: 5))
        for _ in 0..<5 { app.buttons["cash-key-9"].tap() }
        app.buttons["cash-next"].tap()
        app.buttons["Dining"].firstMatch.tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.buttons["home-refresh"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(amount.label, initial)
        capture(app, "Large meal")
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-'")).firstMatch
        first.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.buttons["Delete Entry"].tap()
        XCTAssertEqual(amount.label, initial)
        capture(app, "After deletion")
        app.buttons["base-currency"].firstMatch.tap()
        app.buttons["base-code-USD"].tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.buttons["home-settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(amount.label.contains("US$"))
        capture(app, "All currencies in USD")
        app.buttons["expand-month"].tap()
        XCTAssertTrue(app.buttons["comparison-month"].waitForExistence(timeout: 4))
        capture(app, "Dark expanded cards")
        app.buttons["home-settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    func testMonthCardsAndEntry() {
        let app = launch()
        XCTAssertTrue(app.buttons["home-settings"].exists)
        XCTAssertTrue(app.buttons["home-refresh"].exists)
        let calendar = Calendar(identifier: .gregorian)
        func month(_ offset: Int, year: Bool = true) -> String {
            let date = calendar.date(byAdding: .month, value: offset, to: Date())!
            let name = calendar.shortMonthSymbols[calendar.component(.month, from: date) - 1]
            return year ? "\(name) \(calendar.component(.year, from: date))" : name
        }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        func verifyLedger(_ id: String, offset: Int) {
            app.buttons[id].tap()
            XCTAssertTrue(app.navigationBars["Transactions"].waitForExistence(timeout: 4))
            XCTAssertTrue(app.staticTexts[month(offset) + " · Spending"].waitForExistence(timeout: 4))
            app.navigationBars["Transactions"].buttons.firstMatch.tap()
        }
        XCTAssertTrue(app.staticTexts[month(0, year: false) + " Spending"].exists)
        XCTAssertEqual(app.buttons["expand-month"].label, month(-1))
        XCTAssertFalse(app.buttons["spending-comparison"].exists)
        XCTAssertTrue(app.staticTexts["Daylight Coffee"].exists)
        XCTAssertFalse(app.staticTexts["Metro Ride"].exists)
        verifyLedger("spending-current", offset: 0)
        app.buttons["expand-month"].tap()
        XCTAssertTrue(app.buttons["comparison-month"].waitForExistence(timeout: 4))
        capture("Expanded cards")
        verifyLedger("spending-comparison", offset: -1)
        app.buttons["comparison-month"].tap()
        let older = app.buttons[month(-2)].firstMatch
        XCTAssertTrue(older.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Last Month"].exists)
        XCTAssertFalse(app.buttons["Next Month"].exists)
        capture("Month choices")
        older.tap()
        XCTAssertTrue(app.staticTexts[month(-2, year: false) + " Spending"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts[month(0, year: false) + " Spending"].exists)
        verifyLedger("spending-comparison", offset: -2)
        app.buttons["collapse-month"].tap()
        XCTAssertTrue(app.buttons["expand-month"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["expand-month"].label, month(-1))
        XCTAssertFalse(app.buttons["spending-comparison"].exists)
        XCTAssertFalse(app.staticTexts[month(-2, year: false) + " Spending"].exists)
        app.buttons["expand-month"].tap()
        verifyLedger("spending-comparison", offset: -1)
        app.buttons["collapse-month"].tap()
        XCTAssertTrue(app.buttons["expand-month"].waitForExistence(timeout: 4))
        capture("Stacked cards")
        app.buttons["all-transactions"].tap()
        XCTAssertTrue(app.navigationBars["Transactions"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Metro Ride"].waitForExistence(timeout: 4))
        app.navigationBars["Transactions"].buttons.firstMatch.tap()
        app.buttons["Statistics"].tap()
        app.buttons["open-books"].tap()
        XCTAssertTrue(app.buttons["spending-CNY"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["spending-USD"].exists)
        XCTAssertFalse(app.buttons["spending-USDT"].exists)
        XCTAssertTrue(app.staticTexts["15.00"].exists)
        capture("Books")
        app.buttons["spending-CNY"].tap()
        XCTAssertTrue(app.navigationBars["Transactions"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["CNY · Total Spending"].waitForExistence(timeout: 4))
        app.buttons["Home"].tap()
        XCTAssertTrue(app.buttons["home-settings"].waitForExistence(timeout: 3))
        capture("Bottom bar")
        app.buttons["home-settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 4))
        app.buttons["Home"].tap()
        XCTAssertTrue(app.navigationBars["Shizhang"].waitForExistence(timeout: 4))
        app.buttons["new-entry"].tap()
        XCTAssertTrue(app.buttons["cash-key-1"].waitForExistence(timeout: 5))
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Native amount keyboard"
        image.lifetime = .keepAlways
        add(image)
        let zero = app.buttons["cash-key-0"]
        let next = app.buttons["cash-next"]
        XCTAssertFalse(zero.frame.intersects(next.frame))
        app.buttons["cash-key-1"].tap()
        zero.tap()
        let amount = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Amount,")).firstMatch
        XCTAssertEqual(amount.label, "Amount, CNY 10")
        next.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 4))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Home"].exists)
        let home = XCTAttachment(screenshot: app.screenshot())
        home.name = "Native tabs and month cards"
        home.lifetime = .keepAlways
        add(home)
    }
}
