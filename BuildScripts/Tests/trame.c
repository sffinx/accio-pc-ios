#include "../../AccioPC/Utility/BureauTrame.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void verifier(int w, int h, int clair) {
    BureauStop fond[] = {{{24.f/255,32.f/255,28.f/255,1},0}, {{15.f/255,21.f/255,18.f/255,1},1}};
    if (clair) {
        for (int i = 0; i < 2; ++i)
            for (int c = 0; c < 3; ++c) fond[i].v[c] = 1 - fond[i].v[c];
    }
    BureauTable table;
    BureauPreparerTable(&table, fond, 2);
    uint8_t a[4096*4], b[4096*4];
    assert(w <= 4096);
    int unis = 0, maximum = 0;
    for (int y = 0; y < h; ++y) {
        BureauTracerLigne(&table, BureauAxe, w, y, 0, 0, 0, h, a);
        double total = 0;
        double ideal = 255 * (fond[0].v[1] + (fond[1].v[1]-fond[0].v[1])*(y+.5)/h);
        int uniforme = 1;
        for (int x = 0; x < w; ++x) {
            assert(a[4*x+3] == 255);
            total += a[4*x+1];
            if (a[4*x+1] != a[1]) uniforme = 0;
        }
        assert(fabs(total / w - ideal) < 0.05);
        unis = uniforme ? unis+1 : 0;
        if (maximum < unis) maximum = unis;
    }
    assert(maximum < 10);
    BureauStop halo[] = {{{.03f,.20f,.1f,.22f},0}, {{.01f,.04f,.02f,.06f},.5f}, {{0},1}};
    BureauPreparerTable(&table, halo, 3);
    for (int forme = BureauAxe; forme <= BureauAngle; ++forme) {
        for (int y = 0; y < h; y += 13) {
            BureauTracerLigne(&table, forme, w, y, w*.5f,h*.5f,w*.5f,h*.5f,a);
            BureauTracerLigne(&table, forme, w, y, w*.5f,h*.5f,w*.5f,h*.5f,b);
            assert(memcmp(a,b,w*4)==0);
            for (int x = 0; x < w; ++x) {
                for (int c = 0; c < 3; ++c) assert(a[4*x+c] <= a[4*x+3]);
                if (forme == BureauRayon) {
                    int d = a[4*x+3] - a[4*(w-1-x)+3];
                    assert(d >= -1 && d <= 1);
                    if (y == 0 && x == 0) assert(a[3]==0);
                }
            }
        }
    }
    printf("%d x %d, %s, lignes uniformes successives au maximum : %d\n",
           w,h,clair ? "clair":"sombre", maximum);
}

int main(void) {
    const int tailles[][2]={{750,1334},{1179,2556},{1290,2796},{2048,2732}};
    for (int i=0; i<4; ++i) for (int clair=0; clair<2; ++clair) {
        verifier(tailles[i][0], tailles[i][1], clair);
        verifier(tailles[i][1], tailles[i][0], clair);
    }
    return 0;
}
