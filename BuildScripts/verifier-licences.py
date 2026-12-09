#!/usr/bin/env python3
"""Licences de tout ce que l'IPA embarque : aucune GPL, LGPL ni AGPL.

    python3 BuildScripts/verifier-licences.py [--punktfunk <source préparé>] [--go]

- Rust : `cargo metadata --locked` du code manuel (libs/acciocode) et, si son source préparé est
  donné, de la bibliothèque Punktfunk (paquet punktfunk-ffi et ses dépendances réelles).
- Go : modules liés au pont Tailscale (`go list -deps`), licence lue dans leur fichier LICENSE.
- Bibliothèques fournies dans le dépôt : seuls les dossiers connus de libs/ sont admis.
- OpenSSL (paquet binaire) et X1Kit (sous-module) : licence attendue vérifiée.
"""
import argparse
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


def rust(manifeste, paquet=None, options=()):
    meta = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--manifest-path", manifeste, *options],
        capture_output=True, check=True, text=True).stdout)
    paquets = {p["id"]: p for p in meta["packages"]}
    if paquet:
        # Seulement ce que le paquet tire réellement (graphe résolu), pas tout l'espace de travail.
        noeuds = {n["id"]: n for n in meta["resolve"]["nodes"]}
        racine = next(i for i, p in paquets.items() if p["name"] == paquet)
        vus, pile = set(), [racine]
        while pile:
            i = pile.pop()
            if i in vus:
                continue
            vus.add(i)
            pile += [d["pkg"] for d in noeuds[i]["deps"]
                     if any(k.get("kind") in (None, "build") for k in d["dep_kinds"])]
        ids = vus
    else:
        ids = set(paquets) - set(meta["workspace_members"])
    refus = []
    for i in sorted(ids):
        p = paquets[i]
        if p["source"] is None and p["name"] == paquet:
            continue
        lic = p.get("license")
        if not lic or not expression_admise(lic):
            refus.append(f"Rust {p['name']} {p['version']} : {lic or 'licence absente'}")
    return len(ids), refus


def go(dossier):
    lignes = subprocess.run(
        ["go", "-C", dossier, "list", "-deps", "-tags", "ts_omit_logtail",
         "-f", "{{with .Module}}{{if not .Main}}{{.Path}}|{{.Version}}|{{.Dir}}{{end}}{{end}}", "./..."],
        capture_output=True, check=True, text=True).stdout.split()
    refus = []
    modules = sorted(set(lignes))
    for ligne in modules:
        chemin, version, source = ligne.split("|", 2)
        lic = licence_texte(source) if source else None
        if lic not in ADMISES:
            refus.append(f"Go {chemin} {version} : {lic or 'licence non reconnue'}")
    return len(modules), refus


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--punktfunk", help="source Punktfunk préparé par BuildScripts/Punktfunk/prepare.py")
    p.add_argument("--go", action="store_true", help="contrôler aussi les modules Go du pont Tailscale")
    args = p.parse_args()
    refus = []

    libs = {n for n in os.listdir(os.path.join(DEPOT, "libs")) if os.path.isdir(os.path.join(DEPOT, "libs", n))}
    refus += [f"libs/{n} : bibliothèque fournie non admise" for n in sorted(libs - LIBS_ADMISES)]

    n, r = rust(os.path.join(DEPOT, "libs", "acciocode", "Cargo.toml"))
    print(f"Code manuel : {n} bibliothèques Rust")
    refus += r
    if args.punktfunk:
        n, r = rust(os.path.join(args.punktfunk, "Cargo.toml"), "punktfunk-ffi", ["--features", "quic"])
        print(f"Punktfunk : {n} bibliothèques Rust")
        refus += r
    if args.go:
        n, r = go(os.path.join(DEPOT, "libs", "tsbridge", "src"))
        print(f"Pont Tailscale : {n} modules Go")
        refus += r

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


if __name__ == "__main__":
    main()
