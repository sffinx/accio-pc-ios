#!/usr/bin/env python3
"""Provenance du code : chaque ligne suivie doit venir d'un auteur d'Accio PC.

Passe `git blame -w` sur tous les fichiers suivis (le sous-module X1Kit a son propre dépôt et sa
licence MIT) et compte les lignes dont l'auteur n'est pas dans AUTEURS. Cherche aussi les mentions
d'auteur ou d'attribution laissées dans le texte. Les commits de `provenance-mecaniques.txt` (pur
renommage ou en-tête) sont ignorés, pour qu'un renommage ne fasse pas passer une ligne pour nôtre.
Comme git blame ne retrouve pas toujours l'auteur d'une ligne renommée, chaque fichier présent dans
l'application d'origine et encore suivi (même déplacé ou modifié sur place) est aussi listé : un
fichier réécrit est supprimé dans un commit, puis son remplaçant ajouté dans un autre.

    python3 BuildScripts/verifier-provenance.py            # rapport
    python3 BuildScripts/verifier-provenance.py --strict   # échoue au premier écart

Nécessite l'historique complet (`fetch-depth: 0` sur GitHub).
"""
import argparse
import collections
import os
import re
import subprocess
import sys

AUTEURS = {"sffinx"}
# Mentions qui signalent un en-tête ou une attribution hérités.
MENTIONS = re.compile(r"Created by (?!sffinx)|Cameron Gutman|Diego Waxemberg|cgutman|Limelight", re.I)
# Fichiers où la mention est légitime : liste des commits ignorés, ce vérificateur, sous-module,
# valeurs de compatibilité de l'installation (nom de la base, mot de passe PKCS#12) et leur test.
MENTIONS_PERMISES = {"BuildScripts/verifier-provenance.py", "BuildScripts/provenance-mecaniques.txt", ".gitmodules",
                     "AccioPC/Compatibility/InstallationIdentity.h", "BuildScripts/Tests/donnees.m"}

# Dernier commit de l'application d'origine, juste avant le premier commit d'Accio PC.
ORIGINE = "02dc9780496eeeac6d01c8bbdccb8b6fe71ef28a"

ICI = os.path.dirname(os.path.abspath(__file__))
DEPOT = os.path.dirname(ICI)


def git(*args):
    return subprocess.run(["git", "-C", DEPOT, *args], capture_output=True, check=True).stdout


def fichiers():
    sortie = git("ls-files", "-s", "-z").decode("utf-8")
    for entree in filter(None, sortie.split("\0")):
        mode, _, _, chemin = entree.split(None, 3)
        if mode != "160000":
            yield chemin


def fichiers_herites(suivis):
    """Fichiers de l'origine encore suivis, en suivant les déplacements commit par commit."""
    presents = set(git("ls-tree", "-r", "--name-only", "-z", ORIGINE).decode("utf-8").split(chr(0))) - {""}
    journal = git("-c", "diff.renameLimit=0", "log", "--first-parent", "-m", "--reverse", "-M", "--name-status",
                  "-z", "--format=", f"{ORIGINE}..HEAD").decode("utf-8")
    jetons = [j.strip(chr(10)) for j in journal.split(chr(0))]
    i = 0
    while i < len(jetons):
        statut = jetons[i]
        i += 1
        if not statut:
            continue
        if statut[0] in "RC":
            ancien, nouveau = jetons[i], jetons[i + 1]
            i += 2
            if statut[0] == "R" and ancien in presents:
                presents.discard(ancien)
                presents.add(nouveau)
        else:
            if statut[0] == "D":
                presents.discard(jetons[i])
            i += 1
    return sorted(presents & set(suivis))


def auteurs(chemin, ignores):
    args = ["blame", "-w", "--line-porcelain"]
    if ignores:
        args += ["--ignore-revs-file", ignores]
    brut = git(*args, "--", chemin)
    compte = collections.Counter()
    for ligne in brut.split(b"\n"):
        if ligne.startswith(b"author "):
            compte[ligne[7:].decode("utf-8", "replace")] += 1
    return compte


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--strict", action="store_true", help="code de sortie 1 au moindre écart")
    p.add_argument("--sans-ignorer", action="store_true", help="ne pas ignorer les commits mécaniques")
    args = p.parse_args()
    ignores = None if args.sans_ignorer else os.path.join(ICI, "provenance-mecaniques.txt")
    if ignores and not os.path.exists(ignores):
        ignores = None

    ecarts, mentions, total = {}, [], 0
    suivis = list(fichiers())
    for chemin in suivis:
        compte = auteurs(chemin, ignores)
        autres = {a: n for a, n in compte.items() if a not in AUTEURS}
        if autres:
            ecarts[chemin] = autres
            total += sum(autres.values())
        if chemin in MENTIONS_PERMISES:
            continue
        try:
            texte = git("show", f"HEAD:{chemin}").decode("utf-8")
        except (subprocess.CalledProcessError, UnicodeDecodeError):
            continue
        for n, ligne in enumerate(texte.splitlines(), 1):
            if MENTIONS.search(ligne):
                mentions.append(f"{chemin}:{n}: {ligne.strip()[:120]}")

    for chemin, autres in sorted(ecarts.items()):
        detail = ", ".join(f"{a} {n}" for a, n in sorted(autres.items(), key=lambda x: -x[1]))
        print(f"{sum(autres.values()):7d}  {chemin}  ({detail})")
    for m in mentions:
        print(f"mention : {m}")
    herites = fichiers_herites(suivis)
    for chemin in herites:
        print(f"hérité : {chemin}")
    print(f"Lignes d'autres auteurs : {total} dans {len(ecarts)} fichiers ; mentions : {len(mentions)} ; "
          f"fichiers hérités encore suivis : {len(herites)}")
    if args.strict and (total or mentions or herites):
        sys.exit("Provenance : des lignes, des mentions ou des fichiers d'autres auteurs restent.")


if __name__ == "__main__":
    main()
