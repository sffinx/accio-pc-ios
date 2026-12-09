//
//  AppManager.h
//  Accio PC
//
//  Created by Diego Waxemberg on 10/25/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "AccioApp.h"
#import "AccioHost.h"

@protocol AppAssetCallback <NSObject>

- (void) receivedAssetForApp:(AccioApp*)app;

@end

@interface AppAssetManager : NSObject

- (id) initWithCallback:(id<AppAssetCallback>)callback;
- (void) retrieveAssetsFromHost:(AccioHost*)host;
- (void) stopRetrieving;
+ (NSString*) boxArtPathForApp:(AccioApp*)app;

@end
