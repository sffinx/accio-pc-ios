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
    for nom in ("session", "seconde", "sans"):
        app = tmp / f"{nom}.app"
        app.mkdir()
        identifiant = f"test.accio.{nom}"
        info = dict(CFBundleName=nom, CFBundleExecutable="Sonde", CFBundleDisplayName=nom,
                    CFBundleIdentifier=identifiant, CFBundlePackageType="APPL", CFBundleVersion="1",
                    CFBundleShortVersionString="1.0", CFBundleSupportedPlatforms=["iPhoneSimulator"],
                    MinimumOSVersion="17.0", NSSupportsLiveActivities=True, UIDeviceFamily=[1, 2],
                    UIRequiresFullScreen=True, UILaunchScreen={}, UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait",
                    "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"])
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        shutil.copy2(tmp / "Sonde", app / "Sonde")
        if nom != "sans":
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
                if valeur != "ok" and etape not in ("paysage", "portrait"):
                    raise RuntimeError(valeur)
                return
            time.sleep(0.25)
        raise TimeoutError(f"{nom}, étape {etape} sans résultat")

    def capture(nom):
        time.sleep(8)
        sim("io", uid, "screenshot", f"captures/{modele}-{nom}.png")

    for nom in ("session", "sans"):
        sim("install", uid, tmp / f"{nom}.app")
    sim("launch", uid, "test.accio.session")
    constater("session", "debut")
    sim("launch", uid, "test.accio.sans")
    constater("sans", "debut")
    constater("session", "absence")
    constater("sans", "paysage")
    capture("paysage")
    documents = Path(sim("get_app_container", uid, "test.accio.sans", "data")) / "Documents"
    (documents / "redresser").touch()
    constater("sans", "portrait")
    capture("portrait")
    sim("launch", uid, "test.accio.session")
    constater("session", "retour")
    constater("session", "fin")
    etapes = ("paysage", "portrait")
    rapport = {p.name: p.read_text() for p in documents.glob("*") if p.stem in etapes and p.is_file()}
    print(rapport, flush=True)
    Path(f"captures/{modele}.txt").write_text(json.dumps(rapport, ensure_ascii=False))
    return all(rapport.get(e) == "ok" and e + ".taille" in rapport and e + ".erreur" not in rapport for e in etapes)


def verifier(tmp):
    Path("captures").mkdir(exist_ok=True)
    construire(tmp)
    runtimes = json.loads(sim("list", "runtimes", "-j"))["runtimes"]
    ios = max((r for r in runtimes if r["isAvailable"] and r["platform"] == "iOS"),
              key=lambda r: tuple(map(int, r["version"].split("."))))
    types = ios["supportedDeviceTypes"]
    echecs = []
    formats = [("telephone", "iPhone 15 Pro Max"), ("petit", "iPhone SE"), ("tablette", "iPad mini")]
    for modele, recherche in formats:
        candidats = [t for t in types if t["name"].startswith(recherche.split()[0])]
        appareil = next((t for t in candidats if t["name"].startswith(recherche)), None)
        if not appareil:
            raise RuntimeError(f"Modèle absent de ce simulateur, {recherche}")
        print(ios["version"], appareil["name"], flush=True)
        uid = sim("create", "Essai-Accio-" + modele, appareil["identifier"], ios["identifier"])
        try:
            sim("boot", uid)
            lancer("xcrun", "simctl", "bootstatus", uid, "-b", delai=500)
            if not essai(tmp, uid, modele):
                echecs.append(modele)
        finally:
            etat = json.loads(sim("list", "devices", "-j"))["devices"][ios["identifier"]]
            if any(d["udid"] == uid and d["state"] == "Booted" for d in etat):
                sim("shutdown", uid)
            sim("delete", uid)
    if echecs:
        raise RuntimeError(f"Rotation à examiner sur {echecs}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as dossier:
        verifier(Path(dossier))
