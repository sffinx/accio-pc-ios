#include "../../AccioPC/Stream/AccioMesuresVideo.h"
#include <assert.h>
#include <stdio.h>

static int scenarios;

// Une image disponible juste après un top, la suivante juste avant le prochain.
// Simuler la place unique du présentateur, sans rejouer une image sur un top vide.
static int soumissions(double source, double cadence, double phase) {
    int total = 0, prochaine = 0;
    for (int top = 0; top <= (int)cadence + 1; ++top) {
        int avant = prochaine;
        while (prochaine < (int)source) {
            double arrivee = (prochaine + phase + (prochaine % 2 ? -.10 : .10)) / source;
            if (arrivee > top / cadence) break;
            ++prochaine;
        }
        if (prochaine > avant) ++total;
    }
    return total;
}

static void arrivees_irregulieres(double source, double maximum) {
    double cadence = AccioCadencePreferee(source, maximum, 0);
    int anciennes = 0, nouvelles = 0;
    for (int i = 0; i < 100; ++i) {
        double phase = (i + .5) / 100;
        anciennes += soumissions(source, source, phase);
        nouvelles += soumissions(source, cadence, phase);
    }
    assert(anciennes < nouvelles && nouvelles == 100 * (int)source);
    ++scenarios;
}

static void cadence_sans_accroc(double source_hz, double ecran_hz, int variable) {
    double cible = 10, precedente = 0, prochaine_image = 10.001;
    unsigned affichees = 0;
    for (unsigned i = 0; i < 1200; ++i) {
        // Des intervalles à 60 et 120 Hz : la période utilisée appartient à la cible
        // concernée, pas à une ancienne période minimale observée à 120 Hz.
        double periode = variable ? 1.0 / (i % 5 < 3 ? 120 : 60) : 1.0 / ecran_hz;
        cible += periode;
        double avance = .1 * periode, marge = .08 * periode;
        double echeance = cible - avance;
        double disponible = 0;
        while (prochaine_image <= echeance - marge) {
            if (!disponible) disponible = prochaine_image;
            prochaine_image += 1.0 / source_hz;
        }
        if (!disponible) continue;
        AccioMesurePresentation m = AccioEvaluerPresentation(cible, precedente,
            cible, echeance, disponible, periode, marge);
        if (m.accroc) fprintf(stderr, "Accroc inattendu : source %.0f écran %.0f variable %d i %u gap %.6f période %.6f ready %.6f ancien %.6f cible %.6f\n",
            source_hz, ecran_hz, variable, i, m.ecart, periode, disponible, precedente, cible);
        assert(m.valide && !m.cibleManquee && !m.creneauManque && !m.accroc);
        precedente = cible;
        ++affichees;
    }
    assert(affichees > 300);
    ++scenarios;
}

static void surface_unique(void) {
    AccioTourSurface tour = {0};
    assert(!AccioDemanderSurface(&tour, NAN));
    assert(!AccioDemanderSurface(&tour, 0));
    assert(!AccioSurfaceValide(tour, 0, 0));
    assert(AccioDemanderSurface(&tour, 1));
    assert(AccioSurfaceValide(tour, 0, 0));
    assert(!AccioSurfaceValide(tour, 0, 1));
    ++scenarios;

    // Même si une acquisition couvre plusieurs rappels, aucune deuxième
    // demande n'est lancée et la seule cible retenue reste la plus récente.
    for (int i = 1; i <= 120; ++i) {
        double cible = 1 + i / 120.0;
        assert(!AccioDemanderSurface(&tour, cible));
        assert(!AccioDemanderSurface(&tour, cible - .1));
        assert(tour.cible == cible && AccioSurfaceValide(tour, 7, 7));
    }
    ++scenarios;

    // Une reprise, même dans la même génération, ne réactive pas la
    // texture obtenue alors que l'application n'était plus visible.
    AccioAnnulerTour(&tour);
    assert(!AccioDemanderSurface(&tour, 3));
    assert(!AccioSurfaceValide(tour, 7, 7));
    tour.occupe = 0;
    assert(!AccioSurfaceValide(tour, 7, 7));
    assert(AccioDemanderSurface(&tour, 4));
    assert(tour.cible == 4 && AccioSurfaceValide(tour, 8, 8));
    ++scenarios;
}

static void arrivee_entre_rappels(void) {
    // Horloge en secondes, sans délai fixe ni hypothèse sur le matériel.
    const double cadences[] = {24, 30, 50, 60, 80, 90, 100, 120, 144, 240};
    for (unsigned i = 0; i < sizeof(cadences) / sizeof(*cadences); ++i) {
        double p = 1.0 / cadences[i];
        AccioTourSurface tour = {0};
        assert(!AccioArriveeEntreRappels(&tour, 1, p / 4));
        tour.libre = 1 + p;
        assert(AccioArriveeEntreRappels(&tour, 1 + p / 2, p / 4));
        assert(AccioSurfaceValide(tour, 4, 4) && tour.cible == 1 + p);
        assert(!AccioArriveeEntreRappels(&tour, 1 + p / 2, p / 4));
        tour.occupe = 0;
        tour.libre = 1 + p;
        assert(!AccioArriveeEntreRappels(&tour, 1 + p / 2, p / 4));
        tour.libre = 2 + p;
        assert(!AccioArriveeEntreRappels(&tour, 2 + .75 * p, .5 * p));
        assert(!tour.occupe && !tour.libre);
        tour.libre = 3 + p;
        AccioCoutsRendu courts = {p/4, p/4, p/4};
        assert(!AccioArriveeEntreRappels(&tour, 3, AccioBudgetRendu(courts, AccioFileEnRetard, 0)));
        assert(!AccioArriveeEntreRappels(&tour, 3, p / 4));
        tour.libre = 4 + p;
        AccioAnnulerTour(&tour);
        assert(!AccioArriveeEntreRappels(&tour, 4, p / 4));
        assert(AccioDemanderSurface(&tour, 5 + p));
        assert(AccioSurfaceValide(tour, 5, 5));
        ++scenarios;
    }
    AccioTourSurface tour = {0};
    const double absents[] = {0, -1, NAN, INFINITY};
    for (unsigned i = 0; i < sizeof(absents) / sizeof(*absents); ++i) {
        tour.libre = 10;
        assert(!AccioArriveeEntreRappels(&tour, 9, absents[i]));
        tour.libre = 10;
        assert(!AccioArriveeEntreRappels(&tour, absents[i], .005));
    }
    tour.libre = 10;
    assert(!AccioArriveeEntreRappels(&tour, 9.5, .5));
    ++scenarios;
}

static void reprise_en_rafale(void) {
    assert(AccioEtatAuRetrait(0, 5, 0, 10) == AccioFileEnRetard);
    assert(AccioEtatAuRetrait(1, 5, NAN, 10) == AccioFileEnRetard);
    assert(AccioEtatAuRetrait(1, 0, 10, 10) == AccioFileEnRetard);
    assert(AccioEtatAuRetrait(1, 0, 9, 10) == AccioFileDirecte);
    assert(AccioEtatAuRetrait(1, 1, 0, 10) == AccioFileRafale);
    assert(AccioEtatAuRetrait(1, 9, 30, 10) == AccioFileRafale);
    ++scenarios;

    const double cadences[] = {24, 30, 50, 60, 80, 90, 100, 120, 144, 240};
    for (unsigned i = 0; i < sizeof(cadences)/sizeof(*cadences); ++i) {
        double p = 1 / cadences[i];
        AccioCoutsRendu couts = {0};
        AccioTourSurface tour = {0};
        AccioNoterCout(&couts, 2*p);
        AccioNoterCout(&couts, p/4);
        assert(!AccioBudgetRendu(couts, AccioFileRafale, 0));
        AccioNoterCout(&couts, p/8);
        assert(AccioBudgetRendu(couts, AccioFileDirecte, 0) == p/8);
        tour.libre = 1 + p;
        assert(!AccioArriveeEntreRappels(&tour, 1, AccioBudgetRendu(couts, AccioFileRafale, 0)));
        AccioNoterCout(&couts, p/8);
        assert(!AccioBudgetRendu(couts, AccioFileRafale, 1));
        assert(AccioBudgetRendu(couts, AccioFileDirecte, 1) == p/8);
        double cout = AccioBudgetRendu(couts, AccioFileRafale, 0);
        assert(cout == p/4);
        tour.libre = 2 + p;
        assert(AccioArriveeEntreRappels(&tour, 2 + p/2, cout));
        assert(!AccioArriveeEntreRappels(&tour, 2 + p/2, cout));
        AccioAnnulerTour(&tour);
        assert(!AccioSurfaceValide(tour, 3, 3));
        AccioNoterCout(&couts, NAN);
        assert(!AccioBudgetRendu(couts, AccioFileRafale, 0));
        ++scenarios;
    }
}

int main(void) {
    surface_unique();
    arrivee_entre_rappels();
    reprise_en_rafale();
    // Deux arrivées voisines, avec et sans intervalle vide au tour suivant.
    // Si une troisième arrive avant la sélection, la première a été remplacée.
    for (int hz = 30; hz <= 120; hz *= 2) {
        double pas = 1.0 / hz;
        assert(AccioDeuxImagesFraiches(9, 10, 11, .8*pas, pas, pas));
        assert(AccioDeuxImagesFraiches(9, 10, 11, .4*pas, pas/2, pas));
        assert(!AccioDeuxImagesFraiches(9, 11, 12, .8*pas, pas, pas));
        assert(!AccioDeuxImagesFraiches(9, 10, 12, .8*pas, pas, pas));
        assert(!AccioDeuxImagesFraiches(9, 10, 11, 1.01*pas, pas, pas));
        assert(!AccioDeuxImagesFraiches(9, 10, 11, .8*pas, 2*pas, pas));
        assert(!AccioDeuxImagesFraiches(9, 10, 11, .8*pas, 0, pas));
        assert(!AccioDeuxImagesFraiches(9, 10, 11, NAN, pas, pas));
        assert(!AccioDeuxImagesFraiches(0, 1, 2, .8*pas, pas, pas));
        assert(!AccioDeuxImagesFraiches(UINT64_MAX, 0, 1, .2*pas, pas, pas));
        ++scenarios;
    }
    // Le décodeur peut continuer pendant que l’application est inactive.
    assert(!AccioAbsenceAffichage(0, 13, 10, 9, 12.99, 1./60));
    assert(!AccioAbsenceAffichage(1, 13, 12, 9, 12.99, 1./60));
    assert(!AccioAbsenceAffichage(1, 13, 10, 9, 11, 1./60));
    assert(AccioAbsenceAffichage(1, 13, 10, 9, 12.99, 1./60));
    ++scenarios;
    // Bureau immobile à la reprise : une seule image arrive, son drawable est abandonné.
    assert(AccioReprendrePremiereImage(42, 42, 0, 0));
    assert(!AccioReprendrePremiereImage(42, 42, 1, 0));
    assert(!AccioReprendrePremiereImage(42, 43, 0, 0));
    assert(!AccioReprendrePremiereImage(42, 42, 0, 1));
    assert(isnan(AccioIntervalleReassemblageMs(0, 123)));
    assert(isnan(AccioIntervalleReassemblageMs(123, 0)));
    assert(isnan(AccioIntervalleReassemblageMs(123, 122)));
    assert(AccioIntervalleReassemblageMs(123, 123) == 0);
    uint64_t t = UINT64_C(1700000000000000000);
    assert(AccioIntervalleReassemblageMs(t, t + 92500000) == 92.5);
    ++scenarios;
    assert(AccioDimensionTexture(2442, 430, 3) == 2442);
    assert(AccioDimensionTexture(2442, 932, 3) == 2442);
    assert(AccioDimensionTexture(2160, 1024, 2) == 2160);
    assert(AccioDimensionTexture(1920, 768, 2) == 1920);
    assert(AccioDimensionTexture(NAN, 390, 3) == 1170);
    assert(AccioDimensionTexture(0, 0, 2) == 1);
    assert(AccioCadencePreferee(60, 120, 0) == 120);
    assert(AccioCadencePreferee(60, 120, 1) == 120);
    assert(AccioCadencePreferee(120, 60, 1) == 60);
    assert(AccioCadencePreferee(120, 120, 0) == 120);
    assert(AccioCadencePreferee(60, 60, 0) == 60);
    assert(AccioCadencePreferee(90, 120, 0) == 90);
    assert(AccioCadencePreferee(30, 120, 1) == 120);
    assert(AccioCadencePreferee(30, 120, 0) == 60);
    assert(AccioCadencePreferee(24, 120, 0) == 24);
    arrivees_irregulieres(60, 120);
    arrivees_irregulieres(30, 60);
    ++scenarios;
    for (unsigned source = 0; source < 3; ++source) {
        const double frequences[] = {60, 100, 120};
        cadence_sans_accroc(frequences[source], 60, 0);
        cadence_sans_accroc(frequences[source], 120, 0);
        cadence_sans_accroc(frequences[source], 120, 1);
    }
    const double p = 1.0 / 120, marge = p * .1, avance = p * .1;

    // Des pixels étaient prêts pour un créneau réellement attendu à 120 Hz.
    // Une sélection tardive du client laisse passer deux créneaux, puis atteint la
    // nouvelle cible : retard à la cible nul, mais gap admissible bien détecté.
    AccioMesurePresentation m = AccioEvaluerPresentation(10 + 3*p, 10,
        10 + 3*p, 10 + 3*p - avance, 10 + .2*p, p, marge);
    assert(m.valide && !m.cibleManquee && m.creneauManque && m.accroc == 1);
    assert(fabs(m.ecart - 3*p) < 1e-10);
    ++scenarios;

    // Un drawable soumis rate sa cible. Il peut aussi créer un gap : compter une
    // seule image en accroc, tout en conservant les deux indices diagnostiques.
    m = AccioEvaluerPresentation(10 + 2*p, 10,
        10 + p, 10 + p - avance, 10 + .2*p, p, marge);
    assert(m.cibleManquee && m.creneauManque && m.accroc == 1);
    assert(fabs(m.retard - p) < 1e-10);
    ++scenarios;

    // Une source variable, ou un bureau immobile durant longtemps, ne disposait
    // d'aucune nouvelle image pour le premier créneau après la dernière image.
    m = AccioEvaluerPresentation(20, 10, 20, 20 - avance, 20 - 2*avance, p, marge);
    assert(m.valide && m.ecart == 10 && !m.accroc);
    ++scenarios;

    // Sans horodatage d'admission, ne pas inventer de preuve d'un gap admissible.
    m = AccioEvaluerPresentation(10 + 3*p, 10, 10 + 3*p,
        10 + 3*p - avance, 0, p, marge);
    assert(m.valide && !m.accroc);
    m = AccioEvaluerPresentation(10 + 3*p, 10, 10 + 3*p,
        10 + 3*p - avance, NAN, p, marge);
    assert(m.valide && !m.accroc);
    ++scenarios;

    // Callback ancien livré après un callback plus récent : aucun écart négatif
    // ni faux créneau manqué. La mesure de retard propre à sa cible reste valide.
    m = AccioEvaluerPresentation(10 + p, 10 + 2*p,
        10 + p, 10 + p - avance, 10, p, marge);
    assert(m.valide && m.ecart == 0 && !m.accroc);
    ++scenarios;

    // Une cible effectivement espacée par le système ne prouve pas qu'il existait
    // deux cibles intermédiaires. Le gap reste visible ; le compteur n'en invente pas.
    // Un blocage du fil principal et une baisse de cadence peuvent être indiscernables
    // avec cette seule API : tick_hz, rx/disp et traces sont requis pour les distinguer.
    m = AccioEvaluerPresentation(10 + 3*p, 10,
        10 + 3*p, 10 + 3*p - avance, 10 + .2*p, 3*p, marge);
    assert(m.valide && !m.accroc && fabs(m.ecart - 3*p) < 1e-10);
    ++scenarios;

    // Une durée absente/aberrante ne devient jamais une présentation valide.
    m = AccioEvaluerPresentation(0, 10, 10, 9.99, 9.98, p, marge);
    assert(!m.valide && !m.accroc);
    m = AccioEvaluerPresentation(10, 9, 10, 9.99, 9.98, 0, marge);
    assert(!m.valide && !m.accroc);
    m = AccioEvaluerPresentation(10, 9, 10, 9.99, 9.98, p, NAN);
    assert(!m.valide && !m.accroc);
    m = AccioEvaluerPresentation(10, 9, 10, 10.01, 9.98, p, marge);
    assert(!m.valide && !m.accroc);
    ++scenarios;

    // Rappel reçu pendant la conversion de la précédente. Le créneau rendu
    // reste soumis au budget mesuré et ne peut pas servir deux fois.
    for (int hz = 60; hz <= 120; hz += 30) {
        double pas = 1.0 / hz;
        AccioTourSurface s = {0};
        assert(AccioDemanderSurface(&s, 1));
        assert(!AccioDemanderSurface(&s, 1 + pas));
        assert(AccioCloreTour(&s, 1, 1 + .1*pas));
        assert(!s.occupe && s.libre == 1 + pas && s.cible == 1);
        assert(AccioArriveeEntreRappels(&s, 1 + .2*pas, .5*pas));
        assert(!AccioArriveeEntreRappels(&s, 1 + .3*pas, .5*pas));
        assert(!AccioCloreTour(&s, 1 + pas, 1 + .6*pas));
        ++scenarios;

        assert(AccioDemanderSurface(&s, 2));
        assert(!AccioDemanderSurface(&s, 2 + pas));
        assert(!AccioDemanderSurface(&s, 2 + 2*pas));
        assert(AccioCloreTour(&s, 2, 2 + pas));
        assert(s.libre == 2 + 2*pas);
        assert(!AccioArriveeEntreRappels(&s, 2 + 1.7*pas, .5*pas));
        assert(!s.occupe && !s.libre);
        ++scenarios;

        // Acquisition de surface en attente, envoi annulé, expiration,
        // changement de génération, clôture livrée deux fois.
        for (int cas = 0; cas < 4; ++cas) {
            assert(AccioDemanderSurface(&s, 3));
            assert(!AccioDemanderSurface(&s, 3 + pas));
            if (cas == 3) AccioAnnulerTour(&s);
            double envoyee = cas == 0 ? 3 + pas : cas == 1 ? 0 : 3;
            assert(!AccioCloreTour(&s, envoyee, cas == 2 ? 3 + pas : 3));
            assert(!AccioCloreTour(&s, 3, 3));
            assert(!s.occupe && !s.libre);
            ++scenarios;
        }

        double ms = pas * 1000;
        AccioDistributionVideo rapide = {0}, lente = {0}, ecran = {0};
        AccioModePresentation normal = AccioPresentationStandard, actif = AccioPresentationImmediate;
        for (int i = 0; i < 19; ++i) {
            AccioMesurerDuree(&rapide, ms / 4);
            AccioMesurerDuree(&lente, ms * 1.1);
            AccioMesurerDuree(&ecran, ms * 2);
        }
        assert(AccioModeSuivant(normal, ms, &rapide, &rapide, &ecran, 0) == normal);
        AccioMesurerDuree(&rapide, ms / 4);
        AccioMesurerDuree(&lente, ms * 1.1);
        AccioMesurerDuree(&ecran, ms * 2);
        assert(AccioModeSuivant(normal, ms, &rapide, &rapide, &ecran, 0) == actif);
        assert(AccioModeSuivant(normal, ms, &lente, &rapide, &ecran, 0) == normal);
        assert(AccioModeSuivant(normal, ms, &rapide, &rapide, &ecran, 1) == normal);
        assert(AccioModeSuivant(normal, ms, &rapide, &rapide, &rapide, 0) == normal);
        assert(AccioModeSuivant(normal, NAN, &rapide, &rapide, &ecran, 0) == normal);
        ++scenarios;
        assert(AccioModeSuivant(actif, ms, &lente, &rapide, &ecran, 0) == actif);
        assert(AccioModeSuivant(actif, ms, &lente, &rapide, &ecran, 1) == AccioPresentationRetiree);
        assert(AccioModeSuivant(actif, ms, &lente, &lente, &ecran, 0) == AccioPresentationRetiree);
        assert(AccioModeSuivant(AccioPresentationRetiree, ms, &rapide, &rapide, &ecran, 0) ==
               AccioPresentationRetiree);
        ++scenarios;
    }

    printf("Présentation : %d scénarios analytiques du code de production validés.\n", scenarios);
    return 0;
}
