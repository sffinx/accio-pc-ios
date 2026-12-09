// Un PC connu. Les champs enregistrés sont écrits par AccioStore ; les autres ne vivent
// que pendant l'exécution.

#import <Foundation/Foundation.h>
#import "AccioOutils.h"

@interface AccioHost : NSObject

// Enregistrés
@property (atomic, strong) NSString *name;
@property (atomic, strong) NSString *uuid;
@property (atomic, strong) NSString *address;
@property (atomic, strong) NSString *externalAddress;
@property (atomic, strong) NSString *localAddress;
@property (atomic, strong) NSString *ipv6Address;
@property (atomic, strong) NSString *mac;
@property (atomic, strong) NSData *serverCert;
@property (atomic) PairState pairState;
@property (atomic) int serverCodecModeSupport;
@property (atomic, strong) NSSet *appList;

// Pendant l'exécution
@property (atomic) State state;
@property (atomic, strong) NSString *activeAddress;
@property (atomic, strong) NSString *currentGame;
@property (atomic) NSTimeInterval bureauCheckedAt;
@property (atomic) unsigned short nativePort;
@property (atomic, copy) NSData *nativeServerPin;

- (NSComparisonResult)comparerNom:(AccioHost *)autre;
- (BOOL)usesNativeTransport;

@end
