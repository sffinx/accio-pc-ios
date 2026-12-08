#import <Foundation/Foundation.h>
#include <assert.h>

// Only the surrounding platform and transport are substituted. The catalogue,
// identity binding and response construction below come from production sources.
#define Log(...) ((void)0)
enum { PairStateUnpaired, PairStatePaired };
enum { StateOffline, StateOnline };
@interface TemporaryHost : NSObject
@property(copy) NSString *uuid;
@property(copy) NSData *serverCert;
@property(copy) NSData *nativeServerPin;
@property(copy) NSSet *appList;
@property unsigned short nativePort;
@property int pairState;
@property int state;
@property NSTimeInterval bureauCheckedAt;
@property(copy) NSString *activeAddress;
@property(copy) NSString *address;
@property(copy) NSString *localAddress;
@property(copy) NSString *externalAddress;
@property(copy) NSString *ipv6Address;
- (BOOL)usesNativeTransport;
@end
@interface TemporaryApp : NSObject
@property(copy) NSString *id;
@property(copy) NSString *name;
@property(strong) TemporaryHost *host;
@end
@implementation TemporaryApp
@end
@interface AppListResponse : NSObject
@property NSInteger statusCode;
@property(copy) NSString *statusMessage;
- (instancetype)initWithAppList:(NSSet *)apps;
- (NSSet *)getAppList;
- (BOOL)isStatusOk;
@end
static NSString *liveAddress;
@interface BureauCanal : NSObject
+ (instancetype)shared;
- (NSString *)activeAddress:(NSString *)key;
@end
@implementation BureauCanal
+ (instancetype)shared { static BureauCanal *channel; if (!channel) channel = [self new]; return channel; }
- (NSString *)activeAddress:(NSString *)key { assert(key.length); return liveAddress; }
@end
static NSUInteger historicalRequests;
@interface HttpManager : NSObject
- (instancetype)initWithHost:(TemporaryHost *)host;
- (id)newAppListRequest;
- (void)executeRequestSynchronously:(AppListResponse *)response;
@end
@implementation HttpManager
- (instancetype)initWithHost:(TemporaryHost *)host { (void)host; return [super init]; }
- (id)newAppListRequest { return nil; }
- (void)executeRequestSynchronously:(AppListResponse *)response {
    historicalRequests++;
    response.statusCode = 200;
}
@end
@interface HttpRequest : NSObject
+ (AppListResponse *)requestForResponse:(AppListResponse *)response withUrlRequest:(id)request;
@end
@implementation HttpRequest
+ (AppListResponse *)requestForResponse:(AppListResponse *)response withUrlRequest:(id)request {
    (void)request;
    return [response initWithAppList:[NSSet set]];
}
@end
@interface ConnectionHelper : NSObject
+ (AppListResponse *)getAppListForHost:(TemporaryHost *)host;
@end
@interface DiscoveryWorker : NSObject
@property(strong) TemporaryHost *host;
- (BOOL)discoverNativeHost;
+ (NSArray<NSString *> *)bureauAddressesForHost:(TemporaryHost *)host;
+ (NSArray<NSString *> *)bureauControlAddressesForHost:(TemporaryHost *)host;
@end
static BOOL BureauRelayUp;
static BOOL onLAN = YES;
static BOOL BureauOnPhoneLAN(NSString *ip) { (void)ip; return onLAN; }
@interface Utils : NSObject
+ (unsigned short)addressPortStringToPort:(NSString *)address;
+ (NSString *)addressAndPortToAddressPortString:(NSString *)address port:(unsigned short)port;
@end
@implementation Utils
+ (unsigned short)addressPortStringToPort:(NSString *)address {
    return (unsigned short)[address componentsSeparatedByString:@":"].lastObject.intValue;
}
+ (NSString *)addressAndPortToAddressPortString:(NSString *)address port:(unsigned short)port {
    return [NSString stringWithFormat:@"%@:%u", address, port];
}
@end
#include "catalogue-under-test.inc"

int main(void) {
    @autoreleasepool {
        TemporaryHost *host = [TemporaryHost new];
        host.uuid = NSUUID.UUID.UUIDString;
        host.serverCert = [@"pinned-test-identity" dataUsingEncoding:NSUTF8StringEncoding];
        host.nativeServerPin = [NSMutableData dataWithLength:32];
        host.nativePort = 48998;
        host.pairState = PairStatePaired;
        host.appList = [NSSet set];
        NSString *key = [@"AccioNativeIdentity." stringByAppendingString:host.uuid];
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        @try {
            [defaults setObject:host.serverCert forKey:key];
            assert([host usesNativeTransport]);
            assert(![[ConnectionHelper getAppListForHost:host] isStatusOk]);
            assert(historicalRequests == 0);
            liveAddress = @"127.0.0.1:48989";
            AppListResponse *fresh = [ConnectionHelper getAppListForHost:host];
            assert(fresh.isStatusOk && fresh.getAppList.count == 1);
            TemporaryApp *desktop = fresh.getAppList.anyObject;
            assert([desktop.name isEqual:@"Bureau"] && [desktop.id isEqual:@"1"]);
            desktop.id = @"custom-existing-id";
            desktop.name = @"Desktop";
            host.appList = [NSSet setWithObject:desktop];
            assert([ConnectionHelper getAppListForHost:host].getAppList.anyObject == desktop);
            host.pairState = PairStateUnpaired;
            assert(![[ConnectionHelper getAppListForHost:host] isStatusOk]);
            host.pairState = PairStatePaired;
            host.nativeServerPin = [NSData data];
            assert(![[ConnectionHelper getAppListForHost:host] isStatusOk]);
            assert(historicalRequests == 0);
            DiscoveryWorker *discovery = [DiscoveryWorker new];
            discovery.host = host;
            assert([discovery discoverNativeHost] && host.state == StateOffline);
            host.nativeServerPin = [NSMutableData dataWithLength:32];
            assert([discovery discoverNativeHost] && host.state == StateOnline);
            liveAddress = nil;
            assert([discovery discoverNativeHost] && host.state == StateOffline);
            // Reproduce a native PC saved with the old, unrelated historical relay.
            host.address = @"127.0.0.1:47989";
            host.localAddress = @"192.0.2.10:52989";
            host.nativePort = 52998;
            [defaults setObject:@{host.uuid:@[@"192.0.2.10"]} forKey:@"MoonlightBureauLanIPs"];
            for (int relay = 0; relay < 2; relay++) {
                BureauRelayUp = relay;
                NSArray *routes = [DiscoveryWorker bureauAddressesForHost:host];
                assert(([routes isEqual:@[@"192.0.2.10:52989"]]));
            }
            host.nativePort = 0; // Reloaded from Core Data, without live metadata.
            assert(([[DiscoveryWorker bureauAddressesForHost:host] isEqual:@[@"192.0.2.10:52989"]]));
            host.externalAddress = @"198.51.100.10:52989";
            liveAddress = host.externalAddress;
            assert([[DiscoveryWorker bureauControlAddressesForHost:host].firstObject isEqual:liveAddress]);
            assert([[DiscoveryWorker bureauAddressesForHost:host].firstObject isEqual:host.localAddress]);
            liveAddress = @"203.0.113.10:52989"; // A stale route cannot introduce a new candidate.
            assert(![[DiscoveryWorker bureauControlAddressesForHost:host] containsObject:liveAddress]);
            host.address = @"127.0.0.1:48989";
            host.localAddress = @"192.0.2.10:48989";
            host.externalAddress = nil;
            liveAddress = nil;
            assert([[DiscoveryWorker bureauAddressesForHost:host].firstObject isEqual:host.address]);
            BureauRelayUp = NO;
            assert([[DiscoveryWorker bureauAddressesForHost:host].firstObject isEqual:host.localAddress]);
            onLAN = NO;
            assert([[DiscoveryWorker bureauAddressesForHost:host].firstObject isEqual:host.address]);
            assert([DiscoveryWorker bureauAddressesForHost:nil].count == 0);
            assert([DiscoveryWorker bureauControlAddressesForHost:nil].count == 0);
            assert([DiscoveryWorker bureauControlAddressesForHost:[TemporaryHost new]].count == 0);
            host.serverCert = [@"different-identity" dataUsingEncoding:NSUTF8StringEncoding];
            assert(![host usesNativeTransport]);
            assert(![discovery discoverNativeHost]);
            assert([[ConnectionHelper getAppListForHost:host] isStatusOk]);
            assert(historicalRequests == 1);
            puts("Catalogue natif : identité, canal, cache et transport historique vérifiés.");
        } @finally {
            [defaults removeObjectForKey:key];
            [defaults removeObjectForKey:@"MoonlightBureauLanIPs"];
        }
    }
    return 0;
}
