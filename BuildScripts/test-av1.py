"""Vérifie la lecture de l'en-tête de séquence AV1 et la boîte av1C, sans bibliothèque vidéo.

Les unités sont écrites ici bit par bit selon la spécification AV1 (5.5) ; le lecteur de
production doit retrouver chaque champ et produire la boîte attendue.
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent


class Bits:
    def __init__(self):
        self.bits = []

    def f(self, n, valeur):
        self.bits += [(int(valeur) >> i) & 1 for i in reversed(range(n))]

    def uvlc(self, valeur):
        zeros = (valeur + 1).bit_length() - 1
        self.f(zeros, 0)
        self.f(1, 1)
        self.f(zeros, valeur + 1 - (1 << zeros))

    def octets(self):
        self.f(1, 1)  # trailing_one_bit
        while len(self.bits) % 8:
            self.bits.append(0)
        return bytes(int("".join(map(str, self.bits[i:i + 8])), 2) for i in range(0, len(self.bits), 8))


def sequence(profil, profondeur, largeur, hauteur, niveau=8, tier=0, reduit=False, timing=False,
             modele=None, delai_affichage=False, points=None, ids=False, ordre=True, ecran="choix",
             mv="choix", mono=False, couleurs=None, gamme=0, ssx=None, ssy=None, csp=0):
    b = Bits()
    b.f(3, profil)
    b.f(1, 0)
    b.f(1, reduit)
    points = points or [(niveau, tier)]
    if reduit:
        b.f(5, niveau)
        points = [(niveau, 0)]
    else:
        b.f(1, timing)
        if timing:
            b.f(32, 1001)
            b.f(32, 60000)
            b.f(1, 1)
            b.uvlc(5)
            b.f(1, modele is not None)
            if modele is not None:
                b.f(5, modele)
                b.f(32, 90000)
                b.f(5, 23)
                b.f(5, 15)
        b.f(1, delai_affichage)
        b.f(5, len(points) - 1)
        for i, (n, t) in enumerate(points):
            b.f(12, 0 if len(points) == 1 else 0x101 << i)
            b.f(5, n)
            if n > 7:
                b.f(1, t)
            if timing and modele is not None:
                b.f(1, 1)
                b.f(modele + 1, 0b101)
                b.f(modele + 1, 0b011)
                b.f(1, 0)
            if delai_affichage:
                b.f(1, 1)
                b.f(4, 9)
    bits_l, bits_h = max(1, (largeur - 1).bit_length()), max(1, (hauteur - 1).bit_length())
    b.f(4, bits_l - 1)
    b.f(4, bits_h - 1)
    b.f(bits_l, largeur - 1)
    b.f(bits_h, hauteur - 1)
    if not reduit:
        b.f(1, ids)
        if ids:
            b.f(4, 5)
            b.f(3, 2)
    b.f(3, 0b011)
    if not reduit:
        b.f(4, 0b1111)
        b.f(1, ordre)
        if ordre:
            b.f(2, 0b11)
        if ecran == "choix":
            b.f(1, 1)
            force = 2
        else:
            b.f(1, 0)
            b.f(1, ecran)
            force = ecran
        if force:
            if mv == "choix":
                b.f(1, 1)
            else:
                b.f(1, 0)
                b.f(1, mv)
        if ordre:
            b.f(3, 6)
    b.f(3, 0b011)
    b.f(1, profondeur > 8)
    if profil == 2 and profondeur > 8:
        b.f(1, profondeur == 12)
    if profil != 1:
        b.f(1, mono)
    b.f(1, couleurs is not None)
    prim, trans, mat = couleurs or (2, 2, 2)
    if couleurs:
        for c in couleurs:
            b.f(8, c)
    if mono:
        b.f(1, gamme)
        ssx = ssy = 1
        csp = 0
    elif (prim, trans, mat) == (1, 13, 0):
        gamme, ssx, ssy, csp = 1, 0, 0, 0
    else:
        b.f(1, gamme)
        if profil == 0:
            ssx = ssy = 1
        elif profil == 1:
            ssx = ssy = 0
        elif profondeur == 12:
            b.f(1, ssx)
            if ssx:
                b.f(1, ssy)
            else:
                ssy = 0
        else:
            ssx, ssy = 1, 0
        if ssx and ssy:
            b.f(2, csp)
        else:
            csp = 0
    b.f(1, 0)  # separate_uv_delta_q
    b.f(1, 0)  # film_grain_params_present
    niveau0, tier0 = points[0]
    tier0 = tier0 if niveau0 > 7 else 0
    champs = [profil, niveau0, tier0, profondeur, int(mono), ssx, ssy, csp, prim, trans, mat,
              gamme, largeur, hauteur]
    entete = bytes([0x81, profil << 5 | niveau0,
                    tier0 << 7 | (profondeur > 8) << 6 | (profondeur == 12) << 5 | int(mono) << 4 |
                    ssx << 3 | ssy << 2 | csp, 0])
    return b.octets(), champs, entete


def leb128(valeur, longueur=None):
    octets = []
    while True:
        octets.append(valeur & 0x7F)
        valeur >>= 7
        if not valeur and (longueur is None or len(octets) >= longueur):
            break
    return bytes(o | 0x80 for o in octets[:-1]) + bytes([octets[-1]])


def obu(type_, charge, extension=False, taille=True, longueur=None):
    entete = bytes([type_ << 3 | extension << 2 | taille << 1])
    if extension:
        entete += bytes([0b010_01_000])
    return entete + (leb128(len(charge), longueur) if taille else b"") + charge


DELIMITEUR = obu(2, b"")
IMAGE = obu(6, bytes(range(40)))
META_CLL = obu(5, bytes([1, 0x03, 0xE8, 0x01, 0x90, 0x80]))
META_MDCV = obu(5, bytes([2]) + bytes(range(24)) + bytes([0x80]))

cas = []
seq, champs, entete = sequence(0, 8, 1920, 1080, niveau=12, couleurs=(1, 1, 1))
unite = obu(1, seq)
cas.append(("8 bits, 1080p", DELIMITEUR + unite + IMAGE, champs, entete + unite))

seq, champs, entete = sequence(0, 10, 2560, 1440, timing=True, modele=4, delai_affichage=True,
                               points=[(13, 1), (9, 0)], ids=True, couleurs=(9, 16, 9),
                               gamme=1, csp=2)
unite = obu(1, seq, extension=True, longueur=3)
cas.append(("10 bits HDR, modèle de décodeur, deux points", DELIMITEUR + unite + META_CLL + META_MDCV + IMAGE,
            champs, entete + unite + META_CLL + META_MDCV))

seq, champs, entete = sequence(0, 8, 640, 360, niveau=4, reduit=True, mono=True, gamme=1)
unite = obu(1, seq)
cas.append(("image fixe réduite, monochrome", unite + IMAGE, champs, entete + unite))

seq, champs, entete = sequence(2, 12, 3840, 2160, niveau=16, tier=1, ordre=False, ecran=1, mv=0,
                               couleurs=(9, 14, 9), ssx=1, ssy=1, csp=1)
unite = obu(1, seq)
cas.append(("profil 2, 12 bits 4:2:0", DELIMITEUR + unite + IMAGE, champs, entete + unite))

seq, champs, entete = sequence(1, 8, 1280, 720, ecran=0, couleurs=(1, 13, 0))
unite = obu(1, seq, taille=False)
cas.append(("sRGB sans champ de taille", DELIMITEUR + unite, champs, entete + unite))

seq, champs, entete = sequence(2, 10, 1366, 768, timing=True, couleurs=(6, 6, 6), gamme=0)
unite = obu(1, seq)
cas.append(("profil 2, 10 bits 4:2:2", unite + IMAGE, champs, entete + unite))

seq_8 = obu(1, sequence(0, 8, 1920, 1080)[0])
refus = {
    "deux en-têtes de séquence": DELIMITEUR + seq_8 + seq_8 + IMAGE,
    "sans en-tête de séquence": DELIMITEUR + IMAGE,
    "en-tête de séquence vide": DELIMITEUR + obu(1, b"") + IMAGE,
    "métadonnées vides": DELIMITEUR + seq_8 + obu(5, b"") + IMAGE,
    "bit interdit": bytes([0x80 | seq_8[0]]) + seq_8[1:],
    "taille au-delà des données": seq_8[:-3],
    "en-tête de séquence tronqué": obu(1, sequence(0, 8, 1920, 1080)[0][:5]),
    "données vides": b"",
}

compilateur = os.environ.get("CC", "clang")
with tempfile.TemporaryDirectory(prefix="accio-av1-") as temporaire:
    executable = Path(temporaire) / ("test-av1" + (".exe" if os.name == "nt" else ""))
    subprocess.run([compilateur, "-std=c11", "-Wall", "-Wextra", "-Werror",
                    str(root / "BuildScripts/Tests/av1.c"), str(root / "AccioPC/Stream/AccioAV1.c"),
                    "-o", str(executable)], check=True)

    def lire(unite):
        sortie = subprocess.run([str(executable), unite.hex()], check=True,
                                capture_output=True, text=True, timeout=15).stdout.split()
        return sortie

    for nom, unite, champs, boite in cas:
        sortie = lire(unite)
        assert sortie[:-1] == [str(c) for c in champs], (nom, sortie[:-1], champs)
        assert sortie[-1] == boite.hex(), (nom, sortie[-1], boite.hex())
    for nom, unite in refus.items():
        assert lire(unite) == ["refus"], nom

    def echantillon(unite):
        return subprocess.run([str(executable), "echantillon", unite.hex()], check=True,
                              capture_output=True, text=True, timeout=15).stdout.split()

    seq = sequence(0, 8, 1920, 1080)[0]
    sans_taille = obu(1, seq, taille=False)
    echantillons = {
        "délimiteur retiré": (DELIMITEUR + seq_8 + IMAGE, seq_8 + IMAGE),
        "taille ajoutée à la dernière unité": (DELIMITEUR + sans_taille, obu(1, seq)),
        "extension gardée, taille raccourcie": (DELIMITEUR + obu(1, seq, extension=True, longueur=3) + IMAGE,
                                                obu(1, seq, extension=True) + IMAGE),
        "remplissage retiré": (DELIMITEUR + seq_8 + obu(15, bytes(5)) + META_CLL + IMAGE,
                               seq_8 + META_CLL + IMAGE),
        "image seule": (DELIMITEUR + IMAGE, IMAGE),
    }
    for nom, (unite, attendu) in echantillons.items():
        assert echantillon(unite) == [attendu.hex()], (nom, echantillon(unite), attendu.hex())
    vides = {
        "délimiteur seul": DELIMITEUR,
        "données vides": b"",
        "bit interdit": bytes([0x80 | seq_8[0]]) + seq_8[1:],
        "taille au-delà des données": DELIMITEUR + seq_8[:-3],
    }
    for nom, unite in vides.items():
        assert echantillon(unite) == ["refus"], nom

    # The probe picture of the app: its sequence header reads as 8-bit 4:2:0, 256 x 256, and its
    # sample loses only the temporal delimiter.
    source = (root / "AccioPC/Ecrans/AccioAccueil.m").read_text(encoding="utf-8")
    bloc = re.search(r"AccioImageAV1\[\] = \{([^}]*)\}", source)
    assert bloc, "image d'essai AV1 introuvable"
    essai = bytes(int(o, 16) for o in re.findall(r"0x([0-9a-fA-F]{2})", bloc.group(1)))
    champs = lire(essai)
    assert champs[:-1] == ["0", champs[1], "0", "8", "0", "1", "1", "0", "2", "2", "2", "0", "256", "256"], champs
    assert essai[:2] == DELIMITEUR and echantillon(essai) == [essai[2:].hex()]
print(f"AV1 : {len(cas)} en-têtes de séquence lus et boîtes av1C conformes, {len(refus)} unités refusées, "
      f"{len(echantillons)} échantillons conformes, {len(vides)} refusés, image d'essai lisible.")
