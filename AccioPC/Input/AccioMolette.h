#pragma once

#include <math.h>

// Le geste choisit un axe avant l’envoi. Un cran vaut 120 unités.
static inline short AccioUnitesMolette(double points, double zoom, double *reste) {
    double total = points / fmax(zoom, 1) * 10 + *reste;
    short unites = (short)fmax(-32767, fmin(32767, trunc(total)));
    *reste = total - unites;
    return unites;
}

static const double AccioFinMolette = 40; // points par seconde

// Intégrale de la vitesse exponentielle, limitée à l’instant où le geste
// s’arrête. Le dernier pas couvre ainsi la même distance à toutes les cadences.
static inline double AccioPasMolette(double *vitesse, double secondes) {
    const double periode = .25;
    if (!(secondes > 0) || *vitesse == 0) return 0;
    double avant = fabs(*vitesse);
    double apres = avant * exp(-fmin(secondes, .05) / periode);
    double distance = fmax(0, avant - fmax(apres, AccioFinMolette)) * periode;
    double sens = copysign(1, *vitesse);
    *vitesse = apres > AccioFinMolette ? sens * apres : 0;
    return sens * distance;
}
