#pragma once
#include <stdint.h>

// Copie de valeurs uniquement. Le rappel Metal ne conserve ni pixels ni objets.
typedef struct {
    uint64_t numero, pts, generation;
    double session, retrait, decodage, soumission, affichage, cible, echeance;
    double ecart, disponible, marge;
    int recue, decodee, cibleManquee, creneauManque;
} AccioTraceVideo;

enum { AccioCapaciteTraces = 64 };
typedef struct {
    AccioTraceVideo image;
    int64_t instant;
} AccioEchantillonVideo;

typedef struct {
    uint64_t total;
    AccioEchantillonVideo traces[AccioCapaciteTraces];
} AccioTracesVideo;

// L'appelant synchronise les écritures et la copie du journal. Les séquences
// commencent à 1 et identifient les mêmes échantillons entre deux rapports.
static inline void AccioNoterTrace(AccioTracesVideo *journal, AccioTraceVideo image, int64_t instant) {
    journal->traces[journal->total % AccioCapaciteTraces] = (AccioEchantillonVideo){image, instant};
    ++journal->total;
}

static inline uint64_t AccioDebutTraces(const AccioTracesVideo *journal) {
    return journal->total > AccioCapaciteTraces ? journal->total - AccioCapaciteTraces : 0;
}
