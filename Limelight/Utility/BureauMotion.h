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
#import "BureauMessageCard.h"

#pragma mark Motion

// Four durations for the interface (0.6.0-alpha, "Charte des animations et des erreurs.md"); the
// fire keeps its own rhythms. What leaves is never slower than what came.
// The finger lands: the reaction is immediate
static const NSTimeInterval BureauMotionPress = 0.08;
// A state that changes (text, icon, small control); a small element that leaves
static const NSTimeInterval BureauMotionQuick = 0.2;
// Something that appears over the rest: bubble, message, working box, veil, cover
static const NSTimeInterval BureauMotionMedium = 0.3;
// A panel or a screen that comes or goes, a long move
static const NSTimeInterval BureauMotionStandard = 0.45;
// The pause between the end of one motion and the start of the next
static const NSTimeInterval BureauMotionBreath = 0.1;
// A failure told by the fire (red, sputters, ember: 0.62 s): what follows waits for it
static const NSTimeInterval BureauMotionAfterFireOut = 0.75;
// A working box, once seen, stays this long at least: it never flashes
static const NSTimeInterval BureauMotionBusyMinimum = 0.6;

// Runs `block` on the main queue after `delay` seconds
static inline void BureauAfter(NSTimeInterval delay, void (^block)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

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

// Plain fade, for what changes from one state to another
static inline void BureauFade(NSTimeInterval duration, void (^animations)(void), void (^completion)(BOOL finished)) {
    [UIView animateWithDuration:duration
                          delay:0
                        options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:completion];
}

// What appears: it slows down as it arrives
static inline void BureauFadeIn(NSTimeInterval duration, void (^animations)(void), void (^completion)(BOOL finished)) {
    [UIView animateWithDuration:duration
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:completion];
}

// What leaves: it speeds up as it goes
static inline void BureauFadeOut(NSTimeInterval duration, void (^animations)(void), void (^completion)(BOOL finished)) {
    [UIView animateWithDuration:duration
                          delay:0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:completion];
}

#pragma mark Haptics

typedef NS_ENUM(NSInteger, BureauHapticKind) {
    BureauHapticNone = -1,  // a message that needs none (an answer to a question, an information)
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
        case BureauHapticNone:
            break;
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

// Shown on top of what is on screen, but never over a window that waits for an answer (an iOS
// alert or menu), over another message, or during a transition: it waits for them to close
// (checked every 0.5 s, 20 min at most). One message at a time, none lost or stacked.
static inline void BureauShowMessageWhenFree(UIViewController *from, UIViewController *message, BureauHapticKind haptic, NSUInteger tries) {
    UIViewController *host = from;
    if (host == nil || host.view.window == nil || message.presentingViewController != nil) {
        return;
    }
    while (host.presentedViewController != nil && !host.presentedViewController.isBeingDismissed) {
        host = host.presentedViewController;
    }
    BOOL busy = [host isKindOfClass:[UIAlertController class]] || [host isKindOfClass:[BureauMessageCard class]]
        || host.isBeingPresented || host.presentedViewController != nil;
    if (busy && tries < 2400) {
        __weak UIViewController *weakFrom = from;
        BureauAfter(0.5, ^{
            BureauShowMessageWhenFree(weakFrom, message, haptic, tries + 1);
        });
        return;
    }
    BureauHaptic(haptic);
    [host presentViewController:message animated:YES completion:nil];
}

// A message (alert or card) once what announces it is over: after `after` seconds and a breath
// (at once when 0), when the screen is free; its haptic plays as it appears. Dropped if `from`
// has left the screen meanwhile. Given an alert, a message or a window that is closing, it hangs
// on what shows it.
static inline void BureauPresentMessage(UIViewController *from, UIViewController *message, NSTimeInterval after, BureauHapticKind haptic) {
    UIViewController *anchor = from;
    while (([anchor isKindOfClass:[UIAlertController class]] || [anchor isKindOfClass:[BureauMessageCard class]] || anchor.isBeingDismissed)
           && anchor.presentingViewController != nil) {
        anchor = anchor.presentingViewController;
    }
    if (after <= 0) {
        BureauShowMessageWhenFree(anchor, message, haptic, 0);
        return;
    }
    __weak UIViewController *weakAnchor = anchor;
    BureauAfter(after + BureauMotionBreath, ^{
        BureauShowMessageWhenFree(weakAnchor, message, haptic, 0);
    });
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
