//
//  MDNSManager.h
//  Accio PC
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "AccioHost.h"

@protocol MDNSCallback <NSObject>

- (void) updateHost:(AccioHost*)host;

@end

@interface MDNSManager : NSObject <NSNetServiceBrowserDelegate, NSNetServiceDelegate>

@property id<MDNSCallback> callback;

- (id) initWithCallback:(id<MDNSCallback>) callback;
- (void) searchForHosts;
- (void) stopSearching;
- (void) forgetHosts;
- (NSArray<NSArray *> *)bureauNativeCodeCandidates;

@end



