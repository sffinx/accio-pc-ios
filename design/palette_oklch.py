import math, json

def oklch_to_linear_srgb(L, C, h):
    a = C * math.cos(math.radians(h))
    b = C * math.sin(math.radians(h))
    l_ = L + 0.3963377774 * a + 0.2158037573 * b
    m_ = L - 0.1055613458 * a - 0.0638541728 * b
    s_ = L - 0.0894841775 * a - 1.2914855480 * b
    l, m, s = l_ ** 3, m_ ** 3, s_ ** 3
    r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
    g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
    bb = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
    return r, g, bb

def in_gamut(rgb, eps=1e-6):
    return all(-eps <= c <= 1 + eps for c in rgb)

def encode(c):
    c = min(max(c, 0.0), 1.0)
    return 12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055

def luminance(rgb_lin):
    r, g, b = (min(max(c, 0), 1) for c in rgb_lin)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b

def contrast(l1, l2):
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)

def hex_of(rgb_lin):
    return '#' + ''.join('%02X' % round(encode(c) * 255) for c in rgb_lin)

def srgb_hex_to_lum(hx):
    v = [int(hx[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    lin = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in v]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]

H = 158
tokens = {
    # icône et écran de connexion (toujours sombres)
    'flamme':        (0.76, 0.170, H),
    'coeur':         (0.94, 0.070, H),
    'atre':          (0.19, 0.012, H),
    'pierre':        (0.47, 0.016, H),
    # accent de l'interface (clair / sombre)
    'accent_clair':  (0.515, 0.118, H),
    'accent_sombre': (0.78, 0.160, H),
    # états de la flamme dans la liste (mêmes valeurs en clair et sombre)
    # icônes de la liste, mode clair (cellule blanche) / sombre (cellule #1C1C1E)
    'l_pierre':      (0.76, 0.012, H),
    'l_flamme':      (0.60, 0.150, H),
    'l_coeur':       (0.90, 0.075, H),
    'l_braise':      (0.64, 0.016, H),
    'l_recherche':   (0.66, 0.080, H),
    'd_pierre':      (0.50, 0.014, H),
    'd_flamme':      (0.76, 0.170, H),
    'd_coeur':       (0.94, 0.070, H),
    'd_braise':      (0.56, 0.016, H),
    'd_recherche':   (0.66, 0.075, H),
    # icône teintée (niveaux de gris)
    # échec : le même feu qui vire au rouge (teinte 27), fumée et braise froide
    'rouge_flamme':  (0.64, 0.20, 27),
    'rouge_coeur':   (0.90, 0.06, 27),
    'rouge_braise':  (0.50, 0.15, 27),
    'fumee':         (0.62, 0.010, H),
    'braise_froide': (0.40, 0.012, H),
    'gris_flamme':   (0.92, 0.0, 0),
    'gris_pierre':   (0.55, 0.0, 0),
    # réglage « Écran du PC » (0.12.0-alpha) : l'iPhone et l'écran du PC en petit schéma.
    # Sombre, puis clair (_c). Le trait des appareils reprend la braise de la liste (d_braise,
    # l_braise : 3:1 au moins sur la scène), la lueur la flamme de la liste, l'écran éteint
    # clair l'âtre.
    'e_scene':       (0.215, 0.010, H),
    'e_scene_c':     (0.965, 0.005, H),
    'e_appareil':    (0.30, 0.012, H),
    'e_appareil_c':  (0.985, 0.003, H),
    'e_fond1':       (0.62, 0.115, H),
    'e_fond1_c':     (0.82, 0.095, H),
    'e_fond2':       (0.38, 0.075, H),
    'e_fond2_c':     (0.62, 0.120, H),
    'e_fenetre':     (0.94, 0.015, H),
    'e_titre':       (0.80, 0.050, H),
    'e_titre_c':     (0.90, 0.040, H),
    'e_ligne':       (0.85, 0.020, H),
    'e_ligne_c':     (0.92, 0.015, H),
    'e_barre':       (0.21, 0.015, H),
    'e_barre_c':     (0.98, 0.006, H),
    'e_icone':       (0.80, 0.060, H),
    'e_icone_c':     (0.60, 0.100, H),
    'e_eteint':      (0.15, 0.008, H),
}
out = {}
for name, (L, C, h) in tokens.items():
    rgb = oklch_to_linear_srgb(L, C, h)
    c = C
    while not in_gamut(rgb) and c > 0:
        c -= 0.001
        rgb = oklch_to_linear_srgb(L, c, h)
    out[name] = {'oklch': f'oklch({L} {round(c, 3)} {h})', 'hex': hex_of(rgb),
                 'srgb': [round(encode(v), 4) for v in rgb], 'clipped': round(C - c, 3), 'lum': luminance(rgb)}
for k, v in out.items():
    print(f"{k:14s} {v['oklch']:24s} {v['hex']}  srgb={v['srgb']}  chroma rognée={v['clipped']}")

white, black = 1.0, 0.0
bg_light_grouped = srgb_hex_to_lum('#F2F2F7')
cell_dark = srgb_hex_to_lum('#1C1C1E')
bg_dark = srgb_hex_to_lum('#000000')
print()
print('accent_clair  / blanc      %.2f' % contrast(out['accent_clair']['lum'], white))
print('accent_clair  / #F2F2F7    %.2f' % contrast(out['accent_clair']['lum'], bg_light_grouped))
print('accent_sombre / #1C1C1E    %.2f' % contrast(out['accent_sombre']['lum'], cell_dark))
print('accent_sombre / noir       %.2f' % contrast(out['accent_sombre']['lum'], bg_dark))
print('flamme        / atre       %.2f' % contrast(out['flamme']['lum'], out['atre']['lum']))
print('pierre        / atre       %.2f' % contrast(out['pierre']['lum'], out['atre']['lum']))
for k in ('l_flamme','l_pierre','l_braise','l_recherche'):
    print('%-13s / blanc      %.2f' % (k, contrast(out[k]['lum'], white)))
for k in ('d_flamme','d_pierre','d_braise','d_recherche'):
    print('%-13s / #1C1C1E    %.2f' % (k, contrast(out[k]['lum'], cell_dark)))
print('d_braise      / e_scene    %.2f  (trait des appareils, sombre)' % contrast(out['d_braise']['lum'], out['e_scene']['lum']))
print('l_braise      / e_scene_c  %.2f  (trait des appareils, clair)' % contrast(out['l_braise']['lum'], out['e_scene_c']['lum']))
json.dump(out, open('palette.json', 'w', encoding='utf-8'), indent=1, ensure_ascii=False)
