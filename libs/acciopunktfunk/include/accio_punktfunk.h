#pragma once

#define PUNKTFUNK_FEATURE_QUIC 1
#include "punktfunk_core.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Identité native et empreinte obtenues par le canal Accio authentifié.
 * Aucun TOFU, aucune connexion anonyme et aucun repli sur un autre moteur.
 * Fermer après arrêt des consommateurs vidéo, audio et entrées. */
PunktfunkConnection *AccioPunktfunkOpen(const PunktfunkConnectOpts *options,
                                      PunktfunkStatus *status);
void AccioPunktfunkClose(PunktfunkConnection *connection, bool quit);

/* Valeurs produites par les gestionnaires Accio, sans nouveau calcul de geste. */
PunktfunkStatus AccioPunktfunkMousePosition(PunktfunkConnection *connection,
                                          int16_t x, int16_t y,
                                          int16_t width, int16_t height);
PunktfunkStatus AccioPunktfunkMouseMove(PunktfunkConnection *connection,
                                      int16_t dx, int16_t dy);
PunktfunkStatus AccioPunktfunkMouseButton(PunktfunkConnection *connection,
                                        uint8_t action, uint8_t button);
PunktfunkStatus AccioPunktfunkScroll(PunktfunkConnection *connection,
                                   int16_t amount, bool horizontal);

/* Un seul consommateur vidéo. Sur succès, libérer frame->data avec free().
 * La copie reste valide après la lecture suivante et la fermeture du transport. */
PunktfunkStatus AccioPunktfunkCopyNextVideo(PunktfunkConnection *connection,
                                         PunktfunkFrame *frame, uint32_t timeoutMs);
/* false avant la première mesure ; le destinataire reste inchangé dans ce cas. */
bool AccioPunktfunkRttMillis(PunktfunkConnection *connection, double *milliseconds);

#ifdef __cplusplus
}
#endif
