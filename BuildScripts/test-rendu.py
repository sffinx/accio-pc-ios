"""Rendu des vues d’Accio sur un simulateur iOS, sans profil ni connexion."""
from pathlib import Path
import json
import platform
import plistlib
import shutil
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
    app = tmp / "Banc.app"
    app.mkdir()
    ident = "local.accio.banc"
    info = dict(CFBundleExecutable="Banc", CFBundleName="Banc", CFBundleIdentifier=ident,
                CFBundleVersion="1", CFBundlePackageType="APPL", MinimumOSVersion="17.0",
                UIDeviceFamily=[1, 2], UILaunchScreen={}, CFBundleShortVersionString="1.0")
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    (tmp / "Vues.h").write_text(extraire(), encoding="utf-8")
    sdk = sortie("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    subprocess.run(["xcrun", "clang", "-isysroot", sdk, "-target",
                    platform.machine() + "-apple-ios17.0-simulator", "-fobjc-arc", "-fblocks",
                    "-O2", "-IAccioPC/Utility", "-I", tmp, "-framework", "UIKit",
                    "-framework", "CoreGraphics", "-framework", "QuartzCore", "-framework", "Foundation",
                    "AccioPC/Utility/BureauDegrade.m", "BuildScripts/Tests/rendu.m", "-o", app / "Banc"], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    liste = json.loads(sortie(*sim, "list", "devices", "available", "-j"))["devices"]
    appareil = next(d for k in sorted(liste, reverse=True) if ".iOS-" in k for d in liste[k]
                     if d["name"].startswith("iPhone") and d["state"] == "Shutdown")
    uid = appareil["udid"]
    print(appareil["name"], flush=True)
    subprocess.run([*sim, "bootstatus", uid, "-b"], check=True, timeout=300)
    try:
        subprocess.run([*sim, "install", uid, app], check=True)
        racine = Path(sortie(*sim, "get_app_container", uid, ident, "data"))
        subprocess.run([*sim, "launch", uid, ident], check=True)
        for _ in range(90):
            images = list((racine / "Documents").glob("*.png"))
            if len(images) == 16:
                cible = Path("build/rendu-ios")
                cible.mkdir(exist_ok=True, parents=True)
                for image in images:
                    shutil.copyfile(image, cible / image.name)
                return
            time.sleep(1)
        raise RuntimeError(f"{len(images)}/16 rendus disponibles")
    finally:
        subprocess.run([*sim, "uninstall", uid, ident], check=True)
        subprocess.run([*sim, "shutdown", uid], check=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as dossier:
        verifier(Path(dossier))
