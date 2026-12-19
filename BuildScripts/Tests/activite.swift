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
        precondition(vue(active, false, date) == .ouverte(date))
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
                DetailsSession(etat: etat).padding(.top, 4)
            }.padding(16).frame(width: 300).background(.black, in: RoundedRectangle(cornerRadius: 28))
            CarteSession(etat: etat).frame(width: 288)
                .background(CouleurSession.atre, in: RoundedRectangle(cornerRadius: 22))
        }
        .environment(\.dynamicTypeSize, taille)
    }

    @MainActor static func main() throws {
        let maintenant = Date()
        try verifierCycle(maintenant)
        let cible = URL(fileURLWithPath: CommandLine.arguments[1])
        let etats: [AffichageSession] = [.ouverte(maintenant.addingTimeInterval(-28425)),
                                       .enArrierePlan(maintenant.addingTimeInterval(1476)), .incertain]
        var maximum: CGFloat = 0
        var horsLimites = 0
        for (index, etat) in etats.enumerated() {
            for taille: DynamicTypeSize in [.small, .large, .xxxLarge, .accessibility5] {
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
        print("Cycle, confidentialité, 96 cartes et 3 planches de l’activité vérifiés. Hauteur maximale \(maximum) pt.")
    }
}
