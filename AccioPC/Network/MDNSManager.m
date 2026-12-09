//
//  MDNSManager.m
//  Accio PC
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "MDNSManager.h"
#import "AccioHost.h"
#import "BureauNativeDiscovery.h"

#include <arpa/inet.h>


@implementation MDNSManager {
    NSNetServiceBrowser* nativeBrowser;
    NSMutableDictionary<NSString *, NSArray<NSArray *> *> *nativeCandidates;
    NSMutableArray* services;
    BOOL scanActive;
    BOOL timerPending;
}

static NSString* NATIVE_SERVICE_TYPE = @"_punktfunk._udp";

- (id) initWithCallback:(id<MDNSCallback>)callback {
    self = [super init];
    
    self.callback = callback;
    
    scanActive = FALSE;
    
    nativeBrowser = [[NSNetServiceBrowser alloc] init];
    nativeBrowser.delegate = self;
    nativeCandidates = [NSMutableDictionary dictionary];
    
    services = [[NSMutableArray alloc] init];
    
    return self;
}

- (void) searchForHosts {
    if (scanActive) {
        return;
    }
    
    AccioTrace(AccioInfo, @"Starting mDNS discovery");
    scanActive = TRUE;

    if (!timerPending) {
        timerPending = TRUE;

        // Just invoke the timer callback to save a little code
        [self startSearchTimerCallback:nil];
    }
}

- (void) stopSearching {
    if (!scanActive) {
        return;
    }
    
    AccioTrace(AccioInfo, @"Stopping mDNS discovery");
    scanActive = FALSE;
    [nativeBrowser stop];
}

- (void) forgetHosts {
    [services removeAllObjects];
    @synchronized (nativeCandidates) { [nativeCandidates removeAllObjects]; }
}

- (NSArray<NSArray *> *)bureauNativeCodeCandidates {
    NSMutableArray *result = [NSMutableArray array];
    @synchronized (nativeCandidates) {
        for (NSArray *addresses in nativeCandidates.allValues) [result addObjectsFromArray:addresses];
    }
    return result;
}

+ (NSString*)sockAddrToString:(NSData*)addrData {
    char addrStr[INET6_ADDRSTRLEN];
    struct sockaddr* addr = (struct sockaddr*)[addrData bytes];
    if (addr->sa_family == AF_INET) {
        inet_ntop(addr->sa_family, &((struct sockaddr_in*)addr)->sin_addr, addrStr, sizeof(addrStr));
        unsigned short port = ntohs(((struct sockaddr_in*)addr)->sin_port);
        return [NSString stringWithFormat: @"%s:%u", addrStr, port];
    }
    else {
        struct sockaddr_in6* sin6 = (struct sockaddr_in6*)addr;
        inet_ntop(addr->sa_family, &sin6->sin6_addr, addrStr, sizeof(addrStr));
        unsigned short port = ntohs(((struct sockaddr_in6*)addr)->sin6_port);
        if (sin6->sin6_scope_id != 0) {
            // Link-local addresses with scope IDs are special
            return [NSString stringWithFormat: @"[%s%%%u]:%u", addrStr, sin6->sin6_scope_id, port];
        }
        else {
            return [NSString stringWithFormat: @"[%s]:%u", addrStr, port];
        }
    }
}

+ (BOOL)isAddress:(uint8_t*)address inSubnet:(uint8_t*)subnet netmask:(int)bits {
    for (int i = 0; i < bits; i++) {
        uint8_t mask = 1 << (i % 8);
        if ((address[i / 8] & mask) != (subnet[i / 8] & mask)) {
            return NO;
        }
    }
    return YES;
}

+ (BOOL)isLocalIpv6Address:(NSData*)addrData {
    struct sockaddr_in6* sin6 = (struct sockaddr_in6*)[addrData bytes];
    if (sin6->sin6_family != AF_INET6) {
        return NO;
    }
    
    uint8_t* addrBytes = sin6->sin6_addr.s6_addr;
    uint8_t prefix[2];
    
    // fe80::/10
    prefix[0] = 0xfe;
    prefix[1] = 0x80;
    if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:10]) {
        // Link-local
        return YES;
    }
    
    // fec0::/10
    prefix[0] = 0xfe;
    prefix[1] = 0xc0;
    if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:10]) {
        // Site local
        return YES;
    }
    
    // fc00::/7
    prefix[0] = 0xfc;
    prefix[1] = 0x00;
    if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:7]) {
        // ULA
        return YES;
    }
    
    return NO;
}

+ (NSString*)getBestIpv6Address:(NSArray<NSData*>*)addresses {
    for (NSData* addrData in addresses) {
        struct sockaddr_in6* sin6 = (struct sockaddr_in6*)[addrData bytes];
        if (sin6->sin6_family != AF_INET6) {
            continue;
        }
        
        if ([MDNSManager isLocalIpv6Address:addrData]) {
            // Skip non-global addresses
            continue;
        }
        
        uint8_t* addrBytes = sin6->sin6_addr.s6_addr;
        uint8_t prefix[2];
        
        // 2002::/16
        prefix[0] = 0x20;
        prefix[1] = 0x02;
        if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:16]) {
            AccioTrace(AccioInfo, @"Ignoring 6to4 address: %@", [MDNSManager sockAddrToString:addrData]);
            continue;
        }
        
        // 2001::/32
        prefix[0] = 0x20;
        prefix[1] = 0x01;
        if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:32]) {
            AccioTrace(AccioInfo, @"Ignoring Teredo address: %@", [MDNSManager sockAddrToString:addrData]);
            continue;
        }
        
        return [MDNSManager sockAddrToString:addrData];
    }
    
    return nil;
}

- (void)netServiceDidResolveAddress:(NSNetService *)service {
    if ([service.type isEqualToString:NATIVE_SERVICE_TYPE] ||
        [service.type isEqualToString:[NATIVE_SERVICE_TYPE stringByAppendingString:@"."]]) {
        NSData *record = service.TXTRecordData;
        NSDictionary *txt = record.length ? [NSNetService dictionaryFromTXTRecordData:record] : @{};
        NSArray *candidates = BureauNativeCodeCandidates(service.addresses, service.port, txt[@"proto"]);
        NSString *key = [service.domain stringByAppendingString:service.name];
        @synchronized (nativeCandidates) { nativeCandidates[key] = candidates; }
        return;
    }
}

- (void)netService:(NSNetService *)sender didNotResolve:(NSDictionary *)errorDict {
    AccioTrace(AccioAlerte, @"Did not resolve address for: %@\n%@", sender, [errorDict description]);
    
    // Schedule a retry in 2 seconds
    [NSTimer scheduledTimerWithTimeInterval:2.0
                                     target:self
                                   selector:@selector(retryResolveTimerCallback:)
                                   userInfo:sender
                                    repeats:NO];
}

- (void)netServiceBrowser:(NSNetServiceBrowser *)aNetServiceBrowser didFindService:(NSNetService *)aNetService moreComing:(BOOL)moreComing {
    AccioTrace(AccioDebug, @"Found service: %@", aNetService);
    
    if (![services containsObject:aNetService]) {
        AccioTrace(AccioInfo, @"Found new host: %@", aNetService.name);
        [aNetService setDelegate:self];
        [aNetService resolveWithTimeout:5];
        [services addObject:aNetService];
    } else if (aNetServiceBrowser == nativeBrowser) {
        [aNetService setDelegate:self];
        [aNetService resolveWithTimeout:5];
    }
}

- (void)netServiceBrowser:(NSNetServiceBrowser *)aNetServiceBrowser didRemoveService:(NSNetService *)aNetService moreComing:(BOOL)moreComing {
    AccioTrace(AccioInfo, @"Removing service: %@", aNetService);
    [services removeObject:aNetService];
    if (aNetServiceBrowser == nativeBrowser) {
        NSString *key = [aNetService.domain stringByAppendingString:aNetService.name];
        @synchronized (nativeCandidates) { [nativeCandidates removeObjectForKey:key]; }
    }
}

- (void)netServiceBrowser:(NSNetServiceBrowser *)aNetServiceBrowser didNotSearch:(NSDictionary *)errorDict {
    AccioTrace(AccioAlerte, @"Did not perform search: \n%@", [errorDict description]);
    
    // We'll schedule a retry in startSearchTimerCallback
}

- (void)startSearchTimerCallback:(NSTimer *)timer {
    // Check if we've been stopped since this was queued
    if (!scanActive) {
        timerPending = FALSE;
        return;
    }
    
    AccioTrace(AccioDebug, @"Restarting mDNS search");
    [nativeBrowser stop];
    [nativeBrowser searchForServicesOfType:NATIVE_SERVICE_TYPE inDomain:@""];
    
    // Search again in 5 seconds. We need to do this because
    // we want more aggressive querying than Bonjour will normally
    // do for when we're at the hosts screen. This also covers scenarios
    // where discovery didn't work, like if WiFi was disabled.
    [NSTimer scheduledTimerWithTimeInterval:5.0
                                     target:self
                                   selector:@selector(startSearchTimerCallback:)
                                   userInfo:nil
                                    repeats:NO];
}

- (void)retryResolveTimerCallback:(NSTimer *)timer {
    // Check if we've been stopped since this was queued
    if (!scanActive) {
        return;
    }
    
    NSNetService* service = timer.userInfo;
    AccioTrace(AccioInfo, @"Retrying mDNS resolution for %@", service);
    
    if (service.hostName == nil) {
        [service setDelegate:self];
        [service resolveWithTimeout:5];
    }
}

@end
