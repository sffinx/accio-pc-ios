import XCTest

final class Deplie: XCTestCase {
    func photo(_ titre: String) {
        let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        photo.name = titre
        photo.lifetime = .keepAlways
        add(photo)
    }

    func testPresentation() {
        let session = XCUIApplication(bundleIdentifier: "test.accio.session")
        let fond = XCUIApplication()
        let seconde = XCUIApplication(bundleIdentifier: "test.accio.seconde")
        session.launch()
        sleep(12)
        fond.launch()
        sleep(15)
        photo("compact")
        for (i, position) in [0.327, 0.673].enumerated() {
            let origine = fond.coordinate(withNormalizedOffset: .zero)
            let point = origine.withOffset(CGVector(dx: fond.frame.width * position, dy: 30))
            point.press(forDuration: 1.15)
            sleep(1)
            photo("appui-\(i)")
            sleep(6)
        }
        let debut = fond.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.005))
        let fin = fond.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.92))
        debut.press(forDuration: 0.15, thenDragTo: fin)
        sleep(4)
        photo("notifications")
        XCUIDevice.shared.press(.home)
        sleep(2)
        seconde.launch()
        sleep(10)
        fond.activate()
        sleep(12)
        photo("deux")
        seconde.activate()
        sleep(5)
        fond.activate()
        sleep(9)
        let origine = fond.coordinate(withNormalizedOffset: .zero)
        origine.withOffset(CGVector(dx: fond.frame.width * 0.327, dy: 30)).press(forDuration: 1.15)
        sleep(1)
        photo("avant-retour")
        let systeme = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let point = systeme.coordinate(withNormalizedOffset: .zero)
        point.withOffset(CGVector(dx: fond.frame.width - 53, dy: 86)).tap()
        sleep(4)
        photo("retour")
        XCTAssertTrue(session.wait(for: .runningForeground, timeout: 10))
    }
}
