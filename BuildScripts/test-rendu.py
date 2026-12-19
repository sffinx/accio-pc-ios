"""Rendu des vues d’Accio sur un simulateur iOS, sans profil ni connexion."""
from pathlib import Path
import json
import platform
import subprocess
import tempfile
import time


def sortie(*args):
    return subprocess.check_output(args, text=True).strip()


def extraire():
    source = Path("AccioPC/Ecrans/AccioAccueil.m").read_text(encoding="utf-8")
    def partie(debut, fin):
        i = source.index(debut)
        return source[i:source.index(fin, i) + len(fin)] + "\n"
    return (partie("@interface BureauGradientView", "@implementation BureauTopShadeView")
            + partie("@implementation BureauTopShadeView", "@end").removeprefix("@implementation BureauTopShadeView")
            + partie("typedef NS_ENUM(NSInteger, BureauScreenMode)", "};")
            + partie("@interface BureauScreenSceneView", "@end")
            + partie("@implementation BureauScreenSceneView", "@end")
            + partie("static UIColor *BureauPageGround(void) {", "\n}"))


def verifier(tmp):
    sim = ["xcrun", "simctl"]
    banc = tmp / "Banc"
    (tmp / "Vues.h").write_text(extraire(), encoding="utf-8")
    sdk = sortie("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    subprocess.run(["xcrun", "clang", "-isysroot", sdk, "-target",
                    platform.machine() + "-apple-ios17.0-simulator", "-fobjc-arc", "-fblocks",
                    "-O2", "-IAccioPC/Utility", "-I", tmp, "-framework", "UIKit",
                    "-framework", "CoreGraphics", "-framework", "QuartzCore", "-framework", "Foundation",
                    "AccioPC/Utility/BureauDegrade.m", "BuildScripts/Tests/rendu.m", "-o", banc], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", banc], check=True)
    activite = tmp / "BancActivite"
    subprocess.run(["xcrun", "--sdk", "iphonesimulator", "swiftc", "-sdk", sdk, "-target", platform.machine() + "-apple-ios17.0-simulator",
                    "-swift-version", "5", "-O", "-parse-as-library", "AccioPC/Utility/SessionAccio.swift",
                    "AccioPC/Utility/AccioActiviteSession.swift", "ActiviteAccio/VuesSession.swift",
                    "BuildScripts/Tests/activite.swift", "-o", activite], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", activite], check=True)
    liste = json.loads(sortie(*sim, "list", "devices", "available", "-j"))["devices"]
    appareil = next(d for k in sorted(liste, reverse=True) if ".iOS-" in k for d in liste[k]
                     if d["name"].startswith("iPhone") and d["state"] == "Shutdown")
    uid = appareil["udid"]
    print(appareil["name"], flush=True)
    # Le banc ne dépend que de launchd et des frameworks du simulateur.
    # bootstatus attend aussi les migrations du système (CoreLocation notamment).
    subprocess.run([*sim, "boot", uid], check=True, timeout=120)
    try:
        for _ in range(60):
            etat = json.loads(sortie(*sim, "list", "devices", "available", "-j"))["devices"]
            if any(d["udid"] == uid and d["state"] == "Booted" for ds in etat.values() for d in ds):
                break
            time.sleep(1)
        else:
            raise TimeoutError("Démarrage du simulateur incomplet")
        cible = Path("build/rendu-ios").resolve()
        cible.mkdir(exist_ok=True, parents=True)
        subprocess.run([*sim, "spawn", uid, banc, cible], check=True, timeout=180)
        images = [p for p in cible.glob("*.png") if not p.name.startswith("activite-")]
        if len(images) != 16:
            raise RuntimeError(f"{len(images)}/16 rendus disponibles")
        subprocess.run([*sim, "spawn", uid, activite, cible], check=True, timeout=120)
        if len(list(cible.glob("activite-*.png"))) != 3:
            raise RuntimeError("Planches de l’activité manquantes")
    finally:
        subprocess.run([*sim, "shutdown", uid], check=True, timeout=120)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as dossier:
        verifier(Path(dossier))
