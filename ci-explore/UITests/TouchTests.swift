import XCTest
final class TouchTests: XCTestCase {
    func shot(_ n: String) { try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.4)?.write(to: URL(fileURLWithPath: "/tmp/shots/\(n).jpg")) }
    func testTouch() throws {
        let app = XCUIApplication(); app.launch(); shot("1-launch")
        app.buttons["Open PDF…"].tap(); sleep(3); shot("2-picker")
        let file = app.cells.containing(NSPredicate(format: "label CONTAINS 'Sample'")).firstMatch
        if !file.waitForExistence(timeout: 5) {
            for b in ["Browse", "On My iPhone", "PDFCopy"] { for q in [app.buttons[b], app.tabBars.buttons[b], app.cells[b], app.staticTexts[b]] where q.firstMatch.exists && q.firstMatch.isHittable { q.firstMatch.tap(); sleep(2); break }; if file.exists { break } }
        }
        shot("3-file"); if !file.exists { print(app.debugDescription) }
        file.tap()
        let ready = app.staticTexts["pageReadiness"]
        XCTAssertTrue(ready.waitForExistence(timeout: 15))
        expectation(for: NSPredicate(format: "label CONTAINS 'ready'"), evaluatedWith: ready); waitForExpectations(timeout: 60); shot("4-ready")
        for _ in 0..<1 { app.buttons["Next page"].tap() }; sleep(3); shot("5-page2")
        // Sweep down the page, tapping until the recognized sentence is hit.
        let copy = app.buttons["Copy"].firstMatch, window = app.windows.firstMatch
        var hits: [String] = []
        for y in stride(from: 0.2, through: 0.8, by: 0.025) {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y)).tap(); usleep(500_000)
            if copy.isEnabled { let s = app.staticTexts["Selected text"].firstMatch; hits.append("\(y):\(s.exists ? String(describing: s.value ?? s.label) : "?")"); if hits.count == 1 { shot("6-selected") } }
        }
        print("HITS \(hits)"); XCTAssertFalse(hits.isEmpty); XCTAssertFalse(copy.isEnabled, "blank taps clear")
        app.buttons["Search"].firstMatch.tap(); let field = app.textFields["pdfSearchField"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5)); sleep(2); field.typeText("sentence")
        sleep(2); XCTAssertEqual(field.value as? String, "sentence"); print("COUNT \(app.staticTexts["searchCount"].label)"); shot("7-search")
        XCUIDevice.shared.press(.home); sleep(2); app.activate(); sleep(4); shot("8-back"); print("RESULT close frame \(app.buttons["Close search"].frame)"); XCTAssertTrue(ready.exists)
        app.buttons["Close search"].tap(); app.buttons["More"].tap(); sleep(1); shot("9-more")
        app.buttons["Recognize Area…"].tap(); sleep(1)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.3)).press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
        sleep(5); shot("10-area")
        XCTAssertTrue(app.staticTexts["Text from area"].exists || app.alerts.firstMatch.exists)
    }
    func testTyping() throws {
        let app = XCUIApplication(); app.launch(); app.buttons["Open PDF…"].tap(); sleep(3)
        let file = app.cells.containing(NSPredicate(format: "label CONTAINS 'Sample'")).firstMatch
        if !file.waitForExistence(timeout: 5) {
            for b in ["Browse", "On My iPhone", "PDFCopy"] { for q in [app.buttons[b], app.tabBars.buttons[b], app.cells[b], app.staticTexts[b]] where q.firstMatch.exists && q.firstMatch.isHittable { q.firstMatch.tap(); sleep(2); break }; if file.exists { break } }
        }
        file.tap(); XCTAssertTrue(app.staticTexts["pageReadiness"].waitForExistence(timeout: 15)); sleep(6)
        for pause in [0, 0, 0, 2, 2, 2] as [UInt32] {
            app.buttons["Search"].firstMatch.tap()
            let field = app.textFields["pdfSearchField"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); sleep(pause)
            field.typeText("sentence"); sleep(2)
            print("RESULT typing pause=\(pause) value=\(field.value ?? "nil") count=\(app.staticTexts["searchCount"].label)")
            app.buttons["Close search"].tap(); sleep(1)
        }
    }
}
