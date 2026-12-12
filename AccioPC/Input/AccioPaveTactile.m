#include "../Compatibility/InstallationIdentity.h"
#import "../Stream/StreamInput.h"
#import "AccioPaveTactile.h"
#import "AccioVueFlux.h"
#import "../Utility/BureauDiag.h"
#include "StreamTypes.h"

// Accio PC: the trackpad cursor is tracked here and sent as an absolute position,
// so the zoomed view can follow it and its speed doesn't depend on the host resolution.
// As in Chrome Remote Desktop's trackpad mode (remoting/client/input/trackpad_input_strategy.cc:
// the finger translation goes through the inverse view transform), the cursor moves exactly as
// far as the finger on screen, divided by the zoom, without any acceleration: same finger
// movement, same cursor movement, so it can be aimed. Zoomed in, it gets more precise.
// (Up to 0.8.3 a speed-dependent gain of 1 to 2.5 made the same movement land at different
// places.)
//
// The cursor starts once the finger has moved CURSOR_SLOP points from where it landed, like the
// iOS pan gesture Chrome Remote Desktop relies on: a tap or a resting finger does not nudge it.
// The first finger of a two-finger gesture lands a few hundredths of a second before the second
// one, so the movement is also held for CURSOR_HOLD after the touch, then sent at once (dropped
// if a second finger comes). Up to 0.8.3 it was held 120 ms and caught up 35 % per event: the
// start of every movement lagged behind the finger.
static const CGFloat CURSOR_SLOP = 6.0;            // points on screen
static const CFTimeInterval CURSOR_HOLD = 0.04;    // seconds after the touch
// One event moving more than this is not a finger (touch swapped by iOS): ignored
static const CGFloat CURSOR_MAX_EVENT_POINTS = 120.0;

BOOL BureauTrackpadSingleFingerLock = NO;

// Fling (inertia) after lifting the finger, constants and formula of Chrome Remote Desktop
// (Chromium remoting/client/gesture_interpreter.cc and ui/fling_tracker.cc):
// displacement x(t) = T * v0 * (1 - e^(-t/T)), stops when the speed falls under 0.01 px/ms,
// no fling if the total displacement would be under 20 px.
static const CGFloat FLING_TIME_CONSTANT_MS = 180.0;
static const CGFloat FLING_MIN_SPEED = 0.01;        // points per ms
static const CGFloat FLING_MIN_DISPLACEMENT = 20.0; // points
static const CFTimeInterval FLING_MAX_IDLE = 0.05;  // finger must still be moving when lifted

// Un doigt tenu immobile commence un glisser (bouton gauche tenu).
static const NSTimeInterval AccioDelaiGlisser = 0.650;

static CGPoint AccioMilieu(NSSet<UITouch *> *doigts, UIView *vue) {
    CGPoint somme = CGPointZero;
    for (UITouch *doigt in doigts) {
        CGPoint point = [doigt locationInView:vue];
        somme.x += point.x;
        somme.y += point.y;
    }
    return CGPointMake(somme.x / doigts.count, somme.y / doigts.count);
}

// Au-delà de 5 points, le doigt a vraiment bougé.
static BOOL AccioDeplacementNet(CGPoint a, CGPoint b) {
    return hypot(a.x - b.x, a.y - b.y) >= 5;
}

@implementation AccioPaveTactile {
    CGPoint cursorLocation;
    BOOL cursorKnown;
    CGRect cursorArea;                 // video area the cursor position refers to
    CGPoint screenTouch, screenOriginal; // finger in window coordinates (do not move with the zoomed image)
    CFTimeInterval lastMoveTime;
    CGPoint velocity;                  // points per second, smoothed
    CADisplayLink* flingLink;
    // Accio PC: a two-finger gesture (wheel, zoom, right click) is under way; the finger
    // left on screen while the other lifts must not move the cursor (the view would follow it)
    BOOL multiTouchSequence;
    // A touch that only stops a moving cursor or wheel (fling) must not click
    BOOL touchStoppedFling;
    // Movement held until the finger passes CURSOR_SLOP and CURSOR_HOLD (see above), dropped if
    // a second finger comes (otherwise the cursor, and the zoomed view following it, jumped at
    // each scroll)
    CFTimeInterval firstTouchTime;
    CGPoint heldMove;
    BOOL cursorStarted;                // this touch moves the cursor (slop and hold passed)
    CFTimeInterval flingStart;
    CGFloat flingSpeed, flingDuration, flingDirX, flingDirY;
    CGPoint flingPrevious;
    // Like Chrome Remote Desktop (one-finger pan recognizer, its own touch): once the cursor
    // moves with one finger, that finger alone drives it until it lifts. Another finger
    // landing elsewhere is ignored (no wheel, zoom or click): before, the cursor and the view
    // jumped.
    UITouch *trackedTouch;
    BOOL singleLocked;
    CGPoint touchLocation;
    CGPoint originalLocation;
    BOOL touchMoved;
    BOOL isDragging;
    NSTimer *dragTimer;
    NSUInteger peakTouchCount;      // doigts posés au plus fort du geste
    __weak AccioVueFlux *view;
}

- (instancetype)initAvecVue:(AccioVueFlux *)vue {
    if ((self = [super init])) {
        view = vue;
    }
    return self;
}

- (void)bureauSyncCursor {
    [self moveCursorByX:0 y:0];
}

- (void)bureauPlacerCurseur:(CGPoint)point {
    CGSize videoSize = [view tailleImage];
    cursorArea = CGRectMake(view.bounds.size.width / 2 - videoSize.width / 2,
                            view.bounds.size.height / 2 - videoSize.height / 2,
                            videoSize.width, videoSize.height);
    cursorLocation = point;
    cursorKnown = YES;
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyCursorMoved
                                                        object:nil
                                                      userInfo:@{@"point": [NSValue valueWithCGPoint:cursorLocation]}];
}

- (void)stopFling {
    [flingLink invalidate];
    flingLink = nil;
}

- (void)startFlingWithVelocity:(CGPoint)v {
    [self stopFling];
    CGFloat speed = hypot(v.x, v.y) / 1000.0; // points per ms
    if (speed < FLING_MIN_SPEED) {
        return;
    }
    CGFloat duration = -FLING_TIME_CONSTANT_MS * log(FLING_MIN_SPEED / speed);
    CGFloat finalDisplacement = FLING_TIME_CONSTANT_MS * speed * -expm1(-duration / FLING_TIME_CONSTANT_MS);
    if (finalDisplacement < FLING_MIN_DISPLACEMENT) {
        return;
    }
    flingSpeed = speed;
    flingDuration = duration;
    flingDirX = v.x / 1000.0 / speed;
    flingDirY = v.y / 1000.0 / speed;
    flingPrevious = CGPointZero;
    flingStart = CACurrentMediaTime();
    flingLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(flingTick:)];
    [flingLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)flingTick:(CADisplayLink*)link {
    CGFloat elapsed = (CACurrentMediaTime() - flingStart) * 1000.0;
    if (elapsed > flingDuration) {
        [self stopFling];
        return;
    }
    CGFloat displacement = FLING_TIME_CONSTANT_MS * flingSpeed * -expm1(-elapsed / FLING_TIME_CONSTANT_MS);
    CGPoint position = CGPointMake(displacement * flingDirX, displacement * flingDirY);
    [self moveCursorByX:position.x - flingPrevious.x y:position.y - flingPrevious.y];
    flingPrevious = position;
}

- (void)moveCursorByX:(CGFloat)dx y:(CGFloat)dy {
    CGSize videoSize = [view tailleImage];
    if (videoSize.width < 1 || videoSize.height < 1) {
        return;
    }
    CGPoint origin = CGPointMake(view.bounds.size.width / 2 - videoSize.width / 2,
                                 view.bounds.size.height / 2 - videoSize.height / 2);

    // Rotation (portrait/landscape) changes the video area: keep the same relative position
    CGRect area = CGRectMake(origin.x, origin.y, videoSize.width, videoSize.height);
    if (cursorKnown && !CGRectEqualToRect(area, cursorArea) && cursorArea.size.width > 0 && cursorArea.size.height > 0) {
        CGFloat rx = (cursorLocation.x - cursorArea.origin.x) / cursorArea.size.width;
        CGFloat ry = (cursorLocation.y - cursorArea.origin.y) / cursorArea.size.height;
        cursorLocation = CGPointMake(area.origin.x + rx * area.size.width, area.origin.y + ry * area.size.height);
    }
    cursorArea = area;

    // The host cursor position is unknown at the start: begin in the middle of the screen.
    if (!cursorKnown) {
        cursorLocation = CGPointMake(origin.x + videoSize.width / 2, origin.y + videoSize.height / 2);
        cursorKnown = YES;
    }

    // Exactly the finger's movement (already divided by the zoom), kept on the desktop
    // (Chrome Remote Desktop: ConstrainPointToDesktop)
    cursorLocation.x = MIN(MAX(cursorLocation.x + dx, origin.x), origin.x + videoSize.width - 0.5);
    cursorLocation.y = MIN(MAX(cursorLocation.y + dy, origin.y), origin.y + videoSize.height - 0.5);

    // Send in physical pixels rather than points so the host gets full precision
    CGFloat scale = view.window.screen.scale > 0 ? view.window.screen.scale : 1;
    AccioSendMousePositionEvent((short)((cursorLocation.x - origin.x) * scale),
                             (short)((cursorLocation.y - origin.y) * scale),
                             (short)(videoSize.width * scale),
                             (short)(videoSize.height * scale));
    [view curseurLocal:cursorLocation];

    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyCursorMoved
                                                        object:nil
                                                      userInfo:@{@"point": [NSValue valueWithCGPoint:cursorLocation]}];
}

- (void)bureauMoveWithTouch:(UITouch *)touch {
        CGPoint currentLocation = [touch locationInView:view];
        // Finger movement measured in window coordinates, then divided by the zoom (as
        // Chrome Remote Desktop: inverse view transform). Measuring it in the stream view's
        // own coordinates made a feedback loop: re-centering the zoomed image moved the view
        // under a still finger, which moved the cursor again, which moved the image...
        CGPoint screenLocation = [touch locationInView:nil];
        if (screenTouch.x != screenLocation.x ||
            screenTouch.y != screenLocation.y)
        {
            CGFloat zoom = MAX(view.transform.a, 1.0);
            CGFloat dx = (screenLocation.x - screenTouch.x) / zoom, dy = (screenLocation.y - screenTouch.y) / zoom;
            screenTouch = screenLocation;
            CFTimeInterval now = CACurrentMediaTime();
            CFTimeInterval dt = MAX(now - lastMoveTime, 1.0 / 240.0);
            if (hypot(dx, dy) > CURSOR_MAX_EVENT_POINTS) {
                BureauDiagAnomaly(@"touch_spike", [NSString stringWithFormat:@"Saut de doigt ignoré (%.0f pt en un événement).", hypot(dx, dy)]);
                lastMoveTime = now;
                return;
            }
            // Smoothed velocity (points per second) for the fling
            velocity = CGPointMake(0.6 * dx / dt + 0.4 * velocity.x, 0.6 * dy / dt + 0.4 * velocity.y);
            lastMoveTime = now;
            touchLocation = currentLocation;
            if (hypot(screenTouch.x - screenOriginal.x, screenTouch.y - screenOriginal.y) >= CURSOR_SLOP) {
                touchMoved = true;
            }
            if (!cursorStarted) {
                heldMove = CGPointMake(heldMove.x + dx, heldMove.y + dy);
                if (!touchMoved || now - firstTouchTime < CURSOR_HOLD) {
                    return;
                }
                // Started: all the finger did so far at once, then 1:1
                cursorStarted = YES;
                dx = heldMove.x;
                dy = heldMove.y;
                heldMove = CGPointZero;
            }
            [self moveCursorByX:dx y:dy];
            // Inclut la réception du toucher et la mise à jour locale de la vue.
            // Le retour réseau et la présentation physique sont mesurés séparément.
            double age = NSProcessInfo.processInfo.systemUptime - touch.timestamp;
            if (age >= 0) BureauDiagStat(@"touch_to_pan_ms", age * 1000);
        }
}

- (void)oublierMinuteurGlisser {
    [dragTimer invalidate];
    dragTimer = nil;
}

- (void)onDragStart:(NSTimer *)minuteur {
    if (touchMoved || isDragging) return;
    isDragging = true;
        AccioSendMouseButtonEvent(ACCIO_BOUTON_ENFONCE, ACCIO_SOURIS_GAUCHE);
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyDragStarted object:nil];
}

- (void)finirGlisser {
    isDragging = false;
    AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, ACCIO_SOURIS_GAUCHE);
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyDragEnded object:nil];
}

// Toucher sans mouvement : un doigt = clic gauche, deux doigts = clic droit, chacun tenu 100 ms.
- (void)cliquerApresToucher {
    dispatch_queue_t file = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0);
    if (peakTouchCount == 2) {
        dispatch_async(file, ^{
            AccioTrace(AccioDebug, @"Clic droit");
            AccioSendMouseButtonEvent(ACCIO_BOUTON_ENFONCE, ACCIO_SOURIS_DROIT);
            usleep(100 * 1000);
            AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, ACCIO_SOURIS_DROIT);
        });
    } else if (peakTouchCount == 1) {
        dispatch_async(file, ^{
            // Un glisser commencé entre-temps : seulement relâcher.
            if (!self->isDragging) {
                AccioTrace(AccioDebug, @"Clic gauche");
                AccioSendMouseButtonEvent(ACCIO_BOUTON_ENFONCE, ACCIO_SOURIS_GAUCHE);
                usleep(100 * 1000);
            }
            self->isDragging = false;
            AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, ACCIO_SOURIS_GAUCHE);
        });
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (singleLocked && [[event allTouches] count] > [touches count]) {
        BureauDiagEvent(@"touch_2nd", nil);
        return;
    }
    if ([[event allTouches] count] == [touches count]) {
        singleLocked = NO;
        BureauTrackpadSingleFingerLock = NO;
        trackedTouch = [touches count] == 1 ? [touches anyObject] : nil;
    }
    // Like iOS lists: a tap on something still moving stops it, without clicking
    if ([[event allTouches] count] == [touches count]) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyTouchBegan object:nil userInfo:info];
        touchStoppedFling = flingLink != nil || [info[@"stopped"] boolValue];
    }
    [self stopFling];
    velocity = CGPointZero;
    lastMoveTime = CACurrentMediaTime();
    if ([[event allTouches] count] == [touches count]) {
        multiTouchSequence = NO; // first finger(s) of a new gesture
    }
    if ([[event allTouches] count] >= 2) {
        multiTouchSequence = YES;
    }
    if ([[event allTouches] count] == [touches count]) {
        firstTouchTime = CACurrentMediaTime();
        heldMove = CGPointZero;
        cursorStarted = NO;
    }
    NSSet<UITouch *> *doigts = [event allTouches];
    touchMoved = false;
    peakTouchCount = doigts.count;
    if (doigts.count == 1) {
        UITouch *doigt = doigts.anyObject;
        originalLocation = touchLocation = [doigt locationInView:view];
        screenOriginal = screenTouch = [doigt locationInView:nil];
        if (!isDragging) {
            dragTimer = [NSTimer scheduledTimerWithTimeInterval:AccioDelaiGlisser target:self
                                                       selector:@selector(onDragStart:) userInfo:nil repeats:NO];
        }
    } else if (doigts.count == 2) {
        [self oublierMinuteurGlisser];
        originalLocation = touchLocation = AccioMilieu(doigts, view);
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (singleLocked) {
        if (trackedTouch != nil && [touches containsObject:trackedTouch]) {
            [self bureauMoveWithTouch:trackedTouch];
        }
        return;
    }
    if (multiTouchSequence && [[event allTouches] count] == 1) {
        return;
    }
    if ([[event allTouches] count] == 1) {
        [self bureauMoveWithTouch:[[event allTouches] anyObject]];
        if (touchMoved && !multiTouchSequence) {
            singleLocked = YES;
            BureauTrackpadSingleFingerLock = YES;
            trackedTouch = [[event allTouches] anyObject];
        }
        return;
    }
    NSSet<UITouch *> *doigts = [event allTouches];
    if (doigts.count != 2) return;
        // Accio PC (iOS): the wheel is sent by AccioEcranSession (bureauWheel:),
        // measured on screen so it does not depend on the zoom.
    if (AccioDeplacementNet([doigts.allObjects.firstObject locationInView:view], originalLocation)) {
        touchMoved = true;
    }
    touchLocation = AccioMilieu(doigts, view);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    BOOL lastFingers = [[event allTouches] count] == [touches count];
    if (singleLocked && !lastFingers) {
        // Another finger lifted: nothing. The tracked finger lifted first: the other one,
        // still down, does nothing until all fingers are up.
        if (trackedTouch != nil && [touches containsObject:trackedTouch]) {
            trackedTouch = nil;
            [dragTimer invalidate];
            dragTimer = nil;
            if (isDragging) {
                isDragging = false;
                AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, ACCIO_SOURIS_GAUCHE);
                [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyDragEnded object:nil];
            }
        }
        return;
    }
    if (singleLocked && lastFingers) {
        singleLocked = NO;
        BureauTrackpadSingleFingerLock = NO;
        if (trackedTouch == nil || ![touches containsObject:trackedTouch]) {
            // The tracked finger was already up: no fling, no click
            trackedTouch = nil;
            heldMove = CGPointZero;
            touchMoved = true;
            peakTouchCount = 0;
        }
        trackedTouch = nil;
    }
    [self oublierMinuteurGlisser];
    // Very quick one-finger flick (lifted before CURSOR_HOLD): send what was held back. A tap
    // (finger within CURSOR_SLOP) does not move the cursor: the click lands where it is.
    if (!multiTouchSequence && touchMoved && !cursorStarted && (heldMove.x != 0 || heldMove.y != 0)) {
        [self moveCursorByX:heldMove.x y:heldMove.y];
    }
    heldMove = CGPointZero;
    if (!isDragging && touchMoved && peakTouchCount == 1 && [[event allTouches] count] == [touches count] &&
        CACurrentMediaTime() - lastMoveTime < FLING_MAX_IDLE) {
        [self startFlingWithVelocity:velocity];
    }
    if (touchStoppedFling && !isDragging) {
        if ([[event allTouches] count] == [touches count]) {
            touchStoppedFling = NO;
        }
        touchMoved = true; // no click for this touch
    }
    if (isDragging) {
        [self finirGlisser];
    } else if (!touchMoved) {
        [self cliquerApresToucher];
    }

    // Deux doigts à un : le doigt restant devient la référence, sans saut au mouvement
    // suivant ni clic gauche après un clic droit.
    NSMutableSet<UITouch *> *restants = [[event allTouches] mutableCopy];
    [restants minusSet:touches];
    if (restants.count == 1) {
        UITouch *reste = restants.anyObject;
        touchLocation = [reste locationInView:view];
        screenTouch = [reste locationInView:nil];
        touchMoved = true;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if ([[event allTouches] count] == [touches count]) {
        singleLocked = NO;
        BureauTrackpadSingleFingerLock = NO;
        trackedTouch = nil;
    }
    [self oublierMinuteurGlisser];
    if (isDragging) [self finirGlisser];
    peakTouchCount = 0;
}

@end
