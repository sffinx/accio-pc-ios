#!/usr/bin/env python3
"""Licences de tout ce que l'IPA embarque : aucune GPL, LGPL ni AGPL.

    python3 BuildScripts/verifier-licences.py [--punktfunk <source préparé>] [--go]
        [--mentions <fichier> --toolchain <version de Rust>]

- Rust : `cargo metadata --locked` du code manuel (libs/acciocode) et, si son source préparé est
  donné, de la bibliothèque Punktfunk (paquet punktfunk-ffi et ses dépendances réelles).
- Go : modules liés au pont Tailscale (`go list -deps`), licence lue dans leur fichier LICENSE.
- Bibliothèques fournies dans le dépôt : seuls les dossiers connus de libs/ sont admis.
- OpenSSL (paquet binaire) et X1Kit (sous-module) : licence attendue vérifiée.

`--mentions` écrit aussi le fichier des mentions que l'IPA embarque (`ComposantsTiers.txt`) :
textes de licence de Punktfunk, X1Kit, OpenSSL, des bibliothèques standard de Rust et de Go, et de
chaque bibliothèque Rust ou module Go lié dans l'appli. Il demande `--punktfunk` et `--go`.
"""
import argparse
import html
import json
import os
import re
import subprocess
import sys

ADMISES = {
    "MIT", "MIT-0", "Apache-2.0", "ISC", "BSD-2-Clause", "BSD-3-Clause", "0BSD", "Zlib",
    "Unicode-3.0", "Unicode-DFS-2016", "Unlicense", "CC0-1.0", "BSL-1.0", "MPL-2.0", "BSD",
    # Racines de confiance de Mozilla embarquées par webpki-roots : licence de données permissive.
    "CDLA-Permissive-2.0",
}
LIBS_ADMISES = {"acciocode", "acciopunktfunk", "tsbridge"}
CIBLE = "aarch64-apple-ios"
FICHIER_MENTION = re.compile(r"^(LICEN[CS]E|COPYING|COPYRIGHT|NOTICE|UNLICENSE)([-._][\w.-]*)?$", re.I)
EXTENSIONS_CODE = (".rs", ".go", ".c", ".h", ".py", ".toml", ".json", ".yml", ".yaml", ".sh")
DEPOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def expression_admise(expr):
    """Évalue une expression SPDX (OR, AND, WITH, parenthèses, ancienne barre oblique)."""
    jetons = re.findall(r"\(|\)|[^\s()]+", expr.replace("/", " OR "))
    pos = 0

    def ou():
        nonlocal pos
        ok = et()
        while pos < len(jetons) and jetons[pos] == "OR":
            pos += 1
            ok = et() or ok
        return ok

    def et():
        nonlocal pos
        ok = terme()
        while pos < len(jetons) and jetons[pos] == "AND":
            pos += 1
            ok = terme() and ok
        return ok

    def terme():
        nonlocal pos
        j = jetons[pos]
        pos += 1
        if j == "(":
            ok = ou()
            if jetons[pos] != ")":
                raise ValueError(f"parenthèse non fermée : {expr}")
            pos += 1
            return ok
        if pos < len(jetons) and jetons[pos] == "WITH":
            pos += 2
        return j in ADMISES

    ok = ou()
    if pos != len(jetons):
        raise ValueError(f"expression illisible : {expr}")
    return ok


def licence_texte(dossier):
    for nom in sorted(os.listdir(dossier)):
        if re.match(r"(LICEN[CS]E|COPYING)", nom, re.I) and os.path.isfile(os.path.join(dossier, nom)):
            texte = open(os.path.join(dossier, nom), encoding="utf-8", errors="replace").read()
            if re.search(r"GNU (AFFERO|LESSER|LIBRARY|GENERAL PUBLIC)", texte):
                return None
            if re.search(r"Mozilla Public License,? [Vv]ersion 2\.0", texte):
                return "MPL-2.0"
            if "Apache License" in texte:
                return "Apache-2.0"
            if "Redistribution and use in source and binary forms" in texte:
                return "BSD"
            if "Permission is hereby granted, free of charge" in texte:
                return "MIT"
            if re.search(r"Permission to use, copy, modify, and(/or)? distribute", texte):
                return "ISC"
    return None


def lire(chemin):
    return open(chemin, encoding="utf-8", errors="replace").read().strip()


def mentions_dossier(dossier):
    """Textes de licence et de mentions posés à la racine d'un dossier."""
    return [lire(os.path.join(dossier, nom)) for nom in sorted(os.listdir(dossier))
            if FICHIER_MENTION.match(nom) and not nom.lower().endswith(EXTENSIONS_CODE)
            and os.path.isfile(os.path.join(dossier, nom))]


def rust(manifeste, paquet, options=()):
    """Bibliothèques que tire `paquet` pour l'iPhone (graphe résolu, pas tout l'espace de travail).

    Renvoie leur nombre, les refus de licence, et celles liées dans l'appli (dépendances normales,
    hors macros procédurales, qui ne servent qu'à la compilation) avec leurs textes de licence.
    Les paquets locaux sans texte propre sont le code de Punktfunk lui-même, couvert par sa licence.
    """
    meta = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", CIBLE,
         "--manifest-path", manifeste, *options],
        capture_output=True, check=True, text=True, encoding="utf-8").stdout)
    paquets = {p["id"]: p for p in meta["packages"]}
    noeuds = {n["id"]: n for n in meta["resolve"]["nodes"]}
    racine = next(i for i, p in paquets.items() if p["name"] == paquet)

    def macro(i):
        return any("proc-macro" in cible["kind"] for cible in paquets[i]["targets"])

    def parcours(genres, franchir):
        vus, pile = set(), [racine]
        while pile:
            i = pile.pop()
            if i in vus:
                continue
            vus.add(i)
            if franchir(i):
                pile += [d["pkg"] for d in noeuds[i]["deps"]
                         if any(k.get("kind") in genres for k in d["dep_kinds"])]
        return vus - {racine}

    tires = parcours((None, "build"), lambda i: True)
    refus = []
    for i in sorted(tires):
        p = paquets[i]
        lic = p.get("license")
        if not lic or not expression_admise(lic):
            refus.append(f"Rust {p['name']} {p['version']} : {lic or 'licence absente'}")
    lies = []
    for i in sorted(parcours((None,), lambda i: not macro(i))):
        p = paquets[i]
        textes = [] if macro(i) else mentions_dossier(os.path.dirname(p["manifest_path"]))
        if macro(i) or (p["source"] is None and not textes):
            continue
        lies.append((f"{p['name']} {p['version']}", p.get("license") or "?", textes))
    return len(tires), refus, lies


def go(dossier):
    """Modules liés au pont Tailscale compilé pour l'iPhone, refus et textes de licence."""
    env = dict(os.environ, GOOS="ios", GOARCH="arm64", CGO_ENABLED="1")
    lignes = subprocess.run(
        ["go", "-C", dossier, "list", "-deps", "-tags", "ts_omit_logtail",
         "-f", "{{with .Module}}{{if not .Main}}{{.Path}}|{{.Version}}|{{.Dir}}{{end}}{{end}}", "./..."],
        capture_output=True, check=True, text=True, encoding="utf-8", env=env).stdout.split()
    refus, lies = [], []
    modules = sorted(set(lignes))
    for ligne in modules:
        chemin, version, source = ligne.split("|", 2)
        lic = licence_texte(source) if source else None
        if lic not in ADMISES:
            refus.append(f"Go {chemin} {version} : {lic or 'licence non reconnue'}")
        lies.append((f"{chemin} {version}", lic or "?", mentions_dossier(source) if source else []))
    return len(modules), refus, lies


def texte_html(chemin):
    """Texte d'une page HTML de mentions (celle de la bibliothèque standard de Rust)."""
    t = open(chemin, encoding="utf-8").read()
    t = re.sub(r"(?is)<(script|style)\b.*?</\1>", "", t)
    t = re.sub(r"(?i)<br\s*/?>|</(p|li|h[1-6]|div|tr|pre|ul|ol|table|dt|dd)>", "\n", t)
    t = html.unescape(re.sub(r"<[^>]+>", "", t))
    t = "\n".join(ligne.rstrip() for ligne in t.splitlines())
    return re.sub(r"\n{3,}", "\n\n", t).strip()


def ecrire_mentions(chemin, toolchain, rust_lies, go_lies):
    """Fichier des mentions embarqué dans l'IPA : composants nommés, puis bibliothèques groupées
    par texte de licence identique (chaque texte une seule fois)."""
    racine_rust = subprocess.run(["rustc", f"+{toolchain}", "--print", "sysroot"],
                                 capture_output=True, check=True, text=True).stdout.strip()
    doc_rust = os.path.join(racine_rust, "share", "doc", "rust")
    version_go = subprocess.run(["go", "env", "GOVERSION"], capture_output=True, check=True, text=True).stdout.strip()
    racine_go = subprocess.run(["go", "env", "GOROOT"], capture_output=True, check=True, text=True).stdout.strip()
    paquet = open(os.path.join(DEPOT, "BuildScripts", "OpenSSL", "Package.swift"), encoding="utf-8").read()
    openssl = re.search(r"releases/download/(3\.\d+\.\d+)", paquet).group(1)
    apache = lire(os.path.join(doc_rust, "licenses", "Apache-2.0.txt"))

    trait = "=" * 78
    blocs = [
        "Composants tiers d'Accio PC pour iPhone et iPad\n\n"
        "Accio PC est sous l'avis « Tous droits réservés » de son auteur. Les composants ci-dessous\n"
        "sont compilés dans l'appli et restent sous leur propre licence ; leurs mentions suivent.",
        f"Punktfunk (moteur de session) : MIT\n\n{lire(os.path.join(DEPOT, 'BuildScripts', 'Punktfunk', 'LICENSE-MIT'))}",
        f"X1Kit (souris Citrix X1) : MIT\n\n{lire(os.path.join(DEPOT, 'X1Kit', 'LICENSE.md'))}",
        "Liste française de BIP-39 (phrase de secours) : MIT\n\n"
        f"{lire(os.path.join(DEPOT, 'libs', 'acciocode', 'src', 'donnees', 'LICENCE-BIP39.txt'))}",
        f"OpenSSL {openssl} : Apache-2.0\n\n"
        "Copyright (c) 1998-2026 The OpenSSL Project Authors\n"
        f"Copyright (c) 1995-1998 Eric A. Young, Tim J. Hudson\n\n{apache}",
        f"Bibliothèque standard de Rust {toolchain} : MIT OR Apache-2.0\n\n"
        f"{texte_html(os.path.join(doc_rust, 'COPYRIGHT-library.html'))}",
        f"Go {version_go.removeprefix('go')} (bibliothèque standard et exécution) : BSD-3-Clause\n\n"
        f"{lire(os.path.join(racine_go, 'LICENSE'))}",
    ]
    for titre, lies in (("Bibliothèques Rust", rust_lies), ("Modules Go", go_lies)):
        # Même texte à la mise en page près : un seul exemplaire (le premier rencontré).
        groupes = {}
        for nom, lic, textes in sorted(set((n, l, tuple(t)) for n, l, t in lies)):
            cle = tuple(" ".join(x.split()) for x in textes)
            groupes.setdefault(cle, (textes, []))[1].append(f"  {nom} ({lic})")
        for textes, noms in sorted(groupes.values(), key=lambda g: g[1][0]):
            blocs.append(f"{titre} :\n" + "\n".join(noms) + "\n\n" + "\n\n".join(textes))
    with open(chemin, "w", encoding="utf-8", newline="\n") as f:
        f.write(f"\n\n{trait}\n\n".join(blocs) + "\n")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--punktfunk", help="source Punktfunk préparé par BuildScripts/Punktfunk/prepare.py")
    p.add_argument("--go", action="store_true", help="contrôler aussi les modules Go du pont Tailscale")
    p.add_argument("--mentions", help="écrire le fichier des mentions embarqué dans l'IPA")
    p.add_argument("--toolchain", help="version de Rust du moteur, pour les mentions de sa bibliothèque standard")
    args = p.parse_args()
    if args.mentions and not (args.punktfunk and args.go and args.toolchain):
        p.error("--mentions demande --punktfunk, --go et --toolchain")
    lies = {"rust": [], "go": []}
    refus = []

    libs = {n for n in os.listdir(os.path.join(DEPOT, "libs")) if os.path.isdir(os.path.join(DEPOT, "libs", n))}
    refus += [f"libs/{n} : bibliothèque fournie non admise" for n in sorted(libs - LIBS_ADMISES)]

    n, r, l = rust(os.path.join(DEPOT, "libs", "acciocode", "Cargo.toml"), "acciocode")
    print(f"Code manuel : {n} bibliothèques Rust")
    refus += r
    lies["rust"] += l
    if args.punktfunk:
        n, r, l = rust(os.path.join(args.punktfunk, "Cargo.toml"), "punktfunk-ffi", ["--features", "quic"])
        print(f"Punktfunk : {n} bibliothèques Rust")
        refus += r
        lies["rust"] += l
    if args.go:
        n, r, l = go(os.path.join(DEPOT, "libs", "tsbridge", "src"))
        print(f"Pont Tailscale : {n} modules Go")
        refus += r
        lies["go"] += l
    if args.mentions:
        refus += [f"{nom} : aucun texte de licence à joindre" for nom, _, textes in lies["rust"] + lies["go"]
                  if not textes]

    paquet = open(os.path.join(DEPOT, "BuildScripts", "OpenSSL", "Package.swift"), encoding="utf-8").read()
    if not re.search(r"openssl-iosx/releases/download/3\.", paquet):
        refus.append("OpenSSL : version 3 attendue (Apache-2.0)")
    x1 = os.path.join(DEPOT, "X1Kit")
    if os.path.isdir(x1) and os.listdir(x1) and licence_texte(x1) != "MIT":
        refus.append("X1Kit : licence MIT attendue")

    for r in refus:
        print(f"Refusé : {r}")
    if refus:
        sys.exit(f"{len(refus)} composant(s) sous une licence non admise.")
    print("Licences admises pour tout ce que l'IPA embarque.")
    if args.mentions:
        ecrire_mentions(args.mentions, args.toolchain, lies["rust"], lies["go"])
        print(f"Mentions : {len(set(n for n, _, _ in lies['rust']))} bibliothèques Rust et "
              f"{len(set(n for n, _, _ in lies['go']))} modules Go liés, dans {args.mentions}")


if __name__ == "__main__":
    main()
