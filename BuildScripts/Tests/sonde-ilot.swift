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

    private func constater(_ fichier: String, fin: Date? = nil, attente: (Activity<SessionAccio>) -> Bool) async {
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
                if nombre == (vide ? 0 : 1), await verifierRappel(fin) {
                    try? Data("ok".utf8).write(to: adresse, options: .atomic)
                    return
                }
            }
        }
        let centre = UNUserNotificationCenter.current()
        let droits = await centre.notificationSettings()
        let rappels = await centre.pendingNotificationRequests()
        let etat = "Activités \(Activity<SessionAccio>.activities.count), autorisation \(droits.authorizationStatus.rawValue), rappels \(rappels.count)"
        try? Data(etat.utf8).write(to: adresse, options: .atomic)
    }

    private func verifierRappel(_ fin: Date?) async -> Bool {
        let rappels = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let fin else { return rappels.isEmpty }
        guard rappels.count == 1, let rappel = rappels.first,
              rappel.identifier == RappelSession.identifiant,
              let alarme = rappel.trigger as? UNTimeIntervalNotificationTrigger else { return false }
        // Le déclencheur conserve la durée d’origine, même si le contrôle arrive plus tard.
        return !alarme.repeats && alarme.timeInterval <= 1500 &&
               alarme.timeInterval >= fin.timeIntervalSinceNow - 301
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Task { @MainActor in
            // Autorisation silencieuse réservée au banc de simulateur.
            if !retour {
                do {
                    _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.provisional, .alert])
                } catch {
                    fatalError("Autorisation de test indisponible \(error)")
                }
            }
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
            await constater("absence", fin: date) {
                guard let fin = $0.content.state.deconnexion, let limite = $0.content.staleDate else { return false }
                return abs(fin.timeIntervalSince(date)) < 0.1 && abs(limite.timeIntervalSince(date)) < 0.1
            }
            if !avecExtension {
                session.terminer()
                await constater("fin") { _ in false }
            }
        }
    }
}
