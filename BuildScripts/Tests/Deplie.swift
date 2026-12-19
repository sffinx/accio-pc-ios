import XCTest

final class Deplie: XCTestCase {
    func photo(_ titre: String) {
        let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        photo.name = titre
        photo.lifetime = .keepAlways
        add(photo)
    }

    func testRappel() {
        let fond = XCUIApplication()
        let systeme = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for (nom, autoriser) in [("session", true), ("seconde", false)] {
            let session = XCUIApplication(bundleIdentifier: "test.accio." + nom)
            session.launch()
            let invite = systeme.alerts.firstMatch
            guard invite.waitForExistence(timeout: 30) else {
                photo("invite-absente")
                XCTFail("Invitation absente")
                return
            }
            photo("autorisation-" + nom)
            let libelles = autoriser ? ["Allow", "Autoriser"] : ["Don’t Allow", "Don't Allow", "Ne pas autoriser", "Refuser"]
            let bouton = invite.buttons.matching(NSPredicate(format: "label IN %@", libelles)).firstMatch
            XCTAssertTrue(bouton.waitForExistence(timeout: 8), invite.debugDescription)
            bouton.tap()
            sleep(6)
            fond.launch()
            sleep(13)
            photo("rappel-" + nom)
            sleep(7)
            if autoriser {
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
            session.activate()
            sleep(8)
        }
    }
}
