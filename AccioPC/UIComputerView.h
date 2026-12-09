//
//  UIComputerView.h
//  Accio PC
//
//  Created by Diego Waxemberg on 10/22/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "AccioHost.h"

@protocol HostCallback <NSObject>

- (void) hostClicked:(AccioHost*)host view:(UIView*)view;
- (void) hostLongClicked:(AccioHost*)host view:(UIView*)view;
- (void) addHostClicked;

@end

@interface UIComputerView : UIButton <UIContextMenuInteractionDelegate>

- (id) initWithComputer:(AccioHost*)host andCallback:(id<HostCallback>)callback;
- (id) initForAddWithCallback:(id<HostCallback>)callback;

@end
