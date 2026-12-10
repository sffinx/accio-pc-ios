// Accio PC: everything a session needs, fixed when the PC is chosen.
#import <Foundation/Foundation.h>

@interface AccioParametresSession : NSObject
@property(copy) NSString *hote;               // "address" or "address:port" of the PC
@property(copy) NSData *certificat;           // PC certificate, for its clipboard and screen channel
@property int largeur;
@property int hauteur;
@property int imagesParSeconde;
@property int debit;                          // kb/s
@property int audio;                          // ACCIO_SON_*
@property int formatsVideo;                   // ACCIO_FORMAT_* accepted by this device
@property BOOL imageReguliere;                // keep one picture in reserve against network jitter
@property BOOL inverserABXY;
@property BOOL plusieursManettes;
// Accio PC: every known address of the PC ("ip:port", HTTP port), for its clipboard helper
@property NSArray<NSString *>* bureauAddresses;
// Set together only after the authenticated companion selected the native transport.
@property unsigned short nativePort;
@property(copy) NSString *nativeRelayKey;
@property NSData *nativeServerPin;
@property NSString *nativeClientCertificate;
@property NSString *nativeClientKey;
// ML-DSA-87 side of the session (Punktfunk rollover, FIPS 204): this app's identity, always
// offered; the PC's ML-DSA-87 pin proved on the channel, once its engine holds this app's key;
// and whether that key is confirmed there (then the classical pin is no longer accepted).
@property NSString *nativePqCertificate;
@property NSString *nativePqKey;
@property NSData *nativePqPin;
@property BOOL nativePqConfirmed;
@property(copy) NSString *bureauScreenMode;
@property NSNumber *bureauScreenVersion;
@end
