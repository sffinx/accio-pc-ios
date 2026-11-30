//
//  LoadingFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 2/24/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "LoadingFrameViewController.h"
#if !TARGET_OS_TV
#import "../Utility/BureauFire.h"
#endif

@implementation LoadingFrameViewController {
    BOOL presented;
};

- (void)viewDidLoad {
    [super viewDidLoad];
    // center the loading spinner
    self.loadingSpinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
#if !TARGET_OS_TV
    // Accio PC: the waiting flame instead of the system wheel
    self.loadingSpinner.hidden = YES;
    BureauFlameSpinnerView *flame = [[BureauFlameSpinnerView alloc] initWithFrame:CGRectMake(0, 0, 30, 36)];
    flame.tag = 4242;
    [self.view addSubview:flame];
#endif
}

// Moonlight Bureau: centered again after a rotation (it stayed where the first layout put it,
// next to the app tiles in landscape)
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.loadingSpinner.center = CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
    [self.view viewWithTag:4242].center = CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
}

#if !TARGET_OS_TV
// Accio PC: a veil of the hearth colour, shown only if the wait lasts (no flash for a quick
// answer) and fading in; it still blocks touches at once
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bureauShowVeil:YES];
    self.view.alpha = 0;
}

- (void)bureauShowVeil:(BOOL)shown {
    self.view.backgroundColor = shown ? [BureauHearth() colorWithAlphaComponent:0.45] : UIColor.clearColor;
    [self.view viewWithTag:4242].alpha = shown ? 1 : 0;
}

// A message shown over the wait (the pairing code, an error) has its own dim and its own waiting
// flame: the veil and its flame step aside, and still block the touches. They come back if the
// wait goes on once it has left (the apps of the PC after pairing). Before 0.11.2-alpha a second
// flame floated in the middle of the screen, above the card.
- (void)presentViewController:(UIViewController *)viewControllerToPresent animated:(BOOL)flag completion:(void (^)(void))completion {
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self bureauShowVeil:NO];
    } completion:nil];
    [super presentViewController:viewControllerToPresent animated:flag completion:completion];
}

- (void)dismissViewControllerAnimated:(BOOL)flag completion:(void (^)(void))completion {
    if (self.presentedViewController == nil) {
        [super dismissViewControllerAnimated:flag completion:completion];
        return;
    }
    [super dismissViewControllerAnimated:flag completion:^{
        if (self->presented && self.presentedViewController == nil) {
            [UIView animateWithDuration:0.25 delay:0.3 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
                [self bureauShowVeil:YES];
            } completion:nil];
        }
        if (completion) {
            completion();
        }
    }];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [UIView animateWithDuration:0.25 delay:0.3 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.view.alpha = 1;
    } completion:nil];
}
#endif

- (UIViewController*) activeViewController {
    UIViewController *topController = [UIApplication sharedApplication].delegate.window.rootViewController;
    
    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }
    
    return topController;
}

- (void)showLoadingFrame:(void (^)(void))completion {
    if (!presented) {
        Log(LOG_I, @"Loading frame presenting start");
        presented = YES;
        [[self activeViewController] presentViewController:self animated:NO completion:^{
            Log(LOG_I, @"Loading frame presenting complete");
            if (completion) {
                completion();
            }
        }];
    }
    else if (completion) {
        Log(LOG_E, @"Loading frame already shown!");
        completion();
    }
}

- (void)dismissLoadingFrame:(void (^)(void))completion {
    if (presented) {
        Log(LOG_I, @"Loading frame hiding start");
        [self dismissViewControllerAnimated:NO completion:^{
            Log(LOG_I, @"Loading frame hiding complete");
            
            // Since presented is set to NO here rather than
            // immediately in dismissLoadingFrame, we may
            // falsely avoid displaying the loading frame if
            // a dismiss is in progress while attempting to show
            // the frame. That's preferable to crashing due to
            // displaying the same VC twice though.
            //
            // This scenario can happen if the app is suspended
            // while the dismiss is in progress then on resume
            // it attempts to display it again before the dismiss
            // completes. It can be reproduced by rapidly pressing
            // Home and switching back to Moonlight while in the app grid.
            // It reproduces more easily if the VC transitions are animated.
            self->presented = NO;
            
            if (completion) {
                completion();
            }
        }];
    }
    else if (completion) {
        completion();
    }
}

- (BOOL)isShown {
    return presented;
}

@end
