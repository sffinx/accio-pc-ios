//
//  BureauMotion.h
//  Accio PC
//
//  One motion and haptic language for the whole app, in the spirit of the hearth: a session
//  opens from the fire of its PC and goes back into it, states fade into one another, nothing
//  bounces for show. Few haptics, each with one meaning, never on top of the ones iOS already
//  gives (switches, menus, swipe actions, pickers). Header only (not in the Xcode project):
//  import it by relative path.
//

#import <UIKit/UIKit.h>

#pragma mark Motion

// A state that changes (text, icon, small control)
static const NSTimeInterval BureauMotionQuick = 0.2;
// A panel or a screen that comes or goes
static const NSTimeInterval BureauMotionStandard = 0.45;

// Spring without visible bounce, for anything that moves or grows
static inline void BureauSpring(NSTimeInterval duration, void (^animations)(void), void (^completion)(BOOL finished)) {
    [UIView animateWithDuration:duration
                          delay:0
         usingSpringWithDamping:0.9
          initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:completion];
}

// Plain fade, for what only appears or disappears
static inline void BureauFade(NSTimeInterval duration, void (^animations)(void), void (^completion)(BOOL finished)) {
    [UIView animateWithDuration:duration
                          delay:0
                        options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:completion];
}

#pragma mark Haptics

typedef NS_ENUM(NSInteger, BureauHapticKind) {
    BureauHapticKey,        // a key or shortcut sent to the PC: barely there, like the iOS keyboard
    BureauHapticTap,        // a touch that starts something: opening a PC, a drag that lifts
    BureauHapticLand,       // something arrives: the PC picture after the connection
    BureauHapticSelection,  // a choice or a position changes: toggle, button side, zoom back to 100 %
    BureauHapticSuccess,    // something waited for is done: copy, PC disconnected, PC paired
    BureauHapticWarning,    // nothing done, a decision is needed: PC off, network changed, empty paste
    BureauHapticError,      // something failed: connection, PC unreachable
};

// UIFeedbackGenerator follows the system setting (Sounds & Haptics > System Haptics)
static inline void BureauHaptic(BureauHapticKind kind) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BureauHaptic(kind);
        });
        return;
    }
    static UIImpactFeedbackGenerator *light;
    static UIImpactFeedbackGenerator *soft;
    static UISelectionFeedbackGenerator *selection;
    static UINotificationFeedbackGenerator *notification;
    switch (kind) {
        case BureauHapticKey:
        case BureauHapticTap:
            if (light == nil) {
                light = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            }
            [light impactOccurredWithIntensity:(kind == BureauHapticKey ? 0.5 : 1.0)];
            [light prepare]; // keys often come one after another
            break;
        case BureauHapticLand:
            if (soft == nil) {
                soft = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft];
            }
            [soft impactOccurred];
            break;
        case BureauHapticSelection:
            if (selection == nil) {
                selection = [[UISelectionFeedbackGenerator alloc] init];
            }
            [selection selectionChanged];
            break;
        case BureauHapticSuccess:
        case BureauHapticWarning:
        case BureauHapticError:
            if (notification == nil) {
                notification = [[UINotificationFeedbackGenerator alloc] init];
            }
            [notification notificationOccurred:(kind == BureauHapticSuccess ? UINotificationFeedbackTypeSuccess
                                                : kind == BureauHapticWarning ? UINotificationFeedbackTypeWarning
                                                : UINotificationFeedbackTypeError)];
            break;
    }
}

#pragma mark Session transition

// The stream screen tells the PC list where its hearth is, hides its controls while the session
// opens from the PC's row, and says whether its fire flies back when the session ends
// (BureauHearthAnimator in MainFrameViewController.m)
@protocol BureauHearthTransitionTarget <NSObject>
- (CGRect)bureauHearthFrameInView:(UIView *)view;   // CGRectNull once the PC picture is there
- (CGRect)bureauHearthPlaceInView:(UIView *)view;   // where it sits, also once the picture is there
- (void)bureauSetControlsHidden:(BOOL)hidden;       // text, round button and tip; faded back in
- (void)bureauHearthLand;                           // the hearth flying from the row lands in it
- (BOOL)bureauFireIsOut;                            // the connection failed: no fire flies back
@end
