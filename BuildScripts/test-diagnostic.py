"""Teste les calculs et le stockage de production du diagnostic, sans réimplémentation.

Les calculs C s'exécutent aussi sous Linux. Les tests de concurrence, de JSON et
de conservation Objective-C demandent Foundation sur macOS ; leur absence est
annoncée explicitement, elle ne vaut pas validation de ces comportements.
"""

from pathlib import Path
import platform
import re
import shutil
import subprocess
import tempfile


root = Path(__file__).resolve().parent.parent
source = (root / "AccioPC/Utility/BureauServices.m").read_text(encoding="utf-8")


def verifier_capacite_video():
    """Compter les mesures publiées, y compris les suffixes des distributions."""
    dossier = root / "AccioPC/Stream"
    rendu = (dossier / "AccioPresentationVideo.m").read_text(encoding="utf-8")
    natif = (dossier / "AccioRenduVideo.m").read_text(encoding="utf-8")
    fenetre = rendu[rendu.index("- (void)releverMesures"):rendu.index("BureauDiagVideoWindow(mesures)")]
    cles = set(re.findall(r'@"(\w+)":', fenetre))
    cles.update(re.findall(r'mesures\[@"(\w+)"\] =', fenetre))
    cles.update(re.findall(r'@"(native_\w+)":', natif))
    distributions = re.findall(r'AccioAjouterDistribution\(mesures, @"(\w+)"', fenetre)
    suffixes = re.findall(r'stringByAppendingString:@"(_\w+)"', rendu)
    if not distributions or not suffixes or "native_rtt_us" not in cles or "disp" not in cles:
        raise SystemExit("Impossible de vérifier le format des fenêtres vidéo.")
    cles.update(nom + suffixe for nom in distributions for suffixe in suffixes)
    limite = int(re.search(r"BUREAU_DIAG_MAX_VIDEO_FIELDS = (\d+);", source)[1])
    if len(cles) > limite:
        raise SystemExit(f"Fenêtre vidéo tronquée, {len(cles)} mesures pour {limite} places.")
    print(f"Diagnostic vidéo complet, {len(cles)} mesures pour {limite} places.")


verifier_capacite_video()


def function(signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2] + "\n"


math_functions = "\n".join(function(s) for s in (
    "static double BureauDiagAverage(", "static double BureauDiagRound(",
))

with tempfile.TemporaryDirectory(prefix="accio-diagnostic-") as temporary:
    work = Path(temporary)
    numerical = work / "diagnostic-maths.c"
    numerical.write_text("""
#include <assert.h>
#include <float.h>
#include <math.h>
#include <stdio.h>
#include "AccioTraceVideo.h"
""" + math_functions + """
int main(void) {
    AccioTracesVideo traces = {0};
    assert(AccioDebutTraces(&traces) == 0);
    for (uint64_t i = 0; i < 13719; ++i) {
        AccioNoterTrace(&traces, (AccioTraceVideo){.numero=i, .pts=UINT64_MAX-i}, i * 8);
        if (i == 63) assert(AccioDebutTraces(&traces) == 0);
        if (i == 64) assert(AccioDebutTraces(&traces) == 1);
    }
    assert(traces.total - AccioDebutTraces(&traces) == 64);
    for (uint64_t i = AccioDebutTraces(&traces); i < traces.total; ++i) {
        AccioEchantillonVideo f = traces.traces[i % AccioCapaciteTraces];
        assert(f.image.numero == i && f.image.pts == UINT64_MAX - i);
        assert(f.instant == (int64_t)i * 8);
    }
    double mean = 0;
    for (unsigned i = 0; i < 2000; i++) {
        mean = BureauDiagAverage(mean, i < 1000 ? 0 : 10, i);
    }
    assert(fabs(mean - 5) < 1e-10);
    assert(BureauDiagRound(mean) == 5);
    assert(BureauDiagRound(0.144) == 0.1);
    assert(BureauDiagRound(0.156) == 0.2);
    assert(BureauDiagRound(-0.156) == -0.2);
    assert(BureauDiagRound(DBL_MAX) == DBL_MAX);
    assert(BureauDiagRound(-DBL_MAX) == -DBL_MAX);
    assert(BureauDiagAverage(DBL_MAX, -DBL_MAX, 1) == 0);
    assert(BureauDiagAverage(-DBL_MAX, DBL_MAX, 1) == 0);
    assert(BureauDiagAverage(DBL_MAX, DBL_MAX, 1000) == DBL_MAX);
    assert(BureauDiagAverage(-DBL_MAX, -DBL_MAX, 1000) == -DBL_MAX);
    puts("Diagnostic : calculs de production vérifiés.");
}
""", encoding="utf-8")
    compiler = shutil.which("clang") or shutil.which("cc")
    if not compiler:
        raise SystemExit("Calculs non testés : compilateur C introuvable.")
    windows = platform.system() == "Windows"
    executable = work / ("diagnostic-maths.exe" if windows else "diagnostic-maths")
    libraries = [] if windows else ["-lm"]
    subprocess.run([compiler, "-std=c11", "-Wall", "-Wextra", "-Werror",
                    "-I", str(root / "AccioPC/Utility"), str(numerical), *libraries,
                    "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)

    if platform.system() != "Darwin":
        print("Diagnostic : tests Objective-C NON exécutés (Foundation/macOS requis).")
    else:
        declarations = source[source.index("static const NSUInteger BUREAU_DIAG_MAX_EVENTS"):
                              source.index("static NSDate *bureauDiagLaunchDate;")]
        functions = "\n".join(function(s) for s in (
            "static dispatch_queue_t BureauDiagQueue(", "static long long BureauDiagNow(",
            "void BureauDiagReset(", "void BureauDiagEvent(",
            "static double BureauDiagAverage(", "static double BureauDiagRound(",
            "void BureauDiagStat(", "static NSDictionary *BureauDiagVideoEntry(",
            "void BureauDiagVideoWindow(", "void BureauDiagVideoFrame(",
            "static NSArray *BureauDiagVideoSamples(", "NSDictionary *BureauDiagSnapshot(",
            "static void BureauDiagConserverInterruption(", "static NSDictionary *BureauDiagLirePrecedent(",
            "static NSDictionary *BureauDiagValeurs(", "NSDictionary *BureauDiagRapportManuel(",
            "NSData *BureauDiagEncoderRapport(",
        ))
        (work / "diagnostic-under-test.inc").write_text(declarations + functions, encoding="utf-8")
        objc_executable = work / "diagnostic-storage"
        subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                        "-framework", "Foundation", "-I", str(work),
                        "-I", str(root / "AccioPC/Utility"),
                        str(root / "BuildScripts/Tests/diagnostic.m"), "-o", str(objc_executable)],
                       check=True)
        subprocess.run([str(objc_executable)], check=True, timeout=15)
