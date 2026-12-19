// Maquette réservée au simulateur. Aucune donnée ni action de session.
import ActivityKit
import SwiftUI
import WidgetKit

private struct Foyer: View {
    var body: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.06, green: 0.34, blue: 0.22).opacity(0.65), .clear],
                           center: .center, startRadius: 0, endRadius: 23)
            Path { p in
                p.move(to: CGPoint(x: 300, y: 790))
                p.addLine(to: CGPoint(x: 300, y: 500))
                p.addArc(center: CGPoint(x: 512, y: 500), radius: 212,
                         startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                p.addLine(to: CGPoint(x: 724, y: 790))
                p.move(to: CGPoint(x: 244, y: 790))
                p.addLine(to: CGPoint(x: 780, y: 790))
            }.applying(CGAffineTransform(translationX: 23, y: 23)
                .scaledBy(x: 0.07, y: 0.07).translatedBy(x: -512, y: -539))
             .stroke(Color(red: 0.39, green: 0.47, blue: 0.43), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            FlammeSession().scaleEffect(1.13).offset(y: 2)
        }.frame(width: 46, height: 46).accessibilityHidden(true)
    }
}

private struct Session: View {
    var ilot: Bool
    var incertain: Bool = false
    var distant: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Foyer()
            VStack(alignment: .leading, spacing: 3) {
                Text(incertain ? "État à vérifier" : "Session ouverte")
                    .font(.headline).foregroundStyle(.white)
                HStack(spacing: 5) {
                    if !incertain {
                        Image(systemName: distant ? "globe" : "house.fill")
                            .font(.caption.weight(.medium)).accessibilityHidden(true)
                    }
                    Text(incertain ? "Délai écoulé" : (distant ? "Accès partout" : "Réseau local"))
                        .font(.subheadline)
                }.foregroundStyle(Color(white: 0.72))
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: ilot ? "arrow.up.right" : "chevron.right")
                .font(.system(size: ilot ? 16 : 14, weight: .semibold))
                .foregroundStyle(ilot ? CouleurSession.accent : Color(white: 0.65))
                .frame(width: ilot ? 36 : 16, height: 36)
                .background(CouleurSession.accent.opacity(ilot ? 0.14 : 0), in: Circle())
                .accessibilityHidden(true)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, ilot ? 4 : 16)
        .padding(.vertical, ilot ? 3 : 15)
        .accessibilityElement(children: .combine)
    }
}

@main
struct Prototype: Widget {
    // Une seconde app de démonstration occupe l’autre place. iOS compose les deux.
    private let autre = Bundle.main.bundleIdentifier == "test.accio.seconde.activite"
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionAccio.self) { _ in
            if autre {
                Label("Lecture", systemImage: "waveform").foregroundStyle(.orange).padding()
            } else {
                Session(ilot: false).activityBackgroundTint(CouleurSession.atre)
            }
        } dynamicIsland: { _ in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    if autre {
                        Label("Lecture", systemImage: "waveform").foregroundStyle(.orange)
                    } else {
                        Session(ilot: true)
                    }
                }
            } compactLeading: {
                if autre {
                    Image(systemName: "waveform").foregroundStyle(.orange)
                } else {
                    FlammeSession()
                }
            } compactTrailing: {
                if autre {
                    Image(systemName: "headphones").foregroundStyle(.orange)
                } else {
                    Image(systemName: "house.fill")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(CouleurSession.accent)
                }
            } minimal: {
                if autre {
                    Image(systemName: "waveform").foregroundStyle(.orange)
                } else {
                    FlammeSession()
                }
            }
        }
    }
}
