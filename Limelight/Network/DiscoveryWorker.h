//
//  DiscoveryWorker.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "TemporaryHost.h"

@interface DiscoveryWorker : NSOperation

- (id) initWithHost:(TemporaryHost*)host uniqueId:(NSString*)uniqueId;
- (void) discoverHost;
- (TemporaryHost*) getHost;

// Moonlight Bureau: whether the in-app Tailscale relay reaches a PC now (set by the PC list).
// When it does not (Tailscale paused, off or starting), a PC's home-network address goes first.
+ (void)bureauSetRelayUp:(BOOL)up;
// The addresses of a PC in the order to try them: the relay while it reaches the PC, its home-network
// addresses when the iPhone is on that network (first when the relay is down), then the others
+ (NSArray<NSString *> *)bureauAddressesForHost:(TemporaryHost *)host;
// One-shot controls and diagnostics prefer the current authenticated route.
+ (NSArray<NSString *> *)bureauControlAddressesForHost:(TemporaryHost *)host;
// Store only routing metadata received on this PC's authenticated companion channel.
+ (void)bureauLearnNativeRouteForHost:(TemporaryHost *)host state:(NSDictionary *)state;
+ (NSString *)bureauNativeTailnetAddressForHost:(TemporaryHost *)host;
// Whether this IPv4 address is on the network of the iPhone's Wi-Fi (or Ethernet) right now
+ (BOOL)bureauIsOnPhoneNetwork:(NSString *)ip;

@end
