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

// Réglage « Secouer pour signaler » (activé par défaut : la clé dit qu'il est coupé)
#define BureauDiagShakeOffKey @"AccioSecousseCoupee"

// Called once at launch: lifecycle, memory, heat and main-thread freeze watchers
void BureauDiagInstall(void);
// The keyboard is on screen (shaking then stays iOS's "shake to undo")
BOOL BureauDiagKeyboardShown(void);
// Seconds since the app started
double BureauDiagUptime(void);

// Event: short code + small data (numbers and short strings)
void BureauDiagEvent(NSString *code, NSDictionary *data);
// Something wrong, counted per code; detail in French, readable by anyone
void BureauDiagAnomaly(NSString *code, NSString *detail);
// Numeric sample (count, min, max, average, last)
void BureauDiagStat(NSString *code, double value);

// { "ev": [[ms, code, data?]...], "an": {code: {n, d, t}}, "st": {code: [n, min, max, avg, last]} }
NSDictionary *BureauDiagSnapshot(void);
void BureauDiagReset(void);

// Wall-clock time of the launch: event times (ms) are relative to it, so the PC can line them
// up with its own logs
NSDate *BureauDiagLaunchDate(void);
// Journal of the previous run, kept on disk ({crashed, snap}); crashed = the app ended while in
// front (crash or forced stop). nil if there is none.
NSDictionary *BureauDiagPrevious(void);
// Writes the current journal to disk (done by itself every 30 s and when leaving the screen)
void BureauDiagPersist(void);

// One request line to the PC helper (Presse-Papiers-Tel.ps1), first reply line back; nil if the
// PC did not answer. Background thread only.
NSData *BureauHelperExchange(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, BOOL textReply, double timeoutSeconds);
NSString *BureauHelperRequest(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, double timeoutSeconds);
