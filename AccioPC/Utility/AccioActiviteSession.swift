import ActivityKit
import Foundation
import OSLog
import UIKit
import UserNotifications

// Indépendant de l’extension et de l’autorisation des activités en direct.
enum RappelSession {
    static let identifiant = "accio.session.rappel"
    private static let journal = Logger(subsystem: "AccioPC", category: "Rappel")

    static func demande(fin: Date, maintenant: Date) -> UNNotificationRequest? {
        let attente = fin.timeIntervalSince(maintenant) - 5 * 60
        guard attente > 0 else { return nil }
        let contenu = UNMutableNotificationContent()
        contenu.title = "Déconnexion à " + fin.formatted(date: .omitted, time: .shortened)
        contenu.body = "Rouvrez Accio PC pour garder la session ouverte."
        contenu.sound = .default
        let declencheur = UNTimeIntervalNotificationTrigger(timeInterval: attente, repeats: false)
        return UNNotificationRequest(identifier: identifiant, content: contenu, trigger: declencheur)
    }

    @MainActor static func proposer(siVisible: () -> Bool) async {
        let centre = UNUserNotificationCenter.current()
        let reglages = await centre.notificationSettings()
        guard reglages.authorizationStatus == .notDetermined,
              UIApplication.shared.applicationState == .active, siVisible() else { return }
        do {
            _ = try await centre.requestAuthorization(options: [.alert, .sound])
        } catch {
            journal.notice("Autorisation des rappels indisponible (code \((error as NSError).code)).")
        }
    }

    static func programmer(fin: Date) async {
        let centre = UNUserNotificationCenter.current()
        let reglages = await centre.notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(reglages.authorizationStatus),
              let rappel = demande(fin: fin, maintenant: Date()) else { return }
        do {
            try await centre.add(rappel)
        } catch {
            journal.notice("Rappel de déconnexion indisponible (code \((error as NSError).code)).")
        }
    }

    static func effacer() {
        let centre = UNUserNotificationCenter.current()
        centre.removePendingNotificationRequests(withIdentifiers: [identifiant])
        centre.removeDeliveredNotifications(withIdentifiers: [identifiant])
    }
}

// Un cycle par écran de session. Une interruption (Face ID, centre de contrôle)
// n’est pas une mise en arrière-plan. Un balayage de l’activité reste définitif.
struct CycleActivite {
    enum Action: Equatable {
        case debut
        case actualiser(Date?)
        case erreur
        case fin
    }

    private enum Phase { case attente, visible, absente, erreur, terminee }
    private var phase = Phase.attente
    var visible: Bool { phase == .visible }

    mutating func premierPlan() -> Action? {
        switch phase {
        case .attente:
            phase = .visible
            return .debut
        case .absente:
            phase = .visible
            return .actualiser(nil)
        case .visible, .erreur, .terminee:
            return nil
        }
    }

    mutating func arrierePlan(_ fin: Date) -> Action? {
        guard phase == .visible else { return nil }
        phase = .absente
        return .actualiser(fin)
    }

    mutating func signalerErreur() -> Action? {
        guard phase == .visible else { return nil }
        phase = .erreur
        return .erreur
    }

    mutating func terminer() -> Action? {
        defer { phase = .terminee }
        return phase == .visible || phase == .absente || phase == .erreur ? .fin : nil
    }
}

// Ordonner les rappels et ActivityKit, y compris entre deux sessions.
// Aucune attente sur le fil d’interface, aucune opération sur la file vidéo.
@objc final class AccioActiviteSession: NSObject {
    private static let journal = Logger(subsystem: "AccioPC", category: "Activite")
    private static let incluse = Bundle.main.builtInPlugInsURL.map {
        FileManager.default.fileExists(atPath: $0.appendingPathComponent("ActiviteAccio.appex").path)
    } ?? false

    @MainActor private static var derniere: Task<Void, Never>?
    #if targetEnvironment(simulator)
    @MainActor static func attendreOperationsDeTest() async {
        await derniere?.value
    }
    #endif
    @MainActor private var cycle = CycleActivite()
    // Accès uniquement dans la suite d’opérations ci-dessous.
    private var activite: Activity<SessionAccio>?

    @MainActor private static func ordonner(_ operation: @escaping @Sendable () async -> Void) {
        let precedente = derniere
        derniere = Task.detached(priority: .utility) {
            await precedente?.value
            await operation()
        }
    }

    @MainActor @objc static func nettoyerAuLancement() {
        ordonner {
            RappelSession.effacer()
            guard incluse else { return }
            for ancienne in Activity<SessionAccio>.activities {
                await ancienne.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    @MainActor @objc func premierPlan() {
        guard UIApplication.shared.applicationState == .active else { return }
        let action = cycle.premierPlan()
        appliquer(action)
        if action == .debut {
            // Une éventuelle réponse de l’utilisateur ne bloque ni l’activité ni sa fin.
            Task { [weak self] in
                await RappelSession.proposer { self?.cycle.visible == true }
            }
        }
    }

    @MainActor @objc(arrierePlanJusqua:) func arrierePlan(jusqua date: Date) {
        appliquer(cycle.arrierePlan(date))
    }

    @MainActor @objc func terminer() {
        appliquer(cycle.terminer())
    }

    @MainActor @objc func signalerErreur() {
        appliquer(cycle.signalerErreur())
    }

    @MainActor private func appliquer(_ action: CycleActivite.Action?) {
        guard let action else { return }
        Self.ordonner { [self] in
            switch action {
            case .debut:
                guard Self.incluse, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
                do {
                    activite = try Activity.request(attributes: SessionAccio(),
                        content: SessionAccio.contenu(deconnexion: nil), pushType: nil)
                } catch {
                    Self.journal.notice("Activité en direct indisponible (code \((error as NSError).code)).")
                }
            case .actualiser(let fin):
                if let fin {
                    await RappelSession.programmer(fin: fin)
                } else {
                    RappelSession.effacer()
                }
                guard let activite, activite.activityState == .active || activite.activityState == .stale else { return }
                await activite.update(SessionAccio.contenu(deconnexion: fin))
            case .erreur:
                RappelSession.effacer()
                let etat = SessionAccio.ContentState(deconnexion: nil, interrompue: true)
                await activite?.update(ActivityContent(state: etat, staleDate: nil))
            case .fin:
                RappelSession.effacer()
                await activite?.end(nil, dismissalPolicy: .immediate)
                activite = nil
            }
        }
    }
}
