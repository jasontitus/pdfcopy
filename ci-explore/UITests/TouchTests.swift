import XCTest
final class TouchTests: XCTestCase {
    func shot(_ n: String) { try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.4)?.write(to: URL(fileURLWithPath: "/tmp/shots/\(n).jpg")) }
    func testProbe() throws {
        for variant in ["none", "first", "animate", "highlight"] {
            let app = XCUIApplication(); app.launchEnvironment["PROBE"] = variant; app.launch()
            app.buttons["Open PDF…"].tap()
            let file = app.cells.containing(NSPredicate(format: "label CONTAINS 'Sample'")).firstMatch
            if !file.waitForExistence(timeout: 5) {
                for b in ["Browse", "On My iPhone", "PDFCopy"] { for q in [app.buttons[b], app.tabBars.buttons[b], app.cells[b], app.staticTexts[b]] where q.firstMatch.exists && q.firstMatch.isHittable { q.firstMatch.tap(); sleep(2); break }; if file.exists { break } }
            }
            file.tap(); XCTAssertTrue(app.staticTexts["pageReadiness"].waitForExistence(timeout: 15)); sleep(6)
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2585)).tap(); sleep(2); shot("probe-\(variant)")
        }
    }
}
