import ActivityKit
import SwiftUI
import WidgetKit

private func affichage(_ contexte: ActivityViewContext<SessionAccio>) -> AffichageSession {
    AffichageSession(session: contexte.attributes, etat: contexte.state, perime: contexte.isStale)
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
                    FlammeSession().accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SymboleSession(etat: etat).accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    DetailsSession(etat: etat).padding(.top, 4)
                }
            } compactLeading: {
                FlammeSession().accessibilityHidden(true)
            } compactTrailing: {
                SymboleSession(etat: etat)
            } minimal: {
                FlammeSession().accessibilityLabel(etat.descriptionCourte)
            }
        }
    }
}
