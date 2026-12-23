import XCTest
final class TouchTests: XCTestCase {
    func shot(_ n: String) { try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.4)?.write(to: URL(fileURLWithPath: "/tmp/shots/\(n).jpg")) }
    func testTyping() throws {
        let app = XCUIApplication(); app.launch(); app.buttons["Open PDF…"].tap(); sleep(3)
        let file = app.cells.containing(NSPredicate(format: "label CONTAINS 'Sample'")).firstMatch
        if !file.waitForExistence(timeout: 5) {
            for b in ["Browse", "On My iPhone", "PDFCopy"] { for q in [app.buttons[b], app.tabBars.buttons[b], app.cells[b], app.staticTexts[b]] where q.firstMatch.exists && q.firstMatch.isHittable { q.firstMatch.tap(); sleep(2); break }; if file.exists { break } }
        }
        file.tap(); XCTAssertTrue(app.staticTexts["pageReadiness"].waitForExistence(timeout: 15)); sleep(6)
        app.buttons["Next page"].tap(); sleep(2)
        var lost = 0
        for round in 1...20 {
            for y in [0.375, 0.45, 0.6, 0.8] { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y)).tap() }
            app.buttons["Search"].firstMatch.tap()
            let field = app.textFields["pdfSearchField"]; XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.typeText("sentence"); usleep(700_000)
            let value = field.value as? String ?? "nil"
            if value != "sentence" { lost += 1; shot("lost-\(round)"); field.typeText("again"); sleep(1); print("RESULT round \(round) lost: \(value), then \(field.value ?? "nil")") }
            app.buttons["Close search"].tap()
        }
        print("RESULT typing lost in \(lost) of 20")
    }
}
