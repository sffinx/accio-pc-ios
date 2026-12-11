// Accio PC — calcul des routes vers un PC.

#include "../Compatibility/InstallationIdentity.h"
#import "AccioRoutes.h"
#import "AccioHost.h"
#import "AccioOutils.h"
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

@implementation AccioRoutes

+ (void)bureauSetRelayUp:(BOOL)up {
    BureauRelayUp = up;
}

+ (BOOL)bureauIsOnPhoneNetwork:(NSString *)ip {
    return ip.length > 0 && BureauOnPhoneLAN(ip);
}

// This metadata never replaces a trust root. A certificate change invalidates it.
+ (void)bureauLearnNativeRouteForHost:(AccioHost *)host state:(NSDictionary *)state {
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
}

+ (NSDictionary *)bureauNativeRouteForHost:(AccioHost *)host {
    NSDictionary *route = host.uuid.length ? [NSUserDefaults.standardUserDefaults
        dictionaryForKey:[@"AccioNativeRoute." stringByAppendingString:host.uuid]] : nil;
    NSNumber *base = route[@"base"];
    if (![base isKindOfClass:NSNumber.class] || base.doubleValue != base.unsignedShortValue ||
        base.unsignedShortValue < 4 || base.unsignedShortValue > 65526 ||
        ![route[@"ip"] isKindOfClass:NSString.class]) return nil;
    return host.pairState == PairStatePaired && host.serverCert.length &&
        [route[@"cert"] isEqual:host.serverCert] ? route : nil;
}

+ (NSString *)bureauNativeTailnetAddressForHost:(AccioHost *)host {
    return [host usesNativeTransport] ? [self bureauNativeRouteForHost:host][@"ip"] : nil;
}

// The addresses of a PC, in the order to try them (also used for closing a session and for the
// diagnostic, so they reach the PC the same way)
+ (NSArray<NSString *> *)bureauAddressesForHost:(AccioHost *)host {
    if (host == nil) {
        return @[];
    }
    NSMutableArray *array = [NSMutableArray array];
    BOOL native = [host usesNativeTransport];
    NSDictionary *nativeRoute = native ? [self bureauNativeRouteForHost:host] : nil;
    unsigned short nativeBase = host.nativePort > 12 ? host.nativePort - 9 :
        (nativeRoute ? [nativeRoute[@"base"] unsignedShortValue] :
            [AccioAdresse port:host.localAddress ?: host.address]);
    NSString *nativeRelay = nil;
    BOOL relayUp = BureauRelayUp;
    if (nativeRoute && [nativeRoute[@"ip"] isKindOfClass:NSString.class]) {
        int base = MBTailscaleNativeRoute(host.uuid.UTF8String, [nativeRoute[@"ip"] UTF8String], nativeBase);
        if (base > 0) nativeRelay = [AccioAdresse avecHote:@"127.0.0.1" port:base];
        relayUp = MBTailscaleNativeReady(host.uuid.UTF8String) == 1;
    } else if (host.uuid.length) {
        MBTailscaleNativeForget(host.uuid.UTF8String);
    }

    NSString *saved[] = {host.localAddress, host.address, host.externalAddress, host.ipv6Address};
    for (size_t k = 0; k < sizeof(saved) / sizeof(saved[0]); k++) {
        if (saved[k] != nil) [array addObject:saved[k]];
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

    // Accio PC: the PC's addresses on its home network (learned by the PC list), only when
    // the iPhone is on that network. Reached through Tailscale, the PC gives its Tailscale address
    // as its local one, so without them a paused or cut Tailscale left it "Hors ligne" at home.
    NSMutableArray *home = [NSMutableArray array];
    NSArray *known = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:AccioKeyLanIPs][host.uuid] : nil;
    if ([known isKindOfClass:[NSArray class]]) {
        unsigned short port = native ? nativeBase : 0;
        for (NSString *a in @[host.address ?: @"", host.localAddress ?: @""]) {
            if (port != 0) break;
            if ([a containsString:@":"]) {
                port = [AccioAdresse port:a];
                break;
            }
        }
        for (NSString *ip in known) {
            if (![ip isKindOfClass:[NSString class]] || !BureauOnPhoneLAN(ip)) {
                continue;
            }
            NSString *address = [AccioAdresse avecHote:ip port:(port != 0 ? port : 47989)];
            if (![home containsObject:address]) {
                [home addObject:address];
            }
        }
    }
    // Une adresse du PC sur ce sous-réseau est seulement une candidate. Le canal
    // exige toujours le certificat associé avant de la déclarer active. Ailleurs,
    // le pont passe devant les adresses mémorisées et évite les délais sur mobile.
    if (native && host.localAddress.length && ![home containsObject:host.localAddress] &&
        [AccioAdresse port:host.localAddress] == nativeBase &&
        BureauOnPhoneLAN([AccioAdresse hote:host.localAddress])) {
        [home addObject:host.localAddress];
    }
    NSMutableArray *relay = [NSMutableArray array];
    NSMutableArray *rest = [NSMutableArray array];
    for (NSString *a in array) {
        if ([home containsObject:a]) {
            continue;
        }
        [([a hasPrefix:@"127.0.0.1:"] ? relay : rest) addObject:a];
    }
    NSMutableArray *ordered = [NSMutableArray array];
    if (relayUp && !native) {
        [ordered addObjectsFromArray:relay];
        [ordered addObjectsFromArray:home];
    } else {
        [ordered addObjectsFromArray:home];
        [ordered addObjectsFromArray:relay];
    }
    [ordered addObjectsFromArray:rest];
    return ordered;
}

+ (NSArray<NSString *> *)bureauControlAddressesForHost:(AccioHost *)host {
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

@end
