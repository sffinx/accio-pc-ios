import ActivityKit
import SwiftUI
import WidgetKit

private func affichage(_ contexte: ActivityViewContext<SessionAccio>) -> AffichageSession {
    AffichageSession(etat: contexte.state, perime: contexte.isStale)
}

@main
struct ActiviteAccio: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionAccio.self) { contexte in
            CarteSession(etat: affichage(contexte))
                .activityBackgroundTint(CouleurSession.atre)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { contexte in
            let etat = affichage(contexte)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    MarqueIlot()
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StatutSession(etat: etat)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    BasIlotSession(etat: etat)
                }
            } compactLeading: {
                FlammeSession().accessibilityHidden(true)
            } compactTrailing: {
                VoyantSession(etat: etat)
            } minimal: {
                FlammeSession().accessibilityLabel(etat.descriptionCourte)
            }
        }
    }
}
