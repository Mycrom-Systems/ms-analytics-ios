// Taps the trial app like a person and prints where, so the stored recording can be compared.
import XCTest

final class TapTests: XCTestCase {
    /// Taps button `name` of `app` and prints its place.
    private func tap(_ app: XCUIApplication, _ name: String) {
        let b = app.buttons[name]
        XCTAssertTrue(b.waitForExistence(timeout: 20))
        print("TRIAL tap \(name) at \(b.frame.midX) \(b.frame.midY)")
        b.tap()
    }

    func testWalk() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Pay"].waitForExistence(timeout: 60))
        sleep(25)
        tap(app, "Pay")
        sleep(3)
        tap(app, "Next")
        sleep(4)
        tap(app, "5")
        sleep(1)
        tap(app, "1")
        sleep(2)
        tap(app, "Next")
        sleep(4)
        tap(app, "Order")
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(10)
    }
}
