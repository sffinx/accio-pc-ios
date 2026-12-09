//
//  StreamFrameViewController.h
//  Accio PC
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "AccioConnexion.h"
#import "AccioParametresSession.h"
#import "AccioVueFlux.h"
#import "AccioManettes.h"

#import <UIKit/UIKit.h>

@interface StreamFrameViewController : UIViewController <AccioSessionDelegue, AccioManettesDelegue, AccioVueFluxDelegue, UIScrollViewDelegate>
@property (nonatomic) AccioParametresSession* streamConfig;

-(void)updatePreferredDisplayMode:(BOOL)streamActive;

// Accio PC diagnostic: figures of the session on display (nil when none)
+ (NSDictionary *)bureauCurrentLiveFigures;

@end
