// Accio PC — un PC est en ligne quand son canal de compagnon authentifié est actif ;
// sinon la sonde cherche une route par Tailscale.

#import "AccioSonde.h"
#import "AccioHost.h"
#import "AccioOutils.h"
#import "AccioRoutes.h"
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauCanal.h"
#import "../Stream/TailscaleBridge.h"

static const NSTimeInterval AccioIntervalleSonde = 2.0;

@implementation AccioSonde {
    NSTimeInterval _nativeRouteSearchAt;
    NSUInteger _nativeRoutePeerOffset;
}

- (instancetype)initWithHost:(AccioHost *)host {
    if ((self = [super init])) {
        _host = host;
    }
    return self;
}

- (void)main {
    for (;;) {
        if (self.cancelled) return;
        [self sonder];
        if (self.cancelled) return;
        [NSThread sleepForTimeInterval:AccioIntervalleSonde];
    }
}

- (void)sonder {
    if ([self discoverNativeHost]) return;
    _host.state = StateOffline;
    _host.bureauCheckedAt = [NSProcessInfo processInfo].systemUptime;
}

- (void)discoverNativeRoute {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.cancelled || (_nativeRouteSearchAt && now - _nativeRouteSearchAt < 10) ||
        _host.pairState != PairStatePaired || ![_host usesNativeTransport]) return;
    NSDictionary *known = [AccioRoutes bureauNativeRouteForHost:_host];
    if (known && MBTailscaleNativeReady(_host.uuid.UTF8String) == 1) return;
    unsigned short base = _host.nativePort > 12 ? _host.nativePort - 9 :
        (known ? [known[@"base"] unsignedShortValue] :
            [AccioAdresse port:_host.localAddress ?: _host.address]);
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

@end
