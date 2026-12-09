//
//  AppAssetRetriever.h
//  Accio PC
//
//  Created by Diego Waxemberg on 1/31/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "AccioHost.h"
#import "AccioApp.h"
#import "AppAssetManager.h"

@interface AppAssetRetriever : NSOperation

@property (nonatomic) AccioHost* host;
@property (nonatomic) AccioApp* app;
@property (nonatomic) id<AppAssetCallback> callback;

@end
