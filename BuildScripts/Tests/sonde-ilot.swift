// Application de simulateur indépendante. Aucune session ni donnée réelle.
import ActivityKit
import UIKit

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

    private func constater(_ fichier: String, attente: (Activity<SessionAccio>) -> Bool) async {
        let adresse = URL.documentsDirectory.appendingPathComponent(fichier)
        // Le tout premier lancement du processus WidgetKit peut prendre plusieurs
        // secondes sur un simulateur neuf. Observer après la réponse d’ActivityKit.
        await AccioActiviteSession.attendreOperationsDeTest()
        for _ in 0..<80 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let liste = Activity<SessionAccio>.activities
            let vide = !avecExtension || fichier == "fin"
            if vide ? liste.isEmpty : (liste.count == 1 && liste.allSatisfy(attente)) {
                let nombre = Activity<SessionAccio>.activities.count
                if nombre == (vide ? 0 : 1) {
                    try? Data("ok".utf8).write(to: adresse, options: .atomic)
                    return
                }
            }
        }
        let etat = "Autorisation \(ActivityAuthorizationInfo().areActivitiesEnabled), activités \(Activity<SessionAccio>.activities.count)"
        try? Data(etat.utf8).write(to: adresse, options: .atomic)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Task { @MainActor in
            session.premierPlan()
            session.premierPlan()
            await constater(retour ? "retour" : "debut") {
                $0.activityState == .active && $0.content.state.deconnexion == nil && $0.content.staleDate == nil
            }
            if retour {
                session.terminer()
                await constater("fin") { _ in false }
            }
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        retour = true
        let tache = application.beginBackgroundTask(expirationHandler: nil)
        let date = Date().addingTimeInterval(1800)
        session.arrierePlan(jusqua: date)
        Task { @MainActor in
            defer { if tache != .invalid { application.endBackgroundTask(tache) } }
            await constater("absence") {
                guard let fin = $0.content.state.deconnexion, let limite = $0.content.staleDate else { return false }
                return abs(fin.timeIntervalSince(date)) < 0.1 && abs(limite.timeIntervalSince(date)) < 0.1
            }
        }
    }
}
