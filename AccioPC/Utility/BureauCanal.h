//
//  BureauCanal.h
//  Accio PC
//
//  Versioned messages with Accio PC on the PC (ACCIO1): one connection kept open per paired PC, on
//  the double-certificate channel (HTTP port of the PC's engine minus 3), with the same mutual TLS
//  as the clipboard (the PC's pinned certificate, the app's pairing certificate). One JSON object
//  per line: bonjour, then pc.etat and ecran.modes from the PC at each change; ecran.choix from the
//  app; ping every 5 s. Contract: docs/collage.md of the companion. A PC without Accio PC closes
//  the connection: tried again later, less and less often.
//  Header only (not in the Xcode project): import it by relative path. Implemented in Utils.m.
//

#import <Foundation/Foundation.h>

// Parses the native fingerprint from authenticated pc.etat only. Parsing grants no trust.
NSData *BureauNativePin(NSDictionary *transport);
unsigned short BureauNativePort(NSDictionary *transport);
// Retrieves the full TLS certificate after native pairing, verifying the complete SHA-256 pin.
NSData *BureauNativeCertificate(NSString *address, unsigned short port, NSData *fingerprint);
// Mutual TLS reachability using only the persisted certificate, including after app restart.
BOOL BureauCompanionReachable(NSString *address, unsigned short port, NSData *certificate);
// ML-DSA-87 fingerprint of the PC with this classical certificate, kept from its first hybrid proof
// on the channel; nil before. What its engine holds of this app's ML-DSA-87 key, as the last proof
// said: 0 nothing, 1 held to be confirmed, 2 confirmed. Note what a native session learned.
NSData *BureauHostPQPin(NSData *serverCert);
int BureauHostPQHeld(NSData *serverCert);
void BureauHostPQNoteHeld(NSData *serverCert, int held);
// Forgets the PC's ML-DSA-87 key kept for this certificate (association that did not complete).
void BureauHostPQForget(NSData *serverCert);
// Association v3: proves on the channel (port of the PC's channel) that this app saw the QR code,
// with the key drawn from its secret (32 bytes), the PC's certificate being pinned by its full
// SHA-256 (fingerprint). Returns the PC's certificate once the PC has approved this app's engine
// request and proved it too; nil otherwise, *refused = YES when the PC answered (refusal or a
// proof that does not hold), NO on a network failure worth retrying. *pinnedNow = YES when this
// exchange kept the PC's ML-DSA-87 key for the first time.
NSData *BureauAssociationProve(NSString *address, unsigned short port, NSData *fingerprint, NSData *key,
                               BOOL *refused, BOOL *pinnedNow);
// Manual code (ACCIOCODE2) with the PC at this address (port of its channel), over hybrid TLS.
// deriveKey writes the 32-byte key of the code for the 16-byte salt the PC sends (libs/acciocode,
// Argon2id), NO if it cannot. Blocking: up to 30 s per step.
typedef NS_ENUM(int32_t, BureauCodeResult) {
    BureauCodeReceived = 0, // *content: what the PC's QR code carries (JSON), after its proof
    BureauCodeNone,         // no association under way on this PC, or this app is not let in
    BureauCodeWrong,        // wrong code; *remaining: tries left on this code
    BureauCodeCancelled,    // too many tries: the PC cancelled the code
    BureauCodeWrongPC,      // the PC could not prove the code: nothing kept
    BureauCodeNetwork,      // unreachable, cut or too slow
    BureauCodeUnreadable,   // unexpected answer
};
BureauCodeResult BureauManualCode(NSString *address, unsigned short port,
                                  BOOL (^deriveKey)(const uint8_t salt[16], uint8_t key[32]),
                                  NSData **content, uint32_t *remaining);

// Owner key (ACCIOPROP1, docs/collage.md of the companion, « Clé de propriétaire »): one ML-DSA-87
// key (FIPS 204) shared by the owner's phones, from its 32-byte seed (libs/acciocode,
// accio_proprietaire_graine); the PC only knows its public key. port: the PC's channel. Blocking.
typedef NS_ENUM(int32_t, BureauOwnerResult) {
    BureauOwnerDone = 0,
    BureauOwnerUnknown,     // this PC does not know this owner key
    BureauOwnerRefused,     // the PC refused the request
    BureauOwnerWrongPC,     // the PC's attestation does not hold: never trusted, nothing kept
    BureauOwnerNetwork,     // unreachable, cut, too slow, or no hybrid exchange
    BureauOwnerUnreadable,  // unexpected answer, or this app's keys unavailable
    BureauOwnerRemoved,     // this phone was removed from this PC: only an association from the PC brings it back
};
// SHA-256 of a certificate (DER), nil if empty.
NSData *BureauFingerprint(NSData *certificate);
// SHA-256 of this app's device certificate (what the PCs call the device), nil if unavailable.
NSData *BureauDeviceFingerprint(void);
// Identifier of the owner key of this seed (SHA-256 of its public key), nil if invalid.
NSData *BureauOwnerIdentifier(NSData *seed);
// Paired PC (serverCert pinned): registers the owner key with its attestation of the ML-DSA-87
// identity the PC proves on this connection and of its certificate.
BureauOwnerResult BureauOwnerRegister(NSString *address, unsigned short port, NSData *serverCert, NSData *seed);
// PC not paired yet: does it know this owner key? Done only once its attestation holds for this
// connection; then *name (may be nil) and *certificate (the PC's channel certificate, to pin).
BureauOwnerResult BureauOwnerFind(NSString *address, unsigned short port, NSData *seed,
                                  NSString **name, NSData **certificate);
// This app's admission by the owner key, the PC pinned by the certificate BureauOwnerFind gave.
// The PC approves the engine request named accio_proprietaire_nom_demande(BureauDeviceFingerprint())
// if it arrives within 8 s.
BureauOwnerResult BureauOwnerAdmit(NSString *address, unsigned short port, NSData *serverCert, NSData *seed);
// Devices of this owner on this paired PC: [{id (hex), nom, derniere_connexion, moi}].
BureauOwnerResult BureauOwnerDevices(NSString *address, unsigned short port, NSData *serverCert, NSData *seed,
                                     NSArray<NSDictionary *> **devices);
// Removes a device of this owner (its 32-byte identifier) from this paired PC.
BureauOwnerResult BureauOwnerRemove(NSString *address, unsigned short port, NSData *serverCert, NSData *seed,
                                    NSData *device);
// Replaces the owner key on this paired PC by the key of newSeed, signed by the current key.
BureauOwnerResult BureauOwnerReplace(NSString *address, unsigned short port, NSData *serverCert, NSData *seed,
                                     NSData *newSeed);

@interface BureauCanal : NSObject
+ (instancetype)shared;

// Each message of a PC except pong (bonjour, pc.etat, ecran.modes, ecran.choix, pc.evenement,
// erreur, mise_a_jour), on the main thread, with the key of the PC
@property (nonatomic, copy) void (^onMessage)(NSString *key, NSDictionary *message);

// PCs to stay connected with: key → @{@"addresses": @[@"host:port", ...] (HTTP ports of the engine,
// in the order to try), @"cert": NSData (the PC's certificate, DER)}. Connections to the others close.
- (void)watch:(NSDictionary<NSString *, NSDictionary *> *)pcs;
// Closes everything (app in the background)
- (void)stopAll;

// Sends a message (a dictionary with a "type") to a PC: at once when connected, else when it
// connects (dropped after 30 s). Returns its "id" (a number given here).
- (NSInteger)send:(NSDictionary *)message to:(NSString *)key;

// A message of this PC arrived less than 12 s ago (no state shown otherwise: "Recherche")
- (BOOL)isLive:(NSString *)key;
// Address that completed mutual TLS and negotiation; nil once the channel is stale or closed.
- (NSString *)activeAddress:(NSString *)key;
// Background thread: wait for pc.etat from this exact pinned identity, never an old connection.
- (NSDictionary *)waitForState:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout;
// Background thread: one acknowledged command on this pinned connection; never replayed.
- (NSDictionary *)request:(NSDictionary *)message to:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout;
@end
