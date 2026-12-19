#!/usr/bin/env python3
"""Écrit le projet Xcode d'Accio PC (AccioPC.xcodeproj/project.pbxproj) à partir du dépôt.

Les sources sont trouvées dans AccioPC/ ; les ressources, bibliothèques et réglages sont décrits
ci-dessous. Après l'ajout, le retrait ou le déplacement d'un fichier : relancer ce script.

    python3 BuildScripts/generer-projet.py             # écrit le projet
    python3 BuildScripts/generer-projet.py --verifier  # échoue si le projet suivi n'est pas à jour

Les identifiants des objets sont dérivés de leur rôle et de leur chemin : deux générations
identiques donnent le même fichier, octet pour octet.
"""
import argparse
import hashlib
import os
import re
import sys

DEPOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROJET = os.path.join(DEPOT, "AccioPC.xcodeproj", "project.pbxproj")
CIBLE = "AccioPC"
ACTIVITE = "ActiviteAccio"

# Fichiers compilés hors du dossier de l'appli (chemin depuis la racine du dépôt).
SOURCES_EXTERNES = [
    "libs/acciopunktfunk/src/accio_punktfunk.c",
    "X1Kit/Sources/X1Kit/X1Kit.swift",
]
# Ressources hors du dossier de l'appli.
RESSOURCES_EXTERNES = []
# Bibliothèques statiques fournies dans le dépôt, liées à l'appli.
ARCHIVES = []
# Bibliothèques du système liées explicitement (les autres viennent des modules Clang).
SYSTEME = [
    "System/Library/Frameworks/CoreData.framework",
    "System/Library/Frameworks/CoreFoundation.framework",
    "System/Library/Frameworks/CoreGraphics.framework",
    "System/Library/Frameworks/CoreMotion.framework",
    "System/Library/Frameworks/Foundation.framework",
    "System/Library/Frameworks/UIKit.framework",
]
PAQUETS = {"BuildScripts/OpenSSL": ["OpenSSL"]}

# Avant la compilation : la bibliothèque Punktfunk doit avoir été construite.
VERIFICATION_NATIVE = {
    "name": "Vérifier le transport natif",
    "inputPaths": [
        "$(SRCROOT)/libs/acciopunktfunk/lib/$(PLATFORM_NAME)/libpunktfunk_ffi.a",
        "$(SRCROOT)/libs/acciopunktfunk/include/punktfunk_core.h",
    ],
    "shellScript": (
        "set -eu\n"
        'for file in "$SCRIPT_INPUT_FILE_0" "$SCRIPT_INPUT_FILE_1"; do\n'
        '    test -s "$file" || { echo "Transport natif absent : exécuter BuildScripts/Punktfunk/build.sh avant Xcode." >&2; exit 1; }\n'
        "done\n"
    ),
}

# Réglages du projet, communs aux deux configurations.
AVERTISSEMENTS = {k: "YES" for k in [
    "CLANG_WARN_BLOCK_CAPTURE_AUTORELEASING", "CLANG_WARN_BOOL_CONVERSION", "CLANG_WARN_COMMA",
    "CLANG_WARN_CONSTANT_CONVERSION", "CLANG_WARN_DEPRECATED_OBJC_IMPLEMENTATIONS", "CLANG_WARN_EMPTY_BODY",
    "CLANG_WARN_ENUM_CONVERSION", "CLANG_WARN_INFINITE_RECURSION", "CLANG_WARN_INT_CONVERSION",
    "CLANG_WARN_NON_LITERAL_NULL_CONVERSION", "CLANG_WARN_OBJC_IMPLICIT_RETAIN_SELF",
    "CLANG_WARN_OBJC_LITERAL_CONVERSION", "CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER",
    "CLANG_WARN_RANGE_LOOP_ANALYSIS", "CLANG_WARN_STRICT_PROTOTYPES", "CLANG_WARN_SUSPICIOUS_MOVE",
    "CLANG_WARN_UNREACHABLE_CODE", "CLANG_WARN__DUPLICATE_METHOD_MATCH", "GCC_WARN_64_TO_32_BIT_CONVERSION",
    "GCC_WARN_UNDECLARED_SELECTOR", "GCC_WARN_UNUSED_FUNCTION", "GCC_WARN_UNUSED_VARIABLE",
]}
PROJET_COMMUN = {
    **AVERTISSEMENTS,
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "CLANG_ALLOW_NON_MODULAR_INCLUDES_IN_FRAMEWORK_MODULES": "YES",
    "CLANG_CXX_LANGUAGE_STANDARD": "gnu++0x",
    "CLANG_CXX_LIBRARY": "libc++",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "CLANG_WARN_DIRECT_OBJC_ISA_USAGE": "YES_ERROR",
    "CLANG_WARN_OBJC_ROOT_CLASS": "YES_ERROR",
    "DEVELOPMENT_TEAM": "DM46QST4M7",
    "ENABLE_STRICT_OBJC_MSGSEND": "YES",
    "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu99",
    "GCC_NO_COMMON_BLOCKS": "YES",
    "GCC_WARN_ABOUT_RETURN_TYPE": "YES_ERROR",
    "GCC_WARN_UNINITIALIZED_AUTOS": "YES_AGGRESSIVE",
    "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
    "SDKROOT": "iphoneos",
    "STRING_CATALOG_GENERATE_SYMBOLS": "YES",
    "SWIFT_OBJC_INTERFACE_HEADER_NAME": "",
    "SWIFT_VERSION": "4.0",
    "TARGETED_DEVICE_FAMILY": "1,2",
}
PROJET_CONFIGS = {
    "Debug": {
        "COPY_PHASE_STRIP": "NO",
        "ENABLE_TESTABILITY": "YES",
        "GCC_DYNAMIC_NO_PIC": "NO",
        "GCC_OPTIMIZATION_LEVEL": "0",
        "GCC_PREPROCESSOR_DEFINITIONS": ["DEBUG=1", "$(inherited)"],
        "GCC_SYMBOLS_PRIVATE_EXTERN": "NO",
        "ONLY_ACTIVE_ARCH": "YES",
    },
    "Release": {
        "COPY_PHASE_STRIP": "YES",
        "ENABLE_NS_ASSERTIONS": "NO",
        "GCC_PREPROCESSOR_DEFINITIONS": ["NDEBUG", "ENABLE_APP_STORE_RESTRICTIONS"],
        "PROVISIONING_PROFILE": "",
        "VALIDATE_PRODUCT": "YES",
    },
}


def bibliotheques(plateforme):
    """Dossiers de bibliothèques et options d'édition de liens pour iphoneos ou le simulateur."""
    appareil = plateforme == "iphoneos"
    # Simulateur : le pont Tailscale y est remplacé par un module vide (captures.yml).
    dossiers = ["tsbridge/lib/iOS", "acciocode/lib/iOS", "acciopunktfunk/lib/iphoneos"] if appareil else [
                "tsbridge/lib/iOS-Sim", "acciocode/lib/iOS-Sim", "acciopunktfunk/lib/iphonesimulator"]
    liens = ["-ltsbridge", "-lacciocode", "-lpunktfunk_ffi", "-lresolv"]
    cadres = ["Security", "CoreFoundation", "SystemConfiguration", "Network"] if appareil else [
        "Security", "SystemConfiguration"]
    for c in cadres:
        liens += ["-framework", c]
    return ["$(inherited)"] + [f"$(PROJECT_DIR)/libs/{d}" for d in dossiers], ["$(inherited)"] + liens


def reglages_cible(config):
    appareil_dossiers, appareil_liens = bibliotheques("iphoneos")
    sim_dossiers, sim_liens = bibliotheques("iphonesimulator")
    r = {
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "CLANG_ENABLE_MODULES": "YES",
        "CODE_SIGN_IDENTITY": "iPhone Developer",
        "CODE_SIGN_IDENTITY[sdk=iphoneos*]": "iPhone Developer",
        "CURRENT_PROJECT_VERSION": "1",
        "GCC_PRECOMPILE_PREFIX_HEADER": "YES",
        "GCC_PREFIX_HEADER": "AccioPC/Prefixe.pch",
        "HEADER_SEARCH_PATHS": [
            "$(inherited)",
            "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/include",
            "$(PROJECT_DIR)/libs/**",
            "$(PROJECT_DIR)/AccioPC/Stream",
        ],
        "INFOPLIST_FILE": "AccioPC/Info.plist",
        "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.games",
        "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
        "LIBRARY_SEARCH_PATHS[sdk=iphoneos*]": appareil_dossiers,
        "LIBRARY_SEARCH_PATHS[sdk=iphonesimulator*]": sim_dossiers,
        "MARKETING_VERSION": "9.0.2",
        "OTHER_LDFLAGS[sdk=iphoneos*]": appareil_liens,
        "OTHER_LDFLAGS[sdk=iphonesimulator*]": sim_liens,
        # Identifiant d'installation : le garder permet la mise à jour par SideStore sans perte.
        "PRODUCT_BUNDLE_IDENTIFIER": "com.moonlight-stream.Moonlight",
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "PROVISIONING_PROFILE": "",
        "SKIP_INSTALL": "NO",
        # Passerelle présente : X1Kit (déclarations internes) visible depuis l'Objective-C.
        "SWIFT_OBJC_BRIDGING_HEADER": "AccioPC/Input/AccioPasserelleSwift.h",
        "SWIFT_OBJC_INTERFACE_HEADER_NAME": "AccioPC-Swift.h",
        "SWIFT_SWIFT3_OBJC_INFERENCE": "Default",
        "SWIFT_VERSION": "5.0",
        "WRAPPER_EXTENSION": "app",
    }
    if config == "Debug":
        r["SWIFT_OPTIMIZATION_LEVEL"] = "-Onone"
    else:
        r["SWIFT_OPTIMIZATION_LEVEL"] = "-O"
        r["SWIFT_COMPILATION_MODE"] = "wholemodule"
    return r


TYPES = {
    ".m": "sourcecode.c.objc", ".h": "sourcecode.c.h", ".c": "sourcecode.c.c", ".swift": "sourcecode.swift",
    ".pch": "sourcecode.c.h", ".plist": "text.plist.xml", ".xcassets": "folder.assetcatalog",
    ".storyboard": "file.storyboard", ".xib": "file.xib", ".a": "archive.ar", ".framework": "wrapper.framework",
    ".tbd": "sourcecode.text-based-dylib-definition", ".xcdatamodel": "wrapper.xcdatamodel",
    ".strings": "text.plist.strings", ".json": "text.json",
}
COMPILES = {".m", ".c", ".swift", ".xcdatamodeld"}
PAQUETS_DOSSIERS = {".xcassets", ".xcdatamodeld"}  # dossiers vus comme un seul fichier


def ident(*cle):
    return hashlib.sha1("\0".join(cle).encode("utf-8")).hexdigest()[:24].upper()


class Projet:
    def __init__(self):
        self.objets = {}

    def ajoute(self, cle, objet, commentaire):
        i = ident(*cle)
        assert i not in self.objets, cle
        self.objets[i] = (objet, commentaire)
        return i


def fichiers_appli():
    """Fichiers du dossier de l'appli, en chemins relatifs au dépôt (paquets compris)."""
    trouves = []
    racine = os.path.join(DEPOT, "AccioPC")
    for dossier, sous, noms in os.walk(racine):
        rel = os.path.relpath(dossier, DEPOT).replace(os.sep, "/")
        for s in list(sous):
            ext = os.path.splitext(s)[1]
            if ext in PAQUETS_DOSSIERS:
                trouves.append(f"{rel}/{s}")
                sous.remove(s)
        sous.sort()
        for n in sorted(noms):
            if os.path.splitext(n)[1] in TYPES and not n.startswith("."):
                trouves.append(f"{rel}/{n}")
    return sorted(trouves)


def genere():
    p = Projet()
    construits = {"sources": [], "ressources": [], "liens": [], "activite": [], "inclusion": []}
    racine = ident("groupe", "#racine")
    appli = ident("groupe", "AccioPC")
    groupes = {"AccioPC": (appli, [], "AccioPC")}  # chemin du dossier -> (id, enfants, nom)

    def groupe(chemin):
        if chemin not in groupes:
            parent, _, nom = chemin.rpartition("/")
            groupe(parent)
            groupes[chemin] = (ident("groupe", chemin), [], nom)
            groupes[parent][1].append(groupes[chemin][0])
        return groupes[chemin][0]

    def reference(chemin, arbre, nom):
        ext = os.path.splitext(chemin)[1]
        obj = {"isa": "PBXFileReference", "lastKnownFileType": TYPES[ext], "name": nom, "path": chemin,
               "sourceTree": arbre}
        if ext in (".m", ".h", ".c", ".swift", ".pch"):
            obj["fileEncoding"] = "4"
        return p.ajoute(("ref", arbre, chemin), obj, nom)

    def construit(phase, ref, nom):
        bf = p.ajoute(("construit", phase, ref), {"isa": "PBXBuildFile", "fileRef": ref}, f"{nom} in {phase}")
        construits[phase].append((bf, f"{nom} in {phase}"))

    # Dossier de l'appli : un groupe par dossier, chemin relatif à son groupe parent.
    for chemin in fichiers_appli():
        dossier, _, nom = chemin.rpartition("/")
        groupe(dossier)
        ext = os.path.splitext(nom)[1]
        if ext == ".xcdatamodeld":
            versions = sorted(v for v in os.listdir(os.path.join(DEPOT, chemin)) if v.endswith(".xcdatamodel"))
            enfants = [p.ajoute(("ref", "modele", f"{chemin}/{v}"),
                                {"isa": "PBXFileReference", "lastKnownFileType": "wrapper.xcdatamodel",
                                 "path": v, "sourceTree": "<group>"}, v) for v in versions]
            courante = re.search(r"<key>_XCCurrentVersionName</key>\s*<string>([^<]+)</string>",
                                 open(os.path.join(DEPOT, chemin, ".xccurrentversion"), encoding="utf-8").read()).group(1)
            ref = p.ajoute(("ref", "<group>", chemin), {
                "isa": "XCVersionGroup", "children": enfants, "currentVersion": ident("ref", "modele", f"{chemin}/{courante}"),
                "path": nom, "sourceTree": "<group>", "versionGroupType": "wrapper.xcdatamodel"}, nom)
        else:
            obj = {"isa": "PBXFileReference", "lastKnownFileType": TYPES[ext], "path": nom, "sourceTree": "<group>"}
            if ext in (".m", ".h", ".c", ".swift", ".pch"):
                obj["fileEncoding"] = "4"
            ref = p.ajoute(("ref", "<group>", chemin), obj, nom)
        groupes[dossier][1].append(ref)
        if ext in COMPILES:
            construit("sources", ref, nom)
        elif ext in (".xcassets", ".storyboard", ".xib", ".strings"):
            construit("ressources", ref, nom)

    externes = []
    # L’extension n’embarque ni le transport, ni l’identité, ni le décodeur.
    partage = "AccioPC/Utility/SessionAccio.swift"
    construit("activite", ident("ref", "<group>", partage), os.path.basename(partage))
    for nom in ("Info.plist", "ActiviteAccio.swift", "VuesSession.swift"):
        ref = reference(f"{ACTIVITE}/{nom}", "SOURCE_ROOT", nom)
        externes.append(ref)
        if nom.endswith(".swift"):
            construit("activite", ref, nom)
    for chemin in SOURCES_EXTERNES:
        ref = reference(chemin, "SOURCE_ROOT", os.path.basename(chemin))
        externes.append(ref)
        construit("sources", ref, os.path.basename(chemin))
    for chemin in RESSOURCES_EXTERNES:
        ref = reference(chemin, "SOURCE_ROOT", os.path.basename(chemin))
        externes.append(ref)
        construit("ressources", ref, os.path.basename(chemin))
    liees = []
    for chemin in ARCHIVES:
        ref = reference(chemin, "SOURCE_ROOT", os.path.basename(chemin))
        liees.append(ref)
        construit("liens", ref, os.path.basename(chemin))
    for chemin in SYSTEME:
        ref = reference(chemin, "SDKROOT", os.path.basename(chemin))
        liees.append(ref)
        construit("liens", ref, os.path.basename(chemin))

    paquets, produits = [], []
    for dossier, noms in PAQUETS.items():
        pk = p.ajoute(("paquet", dossier), {"isa": "XCLocalSwiftPackageReference", "relativePath": dossier},
                      f'XCLocalSwiftPackageReference "{dossier}"')
        paquets.append(pk)
        for nom in noms:
            pr = p.ajoute(("produit", dossier, nom), {"isa": "XCSwiftPackageProductDependency", "package": pk,
                                                       "productName": nom}, nom)
            produits.append(pr)
            bf = p.ajoute(("construit", "liens", pr), {"isa": "PBXBuildFile", "productRef": pr}, f"{nom} in liens")
            construits["liens"].append((bf, f"{nom} in liens"))

    app = p.ajoute(("produit-appli",), {"isa": "PBXFileReference", "explicitFileType": "wrapper.application",
                                        "includeInIndex": "0", "path": f"{CIBLE}.app",
                                        "sourceTree": "BUILT_PRODUCTS_DIR"}, f"{CIBLE}.app")

    extension = p.ajoute(("produit-activite",), {
        "isa": "PBXFileReference", "explicitFileType": "wrapper.app-extension", "includeInIndex": "0",
        "path": f"{ACTIVITE}.appex", "sourceTree": "BUILT_PRODUCTS_DIR"}, f"{ACTIVITE}.appex")
    inclusion = p.ajoute(("inclure-activite",), {
        "isa": "PBXBuildFile", "fileRef": extension, "settings": {"ATTRIBUTES": ["RemoveHeadersOnCopy"]}},
        f"{ACTIVITE}.appex")
    construits["inclusion"].append((inclusion, ACTIVITE))

    # Groupes : l'appli (un groupe par dossier), les fichiers externes, les bibliothèques, les produits.
    for i, enfants, nom in groupes.values():
        p.objets[i] = ({"isa": "PBXGroup", "children": enfants, "path": nom, "sourceTree": "<group>"}, nom)
    ext_g = p.ajoute(("groupe", "#externes"), {"isa": "PBXGroup", "children": externes, "name": "Externes",
                                               "sourceTree": "<group>"}, "Externes")
    lib_g = p.ajoute(("groupe", "#liees"), {"isa": "PBXGroup", "children": liees, "name": "Bibliothèques",
                                            "sourceTree": "<group>"}, "Bibliothèques")
    prod_g = p.ajoute(("groupe", "#produits"), {"isa": "PBXGroup", "children": [app, extension], "name": "Products",
                                                "sourceTree": "<group>"}, "Products")
    p.objets[racine] = ({"isa": "PBXGroup", "children": [appli, ext_g, lib_g, prod_g], "sourceTree": "<group>"}, None)

    def phase(isa, nom, cle, extra=None):
        obj = {"isa": isa, "buildActionMask": "2147483647", "files": [b for b, _ in construits[cle]] if cle else [],
               "runOnlyForDeploymentPostprocessing": "0"}
        obj.update(extra or {})
        return p.ajoute(("phase", nom), obj, nom)

    phases = [
        phase("PBXShellScriptBuildPhase", VERIFICATION_NATIVE["name"], None, {
            "alwaysOutOfDate": "1", "inputPaths": VERIFICATION_NATIVE["inputPaths"],
            "name": VERIFICATION_NATIVE["name"], "outputPaths": [], "shellPath": "/bin/bash",
            "shellScript": VERIFICATION_NATIVE["shellScript"]}),
        phase("PBXSourcesBuildPhase", "Sources", "sources"),
        phase("PBXFrameworksBuildPhase", "Frameworks", "liens"),
        phase("PBXResourcesBuildPhase", "Resources", "ressources"),
        phase("PBXCopyFilesBuildPhase", "Extensions", "inclusion",
              {"name": "Extensions", "dstPath": "", "dstSubfolderSpec": "13"}),
    ]

    def configurations(proprietaire, reglages):
        ids = [p.ajoute(("config", proprietaire, nom), {"isa": "XCBuildConfiguration", "buildSettings": r, "name": nom},
                        nom) for nom, r in reglages.items()]
        return p.ajoute(("configs", proprietaire), {"isa": "XCConfigurationList", "buildConfigurations": ids,
                                                     "defaultConfigurationIsVisible": "0",
                                                     "defaultConfigurationName": "Release"},
                        f'Build configuration list for {proprietaire}')

    def reglages_activite(config):
        app = reglages_cible(config)
        return {
            "APPLICATION_EXTENSION_API_ONLY": "YES", "SKIP_INSTALL": "YES",
            "CURRENT_PROJECT_VERSION": app["CURRENT_PROJECT_VERSION"], "MARKETING_VERSION": app["MARKETING_VERSION"],
            "PRODUCT_BUNDLE_IDENTIFIER": app["PRODUCT_BUNDLE_IDENTIFIER"] + ".activite",
            "PRODUCT_NAME": "$(TARGET_NAME)", "SWIFT_VERSION": app["SWIFT_VERSION"],
            "INFOPLIST_FILE": f"{ACTIVITE}/Info.plist",
            "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks",
                                        "@executable_path/../../Frameworks"],
        }

    activite = p.ajoute(("cible", ACTIVITE), {
        "isa": "PBXNativeTarget", "name": ACTIVITE, "productName": ACTIVITE, "productReference": extension,
        "productType": "com.apple.product-type.app-extension", "buildRules": [], "dependencies": [],
        "buildConfigurationList": configurations(f'PBXNativeTarget "{ACTIVITE}"',
                                                 {c: reglages_activite(c) for c in PROJET_CONFIGS}),
        "buildPhases": [phase("PBXSourcesBuildPhase", "Sources activité", "activite"),
                        phase("PBXFrameworksBuildPhase", "Frameworks activité", None),
                        phase("PBXResourcesBuildPhase", "Ressources activité", None)]}, ACTIVITE)
    proxy = p.ajoute(("proxy", ACTIVITE), {
        "isa": "PBXContainerItemProxy", "containerPortal": ident("projet"), "proxyType": "1",
        "remoteGlobalIDString": activite, "remoteInfo": ACTIVITE}, "PBXContainerItemProxy")
    dependance = p.ajoute(("dependance", ACTIVITE), {
        "isa": "PBXTargetDependency", "target": activite, "targetProxy": proxy}, "PBXTargetDependency")
    cible = p.ajoute(("cible", CIBLE), {
        "isa": "PBXNativeTarget",
        "buildConfigurationList": configurations(f'PBXNativeTarget "{CIBLE}"',
                                                 {c: reglages_cible(c) for c in ("Debug", "Release")}),
        "buildPhases": phases, "buildRules": [], "dependencies": [dependance], "name": CIBLE,
        "packageProductDependencies": produits, "productName": CIBLE, "productReference": app,
        "productType": "com.apple.product-type.application"}, CIBLE)
    projet = p.ajoute(("projet",), {
        "isa": "PBXProject",
        "attributes": {"BuildIndependentTargetsInParallel": "YES", "LastUpgradeCheck": "2700",
                       "ORGANIZATIONNAME": "Sffinx"},
        "buildConfigurationList": configurations(f'PBXProject "{CIBLE}"',
                                                 {c: {**PROJET_COMMUN, **PROJET_CONFIGS[c]} for c in ("Debug", "Release")}),
        "compatibilityVersion": "Xcode 8.0", "developmentRegion": "en", "hasScannedForEncodings": "0",
        "knownRegions": ["en", "Base"], "mainGroup": racine, "packageReferences": paquets,
        "productRefGroup": prod_g, "projectDirPath": "", "projectRoot": "", "targets": [cible, activite]}, "Project object")
    return ecrit(p, projet)


NU = re.compile(r"^[A-Za-z0-9_$/.]+$")


def chaine(v):
    if v != "" and NU.match(v) and not v.startswith("$(") and "//" not in v:
        return v
    v = v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")
    return f'"{v}"'


def ecrit(p, racine):
    def valeur(v, n):
        if isinstance(v, dict):
            dedans = "".join(f"{chr(9) * (n + 1)}{chaine(k)} = {valeur(v[k], n + 1)};\n" for k in sorted(v, key=cle_tri))
            return "{\n" + dedans + "\t" * n + "}"
        if isinstance(v, list):
            dedans = "".join(f"{chr(9) * (n + 1)}{valeur(x, n + 1)},\n" for x in v)
            return "(\n" + dedans + "\t" * n + ")"
        if v in p.objets and p.objets[v][1]:
            return f"{v} /* {p.objets[v][1]} */"
        return chaine(v)

    sortie = ["// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 54;\n\tobjects = {\n"]
    for isa in sorted({o["isa"] for o, _ in p.objets.values()}):
        sortie.append(f"\n/* Begin {isa} section */\n")
        for i in sorted(k for k, (o, _) in p.objets.items() if o["isa"] == isa):
            objet, commentaire = p.objets[i]
            tete = f"{i} /* {commentaire} */" if commentaire else i
            sortie.append(f"\t\t{tete} = {valeur(objet, 2)};\n")
        sortie.append(f"/* End {isa} section */\n")
    sortie.append(f"\t}};\n\trootObject = {racine} /* Project object */;\n}}\n")
    return "".join(sortie)


def cle_tri(k):
    return (k != "isa", k)


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--verifier", action="store_true")
    args = a.parse_args()
    texte = genere()
    if args.verifier:
        actuel = open(PROJET, encoding="utf-8").read() if os.path.exists(PROJET) else ""
        if actuel != texte:
            sys.exit("Le projet Xcode n'est pas à jour : lancer python3 BuildScripts/generer-projet.py")
        print("Projet Xcode à jour.")
        return
    with open(PROJET, "w", encoding="utf-8", newline="\n") as f:
        f.write(texte)
    print(f"Projet écrit : {os.path.relpath(PROJET, DEPOT)}")


if __name__ == "__main__":
    main()
