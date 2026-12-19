// Application de simulateur indépendante. Aucune session ni donnée réelle.
import ActivityKit
import UIKit
import UserNotifications

@main @MainActor
final class Sonde: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let session = AccioActiviteSession()
    private var retour = false
    private var avecExtension: Bool { Bundle.main.bundleIdentifier != "test.accio.sans" }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let fenetre = UIWindow(frame: UIScreen.main.bounds)
        let controleur = UIViewController()
        controleur.view.backgroundColor = UIColor(red: 0.06, green: 0.08, blue: 0.07, alpha: 1)
        fenetre.rootViewController = controleur
        fenetre.makeKeyAndVisible()
        window = fenetre
        AccioActiviteSession.nettoyerAuLancement()
        return true
    }

    private var debut = false
    private var autoriser: Bool { Bundle.main.bundleIdentifier == "test.accio.session" }

    private func noter(_ texte: String) {
        try? Data(texte.utf8).write(to: URL.documentsDirectory.appendingPathComponent("controle"), options: .atomic)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        if !debut {
            debut = true
            session.premierPlan()
        } else if retour {
            retour = false
            Task { @MainActor in
                let centre = UNUserNotificationCenter.current()
                let droits = await centre.notificationSettings()
                let recus = await centre.deliveredNotifications()
                let demandes = await centre.pendingNotificationRequests()
                let attendu = autoriser ? UNAuthorizationStatus.authorized : .denied
                guard droits.authorizationStatus == attendu, demandes.isEmpty,
                      recus.count == (autoriser ? 1 : 0),
                      recus.allSatisfy({ $0.request.identifier == RappelSession.identifiant }) else {
                    noter("Droits \(droits.authorizationStatus.rawValue), reçus \(recus.count), en attente \(demandes.count)")
                    return
                }
                session.premierPlan()
                await AccioActiviteSession.attendreOperationsDeTest()
                for _ in 0..<50 {
                    let restants = await centre.deliveredNotifications()
                    let enAttente = await centre.pendingNotificationRequests()
                    if restants.isEmpty && enAttente.isEmpty {
                        noter("ok")
                        session.terminer()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                noter("Rappel encore visible")
            }
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        retour = true
        let tache = application.beginBackgroundTask(expirationHandler: nil)
        // À 5 min 12 s de la fin fictive, déclenchement dans 12 s.
        session.arrierePlan(jusqua: Date().addingTimeInterval(312))
        Task { @MainActor in
            await AccioActiviteSession.attendreOperationsDeTest()
            if tache != .invalid { application.endBackgroundTask(tache) }
        }
    }
}
