//
//  DiscoveryWorker.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "DiscoveryWorker.h"
#import "Utils.h"
#import "HttpManager.h"
#import "ServerInfoResponse.h"
#import "HttpRequest.h"
#import "DataManager.h"
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauCanal.h"
#import "../Stream/TailscaleBridge.h"
#include <ifaddrs.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <net/if.h>

static volatile BOOL BureauRelayUp = NO;

// Is this IPv4 address on the network of the iPhone's Wi-Fi (or Ethernet) right now?
static BOOL BureauOnPhoneLAN(NSString *ip) {
    struct in_addr target;
    if (inet_pton(AF_INET, ip.UTF8String, &target) != 1) {
        return NO;
    }
    BOOL same = NO;
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) {
        return NO;
    }
    for (struct ifaddrs *i = list; i != NULL; i = i->ifa_next) {
        if (i->ifa_addr == NULL || i->ifa_netmask == NULL || i->ifa_addr->sa_family != AF_INET ||
            strncmp(i->ifa_name, "en", 2) != 0 || !(i->ifa_flags & IFF_UP)) {
            continue;
        }
        uint32_t mine = ((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr;
        uint32_t mask = ((struct sockaddr_in *)i->ifa_netmask)->sin_addr.s_addr;
        if (mask != 0 && (mine & mask) == (target.s_addr & mask)) {
            same = YES;
            break;
        }
    }
    freeifaddrs(list);
    return same;
}

@implementation DiscoveryWorker {
    TemporaryHost* _host;
    NSString* _uniqueId;
    NSTimeInterval _nativeRouteSearchAt;
    NSUInteger _nativeRoutePeerOffset;
}

static const float POLL_RATE = 2.0f; // Poll every 2 seconds

- (id) initWithHost:(TemporaryHost*)host uniqueId:(NSString*)uniqueId {
    self = [super init];
    _host = host;
    _uniqueId = uniqueId;
    return self;
}

- (TemporaryHost*) getHost {
    return _host;
}

+ (void)bureauSetRelayUp:(BOOL)up {
    BureauRelayUp = up;
}

+ (BOOL)bureauIsOnPhoneNetwork:(NSString *)ip {
    return ip.length > 0 && BureauOnPhoneLAN(ip);
}

- (void)main {
    while (!self.cancelled) {
        [self discoverHost];
        if (!self.cancelled) {
            [NSThread sleepForTimeInterval:POLL_RATE];
        }
    }
}

// This metadata never replaces a trust root. A certificate change invalidates it.
+ (void)bureauLearnNativeRouteForHost:(TemporaryHost *)host state:(NSDictionary *)state {
#if !TARGET_OS_TV
    unsigned short port = BureauNativePort(state[@"diffusion"]);
    if (!host.uuid.length || !host.serverCert.length || host.pairState != PairStatePaired || port <= 12) return;
    NSDictionary *access = state[@"acces"];
    if (![access isKindOfClass:NSDictionary.class] || ![access[@"adresse"] isKindOfClass:NSString.class]) return;
    NSString *ip = access[@"adresse"];
    NSString *key = [@"AccioNativeRoute." stringByAppendingString:host.uuid];
    if (!ip.length) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
        return;
    }
    struct in_addr parsed;
    if (inet_pton(AF_INET, ip.UTF8String, &parsed) != 1 ||
        (ntohl(parsed.s_addr) & 0xffc00000) != 0x64400000) return;
    NSDictionary *route = @{@"cert":host.serverCert, @"ip":ip, @"base":@(port-9)};
    if (![route isEqual:[NSUserDefaults.standardUserDefaults dictionaryForKey:key]]) {
        [NSUserDefaults.standardUserDefaults setObject:route forKey:key];
    }
#endif
}

+ (NSDictionary *)bureauNativeRouteForHost:(TemporaryHost *)host {
    NSDictionary *route = host.uuid.length ? [NSUserDefaults.standardUserDefaults
        dictionaryForKey:[@"AccioNativeRoute." stringByAppendingString:host.uuid]] : nil;
    NSNumber *base = route[@"base"];
    if (![base isKindOfClass:NSNumber.class] || base.doubleValue != base.unsignedShortValue ||
        base.unsignedShortValue < 4 || base.unsignedShortValue > 65526 ||
        ![route[@"ip"] isKindOfClass:NSString.class]) return nil;
    return host.pairState == PairStatePaired && host.serverCert.length &&
        [route[@"cert"] isEqual:host.serverCert] ? route : nil;
}

+ (NSString *)bureauNativeTailnetAddressForHost:(TemporaryHost *)host {
    return [host usesNativeTransport] ? [self bureauNativeRouteForHost:host][@"ip"] : nil;
}

// The addresses of a PC, in the order to try them (also used for closing a session and for the
// diagnostic, so they reach the PC the same way)
+ (NSArray<NSString *> *)bureauAddressesForHost:(TemporaryHost *)host {
    if (host == nil) {
        return @[];
    }
    NSMutableArray *array = [[NSMutableArray alloc] initWithCapacity:3];
    BOOL native = [host usesNativeTransport];
    NSDictionary *nativeRoute = native ? [self bureauNativeRouteForHost:host] : nil;
    unsigned short nativeBase = host.nativePort > 12 ? host.nativePort - 9 :
        (nativeRoute ? [nativeRoute[@"base"] unsignedShortValue] :
            [Utils addressPortStringToPort:host.localAddress ?: host.address]);
    NSString *nativeRelay = nil;
    BOOL relayUp = BureauRelayUp;
#if !TARGET_OS_TV
    if (nativeRoute && [nativeRoute[@"ip"] isKindOfClass:NSString.class]) {
        int base = MBTailscaleNativeRoute(host.uuid.UTF8String, [nativeRoute[@"ip"] UTF8String], nativeBase);
        if (base > 0) nativeRelay = [Utils addressAndPortToAddressPortString:@"127.0.0.1" port:base];
        relayUp = MBTailscaleNativeReady(host.uuid.UTF8String) == 1;
    } else if (host.uuid.length) {
        MBTailscaleNativeForget(host.uuid.UTF8String);
    }
#endif

    if (host.localAddress != nil) {
        [array addObject:host.localAddress];
    }
    if (host.address != nil) {
        [array addObject:host.address];
    }
    if (host.externalAddress != nil) {
        [array addObject:host.externalAddress];
    }
    if (host.ipv6Address != nil) {
        [array addObject:host.ipv6Address];
    }
    // Older builds attached the historical relay to every paired PC, even when
    // its native profile used a different port. Never route that PC to another profile.
    if (native) {
        NSIndexSet *wrongRelays = [array indexesOfObjectsPassingTest:^BOOL(NSString *a, NSUInteger i, BOOL *stop) {
            (void)i; (void)stop;
            return [a hasPrefix:@"127.0.0.1:"];
        }];
        [array removeObjectsAtIndexes:wrongRelays];
        if (nativeRelay) [array addObject:nativeRelay];
    }
    
    // Preserve the first occurrence of each address.
    array = [[NSOrderedSet orderedSetWithArray:array].array mutableCopy];
    
    // Moonlight Bureau: the PC's addresses on its home network (learned by the PC list), only when
    // the iPhone is on that network. Reached through Tailscale, the PC gives its Tailscale address
    // as its local one, so without them a paused or cut Tailscale left it "Hors ligne" at home.
    NSMutableArray *home = [NSMutableArray array];
    NSArray *known = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"MoonlightBureauLanIPs"][host.uuid] : nil;
    if ([known isKindOfClass:[NSArray class]]) {
        unsigned short port = native ? nativeBase : 0;
        for (NSString *a in @[host.address ?: @"", host.localAddress ?: @""]) {
            if (port != 0) break;
            if ([a containsString:@":"]) {
                port = [Utils addressPortStringToPort:a];
                break;
            }
        }
        for (NSString *ip in known) {
            if (![ip isKindOfClass:[NSString class]] || !BureauOnPhoneLAN(ip)) {
                continue;
            }
            NSString *address = [Utils addressAndPortToAddressPortString:ip port:(port != 0 ? port : 47989)];
            if (![home containsObject:address]) {
                [home addObject:address];
            }
        }
    }
    // The in-app Tailscale relay (127.0.0.1) first while it reaches the PC: it works everywhere, and
    // trying a home address first on 4G/5G cost a 5 s timeout per address at each launch. When it
    // does not (Tailscale paused, off or starting), the home-network address goes first.
    NSMutableArray *relay = [NSMutableArray array];
    NSMutableArray *rest = [NSMutableArray array];
    for (NSString *a in array) {
        if ([home containsObject:a]) {
            continue;
        }
        [([a hasPrefix:@"127.0.0.1:"] ? relay : rest) addObject:a];
    }
    NSMutableArray *ordered = [NSMutableArray array];
    if (relayUp) {
        [ordered addObjectsFromArray:relay];
        [ordered addObjectsFromArray:home];
    } else {
        [ordered addObjectsFromArray:home];
        [ordered addObjectsFromArray:relay];
    }
    [ordered addObjectsFromArray:rest];
    return ordered;
}

+ (NSArray<NSString *> *)bureauControlAddressesForHost:(TemporaryHost *)host {
    NSMutableArray *ordered = [[self bureauAddressesForHost:host] mutableCopy];
    if (!host.uuid.length) return ordered;
    // Prefer the route that has already authenticated this PC, while it is live
    // and still belongs to the current network's candidates. Keep the discovery
    // definition stable so this preference never restarts its own live channel.
    NSString *active = [[BureauCanal shared] activeAddress:host.uuid];
    if (active.length && [ordered containsObject:active]) {
        [ordered removeObject:active];
        [ordered insertObject:active atIndex:0];
    }
    return ordered;
}

- (NSArray*) getHostAddressList {
    return [DiscoveryWorker bureauAddressesForHost:_host];
}

- (void) discoverHost {
    if ([self discoverNativeHost]) return;
    BOOL receivedResponse = NO;
    NSArray *addresses = [self getHostAddressList];
    
    Log(LOG_D, @"%@ has %d unique addresses", _host.name, [addresses count]);
    
    // Give the PC 2 tries to respond before declaring it offline if we've seen it before.
    // If this is an unknown PC, update the status after 1 attempt to get the UI refreshed quickly.
    for (int i = 0; i < (_host.state == StateUnknown ? 1 : 2); i++) {
        for (NSString *address in addresses) {
            if (self.cancelled) {
                // Get out without updating the status because
                // it might not have finished checking the various
                // addresses
                return;
            }
            
            NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
            ServerInfoResponse* serverInfoResp = [self requestInfoAtAddress:address cert:_host.serverCert];
            // A native announcement may arrive while the historical HTTP request is pending.
            if ([self discoverNativeHost]) return;
            receivedResponse = [self checkResponse:serverInfoResp];
            if (BureauDiagEnabled()) {
                double ms = ([NSProcessInfo processInfo].systemUptime - started) * 1000;
                BureauDiagStat(receivedResponse ? @"disc_ok_ms" : @"disc_fail_ms", ms);
                // Not in the first 15 s: Tailscale is still starting then (expected wait)
                if (receivedResponse && ms > 3000 && BureauDiagUptime() > 15) {
                    BureauDiagAnomaly(@"disc_slow", [NSString stringWithFormat:@"Recherche du PC lente : %.0f ms pour une réponse.", ms]);
                }
            }
            if (receivedResponse) {
                _host.activeAddress = address;
                [serverInfoResp populateHost:_host];
                
                // Update the database using the response
                DataManager *dataManager = [[DataManager alloc] init];
                [dataManager updateHost:_host];
                break;
            }
        }
        
        if (receivedResponse) {
            Log(LOG_D, @"Received serverinfo response on try %d", i);
            break;
        }
    }

    if ([self discoverNativeHost]) return;
    _host.state = receivedResponse ? StateOnline : StateOffline;
    _host.bureauCheckedAt = [NSProcessInfo processInfo].systemUptime;
    if (receivedResponse) {
        Log(LOG_D, @"Received response from: %@\n{\n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", _host.name, _host.address, _host.localAddress, _host.externalAddress, _host.ipv6Address, _host.uuid, _host.mac, _host.pairState, _host.state, _host.activeAddress);
    }
}

// Runs on the discovery worker, never on the UI thread. A cold installation or
// a PC joining Tailscale after the phone left home must not require another LAN visit.
- (void)discoverNativeRoute {
#if !TARGET_OS_TV
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.cancelled || (_nativeRouteSearchAt && now - _nativeRouteSearchAt < 10) ||
        _host.pairState != PairStatePaired || ![_host usesNativeTransport]) return;
    NSDictionary *known = [DiscoveryWorker bureauNativeRouteForHost:_host];
    if (known && MBTailscaleNativeReady(_host.uuid.UTF8String) == 1) return;
    unsigned short base = _host.nativePort > 12 ? _host.nativePort - 9 :
        (known ? [known[@"base"] unsignedShortValue] :
            [Utils addressPortStringToPort:_host.localAddress ?: _host.address]);
    if (base < 4 || base > 65526) return;
    char *json = MBTailscaleNativeCandidates();
    if (!json) return;
    NSData *data = [NSData dataWithBytes:json length:strlen(json)];
    free(json);
    NSArray *peers = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![peers isKindOfClass:NSArray.class] || !peers.count) return;
    _nativeRouteSearchAt = now;
    NSString *key = [_host.uuid copy];
    NSData *certificate = [_host.serverCert copy];
    for (NSUInteger i = 0; i < MIN(peers.count, 4u) && !self.cancelled; ++i) {
        NSString *ip = peers[_nativeRoutePeerOffset++ % peers.count];
        if (![ip isKindOfClass:NSString.class]) continue;
        int trial = MBTailscaleNativeProbeRoute(key.UTF8String, ip.UTF8String, base);
        if (trial <= 3) continue;
        BOOL authenticated = BureauCompanionReachable(@"127.0.0.1", trial - 3, certificate);
        BOOL current = !self.cancelled && [_host usesNativeTransport] &&
            _host.pairState == PairStatePaired && [_host.serverCert isEqual:certificate] &&
            ![[BureauCanal shared] activeAddress:key].length;
        BOOL adopted = MBTailscaleNativeFinishProbe(key.UTF8String, trial, authenticated && current) == 1;
        if (!adopted) continue;
        [NSUserDefaults.standardUserDefaults setObject:@{@"cert":certificate, @"ip":ip, @"base":@(base)}
            forKey:[@"AccioNativeRoute." stringByAppendingString:key]];
        BureauDiagEvent(@"native_route_found", @{});
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:@"AccioNativeRouteChanged" object:nil];
        });
        break;
    }
#endif
}

// A native PC has no GameStream serverinfo. Reachability follows the pinned Accio channel.
- (BOOL)discoverNativeHost {
    if (![_host usesNativeTransport]) return NO;
    NSString *address = [[BureauCanal shared] activeAddress:_host.uuid];
    if (!address.length) [self discoverNativeRoute];
    BOOL ready = address.length && _host.nativePort && _host.nativeServerPin.length == 32;
    _host.state = ready ? StateOnline : StateOffline;
    if (ready) _host.activeAddress = address;
    _host.bureauCheckedAt = [NSProcessInfo processInfo].systemUptime;
    return YES;
}

- (ServerInfoResponse*) requestInfoAtAddress:(NSString*)address cert:(NSData*)cert {
    HttpManager* hMan = [[HttpManager alloc] initWithAddress:address httpsPort:0 serverCert:cert];
    ServerInfoResponse* response = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:response
                                                       withUrlRequest:[hMan newServerInfoRequest:true]
                                       fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
    return response;
}

- (BOOL) checkResponse:(ServerInfoResponse*)response {
    if ([response isStatusOk]) {
        // If the response is from a different host then do not update this host
        if ((_host.uuid == nil || [[response getStringTag:TAG_UNIQUE_ID] isEqualToString:_host.uuid])) {
            return YES;
        } else {
            Log(LOG_I, @"Received response from incorrect host: %@ expected: %@", [response getStringTag:TAG_UNIQUE_ID], _host.uuid);
        }
    }
    return NO;
}

@end
