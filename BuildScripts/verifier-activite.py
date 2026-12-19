"""Contrôle du paquet réellement envoyé à SideStore, avant publication."""
import plistlib
import sys
import zipfile


def verifier(archive):
    app = "Payload/AccioPC.app/"
    extension = app + "PlugIns/ActiviteAccio.appex/"
    with zipfile.ZipFile(archive) as ipa:
        principal, activite = [plistlib.loads(ipa.read(c + "Info.plist")) for c in (app, extension)]
        if principal.get("NSSupportsLiveActivities") is not True:
            raise ValueError("Activités en direct indisponibles")
        for cle in ("CFBundleVersion", "CFBundleShortVersionString", "MinimumOSVersion"):
            if activite[cle] != principal[cle]:
                raise ValueError(f"{cle} incohérent entre l’application et son extension")
        if activite["CFBundleIdentifier"] != principal["CFBundleIdentifier"] + ".activite":
            raise ValueError("L’extension n’appartient pas à cette application")
        if activite["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.widgetkit-extension":
            raise ValueError("Point d’extension incorrect")
        if set(activite["UIDeviceFamily"]) != set(principal["UIDeviceFamily"]) or set(principal["UIDeviceFamily"]) != {1, 2}:
            raise ValueError("Prise en charge iPhone et iPad incomplète")
        if ipa.getinfo(extension + "ActiviteAccio").file_size == 0:
            raise ValueError("Exécutable de l’activité vide")
        print("Activité en direct incluse, versions et familles d’appareils conformes.")


if __name__ == "__main__":
    verifier(sys.argv[1])
