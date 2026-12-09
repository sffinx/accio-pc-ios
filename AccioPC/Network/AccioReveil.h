// Accio PC — réveil du PC par paquet magique (Wake-on-LAN).

#import <Foundation/Foundation.h>

@class AccioHost;

@interface AccioReveil : NSObject

// Résout les adresses du PC : à appeler hors du fil principal.
+ (void)reveiller:(AccioHost *)host;

@end
