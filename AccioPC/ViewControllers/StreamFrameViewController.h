//
//  StreamFrameViewController.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Connection.h"
#import "StreamConfiguration.h"
#import "StreamView.h"

#import <UIKit/UIKit.h>

@interface StreamFrameViewController : UIViewController <ConnectionCallbacks, ControllerSupportDelegate, UserInteractionDelegate, UIScrollViewDelegate>
@property (nonatomic) StreamConfiguration* streamConfig;

-(void)updatePreferredDisplayMode:(BOOL)streamActive;

// Moonlight Bureau diagnostic: figures of the session on display (nil when none)
+ (NSDictionary *)bureauCurrentLiveFigures;

@end
