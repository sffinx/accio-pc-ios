#pragma once
// Histogramme borné par fenêtre. Les percentiles sont des bornes hautes de classes en ms,
// jamais des percentiles exacts reconstruits depuis une moyenne. Aucun stockage par image.
#include <math.h>
#include <stdint.h>

// La vue peut être réduite puis agrandie par le zoom. Garder les pixels du flux
// dans la texture, indépendamment de la taille en points et de l’orientation.
static inline double AccioDimensionTexture(double source, double points, double echelle) {
    return isfinite(source) && source >= 1 ? ceil(source) : fmax(1, ceil(points * echelle));
}

static inline double AccioCadenceAffichage(double source, double maximum, int mouvementLocal) {
    return mouvementLocal ? maximum : fmin(source, maximum);
}

// Rappel Metal sans pixels. N'utiliser le temps restant que si la préparation
// et la soumission CPU mesurées tiennent avant l'échéance donnée par Metal.
// Les deux instants sont locaux et monotones. Zéro signifie « créneau fermé ».
static inline double AccioLimiteCreneau(double maintenant, double echeance, double cout) {
    if (!isfinite(maintenant) || !isfinite(echeance) || !isfinite(cout) || cout <= 0)
        return 0;
    return echeance - cout > maintenant ? echeance - cout : 0;
}

static inline int AccioCreneauValide(uint64_t attendu, uint64_t courant,
                                    double maintenant, double limite) {
    return attendu == courant && limite > 0 && maintenant < limite;
}

// Après une reprise, le PC peut n’envoyer qu’une image si le bureau est immobile.
// Une présentation refusée ne doit pas faire perdre cette unique image.
static inline int AccioReprendrePremiereImage(uint64_t numero, uint64_t dernier,
                                              int premiereConfirmee, int enAttente) {
    return !premiereConfirmee && !enAttente && numero == dernier;
}

// Deux horodatages du réassemblage, sur le même appareil. Une mesure absente
// ou un recul d’horloge ne doit pas produire un faux silence de plusieurs heures.
static inline double AccioIntervalleReassemblageMs(uint64_t avant, uint64_t apres) {
    if (!avant || apres < avant) return NAN;
    return (double)(apres - avant) / 1000000.0;
}

enum { AccioClassesDuree = 22 };
static const double AccioBornesDuree[AccioClassesDuree - 1] = {
    0.25, 0.5, 1, 2, 4, 8, 12, 16, 24, 32, 48, 64, 96, 128, 192, 256,
    384, 512, 768, 1024, 2048
};
typedef struct {
    uint64_t nombre;
    uint64_t classes[AccioClassesDuree];
    double somme;
    double maximum;
} AccioDistributionVideo;

static inline void AccioMesurerDuree(AccioDistributionVideo *d, double ms) {
    if (!isfinite(ms) || ms < 0) return;
    unsigned classe = 0;
    while (classe < AccioClassesDuree - 1 && ms > AccioBornesDuree[classe]) ++classe;
    ++d->classes[classe];
    ++d->nombre;
    d->somme += ms;
    if (ms > d->maximum) d->maximum = ms;
}

// NAN signifie « aucune mesure », et ne doit pas devenir un zéro dans le rapport.
static inline double AccioPercentileDuree(const AccioDistributionVideo *d, double quantile) {
    if (!d->nombre || !isfinite(quantile) || quantile <= 0 || quantile > 1) return NAN;
    uint64_t rang = (uint64_t)ceil(quantile * (double)d->nombre);
    uint64_t cumule = 0;
    for (unsigned i = 0; i < AccioClassesDuree; ++i) {
        cumule += d->classes[i];
        if (cumule >= rang) {
            double borne = i < AccioClassesDuree - 1 ? AccioBornesDuree[i] : d->maximum;
            return fmin(borne, d->maximum);
        }
    }
    return d->maximum;
}

// Les secondes viennent toutes de l'horloge monotone locale. Un long intervalle entre
// deux présentations n'est pas forcément un accroc : une source à 100 Hz sur 120 Hz
// doit naturellement laisser certains créneaux vides. On exige des pixels admissibles
// avant l'échéance ESTIMÉE du premier créneau manqué, ou une vraie présentation tardive
// par rapport à la cible fournie par CAMetalDisplayLink. Ne jamais additionner ces causes.
typedef struct {
    double ecart, retard;
    int valide, cibleManquee, creneauManque, accroc;
} AccioMesurePresentation;

static inline AccioMesurePresentation AccioEvaluerPresentation(
    double instant, double precedent, double cible, double echeance,
    double disponible, double periode, double margeRendu) {
    AccioMesurePresentation resultat = {0};
    if (!isfinite(instant) || instant <= 0 || !isfinite(periode) || periode <= 0)
        return resultat;
    if (isfinite(precedent) && precedent > 0 && instant > precedent)
        resultat.ecart = instant - precedent;
    if (!isfinite(cible) || cible <= 0 || !isfinite(echeance) || echeance <= 0 ||
        echeance > cible || !isfinite(margeRendu) || margeRendu < 0)
        return resultat;
    resultat.valide = 1;
    resultat.retard = fmax(0, instant - cible);
    double epsilon = fmax(1e-9, periode * 1e-6);
    resultat.cibleManquee = resultat.retard > .5 * periode + epsilon;
    double limite = precedent + periode - (cible - echeance) - margeRendu;
    resultat.creneauManque = resultat.ecart > 1.5 * periode + epsilon &&
        isfinite(disponible) && disponible > 0 && disponible <= limite;
    resultat.accroc = resultat.cibleManquee || resultat.creneauManque;
    return resultat;
}
