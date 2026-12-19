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
    swift = ["xcrun", "--sdk", "iphonesimulator", "swiftc", "-sdk", sdk, "-target", platform.machine() + "-apple-ios17.0-simulator",
             "-swift-version", "5", "-parse-as-library", "AccioPC/Utility/SessionAccio.swift"]
    lancer(*swift, "AccioPC/Utility/AccioActiviteSession.swift", "BuildScripts/Tests/sonde-ilot.swift",
           "-o", tmp / "Sonde")
    # Utiliser l’extension assemblée par la vraie cible, métadonnées comprises.
    subprocess.run(["xcodebuild", "-quiet", "-project", "AccioPC.xcodeproj", "-target", "ActiviteAccio",
                    "-configuration", "Release", "-sdk", "iphonesimulator", "ARCHS=" + platform.machine(),
                    "CONFIGURATION_BUILD_DIR=" + str(tmp), "CODE_SIGNING_ALLOWED=NO", "DEVELOPMENT_TEAM=",
                    "build"], check=True, timeout=360)
    for nom in ("session", "seconde", "sans", "fond"):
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
        if nom in ("session", "seconde"):
            ext = app / "PlugIns/ActiviteAccio.appex"
            shutil.copytree(tmp / "ActiviteAccio.appex", ext)
            widget = plistlib.loads((ext / "Info.plist").read_bytes())
            widget.update(CFBundleIdentifier=identifiant + ".activite", CFBundleShortVersionString="1.0")
            (ext / "Info.plist").write_bytes(plistlib.dumps(widget))
            lancer("codesign", "--force", "--sign", "-", ext)
        lancer("codesign", "--force", "--sign", "-", app)


def essai(tmp, uid, modele):
    def constater(nom, etape):
        chemin = Path(sim("get_app_container", uid, "test.accio." + nom, "data")) / "Documents" / etape
        for _ in range(360):
            if chemin.exists():
                valeur = chemin.read_text()
                print(modele, nom, etape, valeur, flush=True)
                if valeur != "ok":
                    raise RuntimeError(valeur)
                return
            time.sleep(0.25)
        raise TimeoutError(f"{nom}, étape {etape} sans résultat")

    def capture(nom):
        time.sleep(8)
        sim("io", uid, "screenshot", f"captures/{modele}-{nom}.png")

    for nom in ("session", "seconde", "sans", "fond"):
        racine = tmp / "lecture" if nom == "seconde" else tmp
        sim("install", uid, racine / f"{nom}.app")
    sim("launch", uid, "test.accio.seconde")
    constater("seconde", "debut")
    sim("launch", uid, "test.accio.fond")
    capture("compact")
    constater("seconde", "mise-a-jour")
    if modele == "telephone":
        capture("compact-stable")
    sim("launch", uid, "test.accio.session")
    constater("session", "debut")
    sim("launch", uid, "test.accio.fond")
    capture("partage")
    constater("session", "mise-a-jour")
    if modele == "telephone":
        capture("partage-stable")
        capture("partage-final")
    for nom in ("session", "seconde"):
        sim("launch", uid, "test.accio." + nom)
        constater(nom, "absence")
        constater(nom, "retour")
        constater(nom, "fin")
    sim("launch", uid, "test.accio.sans")
    constater("sans", "debut")
    capture("fin")
    sim("launch", uid, "test.accio.fond")
    constater("sans", "mise-a-jour")
    sim("launch", uid, "test.accio.sans")
    constater("sans", "absence")
    constater("sans", "fin")


def verifier(tmp):
    Path("captures").mkdir(exist_ok=True)
    construire(tmp)
    vue = Path("ActiviteAccio/ActiviteAccio.swift")
    originale = vue.read_bytes()
    autre = tmp / "lecture"
    autre.mkdir()
    try:
        vue.write_bytes(Path("BuildScripts/Tests/Autre.swift").read_bytes())
        construire(autre)
    finally:
        vue.write_bytes(originale)
    runtimes = json.loads(sim("list", "runtimes", "-j"))["runtimes"]
    ios = max((r for r in runtimes if r["isAvailable"] and r["platform"] == "iOS"),
              key=lambda r: tuple(map(int, r["version"].split("."))))
    types = ios["supportedDeviceTypes"]
    for modele, recherche in [("telephone", "iPhone 15 Pro Max")]:
        candidats = [t for t in types if t["name"].startswith(recherche.split()[0])]
        appareil = next((t for t in candidats if t["name"].startswith(recherche)), candidats[-1])
        print(ios["version"], appareil["name"], flush=True)
        uid = sim("create", "Essai-Accio-" + modele, appareil["identifier"], ios["identifier"])
        try:
            sim("boot", uid)
            sim("bootstatus", uid, "-b")
            filtre = ('process == "ActiviteAccio" OR (eventMessage CONTAINS[c] "test.accio." '
                      'AND (process == "chronod" OR process == "liveactivitiesd" OR process == "SpringBoard"))')
            with Path(f"captures/{modele}.log").open("w") as flux:
                traces = subprocess.Popen(["xcrun", "simctl", "spawn", uid, "log", "stream", "--style", "compact",
                                           "--level", "info", "--predicate", filtre], stdout=flux)
                try:
                    essai(tmp, uid, modele)
                finally:
                    traces.terminate()
                    traces.wait(timeout=15)
        finally:
            etat = json.loads(sim("list", "devices", "-j"))["devices"][ios["identifier"]]
            if any(d["udid"] == uid and d["state"] == "Booted" for d in etat):
                sim("shutdown", uid)
            sim("delete", uid)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as dossier:
        verifier(Path(dossier))
