import ActivityKit
import Foundation
import OSLog
import UIKit

// Un cycle par écran de session. Une interruption (Face ID, centre de contrôle)
// n’est pas une mise en arrière-plan. Un balayage de l’activité reste définitif.
struct CycleActivite {
    enum Action: Equatable {
        case debut
        case actualiser(Date?)
        case fin
    }

    private enum Phase { case attente, visible, absente, terminee }
    private var phase = Phase.attente

    mutating func premierPlan() -> Action? {
        switch phase {
        case .attente:
            phase = .visible
            return .debut
        case .absente:
            phase = .visible
            return .actualiser(nil)
        case .visible, .terminee:
            return nil
        }
    }

    mutating func arrierePlan(_ fin: Date) -> Action? {
        guard phase == .visible else { return nil }
        phase = .absente
        return .actualiser(fin)
    }

    mutating func terminer() -> Action? {
        defer { phase = .terminee }
        return phase == .visible || phase == .absente ? .fin : nil
    }
}

// Les opérations ActivityKit sont ordonnées, y compris entre deux sessions.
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
    private let session = SessionAccio(ouverture: Date())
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
        guard incluse else { return }
        ordonner {
            for ancienne in Activity<SessionAccio>.activities {
                await ancienne.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    @MainActor @objc func premierPlan() {
        guard UIApplication.shared.applicationState == .active else { return }
        appliquer(cycle.premierPlan())
    }

    @MainActor @objc(arrierePlanJusqua:) func arrierePlan(jusqua date: Date) {
        appliquer(cycle.arrierePlan(date))
    }

    @MainActor @objc func terminer() {
        appliquer(cycle.terminer())
    }

    @MainActor private func appliquer(_ action: CycleActivite.Action?) {
        guard let action, Self.incluse else { return }
        Self.ordonner { [self] in
            switch action {
            case .debut:
                guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
                do {
                    activite = try Activity.request(attributes: session,
                        content: SessionAccio.contenu(deconnexion: nil), pushType: nil)
                } catch {
                    Self.journal.notice("Activité en direct indisponible (code \((error as NSError).code)).")
                }
            case .actualiser(let fin):
                guard let activite, activite.activityState == .active || activite.activityState == .stale else { return }
                await activite.update(SessionAccio.contenu(deconnexion: fin))
            case .fin:
                await activite?.end(nil, dismissalPolicy: .immediate)
                activite = nil
            }
        }
    }
}
