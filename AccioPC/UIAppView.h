//
//  UIAppView.h
//  Accio PC
//
//  Created by Diego Waxemberg on 10/22/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "AccioApp.h"

@protocol AppCallback <NSObject>

- (void) appClicked:(AccioApp*)app view:(UIView*)view;
- (void) appLongClicked:(AccioApp*)app view:(UIView*)view;

@end

@interface UIAppView : UIButton <UIContextMenuInteractionDelegate>

- (id) initWithApp:(AccioApp*)app cache:(NSCache*)cache andCallback:(id<AppCallback>)callback;
- (void) updateAppImage;

@end
