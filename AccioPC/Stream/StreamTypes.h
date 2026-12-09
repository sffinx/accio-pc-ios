#pragma once
// Accio PC — valeurs échangées avec le moteur de session : image, son, formats, souris, clavier,
// toucher, stylet et manettes. Les valeurs suivent le protocole du moteur ; celles du son et des
// formats restent celles déjà enregistrées dans les réglages.
#include <stdint.h>
#include <stdbool.h>

// Image reçue : données d'une image, différence ou image clé ; réponse du rendu.
#define ACCIO_DONNEES_IMAGE      0x00
#define ACCIO_IMAGE_DIFFERENCE   0x00
#define ACCIO_IMAGE_CLE          0x01
#define ACCIO_IMAGE_ACCEPTEE     0
#define ACCIO_IMAGE_CLE_DEMANDEE (-1)

// Son : nombre de canaux (octet 1) et masque des enceintes (octets 2 et 3), marqueur 0xCA.
#define ACCIO_SON(canaux, enceintes) (((enceintes) << 16) | ((canaux) << 8) | 0xCA)
#define ACCIO_SON_CANAUX(son)        (((son) >> 8) & 0xFF)
#define ACCIO_SON_STEREO             ACCIO_SON(2, 0x3)
#define ACCIO_SON_5_1                ACCIO_SON(6, 0x3F)
#define ACCIO_SON_7_1                ACCIO_SON(8, 0x63F)

// Formats d'image proposés au PC, par famille : 8 ou 10 bits, 4:2:0 ou 4:4:4.
#define ACCIO_FORMAT_H264         0x0001
#define ACCIO_FORMAT_H264_444     0x0004
#define ACCIO_FORMAT_HEVC         0x0100
#define ACCIO_FORMAT_HEVC_10      0x0200
#define ACCIO_FORMAT_HEVC_444     0x0400
#define ACCIO_FORMAT_HEVC_10_444  0x0800
#define ACCIO_FORMAT_AV1          0x1000
#define ACCIO_FORMAT_AV1_10       0x2000
#define ACCIO_FORMAT_AV1_444      0x4000
#define ACCIO_FORMAT_AV1_10_444   0x8000
#define ACCIO_FORMATS_H264        0x000F
#define ACCIO_FORMATS_HEVC        0x0F00
#define ACCIO_FORMATS_AV1         0xF000
#define ACCIO_FORMATS_10_BITS     (ACCIO_FORMAT_HEVC_10 | ACCIO_FORMAT_HEVC_10_444 | ACCIO_FORMAT_AV1_10 | ACCIO_FORMAT_AV1_10_444)

// Fin de session sans erreur ; entrée que le PC ne gère pas.
#define ACCIO_FIN_NORMALE         0
#define ACCIO_NON_PRIS_EN_CHARGE  (-5501)

// Doigts et stylet.
#define ACCIO_TOUCHER_SURVOL       0x00
#define ACCIO_TOUCHER_POSE         0x01
#define ACCIO_TOUCHER_LEVE         0x02
#define ACCIO_TOUCHER_DEPLACE      0x03
#define ACCIO_TOUCHER_ANNULE       0x04
#define ACCIO_TOUCHER_SURVOL_FINI  0x06
#define ACCIO_OUTIL_STYLET         0x01
#define ACCIO_FONCTION_STYLET      0x01   // le PC accepte le stylet et le toucher

// Souris.
#define ACCIO_BOUTON_ENFONCE  0x07
#define ACCIO_BOUTON_RELACHE  0x08
#define ACCIO_SOURIS_GAUCHE   0x01
#define ACCIO_SOURIS_MILIEU   0x02
#define ACCIO_SOURIS_DROIT    0x03
#define ACCIO_SOURIS_X1       0x04
#define ACCIO_SOURIS_X2       0x05

// Clavier : action, modificateurs, touche envoyée telle quelle (sans conversion de disposition).
#define ACCIO_TOUCHE_ENFONCEE  0x03
#define ACCIO_TOUCHE_RELACHEE  0x04
#define ACCIO_MOD_MAJ          0x01
#define ACCIO_MOD_CTRL         0x02
#define ACCIO_MOD_ALT          0x04
#define ACCIO_MOD_WIN          0x08
#define ACCIO_MOD_ETENDU       0x10
#define ACCIO_TOUCHE_BRUTE     0x01

// Manettes : boutons (un bit chacun), genre, capacités annoncées, état de la batterie.
#define ACCIO_MANETTE_HAUT       0x000001
#define ACCIO_MANETTE_BAS        0x000002
#define ACCIO_MANETTE_GAUCHE     0x000004
#define ACCIO_MANETTE_DROITE     0x000008
#define ACCIO_MANETTE_MENU       0x000010
#define ACCIO_MANETTE_VUE        0x000020
#define ACCIO_MANETTE_L3         0x000040
#define ACCIO_MANETTE_R3         0x000080
#define ACCIO_MANETTE_LB         0x000100
#define ACCIO_MANETTE_RB         0x000200
#define ACCIO_MANETTE_GUIDE      0x000400
#define ACCIO_MANETTE_A          0x001000
#define ACCIO_MANETTE_B          0x002000
#define ACCIO_MANETTE_X          0x004000
#define ACCIO_MANETTE_Y          0x008000
#define ACCIO_MANETTE_PALETTE_1  0x010000
#define ACCIO_MANETTE_PALETTE_2  0x020000
#define ACCIO_MANETTE_PALETTE_3  0x040000
#define ACCIO_MANETTE_PALETTE_4  0x080000
#define ACCIO_MANETTE_PAVE       0x100000
#define ACCIO_MANETTE_PARTAGE    0x200000

#define ACCIO_GENRE_INCONNU      0x00
#define ACCIO_GENRE_XBOX         0x01
#define ACCIO_GENRE_PLAYSTATION  0x02

#define ACCIO_CAPACITE_VIBRATION      0x02
#define ACCIO_CAPACITE_GACHETTES      0x04
#define ACCIO_CAPACITE_PAVE           0x08
#define ACCIO_CAPACITE_ACCELEROMETRE  0x10
#define ACCIO_CAPACITE_GYROSCOPE      0x20
#define ACCIO_CAPACITE_BATTERIE       0x40
#define ACCIO_CAPACITE_LUMIERE        0x80

#define ACCIO_BATTERIE_INCONNUE  0x00
#define ACCIO_BATTERIE_DECHARGE  0x02
#define ACCIO_BATTERIE_CHARGE    0x03
#define ACCIO_BATTERIE_PLEINE    0x05

// Une image reçue, avec ses horodatages pour les chiffres de la session.
typedef struct {
    int frameNumber;
    int frameType;                       // ACCIO_IMAGE_*
    int fullLength;
    uint64_t presentationTimeUs;
    uint64_t receiveTimeUs;
    uint64_t enqueueTimeUs;
    uint16_t frameHostProcessingLatency;
} AccioVideoFrame;
