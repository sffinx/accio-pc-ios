//
//  TailscaleBridge.h
//  Accio PC
//
//  Tailscale inside the app (libs/tsbridge, Go tsnet built as a C archive): no Tailscale app,
//  no iOS VPN. Each PC uses an authenticated native route over the tailnet.
//

#pragma once

// Starts the Tailscale node once. dir keeps the login between launches.
void MBTailscaleStart(char *dir, char *hostname, char *peer, int portStart, int portEnd);

// State as JSON (state, authURL, selfIP, target, forwarding, error, log, expiry: end of the login
// in Unix seconds, 0 when it does not end or is not known; pcExpiry: the same for the PC reached
// last). Free with free().
char *MBTailscaleStatus(void);

// Fresh login link (empty if already connected). Blocks up to 15 s. Free with free().
char *MBTailscaleLogin(void);

// "Prolonger": link to extend this device's login while it runs (connections go on); empty if
// none came. During a pause, run MBTailscaleProbe(1) first. Blocks up to 12 s. Free with free().
char *MBTailscaleRenew(void);

// Signs this device out of Tailscale. Blocks up to 10 s.
void MBTailscaleLogout(void);

// "Accès partout" off without signing out (Tailscale stopped, kept across launches), and on
// again at once. Both return at once; "paused" in the status says which.
void MBTailscaleSuspend(void);
void MBTailscaleResume(void);

// Tailscale goes out through this interface (en0: Wi-Fi, pdp_ip0: mobile data). Returns at once.
void MBTailscaleUseInterface(const char *name);

// "Chercher à nouveau": looks for the PC at once instead of within 15 s. Returns at once.
void MBTailscaleSearch(void);

// Diagnostic: runs Tailscale during a pause without lifting it (the status keeps showing the
// pause; "probe" holds the real state), then on=0 stops it again. Returns 1 when a probe started.
// Blocks up to 10 s; call it off the main thread.
int MBTailscaleProbe(int on);

// Paired native PCs use distinct local bases, even when their remote ports match.
// Metadata must come from the pinned Accio channel. No GameStream ports are opened.
int MBTailscaleNativeRoute(const char *key, const char *ip, int remoteBase);
int MBTailscaleNativeReady(const char *key);
int MBTailscaleNativeMediaPort(const char *key, int localBase, int remotePort);
void MBTailscaleNativeRetain(const char *keysJSON);
void MBTailscaleNativeForget(const char *key);
// Cold remote discovery. Candidates are online tailnet IPs, not trusted identities.
// Free the JSON list. Adopt a trial only after pinned mutual TLS succeeds.
char *MBTailscaleNativeCandidates(void);
int MBTailscaleNativeProbeRoute(const char *key, const char *ip, int remoteBase);
int MBTailscaleNativeFinishProbe(const char *key, int localBase, int authenticated);
