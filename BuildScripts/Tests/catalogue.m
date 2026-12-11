#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#include <assert.h>
#include <arpa/inet.h>
#include <string.h>

// Only the surrounding platform and transport are substituted. The catalogue,
// identity binding and response construction below come from production sources.
#define AccioTrace(...) ((void)0)
#define BureauDiagEvent(...) ((void)0)
enum { PairStateUnpaired, PairStatePaired };
enum { StateOffline, StateOnline };
@interface AccioHost : NSObject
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
@interface AccioApp : NSObject
@property(copy) NSString *id;
@property(copy) NSString *name;
@property(strong) AccioHost *host;
@end
@implementation AccioApp
@end
@interface AccioCatalogue : NSObject
@property(readonly) NSSet *apps;
@property(readonly, copy) NSString *erreur;
+ (AccioCatalogue *)duPC:(AccioHost *)host;
@end
static NSString *liveAddress;
static NSData *liveCertificate;
static NSDictionary *liveState;
@interface BureauCanal : NSObject
+ (instancetype)shared;
- (NSString *)activeAddress:(NSString *)key;
- (NSDictionary *)waitForState:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout;
@end
@implementation BureauCanal
+ (instancetype)shared { static BureauCanal *channel; if (!channel) channel = [self new]; return channel; }
- (NSString *)activeAddress:(NSString *)key { assert(key.length); return liveAddress; }
- (NSDictionary *)waitForState:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout {
    assert(key.length && timeout > 0);
    return liveAddress.length && [certificate isEqual:liveCertificate] ? liveState : nil;
}
@end
@interface AccioRoutes : NSObject
+ (NSDictionary *)bureauNativeRouteForHost:(AccioHost *)host;
+ (NSArray<NSString *> *)bureauAddressesForHost:(AccioHost *)host;
+ (NSArray<NSString *> *)bureauControlAddressesForHost:(AccioHost *)host;
+ (void)bureauLearnNativeRouteForHost:(AccioHost *)host state:(NSDictionary *)state;
+ (NSString *)bureauNativeTailnetAddressForHost:(AccioHost *)host;
@end
@interface AccioSonde : NSOperation {
    NSTimeInterval _nativeRouteSearchAt;
    NSUInteger _nativeRoutePeerOffset;
}
@property(strong) AccioHost *host;
- (void)discoverNativeRoute;
- (BOOL)discoverNativeHost;
@end
static BOOL nativeRelayReady;
static int MBTailscaleNativeRoute(const char *key, const char *ip, int base) {
    assert(key && *key && strcmp(ip, "100.64.0.10") == 0 && base == 52989);
    return 55003;
}
static int MBTailscaleNativeReady(const char *key) { assert(key && *key); return nativeRelayReady; }
static void MBTailscaleNativeForget(const char *key) { assert(key && *key); }
static NSArray *candidatePeers;
static NSUInteger probeCalls, rejectedProbes, adoptedProbes;
static BOOL allowProbeAdoption = YES;
static BOOL validProbeCertificate = YES;
static char *MBTailscaleNativeCandidates(void) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:candidatePeers ?: @[] options:0 error:nil];
    return strdup([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
}
static int MBTailscaleNativeProbeRoute(const char *key, const char *ip, int base) {
    assert(key && *key && base == 52989);
    probeCalls++;
    return strcmp(ip, "100.64.0.10") == 0 ? 55003 : 55013;
}
static BOOL BureauCompanionReachable(NSString *address, unsigned short port, NSData *certificate) {
    assert([address isEqual:@"127.0.0.1"] && [certificate isEqual:liveCertificate]);
    return port == 55000 && validProbeCertificate;
}
static int MBTailscaleNativeFinishProbe(const char *key, int base, int authenticated) {
    assert(key && *key && base > 3);
    if (!authenticated || !allowProbeAdoption) { rejectedProbes++; return 0; }
    adoptedProbes++;
    return 1;
}
static BOOL BureauRelayUp;
static BOOL onLAN = YES;
static BOOL BureauOnPhoneLAN(NSString *ip) { return onLAN && [ip isEqual:@"192.0.2.10"]; }
@interface AccioAdresse : NSObject
+ (NSString *)hote:(NSString *)address;
+ (unsigned short)port:(NSString *)address;
+ (NSString *)avecHote:(NSString *)address port:(unsigned short)port;
@end
@implementation AccioAdresse
+ (NSString *)hote:(NSString *)address { return [address componentsSeparatedByString:@":"].firstObject; }
+ (unsigned short)port:(NSString *)address {
    return (unsigned short)[address componentsSeparatedByString:@":"].lastObject.intValue;
}
+ (NSString *)avecHote:(NSString *)address port:(unsigned short)port {
    return [NSString stringWithFormat:@"%@:%u", address, port];
}
@end
#include "catalogue-under-test.inc"

int main(void) {
    @autoreleasepool {
        AccioHost *host = [AccioHost new];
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
            assert([AccioCatalogue duPC:host].apps == nil);
            liveAddress = @"127.0.0.1:48989";
            liveCertificate = host.serverCert;
            NSDictionary *transport = @{@"moteur":@"natif", @"protocole":@1, @"port":@48998,
                @"empreinte":@"00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"};
            liveState = @{@"type":@"pc.etat", @"diffusion":transport};
            AccioCatalogue *fresh = [AccioCatalogue duPC:host];
            assert(fresh.apps.count == 1);
            AccioApp *desktop = fresh.apps.anyObject;
            assert([desktop.name isEqual:@"Bureau"] && [desktop.id isEqual:@"1"]);
            desktop.id = @"custom-existing-id";
            desktop.name = @"Desktop";
            host.appList = [NSSet setWithObject:desktop];
            assert([AccioCatalogue duPC:host].apps.anyObject == desktop);
            host.pairState = PairStateUnpaired;
            assert([AccioCatalogue duPC:host].apps == nil);
            host.pairState = PairStatePaired;
            // A reloaded host has no native metadata until the new channel authenticates.
            host.nativeServerPin = nil;
            host.nativePort = 0;
            assert([AccioCatalogue duPC:host].apps != nil);
            assert(host.nativeServerPin.length == 32 && host.nativePort == 48998);
            assert([host.activeAddress isEqual:liveAddress]);
            for (NSDictionary *invalid in @[@{}, @{@"port":@0}, @{@"port":@YES},
                    @{@"port":@65536}, @{@"port":@1.5}, @{@"protocole":@YES},
                    @{@"protocole":@2}, @{@"moteur":@"autre"}, @{@"empreinte":@""}]) {
                NSMutableDictionary *bad = [transport mutableCopy];
                if (invalid.count) [bad addEntriesFromDictionary:invalid];
                else [bad removeAllObjects];
                liveState = @{@"type":@"pc.etat", @"diffusion":bad};
                assert([AccioCatalogue duPC:host].apps == nil);
            }
            liveState = nil;
            assert([AccioCatalogue duPC:host].apps == nil);
            liveState = @{@"type":@"pc.etat", @"diffusion":transport};
            liveCertificate = [NSData data];
            assert([AccioCatalogue duPC:host].apps == nil);
            liveCertificate = host.serverCert;
            AccioSonde *discovery = [AccioSonde new];
            discovery.host = host;
            host.nativeServerPin = nil;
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
                NSArray *routes = [AccioRoutes bureauAddressesForHost:host];
                assert(([routes isEqual:@[@"192.0.2.10:52989"]]));
            }
            host.nativePort = 0; // Reloaded from Core Data, without live metadata.
            assert(([[AccioRoutes bureauAddressesForHost:host] isEqual:@[@"192.0.2.10:52989"]]));
            host.externalAddress = @"198.51.100.10:52989";
            liveAddress = host.externalAddress;
            assert([[AccioRoutes bureauControlAddressesForHost:host].firstObject isEqual:liveAddress]);
            assert([[AccioRoutes bureauAddressesForHost:host].firstObject isEqual:host.localAddress]);
            liveAddress = @"203.0.113.10:52989"; // A stale route cannot introduce a new candidate.
            assert(![[AccioRoutes bureauControlAddressesForHost:host] containsObject:liveAddress]);
            host.address = @"127.0.0.1:48989";
            host.localAddress = @"192.0.2.10:52989";
            host.externalAddress = nil;
            liveAddress = nil;
            assert([[AccioRoutes bureauAddressesForHost:host].firstObject isEqual:host.localAddress]);
            NSMutableDictionary *nativeTransport = [transport mutableCopy];
            nativeTransport[@"port"] = @52998;
            NSDictionary *routedState = @{@"diffusion":nativeTransport, @"acces":@{@"adresse":@"100.64.0.10"}};
            [AccioRoutes bureauLearnNativeRouteForHost:host state:routedState];
            assert([[AccioRoutes bureauNativeTailnetAddressForHost:host] isEqual:@"100.64.0.10"]);
            nativeRelayReady = YES;
            NSString *nativeRelay = @"127.0.0.1:55003";
            NSArray *direct = @[host.localAddress, nativeRelay];
            assert([[AccioRoutes bureauAddressesForHost:host] isEqual:direct]);
            [defaults removeObjectForKey:AccioKeyLanIPs];
            assert([[AccioRoutes bureauAddressesForHost:host] isEqual:direct]);
            liveAddress = nativeRelay; // Un PC authentifié sur le pont reste joignable si le LAN est isolé.
            assert([[AccioRoutes bureauControlAddressesForHost:host].firstObject isEqual:nativeRelay]);
            liveAddress = nil;
            BureauRelayUp = NO;
            onLAN = NO;
            assert([[AccioRoutes bureauAddressesForHost:host].firstObject isEqual:nativeRelay]);
            onLAN = YES;
            nativeRelayReady = NO;
            assert([[AccioRoutes bureauAddressesForHost:host].firstObject isEqual:host.localAddress]);
            onLAN = NO;
            assert([[AccioRoutes bureauAddressesForHost:host].firstObject isEqual:nativeRelay]);
            for (id invalidIP in @[@YES, @"192.168.1.1", @"100.128.0.1", @"100.64.0.1:123"]) {
                [AccioRoutes bureauLearnNativeRouteForHost:host state:
                    @{@"diffusion":nativeTransport, @"acces":@{@"adresse":invalidIP}}];
                assert([[AccioRoutes bureauAddressesForHost:host].firstObject isEqual:nativeRelay]);
            }
            [AccioRoutes bureauLearnNativeRouteForHost:host state:
                @{@"diffusion":nativeTransport, @"acces":@{@"adresse":@""}}];
            assert(![[AccioRoutes bureauAddressesForHost:host] containsObject:nativeRelay]);
            [AccioRoutes bureauLearnNativeRouteForHost:host state:routedState];
            assert([AccioRoutes bureauAddressesForHost:nil].count == 0);
            assert([AccioRoutes bureauControlAddressesForHost:nil].count == 0);
            assert([AccioRoutes bureauControlAddressesForHost:[AccioHost new]].count == 0);
            // First remote connection with no route learned on LAN. Only the
            // peer authenticated with the paired certificate may become a route.
            NSString *routeKey = [@"AccioNativeRoute." stringByAppendingString:host.uuid];
            [defaults removeObjectForKey:routeKey];
            liveAddress = nil;
            host.nativePort = 0;
            host.nativeServerPin = nil;
            nativeRelayReady = NO;
            candidatePeers = @[@"100.64.0.9", @"100.64.0.10"];
            AccioSonde *cold = [AccioSonde new];
            cold.host = host;
            assert([cold discoverNativeHost]);
            assert(probeCalls == 2 && rejectedProbes == 1 && adoptedProbes == 1);
            assert(host.state == StateOffline); // Route discovery is not pc.etat.
            assert([[defaults dictionaryForKey:routeKey][@"ip"] isEqual:@"100.64.0.10"]);
            assert([[AccioRoutes bureauAddressesForHost:host].firstObject isEqual:nativeRelay]);
            [cold discoverNativeRoute];
            assert(probeCalls == 2); // No repeated scan within the backoff.
            [defaults removeObjectForKey:routeKey];
            AccioSonde *cancelled = [AccioSonde new];
            cancelled.host = host;
            [cancelled cancel];
            [cancelled discoverNativeRoute];
            assert(probeCalls == 2);
            host.pairState = PairStateUnpaired;
            AccioSonde *unpaired = [AccioSonde new];
            unpaired.host = host;
            [unpaired discoverNativeRoute];
            assert(probeCalls == 2);
            host.pairState = PairStatePaired;
            validProbeCertificate = NO;
            AccioSonde *wrongCertificate = [AccioSonde new];
            wrongCertificate.host = host;
            [wrongCertificate discoverNativeRoute];
            assert(probeCalls == 4 && adoptedProbes == 1 && ![defaults objectForKey:routeKey]);
            validProbeCertificate = YES;
            allowProbeAdoption = NO;
            AccioSonde *paused = [AccioSonde new];
            paused.host = host;
            [paused discoverNativeRoute];
            assert(probeCalls == 6 && adoptedProbes == 1 && ![defaults objectForKey:routeKey]);
            candidatePeers = nil;
            allowProbeAdoption = YES;
            [AccioRoutes bureauLearnNativeRouteForHost:host state:routedState];
            host.serverCert = [@"different-identity" dataUsingEncoding:NSUTF8StringEncoding];
            assert(![host usesNativeTransport]);
            assert([AccioRoutes bureauNativeTailnetAddressForHost:host] == nil);
            assert(![[AccioRoutes bureauAddressesForHost:host] containsObject:nativeRelay]);
            assert(![discovery discoverNativeHost]);
            assert([AccioCatalogue duPC:host].apps == nil);
            puts("Catalogue natif : identité, canal, cache et refus des anciens transports vérifiés.");
        } @finally {
            [defaults removeObjectForKey:key];
            [defaults removeObjectForKey:[@"AccioNativeRoute." stringByAppendingString:host.uuid]];
            [defaults removeObjectForKey:@"MoonlightBureauLanIPs"];
        }
    }
    return 0;
}
