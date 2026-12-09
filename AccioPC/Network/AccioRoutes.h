// Accio PC — routes vers un PC : adresses à essayer, relais Tailscale intégré,
// route apprise du compagnon.

#import <Foundation/Foundation.h>

@class AccioHost;

@interface AccioRoutes : NSObject

+ (void)bureauSetRelayUp:(BOOL)up;
+ (BOOL)bureauIsOnPhoneNetwork:(NSString *)ip;
+ (void)bureauLearnNativeRouteForHost:(AccioHost *)host state:(NSDictionary *)state;
+ (NSDictionary *)bureauNativeRouteForHost:(AccioHost *)host;
+ (NSString *)bureauNativeTailnetAddressForHost:(AccioHost *)host;
+ (NSArray<NSString *> *)bureauAddressesForHost:(AccioHost *)host;
+ (NSArray<NSString *> *)bureauControlAddressesForHost:(AccioHost *)host;

@end
