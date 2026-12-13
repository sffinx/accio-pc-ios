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

// Prendre la dernière image deux fois par période si la dalle offre ce multiple
// exact. Une arrivée de part et d’autre d’un top ne coûte plus une période entière.
// La fréquence du flux et la vitesse des gestes restent indépendantes de ce choix.
static inline double AccioCadencePreferee(double source, double maximum, int mouvementLocal) {
    if (mouvementLocal) return maximum;
    double doubleCadence = 2 * source;
    if (doubleCadence > 0 && doubleCadence <= maximum && fmod(maximum, doubleCadence) == 0) return doubleCadence;
    return fmin(source, maximum);
}

// Une demande de texture au plus. Pendant une attente, seule la dernière
// cible de l'écran reste utile. Une interruption invalide le tour en cours
// sans libérer la place avant le retour de nextDrawable.
typedef struct {
    int occupe, annule;
    double cible, libre;
} AccioTourSurface;

static inline int AccioDemanderSurface(AccioTourSurface *tour, double cible) {
    if (!isfinite(cible) || cible <= 0) return 0;
    if (tour->occupe) {
        if (cible > tour->cible) tour->cible = cible;
        return 0;
    }
    *tour = (AccioTourSurface){1, 0, cible, 0};
    return 1;
}

static inline void AccioAnnulerTour(AccioTourSurface *tour) {
    tour->annule = 1;
    tour->libre = 0;
}

// Si le rappel arrive pendant la conversion, ses pixels ont déjà été
// choisis pour la cible précédente. Rendre ce seul créneau au décodeur.
// Un rappel reçu pendant nextDrawable a déjà servi au choix des pixels.
static inline int AccioCloreTour(AccioTourSurface *tour, double soumise, double maintenant) {
    int ouvrir = tour->occupe && !tour->annule && isfinite(soumise) && soumise > 0 &&
        isfinite(maintenant) && maintenant > 0 && tour->cible > soumise && tour->cible > maintenant;
    tour->occupe = 0;
    if (ouvrir) {
        tour->libre = tour->cible;
        tour->cible = soumise;
    }
    return ouvrir;
}

typedef enum { AccioFileDirecte, AccioFileEnRetard, AccioFileRafale } AccioEtatFile;

// Une unité complète doit réellement suivre. Un âge important ou une
// lecture impossible ne prouvent pas qu'une autre image soit disponible.
static inline AccioEtatFile AccioEtatAuRetrait(int lectureOK, uint32_t attente,
                                             double ageMs, double periodeMs) {
    if (!lectureOK || !isfinite(ageMs) || ageMs < 0 ||
        !isfinite(periodeMs) || periodeMs <= 0) return AccioFileEnRetard;
    if (attente) return AccioFileRafale;
    return ageMs >= periodeMs ? AccioFileEnRetard : AccioFileDirecte;
}

typedef struct { double dernier, precedent, ancien; } AccioCoutsRendu;

static inline void AccioNoterCout(AccioCoutsRendu *couts, double secondes) {
    *couts = (AccioCoutsRendu){secondes, couts->dernier, couts->precedent};
}

// En rafale, vérifier un cycle des trois surfaces. Le seul dernier coût
// sous-estime le travail quand l'attente de texture alterne avec un accès libre.
static inline double AccioBudgetRendu(AccioCoutsRendu couts, AccioEtatFile file, int rappelsDoubles) {
    if (file == AccioFileDirecte) return couts.dernier;
    if (file != AccioFileRafale || rappelsDoubles ||
        !(couts.dernier > 0 && couts.precedent > 0 && couts.ancien > 0)) return 0;
    return fmax(couts.dernier, fmax(couts.precedent, couts.ancien));
}

// Le rappel n'avait aucun pixel à soumettre. Seule la première arrivée
// peut encore l'utiliser, sans conserver une texture ni retarder le décodage.
static inline int AccioArriveeEntreRappels(AccioTourSurface *tour, double maintenant,
                                         double coutRendu) {
    double cible = tour->libre;
    tour->libre = 0;
    if (tour->occupe || !isfinite(cible) || cible <= tour->cible ||
        !isfinite(maintenant) || maintenant <= 0 ||
        !isfinite(coutRendu) || coutRendu <= 0 || maintenant + coutRendu >= cible) return 0;
    return AccioDemanderSurface(tour, cible);
}

static inline int AccioSurfaceValide(AccioTourSurface tour, uint64_t generation, uint64_t actuelle) {
    return tour.occupe && !tour.annule && generation == actuelle;
}

// Deux images successives viennent d'arriver entre deux choix. Un seul report
// est possible, uniquement si les deux images sont encore fraîches. Lors d'un
// rattrapage, d'un saut de numéro ou d'un rafraîchissement manqué, rester en direct.
static inline int AccioDeuxImagesFraiches(uint64_t dernier, uint64_t avant, uint64_t apres,
                                          double age, double intervalle, double periode) {
    return dernier && avant > dernier && avant - dernier == 1 && apres > avant && apres - avant == 1 &&
        isfinite(periode) && periode > 0 && age >= 0 && age <= periode &&
        intervalle > 0 && intervalle <= 1.5 * periode;
}

static inline int AccioAbsenceAffichage(int visible, double maintenant, double reference,
                                        double debutDecodage, double dernierDecodage, double periode) {
    return visible && debutDecodage > 0 && reference > 0 &&
        maintenant - reference >= 2 && dernierDecodage - debutDecodage >= 2 &&
        maintenant - dernierDecodage < fmax(.25, 4 * periode);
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

typedef enum {
    AccioPresentationStandard, AccioPresentationImmediate, AccioPresentationRetiree
} AccioModePresentation;

// UIKit peut avancer la composition d’une période, au prix d’un délai plus
// court pour préparer l’image. Une fenêtre de 20 mesures au minimum permet
// de séparer les 5 % les plus lents. Ne jamais alterner à chaque seconde.
static inline AccioModePresentation AccioModeSuivant(AccioModePresentation mode, double periodeMs,
        const AccioDistributionVideo *rendu, const AccioDistributionVideo *preparation,
        const AccioDistributionVideo *affichage, uint64_t abandons) {
    if (mode == AccioPresentationRetiree || !isfinite(periodeMs) || periodeMs <= 0 ||
        preparation->nombre < 20 || rendu->nombre < 20) return mode;
    int surcharge = AccioPercentileDuree(preparation, .95) >= periodeMs;
    int attente = AccioPercentileDuree(rendu, .95) >= periodeMs;
    if (mode == AccioPresentationImmediate) {
        // Une attente de surface seule ne mesure pas la complexité du rendu.
        return surcharge || (attente && abandons) ? AccioPresentationRetiree : mode;
    }
    if (surcharge || attente || abandons || affichage->nombre < 20) return mode;
    return affichage->somme > periodeMs * affichage->nombre ? AccioPresentationImmediate : mode;
}

// Les secondes viennent toutes de l'horloge monotone locale. Un long intervalle entre
// deux présentations n'est pas forcément un accroc : une source à 100 Hz sur 120 Hz
// doit naturellement laisser certains créneaux vides. On exige des pixels admissibles
// avant l'échéance ESTIMÉE du premier créneau manqué, ou une vraie présentation tardive
// par rapport à la cible fournie par l’écran. Ne jamais additionner ces causes.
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
