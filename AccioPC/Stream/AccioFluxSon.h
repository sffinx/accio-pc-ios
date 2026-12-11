#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

// Tailles en images PCM (tous les canaux d’un même instant), jamais en octets.
// Un seul producteur et un seul consommateur, accès sérialisés par AccioSon.
typedef struct {
    uint64_t lues, muettes, ecourtees, ruptures;
    uint32_t pic;
} AccioMesuresSon;

typedef struct {
    float *pcm;
    uint32_t capacite, frequence, bloc, canaux;
    uint32_t debut, taille, minimum, duree;
    bool enLecture, raccord;
    float dernier[8];
    AccioMesuresSon mesures;
} AccioFluxSon;

// Plafond de sécurité, pas une cible de remplissage. Même borne que le profil
// CoreAudio de Punktfunk (audio/jitter.rs). Un groupe de paquets retardés doit
// pouvoir franchir le creux suivant, sans préremplir le son d’une liaison stable.
static inline uint32_t AccioCapaciteSon(uint32_t frequence, uint32_t bloc) {
    uint32_t limite = (uint32_t)((uint64_t)frequence * 180 / 1000);
    return limite > 4 * bloc ? limite : 4 * bloc;
}

static inline void AccioViderSon(AccioFluxSon *s) {
    s->debut = s->taille = s->duree = 0;
    s->minimum = s->capacite;
    s->enLecture = false;
    s->raccord = true;
    memset(s->dernier, 0, sizeof s->dernier);
}

static inline void AccioAvancerSon(AccioFluxSon *s, uint32_t n) {
    s->debut = (s->debut + n) % s->capacite;
    s->taille -= n;
}

static inline void AccioEcrireSon(AccioFluxSon *s, const float *source, uint32_t n) {
    uint32_t c = s->canaux;
    uint32_t libre = s->capacite - s->taille;
    if (n > libre) {
        uint32_t trop = n - libre;
        uint32_t ancien = trop < s->taille ? trop : s->taille;
        AccioAvancerSon(s, ancien);
        source += (size_t)(trop - ancien) * c;
        n -= trop - ancien;
        s->mesures.ecourtees += trop;
        s->raccord = true;
        s->minimum = 0;
    }
    uint32_t i = (s->debut + s->taille) % s->capacite;
    uint32_t avant = n < s->capacite - i ? n : s->capacite - i;
    memcpy(s->pcm + i * c, source, (size_t)avant * c * sizeof(float));
    memcpy(s->pcm, source + avant * c, (size_t)(n - avant) * c * sizeof(float));
    s->taille += n;
    if (s->taille > s->mesures.pic) s->mesures.pic = s->taille;
}

// Le profil de référence observe deux secondes de dérive et raccorde sur 2 ms.
// Ici le minimum après lecture mesure la réserve réellement restée inutilisée.
// On ne retire jamais un paquet sur la seule observation d’un pic de réception.
static inline void AccioLireSon(AccioFluxSon *s, float *sortie, uint32_t voulu) {
    uint32_t c = s->canaux;
    uint32_t fondu = s->frequence / 500;
    if (fondu > voulu) fondu = voulu;
    uint32_t retire = 0;
    if (s->duree >= 2 * s->frequence) {
        if (s->minimum >= 2 * s->bloc && s->taille >= voulu + s->bloc) retire = s->bloc;
        s->minimum = s->capacite;
        s->duree = 0;
    }
    uint32_t depart = s->debut;
    AccioAvancerSon(s, retire);
    s->mesures.ecourtees += retire;
    uint32_t n = voulu < s->taille ? voulu : s->taille;
    uint32_t avant = n < s->capacite - s->debut ? n : s->capacite - s->debut;
    memcpy(sortie, s->pcm + s->debut * c, (size_t)avant * c * sizeof(float));
    memcpy(sortie + avant * c, s->pcm, (size_t)(n - avant) * c * sizeof(float));
    if (retire || s->raccord) {
        uint32_t longueur = fondu < n ? fondu : n;
        for (uint32_t i = 0; i < longueur; ++i) {
            float t = (float)(i + 1) / longueur;
            for (uint32_t k = 0; k < c; ++k) {
                float ancien = s->raccord ? s->dernier[k] : s->pcm[((depart + i) % s->capacite) * c + k];
                sortie[i*c+k] = ancien + t * (sortie[i*c+k] - ancien);
            }
        }
        if (n) s->raccord = false;
    }
    AccioAvancerSon(s, n);
    if (n) {
        s->enLecture = true;
        memcpy(s->dernier, sortie + (n-1)*c, c * sizeof(float));
    }
    if (n < voulu) {
        memset(sortie + n*c, 0, (size_t)(voulu - n) * c * sizeof(float));
        if (s->enLecture) {
            ++s->mesures.ruptures;
            uint32_t longueur = fondu < voulu - n ? fondu : voulu - n;
            for (uint32_t i = 0; i < longueur; ++i) {
                float gain = 1 - (float)(i + 1) / longueur;
                for (uint32_t k = 0; k < c; ++k) sortie[(n+i)*c+k] = gain * s->dernier[k];
            }
            memset(s->dernier, 0, sizeof s->dernier);
            s->enLecture = false;
            s->raccord = true;
        }
        // Un silence peut aussi venir du PC au repos (DTX). Le compter sans
        // l’attribuer à une perte réseau.
        s->mesures.muettes += voulu - n;
    }
    s->mesures.lues += n;
    if (s->taille < s->minimum) s->minimum = s->taille;
    s->duree += voulu;
}
