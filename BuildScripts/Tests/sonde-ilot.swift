// Application de simulateur indépendante. Aucune session ni donnée réelle.
import ActivityKit
import UIKit

private final class EcranRotation: UIViewController {
    var cible: UIInterfaceOrientationMask = .allButUpsideDown
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { cible }
}

@main @MainActor
final class Sonde: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let session = AccioActiviteSession()
    private var rotationDemandee = false
    private var retour = false
    private var avecExtension: Bool { Bundle.main.bundleIdentifier != "test.accio.sans" }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let fenetre = UIWindow(frame: UIScreen.main.bounds)
        let controleur = EcranRotation()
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

    private func tourner(_ cible: UIInterfaceOrientationMask, nom: String) async {
        let resultat = URL.documentsDirectory.appendingPathComponent(nom)
        guard let scene = window?.windowScene, let ecran = window?.rootViewController as? EcranRotation else {
            try? Data("Scène absente".utf8).write(to: resultat, options: .atomic)
            return
        }
        ecran.cible = cible
        ecran.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: cible)) { erreur in
            // Le système peut encore signaler une erreur après avoir redimensionné la fenêtre.
            try? Data(erreur.localizedDescription.utf8).write(to: resultat.appendingPathExtension("erreur"), options: .atomic)
        }
        var derniere = CGSize.zero
        for _ in 0..<120 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let taille = scene.coordinateSpace.bounds.size
            defer { derniere = taille }
            if taille == derniere, ecran.transitionCoordinator == nil,
               (cible == .portrait ? taille.height > taille.width : taille.width > taille.height) {
                let dimensions = "\(taille.width) × \(taille.height) pt"
                try? Data(dimensions.utf8).write(to: resultat.appendingPathExtension("taille"), options: .atomic)
                try? Data("ok".utf8).write(to: resultat, options: .atomic)
                return
            }
        }
        try? Data("Rotation inachevée".utf8).write(to: resultat, options: .atomic)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Task { @MainActor in
            session.premierPlan()
            session.premierPlan()
            await constater(retour ? "retour" : "debut") {
                $0.activityState == .active && $0.content.state.deconnexion == nil && $0.content.staleDate == nil
            }
            if !avecExtension && !retour {
                guard !rotationDemandee else { return }
                rotationDemandee = true
                await tourner(.landscapeRight, nom: "paysage")
                await tournerApresCapture()
            } else if retour {
                session.terminer()
                await constater("fin") { _ in false }
            }
        }
    }

    private func tournerApresCapture() async {
        let signal = URL.documentsDirectory.appendingPathComponent("redresser")
        for _ in 0..<360 {
            if FileManager.default.fileExists(atPath: signal.path) {
                await tourner(.portrait, nom: "portrait")
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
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
