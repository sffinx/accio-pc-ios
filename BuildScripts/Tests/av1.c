// Reads one temporal unit (hexadecimal, first argument) with the production AV1 reader and
// prints the fields then the av1C box, or "refus" when the unit is rejected.
#include "../../AccioPC/Stream/AccioAV1.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int AccioChiffre(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

// "echantillon <hex>": prints the sample AccioEchantillonAV1 writes, or "refus".
static int AccioEchantillon(const uint8_t *donnees, size_t taille) {
    uint8_t *sortie = malloc(taille + ACCIO_AV1_MARGE);
    if (!sortie) return 2;
    size_t ecrit = AccioEchantillonAV1(donnees, taille, sortie, taille + ACCIO_AV1_MARGE);
    if (!ecrit) {
        puts("refus");
    } else {
        for (size_t i = 0; i < ecrit; i++) printf("%02x", sortie[i]);
        putchar('\n');
        // One byte short is refused rather than truncated.
        if (AccioEchantillonAV1(donnees, taille, sortie, ecrit - 1) != 0) return 1;
    }
    free(sortie);
    return 0;
}

int main(int argc, char **argv) {
    bool echantillon = argc == 3 && strcmp(argv[1], "echantillon") == 0;
    if (echantillon) argv++;
    else if (argc != 2) return 2;
    size_t taille = strlen(argv[1]) / 2;
    uint8_t *donnees = malloc(taille + 1);
    uint8_t *boite = malloc(taille + 4);
    if (!donnees || !boite) return 2;
    for (size_t i = 0; i < taille; i++) {
        int fort = AccioChiffre(argv[1][2 * i]), faible = AccioChiffre(argv[1][2 * i + 1]);
        if (fort < 0 || faible < 0) return 2;
        donnees[i] = (uint8_t)(fort << 4 | faible);
    }
    if (echantillon) return AccioEchantillon(donnees, taille);
    AccioSequenceAV1 s;
    size_t ecrit = AccioLireAV1(donnees, taille, &s, boite, taille + 4);
    if (!ecrit) {
        puts("refus");
        return 0;
    }
    printf("%u %u %u %u %u %u %u %u %u %u %u %u %u %u\n", s.profil, s.niveau, s.tier, s.profondeur,
           s.monochrome, s.sousEchantillonX, s.sousEchantillonY, s.positionChroma, s.primaires,
           s.transfert, s.matrice, s.pleineGamme, s.largeur, s.hauteur);
    for (size_t i = 0; i < ecrit; i++) printf("%02x", boite[i]);
    putchar('\n');
    // A box one byte too small is refused rather than truncated.
    if (AccioLireAV1(donnees, taille, &s, boite, ecrit - 1) != 0) return 1;
    free(donnees);
    free(boite);
    return 0;
}
