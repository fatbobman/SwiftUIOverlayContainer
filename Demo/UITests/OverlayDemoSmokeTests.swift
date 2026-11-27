import XCTest

/// Exercises the documented SwiftUI entry points through the demo's accessible controls.
final class OverlayDemoSmokeTests: XCTestCase {
    @MainActor func testDeclarativeCardsAndDismissal() throws {
        let app = XCUIApplication()
        app.launch()
        let toggle = app.buttons["toggle-boolean-card"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        activate(toggleControl("skip-binding-transitions", in: app))
        activate(toggle)

        let close = app.buttons["Dismiss Boolean card"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: [.elementDetection, .sufficientElementDescription])
        activate(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertEqual(toggle.label, "Show Boolean card")

        activate(app.buttons["next-notice"])
        let first = app.buttons["Dismiss Notice 1"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        activate(app.buttons["next-notice"])
        let second = app.buttons["Dismiss Notice 2"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        activate(second)
        XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    }

    @MainActor func testNoticeBackdropModesAndDoubleTapDismissal() {
        let app = XCUIApplication()
        app.launch()
        let skipTransitions = toggleControl("skip-binding-transitions", in: app)
        XCTAssertTrue(skipTransitions.waitForExistence(timeout: 5))
        activate(skipTransitions)
        let next = app.buttons["next-notice"]
        let canvasButton = app.buttons["notice-canvas-button"]
        activate(next)
        XCTAssertTrue(app.buttons["Dismiss Notice 1"].waitForExistence(timeout: 5))
        activate(canvasButton)
        wait(for: canvasButton, toRead: "Canvas taps: 1")

        select("Block", in: app)
        assertSelectedBackdrop("Block", in: app)
        activate(next)
        XCTAssertTrue(app.buttons["Dismiss Notice 2"].waitForExistence(timeout: 5))
        activateCanvasPoint(canvasButton)
        XCTAssertTrue(app.buttons["Dismiss Notice 2"].exists)
        wait(for: canvasButton, toRead: "Canvas taps: 1")

        select("Dismiss", in: app)
        assertSelectedBackdrop("Dismiss", in: app)
        activate(next)
        let third = app.buttons["Dismiss Notice 3"]
        XCTAssertTrue(third.waitForExistence(timeout: 5))
        activateCanvasPoint(canvasButton)
        XCTAssertTrue(third.waitForNonExistence(timeout: 5))
        wait(for: canvasButton, toRead: "Canvas taps: 1")

        activate(next)
        let fourth = app.buttons["Dismiss Notice 4"]
        XCTAssertTrue(fourth.waitForExistence(timeout: 5))
        let label = app.staticTexts["Notice 4"]
        #if os(macOS)
            label.doubleClick()
        #else
            label.doubleTap()
        #endif
        XCTAssertTrue(fourth.waitForNonExistence(timeout: 5))
    }

    @MainActor func testQueueRefillsAndToastReportsCompletion() {
        let app = XCUIApplication()
        app.launch()
        select("Queue", in: app)
        let queue = app.buttons["queue-three"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        activate(queue)
        let second = app.buttons["Dismiss Card 2"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        let summary = app.staticTexts["queue-summary"]
        wait(for: summary, toRead: "Visible: 2 · Waiting: 1")
        let first = app.buttons["Dismiss Card 1"]
        activate(app.buttons["Expand Card 1"])
        XCTAssertTrue(app.staticTexts["Additional details"].exists)
        select("Horizontal", in: app)
        XCTAssertLessThan(second.frame.midX, first.frame.midX)
        activate(toggleControl("queue-rtl", in: app))
        XCTAssertLessThan(first.frame.midX, second.frame.midX)
        XCTAssertTrue(app.buttons["Collapse Card 1"].exists)
        activate(app.buttons["dismiss-first"])
        XCTAssertTrue(app.buttons["Dismiss Card 3"].waitForExistence(timeout: 5))
        wait(for: summary, toRead: "Visible: 2 · Waiting: 0")

        select("Toast", in: app)
        let begin = app.buttons["begin-upload"]
        XCTAssertTrue(begin.waitForExistence(timeout: 5))
        activate(begin)
        let status = app.staticTexts["toast-status"]
        wait(for: status, toRead: "Presented")
        activate(app.buttons["show-result"])
        let result = app.buttons["Dismiss Upload complete"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        wait(for: status, toRead: "Presented")
        activate(result)
        XCTAssertTrue(result.waitForNonExistence(timeout: 5))
        wait(for: status, toRead: "Finished: dismissed")
    }

    @MainActor private func toggleControl(_ identifier: String, in app: XCUIApplication)
        -> XCUIElement
    {
        #if os(macOS)
            app.checkBoxes[identifier]
        #else
            app.switches[identifier]
        #endif
    }

    @MainActor private func activateCanvasPoint(_ element: XCUIElement) {
        let center = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        #if os(macOS)
            center.click()
        #else
            center.tap()
        #endif
    }

    @MainActor private func select(_ scenario: String, in app: XCUIApplication) {
        #if os(macOS)
            let radio = app.radioButtons[scenario]
            activate(radio.exists ? radio : app.buttons[scenario])
        #else
            activate(app.buttons[scenario])
        #endif
    }

    @MainActor private func assertSelectedBackdrop(_ mode: String, in app: XCUIApplication) {
        #if os(iOS)
            // Wait for the segmented picker to commit before the binding captures its mode.
            let selection = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "selected == true"), object: app.buttons[mode])
            XCTAssertEqual(XCTWaiter.wait(for: [selection], timeout: 5), .completed)
        #endif
    }

    @MainActor private func wait(for element: XCUIElement, toRead label: String) {
        let matchingLabel = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ OR value == %@", label, label),
            object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [matchingLabel], timeout: 5), .completed)
    }

    @MainActor private func activate(_ element: XCUIElement) {
        XCTAssertTrue(element.exists)
        #if os(macOS)
            element.click()
        #else
            element.tap()
        #endif
    }
}
