"""Exécute le code de production des mesures et de la préparation vidéo.

La partie CoreMedia s'exécute sur macOS. Elle ne prétend pas simuler le décodeur
matériel, le GPU ou l'écran d'un iPhone ; ces essais restent physiques.
"""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / "AccioPC/Stream/AccioRenduVideo.m").read_text(encoding="utf-8")


def method(signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2] + "\n"


with tempfile.TemporaryDirectory(prefix="accio-video-pipeline-") as temporary:
    work = Path(temporary)
    compiler = shutil.which("clang") or shutil.which("cc")
    if not compiler:
        raise SystemExit("Tests vidéo non exécutés : compilateur C absent.")
    windows = platform.system() == "Windows"
    libraries = [] if windows else ["-lm"]
    for name in ("video-mesures", "video-presentation", "audio-flux", "molette"):
        test = root / f"BuildScripts/Tests/{name}.c"
        if not test.exists():
            raise SystemExit(f"Test absent : {test.name}")
        executable = work / (name + ".exe" if windows else name)
        subprocess.run([compiler, "-std=c11", "-Wall", "-Wextra", "-Werror",
                        str(test), *libraries, "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True, timeout=15)
    # La fenêtre historique affichée dans l'interface doit aussi avancer au silence.
    connexion = (root / "AccioPC/Stream/AccioConnexion.m").read_text(encoding="utf-8")
    header = (root / "AccioPC/Stream/AccioConnexion.h").read_text(encoding="utf-8")
    structure = header[header.index("typedef struct {"):header.index("} AccioFenetreVideo;") + len("} AccioFenetreVideo;")]
    start = connexion.index("static void AccioCloreFenetre(")
    function = connexion[start:connexion.index("\n}", start) + 2]
    window_test = work / "video-fenetre.c"
    window_test.write_text("""
#include <assert.h>
#include <math.h>
typedef double CFTimeInterval;
typedef int BOOL;
#define YES 1
""" + structure + """
static AccioFenetreVideo fenetreEnCours, fenetreFinie;
static BOOL imagesCommencees;
""" + function + """
int main(void) {
    AccioCloreFenetre(10.25);
    fenetreEnCours.recues = 120;
    AccioCloreFenetre(11.25);
    assert(fenetreFinie.recues == 120 && fenetreFinie.fin - fenetreFinie.debut == 1);
    AccioCloreFenetre(12.25);
    assert(fenetreFinie.recues == 0);
    fenetreEnCours.recues = 42;
    AccioCloreFenetre(30.75);
    assert(fenetreFinie.recues == 0 && fenetreFinie.fin == 30.25);
    fenetreEnCours.recues = 1;
    AccioCloreFenetre(31.25);
    assert(fenetreFinie.recues == 1 && fenetreFinie.fin == 31.25);
}
""", encoding="utf-8")
    executable = work / ("video-fenetre.exe" if windows else "video-fenetre")
    subprocess.run([compiler, "-std=c11", "-Wall", "-Wextra", "-Werror", str(window_test),
                    *libraries, "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
    print("Vidéo : fenêtre de réception active, silencieuse et reprise vérifiée.")
    if platform.system() != "Darwin":
        print("Vidéo : CoreMedia NON testé ici (macOS requis).")
    else:
        (work / "video-buffer-under-test.inc").write_text(
            method("- (BOOL)prendrePlaceDecodeur") +
            method("- (CMSampleBufferRef)echantillon:") + method("- (OSStatus)ajouterUnite:"),
            encoding="utf-8")
        executable = work / "video-buffer"
        subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                        "-framework", "Foundation", "-framework", "CoreMedia", "-I", str(work),
                        str(root / "BuildScripts/Tests/video-buffer.m"),
                        str(root / "AccioPC/Stream/AccioAV1.c"), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True, timeout=15)
