import ActivityKit
import Foundation

// Seule l’échéance permet de ne plus annoncer une session ouverte si l’app
// a été suspendue. La durée de la session n’est pas transmise au widget.
struct SessionAccio: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let deconnexion: Date?
    }

    static func contenu(deconnexion: Date?) -> ActivityContent<ContentState> {
        ActivityContent(state: ContentState(deconnexion: deconnexion), staleDate: deconnexion)
    }
}

enum AffichageSession: Equatable {
    case ouverte
    case incertain

    init(etat: SessionAccio.ContentState, perime: Bool, maintenant: Date = Date()) {
        let echue = etat.deconnexion.map { $0 <= maintenant } ?? false
        self = perime || echue ? .incertain : .ouverte
    }

    var titre: String {
        switch self {
        case .ouverte: return "Session ouverte"
        case .incertain: return "État à vérifier"
        }
    }

    var symbole: String {
        switch self {
        case .ouverte: return "display"
        case .incertain: return "questionmark.circle"
        }
    }

    var descriptionCourte: String {
        switch self {
        case .ouverte: return "Accio PC, session ouverte"
        case .incertain: return "Accio PC, état à vérifier"
        }
    }
}
