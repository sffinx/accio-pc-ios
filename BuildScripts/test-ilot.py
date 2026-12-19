"""Exercice système d’ActivityKit. Les applications de test ne font jamais partie de l’IPA."""
import json
import platform
import plistlib
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


def lancer(*args, delai=180):
    return subprocess.run(args, check=True, text=True, timeout=delai, stdout=subprocess.PIPE).stdout.strip()


def sim(*args):
    return lancer("xcrun", "simctl", *args)


def construire(tmp):
    sdk = lancer("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    swift = ["xcrun", "swiftc", "-sdk", sdk, "-target", platform.machine() + "-apple-ios17.0-simulator",
             "-swift-version", "5", "-parse-as-library", "AccioPC/Utility/SessionAccio.swift"]
    lancer(*swift, "AccioPC/Utility/AccioActiviteSession.swift", "BuildScripts/Tests/sonde-ilot.swift",
           "-o", tmp / "Sonde")
    lancer(*swift, "-application-extension", "ActiviteAccio/VuesSession.swift", "ActiviteAccio/ActiviteAccio.swift",
           "-o", tmp / "ActiviteAccio")
    for nom in ("session", "seconde", "sans"):
        app = tmp / f"{nom}.app"
        app.mkdir()
        identifiant = f"test.accio.{nom}"
        info = dict(CFBundleName=nom, CFBundleExecutable="Sonde", CFBundleDisplayName=nom,
                    CFBundleIdentifier=identifiant, CFBundlePackageType="APPL", CFBundleVersion="1",
                    CFBundleShortVersionString="1.0", CFBundleSupportedPlatforms=["iPhoneSimulator"],
                    MinimumOSVersion="17.0", NSSupportsLiveActivities=True, UIDeviceFamily=[1, 2],
                    UILaunchScreen={}, UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait",
                    "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"])
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        shutil.copy2(tmp / "Sonde", app / "Sonde")
        if nom != "sans":
            ext = app / "PlugIns/ActiviteAccio.appex"
            ext.mkdir(parents=True)
            widget = plistlib.loads(Path("ActiviteAccio/Info.plist").read_bytes())
            widget.update(CFBundleExecutable="ActiviteAccio", CFBundleName="ActiviteAccio",
                          CFBundleIdentifier=identifiant + ".activite", CFBundleVersion="1",
                          CFBundleShortVersionString="1.0", MinimumOSVersion="17.0", UIDeviceFamily=[1, 2],
                          CFBundleSupportedPlatforms=["iPhoneSimulator"])
            (ext / "Info.plist").write_bytes(plistlib.dumps(widget))
            shutil.copy2(tmp / "ActiviteAccio", ext / "ActiviteAccio")
            lancer("codesign", "--force", "--sign", "-", ext)
        lancer("codesign", "--force", "--sign", "-", app)


def essai(tmp, uid, modele):
    def constater(nom, etape):
        chemin = Path(sim("get_app_container", uid, "test.accio." + nom, "data")) / "Documents" / etape
        for _ in range(90):
            if chemin.exists():
                valeur = chemin.read_text()
                print(modele, nom, etape, valeur, flush=True)
                if valeur != "ok":
                    raise RuntimeError(valeur)
                return
            time.sleep(0.25)
        raise TimeoutError(f"{nom}, étape {etape} sans résultat")

    def capture(nom):
        time.sleep(2)
        sim("io", uid, "screenshot", f"captures/{modele}-{nom}.png")

    for nom in ("session", "seconde", "sans"):
        sim("install", uid, tmp / f"{nom}.app")
    sim("launch", uid, "test.accio.session")
    constater("session", "debut")
    sim("launch", uid, "com.apple.Preferences")
    capture("compact")
    constater("session", "absence")
    sim("launch", uid, "test.accio.seconde")
    constater("seconde", "debut")
    sim("launch", uid, "com.apple.Preferences")
    capture("partage")
    constater("seconde", "absence")
    for nom in ("session", "seconde"):
        sim("launch", uid, "test.accio." + nom)
        constater(nom, "retour")
        constater(nom, "fin")
    sim("launch", uid, "test.accio.sans")
    constater("sans", "debut")
    capture("fin")


def verifier(tmp):
    Path("captures").mkdir(exist_ok=True)
    construire(tmp)
    runtimes = json.loads(sim("list", "runtimes", "-j"))["runtimes"]
    ios = max((r for r in runtimes if r["isAvailable"] and r["platform"] == "iOS"),
              key=lambda r: tuple(map(int, r["version"].split("."))))
    types = ios["supportedDeviceTypes"]
    for modele, recherche in [("telephone", "iPhone 15 Pro"), ("tablette", "iPad mini")]:
        candidats = [t for t in types if t["name"].startswith(recherche.split()[0])]
        appareil = next((t for t in candidats if t["name"].startswith(recherche)), candidats[-1])
        print(ios["version"], appareil["name"], flush=True)
        uid = sim("create", "Essai-Accio-" + modele, appareil["identifier"], ios["identifier"])
        try:
            sim("boot", uid)
            sim("bootstatus", uid, "-b")
            essai(tmp, uid, modele)
        finally:
            etat = json.loads(sim("list", "devices", "-j"))["devices"][ios["identifier"]]
            if any(d["udid"] == uid and d["state"] == "Booted" for d in etat):
                sim("shutdown", uid)
            sim("delete", uid)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as dossier:
        verifier(Path(dossier))
