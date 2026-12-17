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
/* Empreinte du certificat vérifié pendant le handshake, pas un changement d'épingle. */
PunktfunkConnection *AccioPunktfunkOpenObserved(const PunktfunkConnectOpts *options,
                                              uint8_t observed[32],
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
/* Protocole privé Accio : mêmes VK, modificateurs et NON_NORMALIZED que le client actuel.
 * À utiliser uniquement avec le moteur intégré Accio. */
PunktfunkStatus AccioPunktfunkKeyboard(PunktfunkConnection *connection, uint16_t key,
                                     uint8_t action, uint8_t modifiers, uint8_t flags);
/* Raccourci du menu. Appel sérialisé pendant toute la séquence. */
PunktfunkStatus AccioPunktfunkShortcut(PunktfunkConnection *connection, uint8_t key, uint8_t modifiers);
/* Texte UTF-8 validé intégralement avant envoi, sans normalisation ni substitution. */
PunktfunkStatus AccioPunktfunkText(PunktfunkConnection *connection,
                                 const char *text, size_t length);

/* État propre à une session, initialisé à zéro, appels sérialisés par le propriétaire.
 * Le moteur numérote les rapports et leur retrait dans le même espace de séquence. */
typedef struct { uint16_t active; } AccioPunktfunkPads;
PunktfunkStatus AccioPunktfunkPadArrival(PunktfunkConnection *connection,
    AccioPunktfunkPads *pads, uint8_t pad, uint16_t activeMask);
PunktfunkStatus AccioPunktfunkPadState(PunktfunkConnection *connection,
    AccioPunktfunkPads *pads, uint8_t pad, uint16_t activeMask, uint32_t buttons,
    uint8_t leftTrigger, uint8_t rightTrigger, int16_t lx, int16_t ly, int16_t rx, int16_t ry);

/* Un seul consommateur vidéo. Sur succès, libérer frame->data avec free().
 * La copie reste valide après la lecture suivante et la fermeture du transport. */
PunktfunkStatus AccioPunktfunkCopyNextVideo(PunktfunkConnection *connection,
                                         PunktfunkFrame *frame, uint32_t timeoutMs);
/* false avant la première mesure ; le destinataire reste inchangé dans ce cas. */
bool AccioPunktfunkRttMillis(PunktfunkConnection *connection, double *milliseconds);

/* Métadonnées CoreMedia en ordre réseau, sans arrondir la luminance HDR10. */
void AccioPunktfunkHdrBytes(const PunktfunkHdrMeta *metadata,
                          uint8_t mastering[24], uint8_t light[4]);

/* Découpage sans allocation pour le décodeur Accio existant.
 * Les unités H264/HEVC gardent un préfixe Annex B de trois octets ; les paramètres
 * restent séparés des images. Offset à zéro au début, NO_FRAME à la fin. */
enum AccioVideoPart { ACCIO_VIDEO_PICTURE, ACCIO_VIDEO_SPS, ACCIO_VIDEO_PPS, ACCIO_VIDEO_VPS };
PunktfunkStatus AccioPunktfunkNextVideoPart(const PunktfunkFrame *frame, uint8_t codec,
                                         size_t *offset, const uint8_t **data,
                                         size_t *length, enum AccioVideoPart *type);

#ifdef __cplusplus
}
#endif
