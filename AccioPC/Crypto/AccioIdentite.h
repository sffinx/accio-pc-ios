// Identité TLS de ce téléphone, présentée aux PC associés.

#import <Foundation/Foundation.h>

@interface AccioIdentite : NSObject
// Lit l'identité du trousseau, ou la crée au premier lancement.
+ (void)preparer;
// PEM ; nil si le trousseau est illisible.
+ (NSData *)certificat;
+ (NSData *)cle;
@end

// client.crt et client.key en PEM, client.p12 en DER ; nil en cas d'échec.
FOUNDATION_EXPORT NSDictionary<NSString *, NSData *> *AccioIdentiteNeuve(void);
