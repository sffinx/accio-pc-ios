#include "../../AccioPC/Stream/AccioMesuresVideo.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    AccioDistributionVideo d = {0};
    assert(isnan(AccioPercentileDuree(&d, .95)));
    AccioMesurerDuree(&d, NAN);
    AccioMesurerDuree(&d, INFINITY);
    AccioMesurerDuree(&d, -1);
    assert(d.nombre == 0);
    for (unsigned i = 1; i <= 100; ++i) AccioMesurerDuree(&d, i);
    assert(d.nombre == 100 && d.maximum == 100 && d.somme == 5050);
    assert(AccioPercentileDuree(&d, .50) == 64);
    assert(AccioPercentileDuree(&d, .95) == 96);
    assert(AccioPercentileDuree(&d, .99) == 100);
    assert(isnan(AccioPercentileDuree(&d, 0)));
    assert(isnan(AccioPercentileDuree(&d, NAN)));
    assert(isnan(AccioPercentileDuree(&d, 1.01)));
    d = (AccioDistributionVideo){0};
    AccioMesurerDuree(&d, 0);
    assert(AccioPercentileDuree(&d, .95) == 0);
    AccioMesurerDuree(&d, 3000);
    assert(AccioPercentileDuree(&d, 1) == 3000);
    d = (AccioDistributionVideo){0};
    for (unsigned i = 0; i < 7200; ++i) AccioMesurerDuree(&d, 1000.0 / 120.0);
    assert(fabs(d.somme / d.nombre - 1000.0 / 120.0) < 1e-8);
    assert(fabs(AccioPercentileDuree(&d, .95) - 1000.0 / 120.0) < 1e-8);
    puts("Vidéo : distributions bornées, précision, inconnues et longues pauses vérifiées.");
}
