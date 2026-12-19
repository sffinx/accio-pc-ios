import ActivityKit
import SwiftUI
import UIKit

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

        let session = SessionAccio(ouverture: date)
        let fin = date.addingTimeInterval(1800)
        let absence = SessionAccio.contenu(deconnexion: fin)
        let active = SessionAccio.contenu(deconnexion: nil)
        precondition(absence.staleDate == fin && active.staleDate == nil)
        func vue(_ contenu: ActivityContent<SessionAccio.ContentState>, _ perime: Bool, _ maintenant: Date) -> AffichageSession {
            AffichageSession(session: session, etat: contenu.state, perime: perime, maintenant: maintenant)
        }
        precondition(vue(active, false, date) == .duree(date))
        precondition(vue(absence, false, date) == .enArrierePlan(fin))
        precondition(vue(absence, false, fin) == .incertain)
        precondition(vue(absence, true, date) == .incertain)
        precondition(vue(active, true, date) == .incertain)
        let encodeur = JSONEncoder()
        let donnees = try encodeur.encode(session)
        let etat = try encodeur.encode(absence.state)
        precondition(donnees.count + etat.count < 4096)
        for (objet, cle) in [(donnees, "ouverture"), (etat, "deconnexion")] {
            let champs = try JSONSerialization.jsonObject(with: objet) as? [String: Any]
            precondition(champs?.count == 1 && champs?[cle] is NSNumber)
        }
    }

    @MainActor static func planche(_ etat: AffichageSession, taille: DynamicTypeSize) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 20) {
                HStack(spacing: 6) {
                    FlammeSession()
                    Color.clear.frame(width: 92, height: 24)
                    SymboleSession(etat: etat)
                }.padding(6).background(.black, in: Capsule())
                FlammeSession().frame(width: 34, height: 34).background(.black, in: Circle())
            }
            VStack(spacing: 4) {
                HStack { FlammeSession(); Spacer(); SymboleSession(etat: etat) }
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

    @MainActor static func verifierHorloge(_ echelle: CGFloat) {
        let maintenant = Date()
        let premierPlan = AffichageSession.duree(maintenant)
        let absence = AffichageSession.enArrierePlan(maintenant.addingTimeInterval(1800))
        precondition(premierPlan.symbole == "clock" && absence.symbole == "clock")
        precondition(AffichageSession.incertain.symbole != absence.symbole)
        precondition(premierPlan.titre == "Durée de session" && absence.titre == "Déconnexion dans")
        let avant = ImageRenderer(content: SymboleSession(etat: premierPlan))
        let apres = ImageRenderer(content: SymboleSession(etat: absence))
        avant.scale = echelle
        apres.scale = echelle
        guard let a = avant.cgImage, let b = apres.cgImage else { fatalError("Horloge absente") }
        let dessin = pixels(a)
        precondition(a.width == b.width && a.height == b.height)
        precondition(dessin.contains(where: { $0 != 0 }) && dessin == pixels(b), "Le pictogramme change à la sortie")
        print("Horloge identique pixel par pixel à \(echelle)× avant et après le passage en arrière-plan.")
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

    // Mesurer le bas de l’encre des deux textes sur l’unique ligne.
    // L’arrondi des glyphes peut dépasser légèrement la ligne de base.
    @MainActor static func ecart(_ etat: AffichageSession, largeur: CGFloat,
                                 taille: DynamicTypeSize, echelle: CGFloat) -> CGFloat {
        let vue = BasIlotSession(etat: etat).environment(\.dynamicTypeSize, taille).frame(width: largeur)
        let rendu = ImageRenderer(content: vue)
        rendu.scale = echelle
        guard let image = rendu.cgImage else { fatalError("Détails indisponibles") }
        let rgba = pixels(image)
        var titre = -1, temps = -1
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = (y * image.width + x) * 4
                if rgba[i+3] < 128 { continue }
                precondition(x >= Int(5 * echelle) && x < image.width - Int(5 * echelle), "Marge latérale perdue")
                if rgba[i+1] > rgba[i] {
                    temps = y
                } else {
                    titre = y
                }
            }
        }
        precondition(titre >= 0 && temps >= 0, "Texte ou temps absent")
        return CGFloat(abs(titre - temps)) / echelle
    }

    @MainActor static func main() throws {
        verifierHorloge(2)
        verifierHorloge(3)
        verifierCentrage(2)
        verifierCentrage(3)
        let maintenant = Date()
        try verifierCycle(maintenant)
        let cible = URL(fileURLWithPath: CommandLine.arguments[1])
        let etats: [AffichageSession] = [.duree(maintenant.addingTimeInterval(-28425)),
                                       .enArrierePlan(maintenant.addingTimeInterval(1476)), .incertain]
        var maximum: CGFloat = 0
        var ecartMax: CGFloat = 0
        var horsLimites = 0
        for (index, etat) in etats.enumerated() {
            for taille: DynamicTypeSize in [.small, .large, .xxxLarge, .accessibility5] {
                if etat != .incertain {
                    for largeur: CGFloat in [228, 268, 300, 344, 370] {
                        for echelle: CGFloat in [2, 3] {
                            let distance = ecart(etat, largeur: largeur, taille: taille, echelle: echelle)
                            ecartMax = max(ecartMax, distance)
                            if distance > 1 {
                                let detail = "Écart \(distance) pt à \(largeur) pt, \(taille), \(echelle)×\n"
                                FileHandle.standardError.write(Data(detail.utf8))
                            }
                        }
                    }
                }
                for largeur: CGFloat in [268, 288, 320, 361, 398, 430, 512, 720] {
                    let carte = CarteSession(etat: etat).environment(\.dynamicTypeSize, taille)
                    let mesure = ImageRenderer(content: carte.frame(width: largeur))
                    guard let image = mesure.uiImage else { fatalError("Rendu de la carte indisponible") }
                    maximum = max(maximum, image.size.height)
                    if image.size.height > 160 || image.size.height <= 32 {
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
        precondition(ecartMax <= 1, "Compteur décalé de \(ecartMax) points")
        print("80 alignements, écart maximal \(ecartMax) pt.")
        print("Cycle, confidentialité, 96 cartes et 3 planches de l’activité vérifiés. Hauteur maximale \(maximum) pt.")
    }
}
