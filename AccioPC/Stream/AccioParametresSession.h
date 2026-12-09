// Accio PC: everything a session needs, fixed when the PC is chosen.
#import <Foundation/Foundation.h>

@interface AccioParametresSession : NSObject
@property(copy) NSString *hote;               // "address" or "address:port" of the PC
@property(copy) NSData *certificat;           // PC certificate, for its clipboard and screen channel
@property int largeur;
@property int hauteur;
@property int imagesParSeconde;
@property int debit;                          // kb/s
@property int audio;                          // AUDIO_CONFIGURATION_*
@property int formatsVideo;                   // VIDEO_FORMAT_* accepted by this device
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
@property(copy) NSString *bureauScreenMode;
@property NSNumber *bureauScreenVersion;
@end
