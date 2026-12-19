import ActivityKit
import Foundation

// Seules ces deux dates peuvent quitter l’app pour l’écran verrouillé.
struct SessionAccio: ActivityAttributes {
    let ouverture: Date

    struct ContentState: Codable, Hashable {
        let deconnexion: Date?
    }

    static func contenu(deconnexion: Date?) -> ActivityContent<ContentState> {
        ActivityContent(state: ContentState(deconnexion: deconnexion), staleDate: deconnexion)
    }
}

enum AffichageSession: Equatable {
    case duree(Date)
    case enArrierePlan(Date)
    case incertain

    init(session: SessionAccio, etat: SessionAccio.ContentState, perime: Bool, maintenant: Date = Date()) {
        if perime {
            self = .incertain
        } else if let fin = etat.deconnexion {
            self = fin > maintenant ? .enArrierePlan(fin) : .incertain
        } else {
            self = .duree(session.ouverture)
        }
    }

    var titre: String {
        switch self {
        case .duree: return "Durée de session"
        case .enArrierePlan: return "Déconnexion dans"
        case .incertain: return "État à vérifier"
        }
    }

    var symbole: String {
        switch self {
        // iOS peut exposer le dernier rendu avant de recevoir l’échéance.
        // L’horloge est donc déjà en place, sans amorcer le décompte.
        case .duree, .enArrierePlan: return "clock"
        case .incertain: return "questionmark.circle"
        }
    }

    var descriptionCourte: String {
        switch self {
        case .duree: return "Accio PC, durée de session"
        case .enArrierePlan: return "Accio PC, déconnexion programmée"
        case .incertain: return "Accio PC, état à vérifier"
        }
    }
}
