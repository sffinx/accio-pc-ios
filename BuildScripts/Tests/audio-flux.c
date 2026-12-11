#include "../../AccioPC/Stream/AccioFluxSon.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

// Envoi toutes les 5 ms, livraison groupée après les pauses de la liaison.
// Le témoin reproduit le rejet des blocs dont plus de 30 ms sont encore en attente.
static uint64_t essai(unsigned canaux, int ancien, unsigned pauseUs) {
    const unsigned bloc = 240, frequence = 48000;
    AccioFluxSon s = { .canaux = canaux, .bloc = bloc, .frequence = frequence,
                       .capacite = AccioCapaciteSon(frequence, bloc) };
    s.pcm = calloc(s.capacite * canaux, sizeof(float));
    assert(s.pcm);
    AccioViderSon(&s);
    float source[240 * 8], sortie[240 * 8];
    unsigned recus = 0, rejetes = 0;
    for (unsigned i = 0; i < 2000; ++i) {
        unsigned phase = (i * 5000 + 262144) % 524288;
        if (phase >= pauseUs) {
            for (; recus <= i; ++recus) {
                if (ancien && (i - recus) * 5 > 30) { ++rejetes; continue; }
                for (unsigned j = 0; j < bloc; ++j) {
                    for (unsigned k = 0; k < canaux; ++k)
                        source[j*canaux+k] = (float)(k+1) / 8;
                }
                AccioEcrireSon(&s, source, bloc);
            }
        }
        AccioLireSon(&s, sortie, bloc);
        assert(s.taille <= s.capacite);
        for (unsigned j = 0; j < bloc; ++j) {
            for (unsigned k = 0; k < canaux; ++k) {
                float v = sortie[j*canaux+k];
                assert(isfinite(v) && v >= 0 && v <= 1);
                assert(fabsf(v - sortie[j*canaux] * (k+1)) < .00001f);
            }
        }
    }
    assert(s.mesures.lues + s.mesures.muettes == 2000 * bloc);
    assert(s.mesures.lues + s.taille + s.mesures.ecourtees == (recus - rejetes) * bloc);
    if (!pauseUs) assert(!s.mesures.muettes && !s.taille && !s.mesures.ecourtees);
    if (!ancien && pauseUs) {
        assert(!s.mesures.ecourtees);
        assert(s.mesures.muettes <= ((pauseUs + 4999) / 5000) * bloc);
    }
    printf("%u canaux, pause %u µs, %s : %u blocs rejetés, %.0f ms sans PCM, %.0f ms en fin de lecture.\n",
           canaux, pauseUs, ancien ? "seuil de la 223" : "flux continu", rejetes,
           s.mesures.muettes / 48., s.taille / 48.);
    if (!ancien && pauseUs) {
        uint64_t avant = s.mesures.muettes;
        // Ne pas conserver le retard de la liaison une fois la livraison redevenue régulière.
        for (unsigned i = 0; i < 8000; ++i) {
            AccioEcrireSon(&s, source, bloc);
            AccioLireSon(&s, sortie, bloc);
        }
        assert(s.mesures.muettes == avant && s.taille <= bloc);
        printf("Après retour stable : %.0f ms en attente, sans nouvelle rupture.\n", s.taille / 48.);
    }
    free(s.pcm);
    return s.mesures.muettes;
}

static void verifierLimites(void) {
    float source[2000], tampon[1800], sortie[50];
    AccioFluxSon s = { .canaux = 1, .bloc = 50, .frequence = 10000,
                       .capacite = AccioCapaciteSon(10000, 50), .pcm = tampon };
    assert(s.capacite == 1800);
    AccioViderSon(&s);
    for (unsigned i = 0; i < 2000; ++i) source[i] = (float)i / 2000;
    AccioEcrireSon(&s, source, 2000);
    assert(s.taille == s.capacite && s.mesures.ecourtees == 200);
    AccioLireSon(&s, sortie, 50);
    assert(sortie[0] < source[200] && sortie[49] == source[249]);
    AccioEcrireSon(&s, source, 100);
    assert(s.taille == s.capacite && s.mesures.ecourtees == 250);
    AccioViderSon(&s);
    AccioLireSon(&s, sortie, 50);
    for (unsigned i = 0; i < 50; ++i) assert(!sortie[i]);
    AccioViderSon(&s);
    s.mesures = (AccioMesuresSon){0};
    AccioEcrireSon(&s, source, 350);
    for (unsigned i = 0; i < 420; ++i) {
        AccioEcrireSon(&s, source, 50);
        AccioLireSon(&s, sortie, 50);
    }
    assert(s.mesures.ecourtees == 50 && s.taille == 300);
    AccioViderSon(&s);
    AccioEcrireSon(&s, source+1000, 50);
    AccioLireSon(&s, sortie, 50);
    float fin = sortie[49];
    AccioLireSon(&s, sortie, 50);
    assert(sortie[0] > 0 && sortie[0] < fin && sortie[19] == 0 && sortie[49] == 0);
}

int main(void) {
    verifierLimites();
    const unsigned formats[] = {2, 6, 8};
    for (unsigned i = 0; i < 3; ++i) {
        unsigned c = formats[i];
        essai(c, 0, 0);
        uint64_t avant = essai(c, 1, 92000);
        uint64_t apres = essai(c, 0, 92000);
        assert(apres < avant);
    }
}
