//
//  BureauDiag.h
//  Moonlight Bureau
//
//  Diagnostic journal, off by default (long press on a PC > "Mode diagnostic"). When on, the
//  app records compact events, statistics and detected anomalies in memory (no typed text, no
//  clipboard content). A report (long press > "Diagnostic complet", or the session menu) adds
//  active tests and automatic checks, is sent to the PC (clipboard helper, MBDIAG1) and can be
//  shared. Implementation in Utils.m.
//

#import <Foundation/Foundation.h>

// Called once at launch: lifecycle, memory, heat and main-thread freeze watchers
void BureauDiagInstall(void);
BOOL BureauDiagEnabled(void);
// Seconds since the app started
double BureauDiagUptime(void);
void BureauDiagSetEnabled(BOOL enabled);

// Event: short code + small data (numbers and short strings). Ignored when off.
void BureauDiagEvent(NSString *code, NSDictionary *data);
// Something wrong, counted per code; detail in French, readable by anyone. Ignored when off.
void BureauDiagAnomaly(NSString *code, NSString *detail);
// Numeric sample (count, min, max, average, last). Ignored when off.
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
