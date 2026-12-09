//
//  DiscoveryManager.h
//  Accio PC
//
//  Created by Diego Waxemberg on 1/1/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "MDNSManager.h"
#import "AccioHost.h"

@protocol DiscoveryCallback <NSObject>

- (void) updateAllHosts:(NSArray*)hosts;

@end

@interface DiscoveryManager : NSObject <MDNSCallback>

- (id) initWithHosts:(NSArray*)hosts andCallback:(id<DiscoveryCallback>) callback;
- (void) startDiscovery;
- (void) stopDiscovery;
- (void) stopDiscoveryBlocking;
- (void) resetDiscoveryState;
- (NSArray<NSArray *> *)bureauNativeCodeCandidates;
- (BOOL) addHostToDiscovery:(AccioHost*)host;
- (void) removeHostFromDiscovery:(AccioHost*)host;
- (void) pauseDiscoveryForHost:(AccioHost *)host;
- (void) resumeDiscoveryForHost:(AccioHost *)host;
- (void) discoverHost:(NSString*)hostAddress withCallback:(void (^)(AccioHost*, NSString*))callback;

@end
