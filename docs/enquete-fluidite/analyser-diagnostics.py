#!/usr/bin/env python3
"""Relit les diagnostics sans confondre agrégats, sessions et images affichées.

Usage : python3 docs/enquete-fluidite/analyser-diagnostics.py [fichier.json ...]
        python3 docs/enquete-fluidite/analyser-diagnostics.py --json
        python3 docs/enquete-fluidite/analyser-diagnostics.py --self-test

Sans argument, lit les JSON du dossier diagnostics voisin. Aucun accès réseau,
aucune dépendance et aucun fichier écrit. Les tableaux st sont restitués tels
qu'enregistrés : nombre, minimum, maximum, moyenne arrondie, dernière valeur.
Une moyenne n'est ni une chronologie ni un percentile. On ne calcule aucun taux
de pertes d'affichage à partir de moyennes rx_fps et disp_fps non synchronisées.
Le schéma vidéo 2 est regroupé par session. Ses cadences sont calculées sur la
durée réelle des fenêtres retenues, sans additionner les snapshots ABR répétés.
"""

import argparse
import json
import math
from pathlib import Path
import re
import sys


STATISTIQUES = (
    "rx_fps", "disp_fps", "disp_hitch", "disp_gap_ms", "drop_pct",
    "pts_fix_us", "key_kb", "key_bpp", "host_ms", "rtt", "cur_echo_ms",
    "first_frame_ms", "main_lag_ms",
)
ANOMALIES = ("picture_stuck", "decoder_failed", "decoder_flush", "heat")
CHAMPS_STAT = ("nombre", "minimum", "maximum", "moyenne_arrondie", "derniere")
COMPTEURS_VIDEO = (
    "rx", "dec", "pres_in", "disp", "queue_drop", "vt_drop", "disp_drop",
    "recovery_hold", "target_miss", "eligible_gap", "pts_equal", "pts_back",
)
MOTIFS_NATIFS = {
    1: "propre", 2: "calme", 3: "incident_isole", 4: "image_perdue",
    5: "purge", 6: "perte_fragments", 7: "delai", 8: "decodage",
    9: "encodage", 10: "demandes_cle",
}


def nombre(valeur, minimum=None):
    return (isinstance(valeur, (int, float)) and not isinstance(valeur, bool)
            and math.isfinite(valeur) and (minimum is None or valeur >= minimum))


def plage(fenetres, cle):
    valeurs = [f[cle] for f in fenetres if nombre(f.get(cle))]
    return {"minimum": min(valeurs), "maximum": max(valeurs)} if valeurs else None


def video_v2(diagnostic):
    """Les compteurs locaux s'additionnent ; les états natifs ne s'additionnent pas."""
    if diagnostic.get("video_schema") != 2:
        return None
    groupes, sequences, invalides, doublons = {}, set(), 0, 0
    for fenetre in diagnostic.get("video", []):
        if not isinstance(fenetre, dict) or not nombre(fenetre.get("dt"), 0) or fenetre["dt"] == 0:
            invalides += 1
            continue
        seq = fenetre.get("seq")
        if nombre(seq, 1):
            if seq in sequences:
                doublons += 1
                continue
            sequences.add(seq)
        session = fenetre.get("session_start_ms")
        session = session if nombre(session, 0) else None
        groupes.setdefault(session, []).append(fenetre)
    sessions = []
    for origine, fenetres in groupes.items():
        duree = sum(f["dt"] for f in fenetres)
        compteurs = {
            cle: sum(f[cle] for f in fenetres)
            if all(nombre(f.get(cle), 0) for f in fenetres) else None
            for cle in COMPTEURS_VIDEO
        }
        # Une fenêtre sans estimation valide n'est jamais transformée en hitch=0.
        accrocs = [f for f in fenetres if f.get("hitch_valid") == 1
                   and nombre(f.get("disp_hitch"), 0)]
        duree_accrocs = sum(f["dt"] for f in accrocs)
        natives = {}
        for f in fenetres:
            identifiant = f.get("native_window_ms")
            if nombre(identifiant, 0):
                # Une même fenêtre peut être relue avec un acquittement plus récent.
                # Conserver son dernier état observé, sans sommer ses pertes ni ses IDR.
                natives[identifiant] = {
                    cle: valeur for cle, valeur in f.items()
                    if cle.startswith("native_") or cle in ("seq", "t_ms")
                }
        motifs = sorted({f["native_reason"] for f in natives.values()
                         if f.get("native_reason") in MOTIFS_NATIFS})
        atypiques = [f for f in diagnostic.get("video_frames", [])
                     if isinstance(f, dict) and f.get("session_start_ms") == origine]
        sessions.append({
            "session_start_ms": origine,
            "fenetres": len(fenetres), "duree_observee_s": duree,
            "seq": plage(fenetres, "seq"), "t_ms": plage(fenetres, "t_ms"),
            "compteurs": compteurs,
            "cadences_moyennes": {
                cle + "_fps": compteurs[cle] / duree if compteurs[cle] is not None else None
                for cle in ("rx", "dec", "disp")
            },
            "display_hz": plage(fenetres, "display_hz"),
            "fenetres_hitch_valides": len(accrocs),
            "disp_hitch_par_seconde_valide": (
                sum(f["disp_hitch"] * f["dt"] for f in accrocs) / duree_accrocs
                if duree_accrocs else None
            ),
            "disp_hitch": plage(accrocs, "disp_hitch"),
            "disp_gap_ms": plage(fenetres, "disp_gap_ms"),
            "fenetres_picture_stuck": sum(f.get("picture_stuck") == 1 for f in fenetres),
            "fenetres_ready_stall": sum(f.get("ready_stall") == 1 for f in fenetres),
            "traces_atypiques_conservees": len(atypiques),
            "bornes_p95_par_fenetre_ms": {
                nom: plage(fenetres, nom + "_p95")
                for nom in ("decode_ms", "dec_to_disp_ms", "pull_to_disp_ms", "gpu_ms", "au_age_ms")
            },
            "native_fenetres_distinctes": len(natives),
            "native_ack_kbps": plage(fenetres, "native_ack_kbps"),
            "native_actual_kbps": plage(list(natives.values()), "native_actual_kbps"),
            "native_probe_kbps": plage(fenetres, "native_probe_kbps"),
            "native_age_ms": plage(fenetres, "native_age_ms"),
            "native_window_age_ms": plage(fenetres, "native_window_age_ms"),
            "native_motifs_observes": {str(m): MOTIFS_NATIFS[m] for m in motifs},
            "native_snapshots_distincts": list(natives.values()),
        })
    return {
        "schema": 2, "fenetres_invalides": invalides, "seq_dupliquees_ignorees": doublons,
        "sessions": sessions,
        "limites": [
            "rx désigne les AU retirées de la file native, pas les paquets reçus sur le réseau.",
            "disp désigne les horodatages Metal présentés et positifs, pas une mesure optique.",
            "Les cadences moyennes couvrent seulement les fenêtres conservées, y compris les périodes immobiles.",
            "Les fenêtres picture_stuck comptent un état persistant, pas le nombre d'incidents.",
            "Les p95 sont des bornes d'histogrammes par fenêtre ; elles ne sont ni moyennées ni fusionnées.",
            "Les fenêtres natives ne sont ni alignées ni exhaustives ; leur âge et leur origine restent distincts.",
            "Une trace atypique absente de l'anneau ne prouve pas l'absence d'incident.",
        ],
    }


def lire(chemin):
    contenu = json.loads(chemin.read_text(encoding="utf-8"))
    appli = contenu["appli"]
    diagnostic = appli["diag"]
    evenements = diagnostic.get("ev", [])
    statistiques = diagnostic.get("st", {})
    etat = appli.get("live", {})
    mode_pc = [
        ligne for ligne in contenu.get("pc", [])
        if isinstance(ligne, str) and ligne.startswith(("Écran 1 (", "Session :"))
    ]
    hz_pc = sorted({
        int(hz) for ligne in mode_pc
        for hz in re.findall(r"\b(\d+) Hz\b", ligne)
    })
    statistiques_lues = {}
    for cle in STATISTIQUES:
        if cle not in statistiques:
            continue
        valeurs = statistiques[cle]
        if not isinstance(valeurs, list) or len(valeurs) != 5:
            raise ValueError(f"{chemin.name} : agrégat {cle} inattendu")
        statistiques_lues[cle] = dict(zip(CHAMPS_STAT, valeurs))
    demandes = [
        {"t_ms": e[0], "cause": e[2].get("r")}
        for e in evenements
        if len(e) >= 3 and e[1] == "key_ask" and isinstance(e[2], dict)
    ]
    gelees = [d["t_ms"] for d in demandes if d["cause"] == "figee"]
    video = video_v2(diagnostic)
    alertes = [
        "Les agrégats sont cumulatifs ; les fichiers ne sont pas additionnés.",
        ("Les fenêtres vidéo v2 apparient rx/dec/disp ; les anciens agrégats st restent cumulatifs."
         if video else "rx_fps et disp_fps ne constituent pas une série de fenêtres appariées."),
    ]
    fps_demandees = etat.get("req_fps", appli.get("set", {}).get("fps"))
    if hz_pc and fps_demandees is not None and hz_pc != [fps_demandees]:
        alertes.append("Le mode d'écran PC annoncé diffère de la cadence demandée par l'appli.")
    if "picture_stuck" in diagnostic.get("an", {}):
        alertes.append("picture_stuck est un constat du détecteur ; il ne prouve pas un gel physique.")
    if "pts_fix_us" in statistiques and not video:
        alertes.append("pts_fix_us compte les corrections, y compris celles d'écart nul après conversion en µs.")
    rapport = {
        "fichier": chemin.name,
        "appli": appli.get("app", {}),
        "fps_demandees": fps_demandees,
        "hz_ecran_ios_max": appli.get("dev", {}).get("hz"),
        "mode_ecran_pc": mode_pc,
        "hz_ecran_pc": hz_pc,
        "etat_instantane": {
            cle: etat[cle] for cle in ("rx_fps", "drop_pct", "since_ms", "host_ms")
            if cle in etat
        },
        "statistiques": statistiques_lues,
        "anomalies": {
            cle: diagnostic["an"][cle] for cle in ANOMALIES
            if cle in diagnostic.get("an", {})
        },
        "images_cles_demandees": demandes,
        "ecarts_demandes_figee_ms": [b - a for a, b in zip(gelees, gelees[1:])],
        "alertes_interpretation": alertes,
    }
    if video is not None:
        rapport["video"] = video
    return rapport, evenements


def recouvrements(rapports, journaux):
    resultat = []
    for i, journal in enumerate(journaux):
        if not journal or not any(len(e) >= 2 and e[1] == "launch" for e in journal):
            continue
        for j in range(i + 1, len(journaux)):
            if rapports[i]["appli"] != rapports[j]["appli"]:
                continue
            autre = journaux[j]
            petit, grand = (i, j) if len(journal) <= len(autre) else (j, i)
            if journaux[grand][:len(journaux[petit])] == journaux[petit]:
                resultat.append({
                    "prefixe": rapports[petit]["fichier"],
                    "prolongement": rapports[grand]["fichier"],
                    "evenements_identiques": len(journaux[petit]),
                })
    return resultat


def afficher(rapports, doublons):
    print("Agrégats : nombre | minimum | maximum | moyenne arrondie | dernière valeur")
    print("Aucun taux de pertes d'affichage ni total inter-fichiers n'est déduit.\n")
    for rapport in rapports:
        print(rapport["fichier"])
        print(f"  Version : {rapport['appli'].get('v', '?')} ; commit : {rapport['appli'].get('c', '?')}")
        print(f"  Cadence demandée : {rapport['fps_demandees']} ; écran iOS max : {rapport['hz_ecran_ios_max']} Hz")
        for ligne in rapport["mode_ecran_pc"]:
            print(f"  PC : {ligne}")
        for cle, valeurs in rapport["statistiques"].items():
            print(f"  {cle}: " + " | ".join(str(valeurs[c]) for c in CHAMPS_STAT))
        for cle, anomalie in rapport["anomalies"].items():
            print(f"  {cle}: compteur {anomalie.get('n')}, dernier événement à {anomalie.get('t')} ms")
            print(f"    {anomalie.get('d', '')}")
        demandes = rapport["images_cles_demandees"]
        print("  Demandes d'image clé (ms:cause) : " + ", ".join(
            f"{d['t_ms']}:{d['cause']}" for d in demandes
        ))
        if rapport["ecarts_demandes_figee_ms"]:
            print(f"  Écarts entre demandes figee : {rapport['ecarts_demandes_figee_ms']} ms")
        if "video" in rapport:
            video = rapport["video"]
            print(f"  Vidéo v2 : {len(video['sessions'])} session(s), "
                  f"{video['fenetres_invalides']} fenêtre(s) invalide(s), "
                  f"{video['seq_dupliquees_ignorees']} doublon(s) de séquence ignoré(s)")
            for session in video["sessions"]:
                print(f"    Session à {session['session_start_ms']} ms du lancement : "
                      f"{session['fenetres']} fenêtres, {session['duree_observee_s']:.3f} s observées")
                print("      Cadences sur leur durée commune : " + ", ".join(
                    f"{cle}={valeur:.2f}" if valeur is not None else f"{cle}=inconnu"
                    for cle, valeur in session["cadences_moyennes"].items()
                ))
                print(f"      Cadence de cibles Metal : {session['display_hz']} Hz")
                print(f"      Accrocs/s sur {session['fenetres_hitch_valides']} fenêtres valides : "
                      f"{session['disp_hitch_par_seconde_valide']} ; écarts : {session['disp_gap_ms']} ms")
                print(f"      États bloqués : {session['fenetres_picture_stuck']} fenêtres ; "
                      f"attente sans présentation : {session['fenetres_ready_stall']} fenêtres ; "
                      f"traces atypiques conservées : {session['traces_atypiques_conservees']}")
                print(f"      ABR : {session['native_fenetres_distinctes']} fenêtres distinctes ; "
                      f"cibles acquittées : {session['native_ack_kbps']} kbit/s ; "
                      f"motifs : {session['native_motifs_observes']}")
                print(f"      Âge du snapshot : {session['native_age_ms']} ms ; "
                      f"âge de sa fenêtre ABR : {session['native_window_age_ms']} ms")
            for limite in video["limites"]:
                print(f"  Lecture vidéo : {limite}")
        for alerte in rapport["alertes_interpretation"]:
            print(f"  Lecture : {alerte}")
        print()
    if doublons:
        print("Journaux qui se recouvrent exactement (ne pas additionner leurs compteurs) :")
        for d in doublons:
            print(f"  {d['prefixe']} est un préfixe de {d['prolongement']} ({d['evenements_identiques']} événements).")


def verifier_analyse_video():
    # Des fenêtres de durées différentes réfutent une moyenne naïve des fps.
    # Deux sessions partagent volontairement le même identifiant ABR relatif.
    base = dict.fromkeys(COMPTEURS_VIDEO, 0)
    a = dict(base, seq=1, t_ms=1100, dt=1, session_start_ms=100,
             rx=120, dec=118, disp=115, rx_fps=999, hitch_valid=1, disp_hitch=.5,
             picture_stuck=1, pull_to_disp_ms_p95=10, native_window_ms=750,
             native_ack_kbps=30000, native_actual_kbps=19000, native_reason=1)
    b = dict(base, seq=2, t_ms=4100, dt=3, session_start_ms=100,
             rx=180, dec=180, disp=175, hitch_valid=0, disp_hitch=None,
             picture_stuck=1, pull_to_disp_ms_p95=100, native_window_ms=750,
             native_ack_kbps=20000, native_actual_kbps=19000, native_reason=1)
    c = dict(base, seq=3, t_ms=7000, dt=1, session_start_ms=6000,
             rx=60, dec=60, disp=60, native_window_ms=750,
             native_ack_kbps=None, native_actual_kbps=0, native_reason=None)
    resultat = video_v2({"video_schema": 2, "video": [a, b, c, a.copy(),
                         {"seq": 4, "dt": 0}, {"seq": 5, "dt": float("nan")}],
                         "video_frames": [{"session_start_ms": 100}]})
    assert resultat["fenetres_invalides"] == 2
    assert resultat["seq_dupliquees_ignorees"] == 1
    assert len(resultat["sessions"]) == 2
    premiere, seconde = resultat["sessions"]
    assert premiere["duree_observee_s"] == 4
    assert premiere["cadences_moyennes"]["rx_fps"] == 75
    assert premiere["cadences_moyennes"]["disp_fps"] == 72.5
    assert premiere["fenetres_hitch_valides"] == 1
    assert premiere["disp_hitch_par_seconde_valide"] == .5
    assert premiere["fenetres_picture_stuck"] == 2
    assert premiere["native_fenetres_distinctes"] == seconde["native_fenetres_distinctes"] == 1
    assert premiere["native_snapshots_distincts"][0]["native_ack_kbps"] == 20000
    assert premiere["bornes_p95_par_fenetre_ms"]["pull_to_disp_ms"] == {"minimum": 10, "maximum": 100}
    assert premiere["traces_atypiques_conservees"] == 1
    assert seconde["native_ack_kbps"] is None
    assert seconde["native_actual_kbps"] == {"minimum": 0, "maximum": 0}
    assert seconde["disp_hitch_par_seconde_valide"] is None
    assert video_v2({"video_schema": 2})["sessions"] == []
    assert video_v2({}) is None
    # Le résultat lui-même doit rester un JSON fini, même face à une entrée NaN.
    json.dumps(resultat, allow_nan=False)
    print("Analyseur : durées, sessions, doublons, fenêtres natives et valeurs inconnues vérifiés.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fichiers", nargs="*", type=Path)
    parser.add_argument("--json", action="store_true", help="sortie structurée sur stdout")
    parser.add_argument("--self-test", action="store_true", help="vérifie l'analyse sur des fenêtres synthétiques")
    arguments = parser.parse_args()
    if arguments.self_test:
        verifier_analyse_video()
        return
    chemins = arguments.fichiers or sorted((Path(__file__).parent / "diagnostics").glob("*.json"))
    if not chemins:
        parser.error("aucun diagnostic trouvé")
    rapports, journaux = [], []
    for chemin in chemins:
        try:
            rapport, journal = lire(chemin)
        except (OSError, ValueError, KeyError, TypeError) as erreur:
            parser.exit(1, f"Diagnostic non lu : {chemin} : {erreur}\n")
        rapports.append(rapport)
        journaux.append(journal)
    doublons = recouvrements(rapports, journaux)
    if arguments.json:
        json.dump({"diagnostics": rapports, "recouvrements": doublons}, sys.stdout,
                  ensure_ascii=False, indent=2)
        print()
    else:
        afficher(rapports, doublons)


if __name__ == "__main__":
    main()
