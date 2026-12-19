"""Appui long système sur une application de test, sans identité de production."""
from pathlib import Path
import json
import runpy
import subprocess
import tempfile

gen = runpy.run_path("BuildScripts/generer-projet.py")
ilot = runpy.run_path("BuildScripts/test-ilot.py")
sim = ilot["sim"]


def projet(tmp):
    p = gen["Projet"]()
    cible = "com.apple.product-type."
    binaire = "BUILT_PRODUCTS_DIR"
    def creer(cle, isa, **champs):
        return p.ajoute((cle,), {"isa": isa, **champs}, cle)
    def config(nom, **reglages):
        debug = creer(nom+"-debug", "XCBuildConfiguration", name="Debug", buildSettings=reglages)
        return creer(nom+"-config", "XCConfigurationList", buildConfigurations=[debug],
                     defaultConfigurationIsVisible="0", defaultConfigurationName="Debug")
    sources, produits, cibles = [], [], []
    for nom, extension, genre in (("Fond", "app", "application"),
                                         ("Deplie", "xctest", "bundle.ui-testing")):
        ref = creer(nom+".swift", "PBXFileReference", sourceTree="<absolute>", lastKnownFileType="sourcecode.swift",
                    path=str(Path(f"BuildScripts/Tests/{nom}.swift").resolve()))
        sources.append(ref)
        lien = creer(nom+"-fichier", "PBXBuildFile", fileRef=ref)
        phase = creer(nom+"-sources", "PBXSourcesBuildPhase", files=[lien], runOnlyForDeploymentPostprocessing="0",
                      buildActionMask="2147483647")
        produit = creer(nom+"-produit", "PBXFileReference", sourceTree=binaire,
                        explicitFileType="wrapper.application" if nom == "Fond" else "wrapper.cfbundle",
                        includeInIndex="0", path=nom+"."+extension)
        produits.append(produit)
        reglages = {"PRODUCT_BUNDLE_IDENTIFIER": "test.accio."+nom.lower(), "PRODUCT_NAME": nom,
                    "GENERATE_INFOPLIST_FILE": "YES"}
        deps = []
        if nom == "Fond":
            reglages.update(INFOPLIST_KEY_UILaunchScreen_Generation="YES",
                            INFOPLIST_KEY_UIApplicationSceneManifest_Generation="YES")
        else:
            reglages.update(TEST_TARGET_NAME="Fond")
            deps.append(creer("dependance", "PBXTargetDependency", target=cibles[0]))
        cibles.append(creer(nom, "PBXNativeTarget", name=nom, productName=nom, productReference=produit,
                            productType=cible+genre, buildConfigurationList=config(nom, **reglages),
                            buildPhases=[phase], buildRules=[], dependencies=deps))
    groupe = creer("Produits", "PBXGroup", name="Products", sourceTree="<group>", children=produits)
    racine = creer("Fichiers", "PBXGroup", children=sources+[groupe], sourceTree="<group>")
    configuration = config("Projet", SWIFT_VERSION="5.0", IPHONEOS_DEPLOYMENT_TARGET="17.0",
                           TARGETED_DEVICE_FAMILY="1", SDKROOT="iphoneos", SWIFT_OPTIMIZATION_LEVEL="-Onone",
                           CODE_SIGN_IDENTITY="-", CLANG_ENABLE_MODULES="YES")
    projet = creer("Projet", "PBXProject", mainGroup=racine, targets=cibles, productRefGroup=groupe, projectDirPath="",
                   compatibilityVersion="Xcode 8.0", developmentRegion="en", knownRegions=["en", "Base"],
                   attributes={"TargetAttributes": {cibles[1]: {"TestTargetID": cibles[0]}}},
                   buildConfigurationList=configuration)
    chemin = tmp / "Fond.xcodeproj"
    dossier = chemin / "xcshareddata/xcschemes"
    dossier.mkdir(parents=True)
    (chemin / "project.pbxproj").write_text(gen["ecrit"](p, projet))
    def ref(i, nom, ext):
        return (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{cibles[i]}" '
                f'BuildableName="{nom}.{ext}" BlueprintName="{nom}" ReferencedContainer="container:Fond.xcodeproj"/>')
    app, test = ref(0,"Fond","app"), ref(1,"Deplie","xctest")
    xml = f"""<Scheme version="1.7">
    <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
    <BuildActionEntry buildForTesting="YES" buildForRunning="YES">{app}</BuildActionEntry>
    <BuildActionEntry buildForTesting="YES">{test}</BuildActionEntry></BuildActionEntries></BuildAction>
    <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB"
    selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
    <Testables><TestableReference skipped="NO">{test}</TestableReference></Testables>
    <MacroExpansion>{app}</MacroExpansion></TestAction></Scheme>"""
    (dossier / "Fond.xcscheme").write_text(xml)
    return chemin


def executer(tmp):
    Path("captures").mkdir(exist_ok=True)
    banc = projet(tmp)
    ilot["construire"](tmp)
    # Une seconde activité distincte pour contrôler le partage géré par iOS.
    app = tmp / "seconde.app"
    ext = app / "PlugIns/ActiviteAccio.appex"
    import platform
    sdk = ilot["lancer"]("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    ilot["lancer"]("xcrun", "--sdk", "iphonesimulator", "swiftc", "-sdk", sdk, "-target",
                  platform.machine() + "-apple-ios17.0-simulator", "-swift-version", "5",
                  "-parse-as-library", "-application-extension", "AccioPC/Utility/SessionAccio.swift",
                  "BuildScripts/Tests/Autre.swift", "-o", ext / "ActiviteAccio")
    ilot["lancer"]("codesign", "--force", "--sign", "-", ext)
    ilot["lancer"]("codesign", "--force", "--sign", "-", app)
    runtimes = json.loads(sim("list", "runtimes", "-j"))["runtimes"]
    ios = max((r for r in runtimes if r["isAvailable"] and r["platform"] == "iOS"),
              key=lambda r: tuple(map(int, r["version"].split("."))))
    appareil = next(t for t in ios["supportedDeviceTypes"] if t["name"] == "iPhone 15 Pro Max")
    uid = sim("create", "Deplie", appareil["identifier"], ios["identifier"])
    resultat = tmp / "test.xcresult"
    try:
        sim("boot", uid)
        ilot["lancer"]("xcrun", "simctl", "bootstatus", uid, "-b", delai=500)
        sim("install", uid, tmp / "session.app")
        sim("install", uid, tmp / "seconde.app")
        subprocess.run(["xcodebuild", "test", "-quiet", "-project", banc, "-scheme", "Fond",
                        "-destination", f"platform=iOS Simulator,id={uid}", "-parallel-testing-enabled", "NO",
                        "-resultBundlePath", resultat], check=True, timeout=800)
    finally:
        if resultat.exists():
            subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", resultat,
                            "--output-path", "captures/photos"], check=True)
        sim("shutdown", uid)
        sim("delete", uid)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as dossier:
        executer(Path(dossier))
