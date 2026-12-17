//
//  BureauDiag.h
//  Accio PC
//
//  Diagnostic journal, always on: the app records compact events, statistics and detected
//  anomalies in memory, bounded (600 events; no typed text, no clipboard content). A report
//  (shaking the iPhone, long press > "Diagnostic complet", or the session menu) adds active
//  tests and automatic checks, is sent to the PC (clipboard helper, MBDIAG1) and can be shared.
//  Implementation in BureauServices.m.
//

#import <Foundation/Foundation.h>
#include "AccioTraceVideo.h"

// Réglage « Secouer pour signaler » (activé par défaut : la clé dit qu'il est coupé)
#define BureauDiagShakeOffKey @"AccioSecousseCoupee"
#define BureauDiagConsentement @"AccioEnvoiTechniquePCv2"

// Called once at launch: lifecycle, memory, heat and main-thread freeze watchers
void BureauDiagInstall(void);
// The keyboard is on screen (shaking then stays iOS's "shake to undo")
BOOL BureauDiagKeyboardShown(void);
// Seconds since the app started
double BureauDiagUptime(void);

// Repères indépendants du verrou de rendu, lisibles même si le fil principal ne répond plus.
typedef NS_ENUM(unsigned, BureauEtape) {
    BureauHorsRendu, BureauEcran, BureauSelection, BureauSurface, BureauConversion,
    BureauSoumission, BureauMesures, BureauEntree
};
void BureauDiagEtape(BureauEtape etape);
void BureauDiagReception(void);
void BureauDiagDecodage(void);
void BureauDiagAffichage(void);

// Event: short code + small data (numbers and short strings)
void BureauDiagEvent(NSString *code, NSDictionary *data);
// Something wrong, counted per code; detail in French, readable by anyone
void BureauDiagAnomaly(NSString *code, NSString *detail);
// Échantillon numérique fini : précision entière en mémoire, arrondi à 0,1 au rapport.
// Les valeurs NaN et infinies sont ignorées ; elles ne deviennent jamais un zéro.
void BureauDiagStat(NSString *code, double value);

// Fenêtre vidéo commune aux étapes réception/décodage/présentation, une fois par seconde.
// 360 fenêtres conservées, indépendantes des 600 événements. Au plus 192 champs par fenêtre.
// Dictionnaire plat de nombres
// finis ou NSNull (mesure indisponible), clés techniques uniquement : jamais de texte,
// image, coordonnées d'entrée, identifiant d'appareil ni adresse. Une valeur refusée devient
// NSNull et incrémente invalid_fields. t_ms (depuis le lancement) et seq sont réservés.
void BureauDiagVideoWindow(NSDictionary *mesures);
// Exemple d'image anormale seulement, choisi par l'appelant ; 64 derniers conservés.
// Même format et horloge que les fenêtres. Ne pas appeler pour chaque image normale.
void BureauDiagVideoFrame(AccioTraceVideo image);

// { "ev": [[ms, code, data?]...], "an": {code: {n, d, t}}, "st": {code: [n, min, max, avg, last]},
//   "video_schema": 2, "video": [{t_ms, seq, ...}], "video_frames": [{t_ms, seq, ...}] }
NSDictionary *BureauDiagSnapshot(void);
// Accord manuel vers le PC associé. Exclut les détails libres produits par les composants.
NSDictionary *BureauDiagRapportManuel(NSDictionary *rapport);
// Encodage MBDIAG1 borné à la capacité du compagnon. Conserver le journal courant.
NSData *BureauDiagEncoderRapport(NSDictionary *rapport);
void BureauDiagReset(void);

// Wall-clock time of the launch: event times (ms) are relative to it, so the PC can line them
// up with its own logs
NSDate *BureauDiagLaunchDate(void);
// Journal précédent. relayed signale une relance sans session entre l'arrêt brutal et ce rapport.
NSDictionary *BureauDiagPrevious(void);
// Writes the current journal to disk (done by itself every 30 s and when leaving the screen)
void BureauDiagPersist(void);

// One request line to the PC helper (Presse-Papiers-Tel.ps1), first reply line back; nil if the
// PC did not answer. Background thread only.
NSData *BureauHelperExchange(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, BOOL textReply, double timeoutSeconds);
NSString *BureauHelperRequest(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, double timeoutSeconds);
