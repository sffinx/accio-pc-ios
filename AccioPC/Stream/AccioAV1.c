// Accio PC: AV1 sequence header reader, written from the AV1 Bitstream & Decoding Process
// Specification (sections 5.3 and 5.5) and the av1C binding.
#include "AccioAV1.h"

#include <string.h>

enum { OBU_SEQUENCE = 1, OBU_DELIMITEUR = 2, OBU_METADATA = 5, OBU_REMPLISSAGE = 15 };

typedef struct {
    const uint8_t *octets;
    size_t bits;
    size_t position;
    bool epuise;
} AccioBits;

static uint32_t AccioLire(AccioBits *b, unsigned nombre) {
    uint32_t valeur = 0;
    for (unsigned i = 0; i < nombre; i++) {
        if (b->position >= b->bits) {
            b->epuise = true;
            return 0;
        }
        uint8_t octet = b->octets[b->position / 8];
        valeur = (valeur << 1) | ((octet >> (7 - b->position % 8)) & 1);
        b->position++;
    }
    return valeur;
}

static bool AccioDrapeau(AccioBits *b) { return AccioLire(b, 1) != 0; }

// uvlc(): only its length matters here.
static void AccioPasserUvlc(AccioBits *b) {
    unsigned zeros = 0;
    while (!b->epuise && !AccioDrapeau(b)) zeros++;
    if (zeros < 32) AccioLire(b, zeros);
}

// One OBU: [debut, fin) is the whole unit, [charge, fin) its payload.
typedef struct {
    size_t debut;
    size_t charge;
    size_t fin;
    unsigned type;
} AccioObu;

// 1: an OBU was read, 0: end of data, -1: malformed.
static int AccioObuSuivante(const uint8_t *d, size_t taille, size_t *curseur, AccioObu *obu) {
    size_t p = *curseur;
    if (p >= taille) return 0;
    uint8_t entete = d[p++];
    if (entete & 0x80) return -1;                     // obu_forbidden_bit
    obu->debut = *curseur;
    obu->type = (entete >> 3) & 0x0F;
    if (entete & 0x04) {                              // obu_extension_flag
        if (p >= taille) return -1;
        p++;
    }
    uint64_t longueur = 0;
    if (entete & 0x02) {                              // obu_has_size_field: leb128()
        unsigned i = 0;
        for (; i < 8; i++) {
            if (p >= taille) return -1;
            uint8_t octet = d[p++];
            longueur |= (uint64_t)(octet & 0x7F) << (7 * i);
            if (!(octet & 0x80)) break;
        }
    } else {
        longueur = taille - p;
    }
    if (longueur > taille - p) return -1;
    obu->charge = p;
    obu->fin = p + (size_t)longueur;
    *curseur = obu->fin;
    return 1;
}

static bool AccioLireCouleurs(AccioBits *b, AccioSequenceAV1 *s) {
    bool hauteProfondeur = AccioDrapeau(b);
    if (s->profil == 2 && hauteProfondeur) {
        s->profondeur = AccioDrapeau(b) ? 12 : 10;
    } else {
        s->profondeur = hauteProfondeur ? 10 : 8;
    }
    s->monochrome = s->profil == 1 ? false : AccioDrapeau(b);
    if (AccioDrapeau(b)) {                            // color_description_present_flag
        s->primaires = (uint8_t)AccioLire(b, 8);
        s->transfert = (uint8_t)AccioLire(b, 8);
        s->matrice = (uint8_t)AccioLire(b, 8);
    } else {
        s->primaires = s->transfert = s->matrice = 2; // unspecified
    }
    s->positionChroma = 0;
    if (s->monochrome) {
        s->pleineGamme = AccioDrapeau(b);
        s->sousEchantillonX = s->sousEchantillonY = 1;
        return !b->epuise;
    }
    if (s->primaires == 1 && s->transfert == 13 && s->matrice == 0) {
        // sRGB: always full range, no chroma subsampling
        s->pleineGamme = true;
        s->sousEchantillonX = s->sousEchantillonY = 0;
        return !b->epuise;
    }
    s->pleineGamme = AccioDrapeau(b);
    switch (s->profil) {
        case 0:
            s->sousEchantillonX = s->sousEchantillonY = 1;
            break;
        case 1:
            s->sousEchantillonX = s->sousEchantillonY = 0;
            break;
        default:
            if (s->profondeur == 12) {
                s->sousEchantillonX = AccioDrapeau(b);
                s->sousEchantillonY = s->sousEchantillonX ? AccioDrapeau(b) : 0;
            } else {
                s->sousEchantillonX = 1;
                s->sousEchantillonY = 0;
            }
            break;
    }
    if (s->sousEchantillonX && s->sousEchantillonY) s->positionChroma = (uint8_t)AccioLire(b, 2);
    return !b->epuise;
}

static bool AccioLireSequence(const uint8_t *charge, size_t taille, AccioSequenceAV1 *s) {
    AccioBits b = {charge, taille * 8, 0, false};
    memset(s, 0, sizeof *s);
    s->profil = (uint8_t)AccioLire(&b, 3);
    AccioLire(&b, 1);                                 // still_picture
    bool reduit = AccioDrapeau(&b);                   // reduced_still_picture_header
    if (reduit) {
        s->niveau = (uint8_t)AccioLire(&b, 5);
    } else {
        bool modeleDecodeur = false;
        unsigned delai = 0;                           // buffer_delay_length_minus_1 + 1
        if (AccioDrapeau(&b)) {                       // timing_info_present_flag
            AccioLire(&b, 32);                        // num_units_in_display_tick
            AccioLire(&b, 32);                        // time_scale
            if (AccioDrapeau(&b)) AccioPasserUvlc(&b); // equal_picture_interval
            modeleDecodeur = AccioDrapeau(&b);
            if (modeleDecodeur) {
                delai = AccioLire(&b, 5) + 1;
                AccioLire(&b, 32);                    // num_units_in_decoding_tick
                AccioLire(&b, 10);                    // removal and presentation time lengths
            }
        }
        bool delaiAffichage = AccioDrapeau(&b);       // initial_display_delay_present_flag
        unsigned points = AccioLire(&b, 5) + 1;
        for (unsigned i = 0; i < points && !b.epuise; i++) {
            AccioLire(&b, 12);                        // operating_point_idc
            uint8_t niveau = (uint8_t)AccioLire(&b, 5);
            uint8_t tier = niveau > 7 ? (uint8_t)AccioLire(&b, 1) : 0;
            if (modeleDecodeur && AccioDrapeau(&b)) {
                AccioLire(&b, delai);                 // decoder_buffer_delay
                AccioLire(&b, delai);                 // encoder_buffer_delay
                AccioLire(&b, 1);                     // low_delay_mode_flag
            }
            if (delaiAffichage && AccioDrapeau(&b)) AccioLire(&b, 4);
            if (i == 0) {
                s->niveau = niveau;
                s->tier = tier;
            }
        }
    }
    unsigned bitsLargeur = AccioLire(&b, 4) + 1;
    unsigned bitsHauteur = AccioLire(&b, 4) + 1;
    s->largeur = AccioLire(&b, bitsLargeur) + 1;
    s->hauteur = AccioLire(&b, bitsHauteur) + 1;
    if (!reduit && AccioDrapeau(&b)) AccioLire(&b, 7); // frame id lengths
    AccioLire(&b, 3);                                 // superblock size, filter intra, intra edge
    if (!reduit) {
        AccioLire(&b, 4);                             // interintra, masked, warped, dual filter
        bool ordre = AccioDrapeau(&b);                // enable_order_hint
        if (ordre) AccioLire(&b, 2);                  // jnt_comp, ref_frame_mvs
        bool forcerEcran = true;
        if (!AccioDrapeau(&b)) forcerEcran = AccioDrapeau(&b); // seq_choose_screen_content_tools
        if (forcerEcran && !AccioDrapeau(&b)) AccioLire(&b, 1); // seq_choose_integer_mv
        if (ordre) AccioLire(&b, 3);                  // order_hint_bits_minus_1
    }
    AccioLire(&b, 3);                                 // superres, cdef, restoration
    return !b.epuise && AccioLireCouleurs(&b, s);
}

size_t AccioLireAV1(const uint8_t *donnees, size_t taille, AccioSequenceAV1 *sequence,
                    uint8_t *boite, size_t capacite) {
    if (!donnees || !sequence || !boite) return 0;
    AccioObu obu, trouvee = {0};
    size_t curseur = 0, metadonnees = 0;
    unsigned sequences = 0;
    int etat;
    while ((etat = AccioObuSuivante(donnees, taille, &curseur, &obu)) == 1) {
        if (obu.type == OBU_SEQUENCE) {
            if (++sequences > 1 || obu.fin == obu.charge) return 0;
            if (!AccioLireSequence(donnees + obu.charge, obu.fin - obu.charge, sequence)) return 0;
            trouvee = obu;
        } else if (obu.type == OBU_METADATA) {
            if (obu.fin == obu.charge) return 0;
            metadonnees += obu.fin - obu.debut;
        }
    }
    if (etat < 0 || !sequences) return 0;
    size_t total = 4 + (trouvee.fin - trouvee.debut) + metadonnees;
    if (total > capacite) return 0;
    const AccioSequenceAV1 *s = sequence;
    boite[0] = 0x81;                                  // marker, version 1
    boite[1] = (uint8_t)(s->profil << 5 | (s->niveau & 0x1F));
    boite[2] = (uint8_t)(s->tier << 7 | (s->profondeur > 8) << 6 | (s->profondeur == 12) << 5 |
                         s->monochrome << 4 | s->sousEchantillonX << 3 | s->sousEchantillonY << 2 |
                         (s->positionChroma & 3));
    boite[3] = 0;                                     // no initial presentation delay
    size_t ecrit = 4;
    memcpy(boite + ecrit, donnees + trouvee.debut, trouvee.fin - trouvee.debut);
    ecrit += trouvee.fin - trouvee.debut;
    curseur = 0;
    while (AccioObuSuivante(donnees, taille, &curseur, &obu) == 1) {
        if (obu.type != OBU_METADATA) continue;
        memcpy(boite + ecrit, donnees + obu.debut, obu.fin - obu.debut);
        ecrit += obu.fin - obu.debut;
    }
    return ecrit;
}

size_t AccioEchantillonAV1(const uint8_t *donnees, size_t taille, uint8_t *sortie, size_t capacite) {
    if (!donnees || !sortie) return 0;
    AccioObu obu;
    size_t curseur = 0, ecrit = 0;
    bool garde = false;
    int etat;
    while ((etat = AccioObuSuivante(donnees, taille, &curseur, &obu)) == 1) {
        if (obu.type == OBU_DELIMITEUR || obu.type == OBU_REMPLISSAGE) continue;
        uint8_t entete = donnees[obu.debut];
        size_t extension = (entete & 0x04) ? 1 : 0;
        size_t charge = obu.fin - obu.charge;
        uint8_t leb[10];
        size_t octets = 0;
        uint64_t reste = charge;
        do {
            uint8_t septet = reste & 0x7F;
            reste >>= 7;
            leb[octets++] = (uint8_t)(septet | (reste ? 0x80 : 0));
        } while (reste);
        if (capacite - ecrit < 1 + extension + octets + charge) return 0;
        sortie[ecrit++] = entete | 0x02;              // obu_has_size_field
        if (extension) sortie[ecrit++] = donnees[obu.debut + 1];
        memcpy(sortie + ecrit, leb, octets);
        ecrit += octets;
        memcpy(sortie + ecrit, donnees + obu.charge, charge);
        ecrit += charge;
        garde = true;
    }
    return etat == 0 && garde ? ecrit : 0;
}
