import ActivityKit
import Foundation

// Échéance ou interruption confirmée. Aucune identité ni détail technique.
struct SessionAccio: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let deconnexion: Date?
        let interrompue: Bool?

        init(deconnexion: Date?, interrompue: Bool? = nil) {
            self.deconnexion = deconnexion
            self.interrompue = interrompue
        }
    }

    static func contenu(deconnexion: Date?) -> ActivityContent<ContentState> {
        ActivityContent(state: ContentState(deconnexion: deconnexion), staleDate: deconnexion)
    }
}

enum AffichageSession: Equatable {
    case ouverte
    case incertain
    case erreur

    init(etat: SessionAccio.ContentState, perime: Bool, maintenant: Date = Date()) {
        let echue = etat.deconnexion.map { $0 <= maintenant } ?? false
        if etat.interrompue == true {
            self = .erreur
        } else {
            self = perime || echue ? .incertain : .ouverte
        }
    }

    var titre: String {
        switch self {
        case .ouverte: return "Session ouverte"
        case .incertain: return "Délai écoulé"
        case .erreur: return "Session interrompue"
        }
    }

    var statut: String {
        switch self {
        case .ouverte: return "Connecté"
        case .incertain: return "À vérifier"
        case .erreur: return "Erreur"
        }
    }

    var action: String {
        switch self {
        case .ouverte: return "Reprendre la session"
        case .incertain: return "Ouvrir Accio PC"
        case .erreur: return "Voir le problème"
        }
    }

    var descriptionCourte: String {
        switch self {
        case .ouverte: return "Accio PC, session ouverte"
        case .incertain: return "Accio PC, état à vérifier"
        case .erreur: return "Accio PC, session interrompue"
        }
    }
}
