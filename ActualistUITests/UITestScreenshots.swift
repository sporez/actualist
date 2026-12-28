import XCTest

extension XCTestCase {
    /// Keeps the app's own window under `name`.
    @MainActor
    func attachAppScreenshot(named name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Keeps the whole screen under `name`, including anything the system draws over the app.
    @MainActor
    func attachScreenScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
