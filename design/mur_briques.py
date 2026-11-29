"""Mur de briques autour du foyer (PC accessible seulement sur le même réseau).

Même géométrie que BureauWallBricks() dans MainFrameViewController.m : espace de l'icône
(1024), avant le décalage de 20 vers le haut. 11 voussoirs avec une clé au centre, 3 briques
de chaque côté posées sur le sol élargi (M176 790 H848), joints de largeur constante.
Les briques sont remplies et tracées de la couleur de la pierre, trait de 8 à joints ronds.
Affiche le chemin SVG des 17 briques.
"""
import math

CX, CY = 512.0, 500.0
RI, RO = 280.0, 336.0          # épaisseur 56, comme le trait de pierre
JOINT, SOFT = 30.0, 8.0         # joint géométrique ; le trait de 8 en mange 4 de chaque côté (joint visible 22)
FLOOR_TOP = 762.0               # haut du trait de sol (790 - 28)
N_ARC, N_LEG = 11, 3


def num(v):
    return f"{v:.1f}".rstrip("0").rstrip(".")


def voussoir(pa, pb):
    d = JOINT / 2

    def corner(phi, rho, side):
        s = math.sqrt(rho * rho - d * d)
        return (CX + s * math.cos(phi) + side * d * math.sin(phi), CY - s * math.sin(phi) + side * d * math.cos(phi))

    a_in, a_out = corner(pa, RI, 1), corner(pa, RO, 1)
    b_in, b_out = corner(pb, RI, -1), corner(pb, RO, -1)
    return (f"M{num(a_in[0])} {num(a_in[1])}L{num(a_out[0])} {num(a_out[1])}"
            f"A{num(RO)} {num(RO)} 0 0 1 {num(b_out[0])} {num(b_out[1])}"
            f"L{num(b_in[0])} {num(b_in[1])}A{num(RI)} {num(RI)} 0 0 0 {num(a_in[0])} {num(a_in[1])}Z")


def bricks():
    parts = []
    step = math.pi / N_ARC
    top = CY + JOINT / 2
    h = (FLOOR_TOP - SOFT / 2 - top - (N_LEG - 1) * JOINT) / N_LEG
    legs = []
    for k in range(N_LEG):
        y0 = top + k * (h + JOINT)
        y1 = FLOOR_TOP + 10 if k == N_LEG - 1 else y0 + h   # la dernière passe sous le sol
        legs.append((y0, y1))
    for y0, y1 in reversed(legs):
        parts.append(f"M{num(CX - RO)} {num(y0)}H{num(CX - RI)}V{num(y1)}H{num(CX - RO)}Z")
    for i in range(N_ARC):
        parts.append(voussoir(math.pi - i * step, math.pi - (i + 1) * step))
    for y0, y1 in legs:
        parts.append(f"M{num(CX + RI)} {num(y0)}H{num(CX + RO)}V{num(y1)}H{num(CX + RI)}Z")
    return parts


if __name__ == "__main__":
    print("".join(bricks()))
