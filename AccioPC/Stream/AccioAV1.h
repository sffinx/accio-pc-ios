// Accio PC: reads the AV1 sequence header of a full picture and builds its "av1C" box
// (AV1 Codec ISO Media File Format Binding, section 2.3), without any media library.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint8_t profil;
    uint8_t niveau;           // seq_level_idx of operating point 0
    uint8_t tier;
    uint8_t profondeur;       // bits per component: 8, 10 or 12
    bool monochrome;
    uint8_t sousEchantillonX;
    uint8_t sousEchantillonY;
    uint8_t positionChroma;
    uint8_t primaires;        // colour codes of the AV1 specification (6.4.2)
    uint8_t transfert;
    uint8_t matrice;
    bool pleineGamme;
    uint32_t largeur;         // max_frame_width_minus_1 + 1
    uint32_t hauteur;
} AccioSequenceAV1;

// Walks the OBUs of a temporal unit. With exactly one non-empty sequence header, fills
// sequence, writes the box (4-byte header, sequence header OBU, then the metadata OBUs) to
// boite and returns its size. Returns 0 otherwise, or when capacite (at least taille + 4
// is always enough) is too small.
size_t AccioLireAV1(const uint8_t *donnees, size_t taille, AccioSequenceAV1 *sequence,
                    uint8_t *boite, size_t capacite);

// Room AccioEchantillonAV1 may need beyond the temporal unit: one size field.
#define ACCIO_AV1_MARGE 8

// Copies the OBUs of a temporal unit in the sample format of av1C (section 2.4): no temporal
// delimiter nor padding, every OBU with its size field. sortie must not overlap donnees;
// taille + ACCIO_AV1_MARGE is always enough. Returns the size written, or 0 for a malformed
// unit, one with nothing left to decode, or a capacite too small.
size_t AccioEchantillonAV1(const uint8_t *donnees, size_t taille, uint8_t *sortie, size_t capacite);
