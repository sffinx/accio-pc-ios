#include "../../AccioPC/Input/AccioMolette.h"
#include <assert.h>
#include <stdio.h>

static void verifier_inertie(double depart, double zoom, int hz, int variable) {
    double v = depart, distance = 0, reste = 0;
    int total = 0, appels = 0;
    while (v != 0) {
        assert(++appels < 1000);
        double dt = 1.0 / hz;
        if (variable && appels % 3 == 0) dt *= 2;
        double avant = v;
        double pas = AccioPasMolette(&v, dt);
        assert(pas * depart > 0 && fabs(v) < fabs(avant));
        distance += pas;
        total += AccioUnitesMolette(pas, zoom, &reste);
        assert(fabs(reste) < 1);
    }
    double attendue = copysign((fabs(depart) - 40) * .25, depart);
    assert(fabs(distance - attendue) < 1e-8);
    assert(fabs(total + reste - attendue * 10 / zoom) < 1e-8);
}

int main(void) {
    double v = 900;
    assert(AccioPasMolette(&v, -.004) == 0 && v == 900);
    assert(AccioPasMolette(&v, 0) == 0 && v == 900);
    double temoin = v;
    assert(AccioPasMolette(&v, 1) == AccioPasMolette(&temoin, .05));
    double reste = 0;
    assert(AccioUnitesMolette(12, 1, &reste) == 120);
    assert(AccioUnitesMolette(-36, 3, &reste) == -120);
    assert(AccioUnitesMolette(.1, 2, &reste) == 0);
    assert(AccioUnitesMolette(.1, 2, &reste) == 1 && reste == 0);
    const int cadences[] = {30, 48, 60, 80, 90, 100, 120, 144};
    const double zooms[] = {1, 1.5, 2.75, 4, 8};
    const double vitesses[] = {-2400, -600, -161, 161, 600, 2400};
    unsigned tests = 0;
    for (unsigned i = 0; i < sizeof cadences / sizeof *cadences; ++i)
        for (unsigned j = 0; j < sizeof zooms / sizeof *zooms; ++j)
            for (unsigned k = 0; k < sizeof vitesses / sizeof *vitesses; ++k)
                for (int variable = 0; variable <= 1; ++variable) {
                    verifier_inertie(vitesses[k], zooms[j], cadences[i], variable);
                    ++tests;
                }
    printf("Défilement vérifié sur %u combinaisons de cadence, zoom et vitesse.\n", tests);
}
