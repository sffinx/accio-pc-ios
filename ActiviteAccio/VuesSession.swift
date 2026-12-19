import SwiftUI

enum CouleurSession {
    static let atre = Color(red: 15/255, green: 21/255, blue: 18/255)
    static let accent = Color(red: 67/255, green: 213/255, blue: 143/255)
}

// Tracé vectoriel de la flamme Accio. La silhouette reste entière dans
// le cercle de 28 points, y compris si l’îlot est partagé ou en paysage.
struct FlammeSession: View {
    // Centrer les bornes du dessin (388...636, 330...740) dans le cadre,
    // indépendamment de la densité de pixels et de la position de l’îlot.
    private let trace = CGAffineTransform(translationX: 8, y: 11)
        .scaledBy(x: 22/410, y: 22/410)
        .translatedBy(x: -512, y: -535)

    var body: some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 512, y: 330))
                p.addCurve(to: CGPoint(x: 636, y: 580), control1: CGPoint(x: 556, y: 410), control2: CGPoint(x: 636, y: 456))
                p.addCurve(to: CGPoint(x: 512, y: 740), control1: CGPoint(x: 636, y: 672), control2: CGPoint(x: 580, y: 740))
                p.addCurve(to: CGPoint(x: 388, y: 580), control1: CGPoint(x: 444, y: 740), control2: CGPoint(x: 388, y: 672))
                p.addCurve(to: CGPoint(x: 452, y: 418), control1: CGPoint(x: 388, y: 500), control2: CGPoint(x: 428, y: 466))
                p.addCurve(to: CGPoint(x: 504, y: 496), control1: CGPoint(x: 464, y: 470), control2: CGPoint(x: 486, y: 494))
                p.addCurve(to: CGPoint(x: 512, y: 330), control1: CGPoint(x: 494, y: 444), control2: CGPoint(x: 488, y: 386))
                p.closeSubpath()
            }.applying(trace).fill(Color(red: 37/255, green: 208/255, blue: 134/255))
            Path { p in
                p.move(to: CGPoint(x: 512, y: 500))
                p.addCurve(to: CGPoint(x: 572, y: 630), control1: CGPoint(x: 540, y: 546), control2: CGPoint(x: 572, y: 572))
                p.addCurve(to: CGPoint(x: 512, y: 712), control1: CGPoint(x: 572, y: 680), control2: CGPoint(x: 545, y: 712))
                p.addCurve(to: CGPoint(x: 452, y: 632), control1: CGPoint(x: 479, y: 712), control2: CGPoint(x: 452, y: 680))
                p.addCurve(to: CGPoint(x: 512, y: 500), control1: CGPoint(x: 452, y: 588), control2: CGPoint(x: 486, y: 560))
                p.closeSubpath()
            }.applying(trace).fill(Color(red: 197/255, green: 250/255, blue: 218/255))
        }
        .frame(width: 16, height: 22)
    }
}

struct SymboleSession: View {
    let etat: AffichageSession
    @Environment(\.accessibilityReduceMotion) private var reduire
    @Environment(\.isLuminanceReduced) private var veille

    var body: some View {
        Image(systemName: etat.symbole)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(CouleurSession.accent)
            .frame(width: 22, height: 20)
            .contentTransition(reduire || veille ? .identity : .opacity)
            .animation(reduire || veille ? nil : .easeOut(duration: 0.2), value: etat.symbole)
            .accessibilityLabel(etat.descriptionCourte)
    }
}

struct DetailsSession: View {
    let etat: AffichageSession
    @Environment(\.accessibilityReduceMotion) private var reduire
    @Environment(\.isLuminanceReduced) private var veille

    private var titre: some View {
        Text(etat.titre).font(.headline).foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var marque: some View {
        Text("Accio PC").font(.caption).foregroundStyle(.white.opacity(0.82))
    }

    // Le système fait avancer les chiffres, même lorsque l’app est suspendue.
    @ViewBuilder private var compteur: some View {
        switch etat {
        case .ouverte(let ouverture):
            Text(timerInterval: ouverture...Date.distantFuture, countsDown: false)
                .accessibilityLabel("Durée de la session")
        case .enArrierePlan(let fin):
            Text(timerInterval: min(Date(), fin)...fin, countsDown: true, showsHours: false)
                .accessibilityLabel("Temps avant la déconnexion")
        case .incertain:
            EmptyView()
        }
    }

    private var temps: some View {
        // Réserver la largeur en chiffres tabulaires évite un déplacement à 59:59.
        Text(etat.avecHeures ? "0:00:00" : "00:00")
            .hidden()
            .overlay { compteur.multilineTextAlignment(.trailing) }
            .font(.title3.weight(.semibold).monospacedDigit())
            .foregroundStyle(CouleurSession.accent)
            .fixedSize()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    titre
                    marque
                }.fixedSize()
                Spacer(minLength: 0)
                if etat != .incertain { temps }
            }
            // En gros caractères, donner toute la première ligne au statut.
            // La durée partage alors la seconde ligne avec le nom de l’app.
            VStack(alignment: .leading, spacing: 4) {
                titre
                HStack(spacing: 6) {
                    marque.lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    if etat != .incertain { temps }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .contentTransition(reduire || veille ? .identity : .opacity)
        .animation(reduire || veille ? nil : .easeOut(duration: 0.2), value: etat.titre)
    }
}

private extension AffichageSession {
    var avecHeures: Bool {
        if case .ouverte = self { return true }
        return false
    }
}

struct BasIlotSession: View {
    let etat: AffichageSession

    var body: some View {
        // Le masque intérieur de la capsule remonte dans les deux coins.
        // Garder les pieds des lettres et des chiffres dans sa partie droite.
        DetailsSession(etat: etat)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }
}

struct CarteSession: View {
    let etat: AffichageSession
    @Environment(\.dynamicTypeSize) private var taille

    var body: some View {
        HStack(spacing: 12) {
            FlammeSession().accessibilityHidden(true)
            DetailsSession(etat: etat)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, taille.isAccessibilitySize ? 8 : 12)
    }
}
