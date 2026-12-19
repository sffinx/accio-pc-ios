import XCTest

final class Deplie: XCTestCase {
    func photo(_ titre: String) {
        let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        photo.name = titre
        photo.lifetime = .keepAlways
        add(photo)
    }

    func testAppuiLong() {
        let session = XCUIApplication(bundleIdentifier: "test.accio.session")
        session.launch()
        sleep(12)
        let fond = XCUIApplication()
        fond.launch()
        sleep(12)
        photo("compact")
        for (i, position) in [0.327, 0.673].enumerated() {
            let origine = fond.coordinate(withNormalizedOffset: .zero)
            let point = origine.withOffset(CGVector(dx: fond.frame.width * position, dy: 30))
            point.press(forDuration: 1.15)
            sleep(1)
            photo("appui-\(i)")
            sleep(6)
        }
    }
}
