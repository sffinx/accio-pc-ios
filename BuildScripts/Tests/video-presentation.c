#include "../../AccioPC/Stream/AccioMesuresVideo.h"
#include <assert.h>
#include <stdio.h>

static int scenarios;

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

int main(void) {
    // Une attente longue ne crée aucune file de demandes. Après la suspension
    // et sur un bureau immobile, aucun retrait de texture inutile.
    int enCours = 0;
    assert(!AccioDemanderSurface(&enCours, 0, 1));
    assert(!AccioDemanderSurface(&enCours, 1, 0));
    assert(AccioDemanderSurface(&enCours, 1, 1));
    for (int i = 0; i < 120; ++i) assert(!AccioDemanderSurface(&enCours, 1, 1));
    enCours = 0;
    assert(AccioDemanderSurface(&enCours, 1, 1));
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
    assert(AccioCadenceAffichage(60, 120, 0) == 60);
    assert(AccioCadenceAffichage(60, 120, 1) == 120);
    assert(AccioCadenceAffichage(120, 60, 1) == 60);
    assert(AccioCadenceAffichage(90, 120, 0) == 90);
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

    printf("Présentation : %d scénarios analytiques du code de production validés.\n", scenarios);
    return 0;
}
