// Tramage spatial fixe. Le même seuil sur les quatre composantes maintient RVB <= alpha.
#pragma once
#include <math.h>
#include <stdint.h>
#include <stddef.h>

typedef struct { float v[4]; float position; } BureauStop;
enum { BureauResol = 4096 };
typedef struct { uint16_t rgba[BureauResol + 1][4]; } BureauTable;
typedef enum { BureauAxe, BureauRayon, BureauAngle } BureauForme;

static inline void BureauPreparerTable(BureauTable *table, const BureauStop *stops, size_t count) {
    size_t i = 1;
    for (int n = 0; n <= BureauResol; ++n) {
        float t = (float)n / BureauResol;
        while (i + 1 < count && t > stops[i].position) ++i;
        const BureauStop *a = &stops[i-1], *b = &stops[i];
        float intervalle = b->position - a->position;
        float f = intervalle > 0 ? (t - a->position) / intervalle : (t >= b->position);
        f = fminf(1, fmaxf(0, f));
        for (int c = 0; c < 4; ++c) {
            float v = a->v[c] + (b->v[c] - a->v[c]) * f;
            table->rgba[n][c] = (uint16_t)(fminf(1, fmaxf(0, v)) * 65280.f + 0.5f);
        }
    }
}

// Coordonnées en pixels physiques, échantillonnées au centre du pixel.
// Les rayons sont indépendants sur X et Y pour conserver les ellipses après rotation.
static inline void BureauTracerLigne(const BureauTable *table, BureauForme forme, int w, int y,
                                     float cx, float cy, float dx, float dy, uint8_t *ligne) {
    float py = (float)y + 0.5f - cy;
    float inv = 1.f / fmaxf(dx*dx + dy*dy, 0.000001f);
    float ax = 1.f / fmaxf(fabsf(dx), 0.001f);
    float ay = py / fmaxf(fabsf(dy), 0.001f);
    float angle = forme == BureauAngle ? atan2f(dy, dx) : 0;
    for (int x = 0; x < w; ++x) {
        float px = (float)x + 0.5f - cx;
        float t;
        if (forme == BureauRayon) {
            t = sqrtf((px * ax) * (px * ax) + ay * ay);
        } else if (forme == BureauAngle) {
            t = (atan2f(py, px) - angle) * 0.15915494309f;
            t -= floorf(t);
        } else {
            t = (px * dx + py * dy) * inv;
        }
        int n = (int)(fminf(1, fmaxf(0, t)) * BureauResol + 0.5f);
        // Bruit de gradient entrelacé à phase fixe. Aucun aléa entre deux images.
        unsigned phase = (4398u * (unsigned)x + 383u * (unsigned)y) & 65535u;
        unsigned seuil = ((phase * 13563u) >> 16) & 255u;
        for (int c = 0; c < 4; ++c) {
            ligne[4*x+c] = (uint8_t)((table->rgba[n][c] + seuil) >> 8);
        }
    }
}
