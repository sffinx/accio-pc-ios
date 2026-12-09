//
//  StreamView.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ControllerSupport.h"
#import "OnScreenControls.h"
#import "Moonlight-Swift.h"
#import "StreamConfiguration.h"

@protocol UserInteractionDelegate <NSObject>

- (void) userInteractionBegan;
- (void) userInteractionEnded;

@end

@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate, UIPointerInteractionDelegate>

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig;
- (void) showOnScreenControls;
- (OnScreenControlsLevel) getCurrentOscState;
// Moonlight Bureau: used by the trackpad cursor to send absolute positions
- (CGSize) getVideoAreaSize;
@property (nonatomic, readonly) CGSize bureauVideoSize;
- (void)bureauSetVideoSize:(CGSize)size;
- (void) bureauSyncCursor;

- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse;

@end
