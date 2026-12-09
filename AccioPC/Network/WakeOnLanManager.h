//
//  WakeOnLanManager.h
//  Accio PC
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "AccioHost.h"

@interface WakeOnLanManager : NSObject

+ (void) wakeHost:(AccioHost*)host;

@end
