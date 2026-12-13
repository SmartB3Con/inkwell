import XCTest

final class EditorTests: XCTestCase {
    @MainActor
    func testSearchSelectAndDragPhoto() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        defer { capture("Last screen") }
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        capture("Library")
        field.tap()
        field.typeText("wme0201\n")
        XCTAssertTrue(app.buttons["File Names"].waitForExistence(timeout: 6))
        app.buttons["File Names"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Rigid bodies'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Electric fields'")).firstMatch.exists)
        capture("Filename search")
        card.tap()

        let lasso = app.buttons["Lasso"]
        XCTAssertTrue(lasso.waitForExistence(timeout: 10))
        lasso.tap()
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.46))
        center.tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        capture("Selected image")
        center.press(forDuration: 0.15, thenDragTo: center.withOffset(CGVector(dx: 85, dy: 105)))
        capture("Dragged image")
        done.tap()
        app.buttons["Back to library"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
    }
}
