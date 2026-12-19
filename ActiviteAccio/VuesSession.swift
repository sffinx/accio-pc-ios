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

private extension AffichageSession {
    var couleur: Color {
        switch self {
        case .ouverte: return CouleurSession.accent
        case .incertain: return .orange
        case .erreur: return .red
        }
    }

    var pictogramme: String {
        switch self {
        case .ouverte: return "display"
        case .incertain: return "questionmark.circle"
        case .erreur: return "exclamationmark.triangle"
        }
    }
}

// Le simple passage en arrière-plan ne change pas l’état affiché.
private struct TransitionSession: ViewModifier {
    let etat: AffichageSession
    @Environment(\.accessibilityReduceMotion) private var reduire
    @Environment(\.isLuminanceReduced) private var veille

    func body(content: Content) -> some View {
        content
            .contentTransition(reduire || veille ? .identity : .opacity)
            .animation(reduire || veille ? nil : .easeInOut(duration: 0.2), value: etat)
    }
}

struct VoyantSession: View {
    let etat: AffichageSession
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differencier

    var body: some View {
        Group {
            if differencier && etat != .ouverte {
                Image(systemName: etat.pictogramme + ".fill").font(.caption2)
            } else {
                Circle().frame(width: 8, height: 8)
            }
        }
        .foregroundStyle(etat.couleur)
        .frame(width: 14, height: 20)
        .modifier(TransitionSession(etat: etat))
        .accessibilityLabel(etat.descriptionCourte)
    }
}

struct MarqueIlot: View {
    var body: some View {
        FlammeSession().padding(.leading, 5).accessibilityHidden(true)
    }
}

struct StatutSession: View {
    let etat: AffichageSession

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                Circle().frame(width: 7, height: 7)
                Text(etat.statut).font(.footnote.weight(.medium))
            }.fixedSize()
            VoyantSession(etat: etat)
        }
        .foregroundStyle(etat.couleur)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(minHeight: 22)
        .padding(.trailing, 5)
        .modifier(TransitionSession(etat: etat))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(etat.statut)
    }
}

struct BasIlotSession: View {
    let etat: AffichageSession

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(etat.titre).font(.title3.weight(.semibold)).foregroundStyle(.white)
                    .lineLimit(2)
                Text("Accio PC").font(.subheadline).foregroundStyle(Color(white: 0.7))
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.13), in: Circle())
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 5)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .modifier(TransitionSession(etat: etat))
        .accessibilityElement(children: .combine)
        .accessibilityHint(etat.action)
    }
}

struct CarteSession: View {
    let etat: AffichageSession

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                FlammeSession().scaleEffect(0.85).accessibilityHidden(true)
                Text("Accio PC").font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                StatutSession(etat: etat)
            }
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    Text(etat.titre).font(.title2.weight(.semibold)).fixedSize()
                    Text(etat.titre).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Image(systemName: etat.pictogramme)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(etat.couleur)
                    .padding(.trailing, 5)
                    .accessibilityHidden(true)
            }
            // Toute la carte rouvre l’app par le geste natif de l’activité.
            Text(etat.action)
                .font(.headline)
                .lineLimit(1).minimumScaleFactor(0.9)
                .foregroundStyle(etat.couleur)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(etat.couleur.opacity(0.14), in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .foregroundStyle(.white)
        .modifier(TransitionSession(etat: etat))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
