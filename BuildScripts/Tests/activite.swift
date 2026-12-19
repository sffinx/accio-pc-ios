import ActivityKit
import SwiftUI
import UIKit
import UserNotifications

@main
struct EssaiActivite {
    static func verifierCycle(_ date: Date) throws {
        var sansImage = CycleActivite()
        precondition(sansImage.arrierePlan(date) == nil)
        precondition(sansImage.terminer() == nil)
        precondition(sansImage.premierPlan() == nil)
        var cycle = CycleActivite()
        precondition(cycle.premierPlan() == .debut)
        precondition(cycle.premierPlan() == nil) // Face ID
        for _ in 0..<20 {
            precondition(cycle.arrierePlan(date) == .actualiser(date))
            precondition(cycle.premierPlan() == .actualiser(nil))
        }
        precondition(cycle.terminer() == .fin)
        precondition(cycle.terminer() == nil)
        precondition(cycle.arrierePlan(date) == nil)
        precondition(cycle.premierPlan() == nil)
        var retour = CycleActivite()
        precondition(retour.premierPlan() == .debut)
        precondition(retour.arrierePlan(date) == .actualiser(date))
        precondition(retour.terminer() == .fin)
        precondition(retour.premierPlan() == nil)

        var erreur = CycleActivite()
        precondition(erreur.signalerErreur() == nil)
        precondition(erreur.premierPlan() == .debut)
        precondition(erreur.signalerErreur() == .erreur)
        precondition(erreur.signalerErreur() == nil)
        precondition(erreur.arrierePlan(date) == nil)
        precondition(erreur.premierPlan() == nil)
        precondition(erreur.terminer() == .fin)
        precondition(erreur.signalerErreur() == nil)

        let session = SessionAccio()
        let fin = date.addingTimeInterval(1800)
        let absence = SessionAccio.contenu(deconnexion: fin)
        let active = SessionAccio.contenu(deconnexion: nil)
        precondition(absence.staleDate == fin && active.staleDate == nil)
        func vue(_ contenu: ActivityContent<SessionAccio.ContentState>, _ perime: Bool, _ maintenant: Date) -> AffichageSession {
            AffichageSession(etat: contenu.state, perime: perime, maintenant: maintenant)
        }
        precondition(vue(active, false, date) == .ouverte)
        precondition(vue(active, false, date.addingTimeInterval(448)) == .ouverte)
        precondition(vue(absence, false, date) == .ouverte)
        precondition(vue(absence, false, fin.addingTimeInterval(-1)) == .ouverte)
        precondition(AffichageSession.ouverte.statut == "Connecté" && AffichageSession.ouverte.titre == "Session ouverte")
        precondition(vue(absence, false, fin) == .incertain)
        precondition(vue(absence, true, date) == .incertain)
        precondition(vue(active, true, date) == .incertain)
        let encodeur = JSONEncoder()
        let donnees = try encodeur.encode(session)
        let etat = try encodeur.encode(absence.state)
        precondition(donnees.count + etat.count < 4096)
        let attributs = try JSONSerialization.jsonObject(with: donnees) as? [String: Any]
        let champs = try JSONSerialization.jsonObject(with: etat) as? [String: Any]
        precondition(attributs?.isEmpty == true)
        precondition(champs?.count == 1 && champs?["deconnexion"] is NSNumber)

        for retard in [0.0, 0.6, 125.0, 1499.0] {
            let instant = date.addingTimeInterval(retard)
            guard let rappel = RappelSession.demande(fin: fin, maintenant: instant),
                  let alarme = rappel.trigger as? UNTimeIntervalNotificationTrigger else {
                fatalError("Rappel manquant")
            }
            precondition(!alarme.repeats && rappel.identifier == RappelSession.identifiant)
            precondition(abs(alarme.timeInterval + retard - 1500) < 0.001)
            precondition(rappel.content.userInfo.isEmpty && !rappel.content.title.isEmpty)
        }
        for retard in [1500.0, 1740.0, 1800.0] {
            precondition(RappelSession.demande(fin: fin, maintenant: date.addingTimeInterval(retard)) == nil)
        }
        print("Rappel unique à cinq minutes de la fermeture, sans envoi tardif.")
    }

    @MainActor static func planche(_ etat: AffichageSession, taille: DynamicTypeSize) -> some View {
        VStack(spacing: 10) {
            VStack(spacing: 4) {
                HStack { MarqueIlot(); Spacer(); StatutSession(etat: etat) }
                BasIlotSession(etat: etat)
            }.padding(16).frame(width: 300).background(.black, in: RoundedRectangle(cornerRadius: 28))
            CarteSession(etat: etat).frame(width: 288)
                .background(CouleurSession.atre, in: RoundedRectangle(cornerRadius: 22))
        }
        .environment(\.dynamicTypeSize, taille)
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        let largeur = image.width, hauteur = image.height
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let contexte = CGContext(data: nil, width: largeur, height: hauteur, bitsPerComponent: 8,
                                       bytesPerRow: largeur * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format),
              let donnees = contexte.data else { fatalError("Pixels indisponibles") }
        contexte.draw(image, in: CGRect(x: 0, y: 0, width: largeur, height: hauteur))
        return Array(UnsafeBufferPointer(start: donnees.assumingMemoryBound(to: UInt8.self), count: largeur * hauteur * 4))
    }

    @MainActor static func verifierCentrage(_ echelle: CGFloat) {
        let rendu = ImageRenderer(content: FlammeSession().frame(width: 28, height: 28))
        rendu.scale = echelle
        guard let image = rendu.cgImage else { fatalError("Rendu de flamme indisponible") }
        let largeur = image.width, hauteur = image.height
        let rgba = pixels(image)
        var gauche = largeur, droite = -1, haut = hauteur, bas = -1
        for y in 0..<hauteur {
            for x in 0..<largeur where rgba[(y * largeur + x) * 4 + 3] >= 128 {
                gauche = min(x, gauche)
                droite = max(x, droite)
                haut = min(y, haut)
                bas = max(y, bas)
            }
        }
        precondition(gauche < droite && haut < bas)
        // Au plus un demi-pixel d’écart entre le centre peint et le centre du cadre.
        precondition(abs(gauche + droite + 1 - largeur) <= 1 && abs(haut + bas + 1 - hauteur) <= 1,
                     "Flamme décentrée à l’échelle \(echelle)")
        print("Flamme \(echelle)×, bornes \(gauche)...\(droite) et \(haut)...\(bas) dans \(largeur) × \(hauteur) pixels.")
    }

    @MainActor static func verifierVoyant(_ etat: AffichageSession, echelle: CGFloat) {
        let rendu = ImageRenderer(content: VoyantSession(etat: etat))
        rendu.scale = echelle
        guard let image = rendu.cgImage else { fatalError("Voyant absent") }
        let donnees = pixels(image)
        let i = (image.width * (image.height / 2) + image.width / 2) * 4
        let r = donnees[i], v = donnees[i+1], b = donnees[i+2]
        switch etat {
        case .ouverte: precondition(v > r && v > b)
        case .incertain: precondition(r > v && v > 100 && v > b)
        case .erreur: precondition(r > v && v < 100 && r > b)
        }
    }

    @MainActor static func verifierStabilite(_ etats: [AffichageSession], largeur: CGFloat,
                                             taille: DynamicTypeSize, echelle: CGFloat) {
        func dessin(_ etat: AffichageSession) -> [UInt8] {
            let contenu = VStack {
                VoyantSession(etat: etat)
                HStack { MarqueIlot(); Spacer(); StatutSession(etat: etat) }
                BasIlotSession(etat: etat)
                CarteSession(etat: etat)
            }.environment(\.dynamicTypeSize, taille).frame(width: largeur)
            let rendu = ImageRenderer(content: contenu)
            rendu.scale = echelle
            guard let image = rendu.cgImage else { fatalError("Détails indisponibles") }
            let rgba = pixels(image)
            var encre = false
            for y in 0..<image.height {
                for x in 0..<image.width where rgba[(y * image.width + x) * 4 + 3] >= 128 {
                    precondition(x >= Int(5 * echelle) && x < image.width - Int(5 * echelle), "Marge latérale perdue")
                    encre = true
                }
            }
            precondition(encre)
            return rgba
        }
        precondition(dessin(etats[0]) == dessin(etats[1]), "Transition parasite au passage en arrière-plan")
    }

    @MainActor static func main() throws {
        verifierCentrage(2)
        verifierCentrage(3)
        let maintenant = Date()
        try verifierCycle(maintenant)
        let cible = URL(fileURLWithPath: CommandLine.arguments[1])
        let phases = [nil, maintenant.addingTimeInterval(1800), maintenant].map {
            AffichageSession(etat: .init(deconnexion: $0), perime: false, maintenant: maintenant)
        }
        let erreur = AffichageSession(etat: .init(deconnexion: nil, interrompue: true), perime: false)
        precondition(phases == [.ouverte, .ouverte, .incertain] && erreur == .erreur)
        let etats = [phases[0], phases[2], erreur]
        precondition(etats[0].action == "Reprendre la session" && etats[1].statut == "À vérifier")
        var maximum: CGFloat = 0
        var horsLimites = 0
        for (index, etat) in etats.enumerated() {
            for echelle: CGFloat in [2, 3] { verifierVoyant(etat, echelle: echelle) }
            for taille: DynamicTypeSize in [.small, .large, .xxxLarge, .accessibility5] {
                if index == 0 {
                    for largeur: CGFloat in [228, 268, 300, 344, 370] {
                        for echelle: CGFloat in [2, 3] {
                            verifierStabilite(phases, largeur: largeur, taille: taille, echelle: echelle)
                        }
                    }
                }
                for largeur: CGFloat in [268, 288, 320, 361, 398, 430, 512, 720] {
                    let carte = CarteSession(etat: etat).environment(\.dynamicTypeSize, taille)
                    let mesure = ImageRenderer(content: carte.frame(width: largeur))
                    guard let image = mesure.uiImage else { fatalError("Rendu de la carte indisponible") }
                    maximum = max(maximum, image.size.height)
                    if image.size.height > 160 || image.size.height < 112 {
                        horsLimites += 1
                        let detail = "Carte \(index), \(taille), \(largeur) pt, hauteur \(image.size.height) pt\n"
                        FileHandle.standardError.write(Data(detail.utf8))
                        try image.pngData()?.write(to: cible.appendingPathComponent("hors-limites-\(horsLimites).png"))
                    }
                }
            }
            let vues = HStack(alignment: .top, spacing: 16) {
                planche(etat, taille: .large)
                planche(etat, taille: .accessibility5)
            }.padding(12).background(Color(white: 0.25))
            let rendu = ImageRenderer(content: vues)
            rendu.scale = index == 1 ? 3 : 2
            guard let png = rendu.uiImage?.pngData() else { fatalError("Planche indisponible") }
            try png.write(to: cible.appendingPathComponent("activite-\(index).png"))
        }
        precondition(horsLimites == 0, "\(horsLimites) cartes hors limites")
        print("40 comparaisons identiques au pixel près entre premier plan et arrière-plan.")
        print("Voyants vert, orange et rouge contrôlés à 2× et 3×.")
        print("Cycle, confidentialité, 96 cartes et 3 planches de l’activité vérifiés. Hauteur maximale \(maximum) pt.")
    }
}
