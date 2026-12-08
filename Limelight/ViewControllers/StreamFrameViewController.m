#import "../Stream/StreamInput.h"
//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "Connection.h"
#import "Utils.h"
#import "DiscoveryWorker.h"
#import "RelativeTouchHandler.h"
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauPalette.h"
#import "../Utility/BureauMotion.h"
#import "../Utility/BureauFire.h"
#import "../Utility/BureauMessageCard.h"
#if !TARGET_OS_TV
@import CoreHaptics;
#endif

#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#include <ifaddrs.h>
#include <net/if.h>

static NSString *const BUREAU_MUTED_KEY = @"MoonlightBureauMuted";
static NSString *const BUREAU_DATA_KEY = @"MoonlightBureauDataUsage2";
static NSString *const BUREAU_SHOW_DATA_KEY = @"MoonlightBureauShowData";

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

#if !TARGET_OS_TV
// Moonlight Bureau: in Chrome Remote Desktop (Chromium remoting/ios/client_gestures.mm and
// client/gesture_interpreter.cc) a two-finger scroll only sends the wheel: the view never
// moves during it, and zoom and scroll exclude each other. Here the zoomed image lives in a
// UIScrollView whose own pinch and pan also moved it with the fingers; disabling them was
// not enough (UIKit turns its pinch back on when zooming is possible), the image followed
// the fingers and our re-centering on the cursor pulled it back ("bug danse"). This scroll
// view refuses its built-in gestures for good: only bureauWheel: zooms, only the cursor moves
// the view.
@interface BureauStreamScrollView : UIScrollView
@property (nonatomic) BOOL bureauNoBuiltInGestures;
@end

@implementation BureauStreamScrollView
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (self.bureauNoBuiltInGestures &&
        (gestureRecognizer == self.pinchGestureRecognizer || gestureRecognizer == self.panGestureRecognizer)) {
        return NO;
    }
    return [super gestureRecognizerShouldBegin:gestureRecognizer];
}
@end

// Direct typing, as Chrome Remote Desktop (remoting/ios/client_keyboard.mm): an invisible view
// takes the iOS keyboard and every key goes to the PC at once. No text field, no correction,
// no suggestion bar: the keyboard is as small as iOS makes it. The default keyboard type is
// kept (accents, French layout) instead of their ASCII one.
@interface BureauKeyInput : UIView <UIKeyInput>
@property (nonatomic) UITextAutocorrectionType autocorrectionType;
@property (nonatomic) UITextAutocapitalizationType autocapitalizationType;
@property (nonatomic) UITextSpellCheckingType spellCheckingType;
@property (nonatomic) UITextSmartQuotesType smartQuotesType;
@property (nonatomic) UITextSmartDashesType smartDashesType;
@property (nonatomic) UITextSmartInsertDeleteType smartInsertDeleteType;
@property (nonatomic) UIKeyboardType keyboardType;
@property (nonatomic) UIKeyboardAppearance keyboardAppearance;
@property (nonatomic, strong) UIView *bureauAccessory;
@property (nonatomic, copy) void (^onText)(NSString *text);
@property (nonatomic, copy) void (^onBackspace)(void);
@end

@implementation BureauKeyInput
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _autocorrectionType = UITextAutocorrectionTypeNo;
        _autocapitalizationType = UITextAutocapitalizationTypeNone;
        _spellCheckingType = UITextSpellCheckingTypeNo;
        _smartQuotesType = UITextSmartQuotesTypeNo;
        _smartDashesType = UITextSmartDashesTypeNo;
        _smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
        _keyboardType = UIKeyboardTypeDefault;
        _keyboardAppearance = UIKeyboardAppearanceDark;
    }
    return self;
}
- (BOOL)canBecomeFirstResponder {
    return YES;
}
// Always "has text", so the delete key always reaches the PC
- (BOOL)hasText {
    return YES;
}
- (void)insertText:(NSString *)text {
    if (self.onText != nil) {
        self.onText(text);
    }
}
- (void)deleteBackward {
    if (self.onBackspace != nil) {
        self.onBackspace();
    }
}
- (UIView *)inputAccessoryView {
    return self.bureauAccessory;
}
@end

// The clipboard and diagnostics share the same pinned, mutually authenticated connection code.
// Targets: @[address, @(port)] of the PC clipboard helper, one per way to the PC.

// The same request on every way to the PC at once; the first answer wins, the PC takes the others
// as repeats. A slow way no longer holds the paste back: on 2026-11-30 the relay of "Accès
// partout" took 25 s to open the connection, while the home network answers at once.
static NSData *BureauHelperRace(NSArray<NSArray *> *targets, NSData *pin, NSData *payload, BOOL textReply, double timeout, NSString **via) {
    NSUInteger count = targets.count;
    if (count == 0) {
        return nil;
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSObject *lock = [[NSObject alloc] init];
    __block NSData *winner = nil;
    __block NSString *winnerVia = nil;
    __block NSUInteger finished = 0;
    for (NSArray *target in targets) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSData *reply = BureauHelperExchange(target[0], [target[1] unsignedShortValue], pin, payload, textReply, timeout);
            BOOL wake = NO;
            @synchronized (lock) {
                finished++;
                if (reply != nil && winner == nil) {
                    winner = reply;
                    winnerVia = target[0];
                    wake = YES;
                } else if (finished == count && winner == nil) {
                    wake = YES;
                }
            }
            if (wake) {
                dispatch_semaphore_signal(done);
            }
        });
    }
    // Connection (3 s at most), then the request and its answer
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((timeout * 2 + 3) * NSEC_PER_SEC)));
    @synchronized (lock) {
        if (via != NULL) {
            *via = winnerVia;
        }
        return winner;
    }
}

// The way that answered, alone (repeated requests then take only that one)
static NSArray<NSArray *> *BureauHelperTargetsVia(NSArray<NSArray *> *targets, NSString *via) {
    for (NSArray *target in targets) {
        if (via != nil && [target[0] isEqualToString:via]) {
            return @[target];
        }
    }
    return targets;
}

// For the journal: which way answered (never the text)
static NSString *BureauHelperWayName(NSString *via) {
    if (via == nil) {
        return @"aucun";
    }
    return [via isEqualToString:@"127.0.0.1"] ? @"partout" : @"direct";
}

static BOOL BureauSendToPCClipboard(NSArray<NSArray *> *targets, NSData *pin, NSData *data, NSString **via) {
    NSMutableData *message = [[[NSString stringWithFormat:@"MBCLIP1 %lu\n", (unsigned long)data.length]
                               dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [message appendData:data];
    NSData *reply = BureauHelperRace(targets, pin, message, NO, 5, via);
    return reply != nil && [[[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding] isEqualToString:@"OK"];
}

static long long BureauFetchPCClipboardSequence(NSArray<NSArray *> *targets, NSData *pin, NSString **via) {
    NSData *reply = BureauHelperRace(targets, pin, [@"MBSEQ1\n" dataUsingEncoding:NSUTF8StringEncoding], NO, 5, via);
    NSString *line = reply ? [[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding] : nil;
    long long seq = -1;
    return line && sscanf(line.UTF8String, "MBSEQ %lld", &seq) == 1 ? seq : -1;
}

static NSString *BureauFetchPCClipboard(NSArray<NSArray *> *targets, NSData *pin, NSString **via) {
    NSData *text = BureauHelperRace(targets, pin, [@"MBCOPY1\n" dataUsingEncoding:NSUTF8StringEncoding], YES, 5, via);
    return text ? [[NSString alloc] initWithData:text encoding:NSUTF8StringEncoding] : nil;
}

// "6 caractères", "1 caractère": characters as seen (an emoji is one)
static NSString *BureauCharacters(NSString *text) {
    __block NSUInteger count = 0;
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired
                          usingBlock:^(NSString *s, NSRange r, NSRange e, BOOL *stop) {
        count++;
    }];
    return count == 1 ? @"1 caractère" : [NSString stringWithFormat:@"%lu caractères", (unsigned long)count];
}

#pragma mark - Accio PC: the fire (interfaces in BureauFire.h)

static void BureauLayerFade(CALayer *layer, float from, float to, CFTimeInterval duration, CFTimeInterval delay, NSString *key) {
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(from);
    fade.toValue = @(to);
    fade.duration = duration;
    fade.beginTime = [layer convertTime:CACurrentMediaTime() fromLayer:nil] + delay;
    fade.fillMode = kCAFillModeBackwards;
    [layer addAnimation:fade forKey:key];
}

// Hearth of the connection screen. Same drawing and colours as the app icon.
@implementation BureauHearthView {
    CAGradientLayer *_whirl;    // long wait: slow green vortex (the whirl of the journey)
    CAGradientLayer *_glow;     // light of the fire on the stones
    CAShapeLayer *_arch;
    CAShapeLayer *_ember;
    CALayer *_fire;
    CAShapeLayer *_flame;
    CAShapeLayer *_core;
    CAEmitterLayer *_sparks;    // a few embers rising from the tip
    BOOL _alive;
    BOOL _whirling;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        UIColor *flame = BureauFlame();
        UIColor *arm = [flame colorWithAlphaComponent:0.16];
        UIColor *none = [flame colorWithAlphaComponent:0];
        _whirl = [CAGradientLayer layer];
        _whirl.type = kCAGradientLayerConic;
        _whirl.colors = @[(id)none.CGColor, (id)arm.CGColor, (id)none.CGColor, (id)arm.CGColor,
                          (id)none.CGColor, (id)arm.CGColor, (id)none.CGColor];
        _whirl.startPoint = CGPointMake(0.5, 0.5);
        _whirl.endPoint = CGPointMake(0.5, 0);
        _whirl.opacity = 0;
        CAGradientLayer *fadeOut = [CAGradientLayer layer];
        fadeOut.type = kCAGradientLayerRadial;
        fadeOut.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
        fadeOut.startPoint = CGPointMake(0.5, 0.5);
        fadeOut.endPoint = CGPointMake(1, 1);
        _whirl.mask = fadeOut;
        _glow = [CAGradientLayer layer];
        _glow.type = kCAGradientLayerRadial;
        _glow.startPoint = CGPointMake(0.5, 0.5);
        _glow.endPoint = CGPointMake(1, 1);
        _glow.opacity = 0.8;
        [self bureauSetGlowColor:flame];
        _arch = [CAShapeLayer layer];
        _arch.fillColor = nil;
        _arch.strokeColor = BureauStone().CGColor;
        _arch.lineCap = kCALineCapRound;
        _ember = [CAShapeLayer layer];
        _ember.fillColor = BureauListEmberDark().CGColor;
        _ember.opacity = 0;
        _fire = [CALayer layer];
        _flame = [CAShapeLayer layer];
        _flame.fillColor = flame.CGColor;
        _core = [CAShapeLayer layer];
        _core.fillColor = BureauCore().CGColor;
        [self.layer addSublayer:_whirl];
        [self.layer addSublayer:_glow];
        [self.layer addSublayer:_arch];
        [self.layer addSublayer:_ember];
        [self.layer addSublayer:_fire];
        [_fire addSublayer:_flame];
        [_fire addSublayer:_core];
    }
    return self;
}

- (void)bureauSetGlowColor:(UIColor *)color {
    _glow.colors = @[(id)[color colorWithAlphaComponent:0.24].CGColor, (id)[color colorWithAlphaComponent:0].CGColor];
}

- (CGRect)bureauSquare {
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    return CGRectMake((self.bounds.size.width - side) / 2, (self.bounds.size.height - side) / 2, side, side);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect square = [self bureauSquare];
    CGFloat side = square.size.width;
    if (side < 1) {
        return;
    }
    CGFloat k = side / 1024.0;
    CGAffineTransform scale = CGAffineTransformMakeScale(k, k);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIBezierPath *arch = BureauHearthArchPath();
    [arch applyTransform:scale];
    _arch.frame = square;
    _arch.path = arch.CGPath;
    _arch.lineWidth = 36 * k;
    UIBezierPath *ember = BureauHearthEmberPath();
    [ember applyTransform:scale];
    _ember.frame = square;
    _ember.path = ember.CGPath;
    // The fire grows, flickers and shrinks from its base on the hearth floor
    CGPoint base = BureauHearthFlameBase();
    _fire.bounds = CGRectMake(0, 0, side, side);
    _fire.anchorPoint = CGPointMake(base.x / 1024.0, base.y / 1024.0);
    _fire.position = CGPointMake(square.origin.x + base.x * k, square.origin.y + base.y * k);
    UIBezierPath *flame = BureauHearthFlamePath();
    [flame applyTransform:scale];
    _flame.frame = _fire.bounds;
    _flame.path = flame.CGPath;
    UIBezierPath *core = BureauHearthCorePath();
    [core applyTransform:scale];
    _core.frame = _fire.bounds;
    _core.path = core.CGPath;
    CGPoint flameCenter = CGPointMake(square.origin.x + 512 * k, square.origin.y + (535 + BureauHearthShift) * k);
    _glow.bounds = CGRectMake(0, 0, side * 2.6, side * 2.6);
    _glow.position = flameCenter;
    _whirl.bounds = CGRectMake(0, 0, side * 3.2, side * 3.2);
    _whirl.position = flameCenter;
    _whirl.mask.frame = _whirl.bounds;
    if (_sparks != nil) {
        _sparks.frame = self.bounds;
        _sparks.emitterPosition = CGPointMake(square.origin.x + 512 * k, square.origin.y + (390 + BureauHearthShift) * k);
        _sparks.emitterSize = CGSizeMake(side * 0.16, 1);
    }
    [CATransaction commit];
}

- (void)bureauStartFlicker {
    _alive = YES;
    [self bureauAddLife];
}

// Flicker, light and embers. Added again when the view comes back on screen: Core Animation
// drops the animations of a layer that leaves the window.
- (void)bureauAddLife {
    if (_whirling && !BureauFireLite()) {
        [self bureauTurnWhirl];
    }
    if (!_alive) {
        return;
    }
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        CAKeyframeAnimation *height = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
        height.values = @[@1.0, @1.06, @0.97, @1.04, @0.99, @1.0];
        height.duration = 1.6;
        height.repeatCount = HUGE_VALF;
        height.calculationMode = kCAAnimationCubic;
        height.removedOnCompletion = NO;
        [_fire addAnimation:height forKey:@"hauteur"];
        CAKeyframeAnimation *width = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
        width.values = @[@1.0, @0.97, @1.02, @0.98, @1.01, @1.0];
        width.duration = 1.3;
        width.repeatCount = HUGE_VALF;
        width.calculationMode = kCAAnimationCubic;
        width.removedOnCompletion = NO;
        [_fire addAnimation:width forKey:@"largeur"];
    }
    CABasicAnimation *heart = [CABasicAnimation animationWithKeyPath:@"opacity"];
    heart.fromValue = @1.0;
    heart.toValue = @0.8;
    heart.duration = 0.9;
    heart.autoreverses = YES;
    heart.repeatCount = HUGE_VALF;
    heart.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    heart.removedOnCompletion = NO;
    [_core addAnimation:heart forKey:@"lueur"];
    CAKeyframeAnimation *light = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    light.values = @[@0.7, @1.0, @0.78, @0.95, @0.82, @0.7];
    light.duration = 1.6;
    light.repeatCount = HUGE_VALF;
    light.calculationMode = kCAAnimationCubic;
    light.removedOnCompletion = NO;
    [_glow addAnimation:light forKey:@"reflet"];
    if (!BureauFireLite()) {
        if (_sparks == nil) {
            _sparks = [CAEmitterLayer layer];
            _sparks.emitterShape = kCAEmitterLayerLine;
            _sparks.renderMode = kCAEmitterLayerAdditive;
            CAEmitterCell *ember = BureauSparkCell(BureauFlame(), 3.0, 1.5, 24, 0.22);
            ember.yAcceleration = -8;
            ember.xAcceleration = 3;
            CAEmitterCell *spark = BureauSparkCell(BureauCore(), 1.2, 1.1, 30, 0.16);
            spark.yAcceleration = -10;
            _sparks.emitterCells = @[ember, spark];
            [self.layer addSublayer:_sparks];
            [self setNeedsLayout];
        }
        _sparks.birthRate = 1;
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window != nil) {
        [self bureauAddLife];
    }
}

- (void)bureauStopLife {
    _alive = NO;
    _sparks.birthRate = 0;
    [_fire removeAllAnimations];
    [_core removeAllAnimations];
    [_glow removeAnimationForKey:@"reflet"];
    if (_whirling) {
        [self bureauSetWhirl:NO];
    }
}

// The picture is there: its flame went to the transition, the stones fade and the hearth leaves
- (void)bureauIgnite {
    [self bureauStopLife];
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

- (void)bureauHideFlame {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fire.opacity = 0;
    [CATransaction commit];
}

- (CGPoint)flameBaseInView:(UIView *)view {
    CGRect square = [self bureauSquare];
    CGFloat k = square.size.width / 1024.0;
    CGPoint base = BureauHearthFlameBase();
    return [self convertPoint:CGPointMake(square.origin.x + base.x * k, square.origin.y + base.y * k) toView:view];
}

- (CGFloat)flameScale {
    return [self bureauSquare].size.width / 1024.0;
}

// Opening: this hearth starts with the look of the PC row's hearth it flies from (its colours, the
// size of its fire, its thicker stones) and takes its own on the way, while the dark opens behind
// it. The caller moves it. Without a row, only its fire grows.
- (void)bureauFlyFromRow:(BureauRowHearthView *)row duration:(CFTimeInterval)duration {
    [self layoutIfNeeded];
    CGFloat k = [self bureauSquare].size.width / 1024.0;
    CAMediaTimingFunction *settle = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    CGFloat fire = row != nil ? row.fireSize : 0.62;
    if (row != nil) {
        NSArray *changes = @[@[_arch, @"strokeColor", row.stoneColor],
                             @[_flame, @"fillColor", row.flameColor],
                             @[_core, @"fillColor", row.coreColor]];
        for (NSArray *change in changes) {
            CABasicAnimation *colour = [CABasicAnimation animationWithKeyPath:change[1]];
            colour.fromValue = (id)((UIColor *)change[2]).CGColor;
            colour.duration = duration * 0.35;
            colour.timingFunction = settle;
            [(CALayer *)change[0] addAnimation:colour forKey:@"envol-couleur"];
        }
        CABasicAnimation *stones = [CABasicAnimation animationWithKeyPath:@"lineWidth"];
        stones.fromValue = @(row.stoneWidth * k);
        stones.duration = duration;
        stones.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.4 :0 :0.2 :1];
        [_arch addAnimation:stones forKey:@"envol-pierres"];
    }
    // The fire catches: full well before it lands
    CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    grow.fromValue = @(MAX(fire, 0.05));
    grow.toValue = @1;
    grow.duration = duration * 0.7;
    grow.timingFunction = settle;
    [_fire addAnimation:grow forKey:@"envol-feu"];
    CABasicAnimation *light = [CABasicAnimation animationWithKeyPath:@"opacity"];
    light.fromValue = @0;
    light.duration = duration * 0.5;
    light.timingFunction = settle;
    [_glow addAnimation:light forKey:@"envol-lueur"];
}

// Closing: this hearth flies back into the hearth of the PC's row and takes its look on the way
// (colours, size of its fire, thicker stones; its light goes). The caller moves it.
- (void)bureauFlyToRow:(BureauRowHearthView *)row duration:(CFTimeInterval)duration {
    [self layoutIfNeeded];
    CGFloat k = [self bureauSquare].size.width / 1024.0;
    CFTimeInterval now = [self.layer convertTime:CACurrentMediaTime() fromLayer:nil];
    CAMediaTimingFunction *smooth = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    CAMediaTimingFunction *travel = [CAMediaTimingFunction functionWithControlPoints:0.4 :0 :0.2 :1];
    // From `from` to `to` between two moments of the flight, then held until the swap
    void (^change)(CALayer *, NSString *, id, id, CGFloat, CGFloat, CAMediaTimingFunction *) =
        ^(CALayer *layer, NSString *keyPath, id from, id to, CGFloat start, CGFloat end, CAMediaTimingFunction *timing) {
        CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:keyPath];
        animation.fromValue = from;
        animation.toValue = to;
        animation.beginTime = now + duration * start;
        animation.duration = duration * (end - start);
        animation.timingFunction = timing;
        animation.fillMode = kCAFillModeBoth;
        animation.removedOnCompletion = NO;
        [layer addAnimation:animation forKey:[@"retour-" stringByAppendingString:keyPath]];
    };
    CGFloat fire = row.fireSize;
    change(_arch, @"strokeColor", (id)BureauStone().CGColor, (id)row.stoneColor.CGColor, 0.72, 1, smooth);
    change(_flame, @"fillColor", (id)BureauFlame().CGColor, (id)row.flameColor.CGColor, 0.72, 1, smooth);
    change(_core, @"fillColor", (id)BureauCore().CGColor, (id)row.coreColor.CGColor, 0.72, 1, smooth);
    change(_arch, @"lineWidth", @(36 * k), @(row.stoneWidth * k), 0, 1, travel);
    change(_fire, @"transform.scale", @1, @(MAX(fire, 0.05)), 0.3, 1, smooth);
    change(_glow, @"opacity", @0.8, @0, 0.55, 1, smooth);
    if (row.state == BureauFlameUnpaired) {
        // A grey flame without its light heart
        change(_core, @"opacity", @1, @0, 0.72, 1, smooth);
    }
    if (fire <= 0) {
        // An ember in the row: the fire sinks into it
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _ember.fillColor = row.emberColor.CGColor;
        [CATransaction commit];
        change(_fire, @"opacity", @1, @0, 0.6, 0.9, smooth);
        change(_ember, @"opacity", @0, @1, 0.6, 1, smooth);
    }
}

- (void)bureauSmokeAfter:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BureauHearthView *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.window == nil) {
            return;
        }
        CGRect square = [strongSelf bureauSquare];
        CGFloat k = square.size.width / 1024.0;
        CGPoint top = CGPointMake(CGRectGetMidX(square), square.origin.y + (790 + BureauHearthShift - 88) * k);
        BureauSmokeWisp(strongSelf.layer, top, square.size.width * 0.55, BureauSmoke());
    });
}

// Failure: the fire turns red, sputters twice and sinks into a red ember; a wisp of smoke
- (void)bureauExtinguish {
    [self bureauStopLife];
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.2];
    _flame.fillColor = BureauFailFlame().CGColor;
    _core.fillColor = BureauFailCore().CGColor;
    [self bureauSetGlowColor:BureauFailFlame()];
    [CATransaction commit];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ember.fillColor = BureauFailEmber().CGColor;
    _fire.opacity = 0;
    _ember.opacity = 1;
    _glow.opacity = 0.35;
    [CATransaction commit];
    if (!still) {
        CAKeyframeAnimation *sputter = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        sputter.values = @[@1.0, @0.7, @0.96, @0.52, @0.74, @0.06];
        sputter.keyTimes = @[@0, @0.18, @0.36, @0.55, @0.72, @1];
        sputter.duration = 0.62;
        sputter.beginTime = [_fire convertTime:CACurrentMediaTime() fromLayer:nil] + 0.1;
        sputter.fillMode = kCAFillModeBoth;
        sputter.removedOnCompletion = NO;
        [_fire addAnimation:sputter forKey:@"crachotement"];
    }
    BureauLayerFade(_fire, 1, 0, 0.2, still ? 0.15 : 0.55, @"extinction");
    BureauLayerFade(_ember, 0, 1, 0.3, still ? 0.15 : 0.45, @"braise");
    BureauLayerFade(_glow, 0.9, 0.35, 0.8, 0, @"assombrissement");
    [self bureauSmokeAfter:(still ? 0.2 : 0.6)];
}

// Chosen end: the flame sinks into a cold ember, a wisp of smoke
- (void)bureauCalmDown {
    [self bureauStopLife];
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ember.fillColor = BureauListEmberDark().CGColor;
    _fire.opacity = 0;
    _ember.opacity = 1;
    _glow.opacity = 0.15;
    [CATransaction commit];
    if (!still) {
        CABasicAnimation *sink = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        sink.fromValue = @1.0;
        sink.toValue = @0.06;
        sink.duration = 0.5;
        sink.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        sink.fillMode = kCAFillModeForwards;
        sink.removedOnCompletion = NO;
        [_fire addAnimation:sink forKey:@"apaisement"];
    }
    BureauLayerFade(_fire, 1, 0, 0.22, still ? 0 : 0.3, @"extinction");
    BureauLayerFade(_ember, 0, 1, 0.3, 0.25, @"braise");
    BureauLayerFade(_glow, 0.8, 0.15, 0.6, 0, @"assombrissement");
    [self bureauSmokeAfter:0.45];
}

// The hearth flying from the PC's row lands in this one: a short flare, a few sparks fly up
- (void)bureauLand {
    if (UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    CAKeyframeAnimation *flare = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    flare.values = @[@1.0, @1.3, @0.95, @1.0];
    flare.keyTimes = @[@0, @0.35, @0.7, @1];
    flare.duration = 0.5;
    [_fire addAnimation:flare forKey:@"arrivee"];
    CAKeyframeAnimation *light = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    light.values = @[@0.8, @1.0, @0.8];
    light.duration = 0.5;
    [_glow addAnimation:light forKey:@"arrivee"];
    if (_sparks != nil && _alive) {
        _sparks.birthRate = 7;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BureauHearthView *strongSelf = weakSelf;
            if (strongSelf != nil) {
                strongSelf->_sparks.birthRate = strongSelf->_alive ? 1 : 0;
            }
        });
    }
}

// Touched while waiting: the fire is stoked (no effect on the connection)
- (void)bureauStoke {
    if (!_alive) {
        return;
    }
    [BureauHapticPlayer crackle];
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        CAKeyframeAnimation *flare = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        flare.values = @[@1.0, @1.2, @1.0];
        flare.duration = 0.35;
        [_fire addAnimation:flare forKey:@"attise"];
    }
    if (_sparks != nil) {
        _sparks.birthRate = 9;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BureauHearthView *strongSelf = weakSelf;
            if (strongSelf != nil) {
                strongSelf->_sparks.birthRate = strongSelf->_alive ? 1 : 0;
            }
        });
    }
}

- (void)bureauTurnWhirl {
    CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    turn.fromValue = @0;
    turn.toValue = @(2 * M_PI);
    turn.duration = 7;
    turn.repeatCount = HUGE_VALF;
    turn.removedOnCompletion = NO;
    [_whirl addAnimation:turn forKey:@"tourbillon"];
}

- (void)bureauSetWhirl:(BOOL)on {
    _whirling = on;
    if (on && BureauFireLite()) {
        return;
    }
    float before = _whirl.presentationLayer != nil ? _whirl.presentationLayer.opacity : _whirl.opacity;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _whirl.opacity = on ? 1 : 0;
    [CATransaction commit];
    BureauLayerFade(_whirl, before, on ? 1 : 0, on ? 1.2 : 0.3, 0, @"apparition");
    if (on) {
        [self bureauTurnWhirl];
    }
}

- (void)bureauSetBanked {
    [self bureauStopLife];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fire.opacity = 0;
    _ember.fillColor = BureauListEmberDark().CGColor;
    _ember.opacity = 1;
    _glow.opacity = 0.3;
    [CATransaction commit];
}
@end

// Small hearth of a PC row: the state of the PC, alive (lights up, goes out, breathes)
static CGFloat BureauRowFireScale(BureauFlameState state) {
    switch (state) {
        case BureauFlameSession:
            return 0.88;
        case BureauFlameOnline:
        case BureauFlameUnpaired:
            return 0.62;
        default:
            return 0;
    }
}

@implementation BureauRowHearthView {
    CAShapeLayer *_arch;
    CAShapeLayer *_ember;
    CALayer *_fire;
    CAShapeLayer *_flame;
    CAShapeLayer *_core;
    CAGradientLayer *_halo;          // light around the hearth when it lights up
    BureauFlameState _bureauState;
    BOOL _bureauWaking;
    BOOL _bureauClosing;
    BOOL _bureauDormant;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        _arch = [CAShapeLayer layer];
        _arch.fillColor = nil;
        _arch.lineCap = kCALineCapRound;
        _ember = [CAShapeLayer layer];
        _fire = [CALayer layer];
        _flame = [CAShapeLayer layer];
        _core = [CAShapeLayer layer];
        _halo = [CAGradientLayer layer];
        _halo.type = kCAGradientLayerRadial;
        _halo.startPoint = CGPointMake(0.5, 0.5);
        _halo.endPoint = CGPointMake(1, 1);
        _halo.opacity = 0;
        [self.layer addSublayer:_halo];
        [self.layer addSublayer:_arch];
        [self.layer addSublayer:_ember];
        [self.layer addSublayer:_fire];
        [_fire addSublayer:_flame];
        [_fire addSublayer:_core];
        _bureauState = BureauFlameOffline;
        [self bureauApplyColors];
        [self bureauApplyShapeAnimated:NO from:BureauFlameOffline];
    }
    return self;
}

- (BureauFlameState)state {
    return _bureauState;
}

- (BOOL)bureauDark {
    return self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
}

- (UIColor *)bureauEmberColorFor:(BureauFlameState)state {
    BOOL dark = [self bureauDark];
    if (state == BureauFlameSearching || _bureauWaking) {
        return dark ? BureauListSearchDark() : BureauListSearchLight();
    }
    return dark ? BureauListEmberDark() : BureauListEmberLight();
}

- (UIColor *)bureauFlameColorFor:(BureauFlameState)state {
    BOOL dark = [self bureauDark];
    if (state == BureauFlameUnpaired) {
        return dark ? BureauListEmberDark() : BureauListEmberLight();
    }
    return dark ? BureauListFlameDark() : BureauListFlameLight();
}

- (void)bureauApplyColors {
    BOOL dark = [self bureauDark];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _arch.strokeColor = [self stoneColor].CGColor;
    _ember.fillColor = [self bureauEmberColorFor:_bureauState].CGColor;
    _flame.fillColor = [self bureauFlameColorFor:_bureauState].CGColor;
    _core.fillColor = (dark ? BureauListCoreDark() : BureauListCoreLight()).CGColor;
    _core.opacity = _bureauState == BureauFlameUnpaired ? 0 : 1;
    UIColor *light = dark ? BureauListFlameDark() : BureauListFlameLight();
    _halo.colors = @[(id)[light colorWithAlphaComponent:(dark ? 0.55 : 0.4)].CGColor, (id)[light colorWithAlphaComponent:0].CGColor];
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self bureauApplyColors];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    if (side < 1) {
        return;
    }
    CGFloat k = side / 1024.0;
    CGAffineTransform scale = CGAffineTransformMakeScale(k, k);
    CGRect square = CGRectMake((self.bounds.size.width - side) / 2, (self.bounds.size.height - side) / 2, side, side);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIBezierPath *arch = BureauHearthArchPath();
    [arch applyTransform:scale];
    _arch.frame = square;
    _arch.path = arch.CGPath;
    _arch.lineWidth = [self stoneWidth] * k;
    // Ember and core scale about their own centre (press, breath)
    CGPoint emberCenter = CGPointMake(512 * k, (790 + BureauHearthShift - 54) * k);
    UIBezierPath *ember = BureauHearthEmberPath();
    [ember applyTransform:scale];
    _ember.bounds = CGRectMake(0, 0, side, side);
    _ember.anchorPoint = CGPointMake(emberCenter.x / side, emberCenter.y / side);
    _ember.position = CGPointMake(square.origin.x + emberCenter.x, square.origin.y + emberCenter.y);
    _ember.path = ember.CGPath;
    CGPoint base = BureauHearthFlameBase();
    _fire.bounds = CGRectMake(0, 0, side, side);
    _fire.anchorPoint = CGPointMake(base.x / 1024.0, base.y / 1024.0);
    _fire.position = CGPointMake(square.origin.x + base.x * k, square.origin.y + base.y * k);
    UIBezierPath *flame = BureauHearthFlamePath();
    [flame applyTransform:scale];
    _flame.frame = _fire.bounds;
    _flame.path = flame.CGPath;
    CGPoint coreCenter = CGPointMake(512 * k, (606 + BureauHearthShift) * k);
    UIBezierPath *core = BureauHearthCorePath();
    [core applyTransform:scale];
    _core.bounds = _fire.bounds;
    _core.anchorPoint = CGPointMake(coreCenter.x / side, coreCenter.y / side);
    _core.position = coreCenter;
    _core.path = core.CGPath;
    _halo.bounds = CGRectMake(0, 0, side * 2.2, side * 2.2);
    _halo.position = CGPointMake(square.origin.x + 512 * k, square.origin.y + (613.5 + BureauHearthShift) * k);
    [CATransaction commit];
}

- (void)setState:(BureauFlameState)state animated:(BOOL)animated {
    BureauFlameState old = _bureauState;
    _bureauState = state;
    [self bureauApplyColors];
    [self bureauApplyShapeAnimated:(animated && old != state && self.window != nil) from:old];
}

- (void)bureauApplyShapeAnimated:(BOOL)animated from:(BureauFlameState)old {
    CGFloat from = BureauRowFireScale(old);
    CGFloat to = BureauRowFireScale(_bureauState);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fire.transform = CATransform3DMakeScale(MAX(to, 0.02), MAX(to, 0.02), 1);
    _fire.opacity = to > 0 ? 1 : 0;
    _ember.opacity = to > 0 ? 0 : 1;
    [CATransaction commit];
    BOOL motion = animated && !UIAccessibilityIsReduceMotionEnabled();
    if (animated && from == 0 && to > 0) {
        // Lights up: the flame grows out of the ember
        if (motion) {
            CAKeyframeAnimation *grow = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
            grow.values = @[@0.05, @(to * 1.3), @(to)];
            grow.keyTimes = @[@0, @0.62, @1];
            grow.duration = 0.5;
            grow.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
                                     [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
            [_fire addAnimation:grow forKey:@"allumage"];
        }
        BureauLayerFade(_fire, 0, 1, 0.18, 0, @"fondu");
        BureauLayerFade(_ember, 1, 0, 0.3, 0.05, @"fondu");
        [self bloom];
    } else if (animated && from > 0 && to == 0) {
        // Goes out: the flame sinks into the ember, a wisp of smoke
        if (motion) {
            CABasicAnimation *sink = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
            sink.fromValue = @(from);
            sink.toValue = @0.05;
            sink.duration = 0.35;
            sink.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
            [_fire addAnimation:sink forKey:@"extinction"];
        }
        BureauLayerFade(_fire, 1, 0, 0.35, 0, @"fondu");
        BureauLayerFade(_ember, 0, 1, 0.3, 0.15, @"fondu");
        [self bureauSmokeAfter:0.2 height:0.75];
    } else if (animated && from > 0 && to > 0) {
        // Rises (session opened) or calms down (session closed)
        if (motion && from != to) {
            CAKeyframeAnimation *change = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
            change.values = @[@(from), @(to + (to - from) * 0.15), @(to)];
            change.keyTimes = @[@0, @0.65, @1];
            change.duration = 0.45;
            [_fire addAnimation:change forKey:@"changement"];
        }
        if (to < from) {
            [self bureauSmokeAfter:0.15 height:0.55];
        }
        if (old == BureauFlameUnpaired && _bureauState != BureauFlameUnpaired) {
            // Paired: the grey flame takes the colour of the fire
            CABasicAnimation *colour = [CABasicAnimation animationWithKeyPath:@"fillColor"];
            colour.fromValue = (id)[self bureauFlameColorFor:BureauFlameUnpaired].CGColor;
            colour.toValue = (id)[self bureauFlameColorFor:_bureauState].CGColor;
            colour.duration = 0.5;
            [_flame addAnimation:colour forKey:@"couleur"];
            BureauLayerFade(_core, 0, 1, 0.4, 0.15, @"fondu");
        }
    } else if (animated) {
        // Ember to ember (offline, searching): only its colour changes
        CABasicAnimation *colour = [CABasicAnimation animationWithKeyPath:@"fillColor"];
        colour.fromValue = (id)[self bureauEmberColorFor:old].CGColor;
        colour.toValue = (id)[self bureauEmberColorFor:_bureauState].CGColor;
        colour.duration = 0.35;
        [_ember addAnimation:colour forKey:@"couleur"];
    }
    [self bureauUpdateLoopsAfter:(animated ? 0.5 : 0)];
}

- (void)bureauSmokeAfter:(NSTimeInterval)delay height:(CGFloat)ratio {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BureauRowHearthView *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.window == nil) {
            return;
        }
        CGFloat side = MIN(strongSelf.bounds.size.width, strongSelf.bounds.size.height);
        CGFloat k = side / 1024.0;
        CGPoint top = CGPointMake(CGRectGetMidX(strongSelf.bounds),
                                  (strongSelf.bounds.size.height - side) / 2 + (790 + BureauHearthShift - 88) * k);
        BureauSmokeWisp(strongSelf.layer, top, side * ratio, BureauSmoke());
    });
}

// Looping life of a state: breathing ember (searching, empty list), ember blown on (waking),
// fire breathing (closing, until the PC answers), fire flickering (session open)
- (void)bureauUpdateLoopsAfter:(NSTimeInterval)delay {
    for (NSString *key in @[@"respiration", @"souffle", @"souffle-taille"]) {
        [_ember removeAnimationForKey:key];
    }
    [_fire removeAnimationForKey:@"respiration"];
    [_fire removeAnimationForKey:@"vacillement"];
    if (self.window == nil) {
        return;
    }
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    CGFloat to = BureauRowFireScale(_bureauState);
    CFTimeInterval start = [self.layer convertTime:CACurrentMediaTime() fromLayer:nil] + delay;
    if (to == 0) {
        if (_bureauWaking) {
            CAKeyframeAnimation *blow = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
            blow.values = @[@0.6, @1.0, @0.6, @0.6];
            blow.keyTimes = @[@0, @0.3, @0.7, @1];
            blow.duration = 1.1;
            blow.repeatCount = HUGE_VALF;
            blow.beginTime = start;
            blow.removedOnCompletion = NO;
            [_ember addAnimation:blow forKey:@"souffle"];
            if (!still) {
                CAKeyframeAnimation *swell = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
                swell.values = @[@1.0, @1.25, @1.0, @1.0];
                swell.keyTimes = @[@0, @0.3, @0.7, @1];
                swell.duration = 1.1;
                swell.repeatCount = HUGE_VALF;
                swell.beginTime = start;
                swell.removedOnCompletion = NO;
                [_ember addAnimation:swell forKey:@"souffle-taille"];
            }
        } else if (_bureauState == BureauFlameSearching || _bureauDormant) {
            CABasicAnimation *breath = [CABasicAnimation animationWithKeyPath:@"opacity"];
            breath.fromValue = @1.0;
            breath.toValue = @(_bureauDormant ? 0.45 : 0.5);
            breath.duration = _bureauDormant ? 1.3 : 0.65;
            breath.autoreverses = YES;
            breath.repeatCount = HUGE_VALF;
            breath.beginTime = start;
            breath.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            breath.removedOnCompletion = NO;
            [_ember addAnimation:breath forKey:@"respiration"];
        }
    } else if (_bureauClosing) {
        CABasicAnimation *breath = [CABasicAnimation animationWithKeyPath:@"opacity"];
        breath.fromValue = @1.0;
        breath.toValue = @0.5;
        breath.duration = 0.55;
        breath.autoreverses = YES;
        breath.repeatCount = HUGE_VALF;
        breath.beginTime = start;
        breath.removedOnCompletion = NO;
        [_fire addAnimation:breath forKey:@"respiration"];
    } else if (_bureauState == BureauFlameSession && !still) {
        CAKeyframeAnimation *flicker = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
        flicker.values = @[@(to), @(to * 1.05), @(to * 0.97), @(to * 1.03), @(to)];
        flicker.duration = 1.6;
        flicker.repeatCount = HUGE_VALF;
        flicker.calculationMode = kCAAnimationCubic;
        flicker.beginTime = start;
        flicker.removedOnCompletion = NO;
        [_fire addAnimation:flicker forKey:@"vacillement"];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self bureauUpdateLoopsAfter:0];
}

- (BOOL)waking {
    return _bureauWaking;
}

- (void)setWaking:(BOOL)waking {
    if (_bureauWaking != waking) {
        _bureauWaking = waking;
        [self bureauApplyColors];
        [self bureauUpdateLoopsAfter:0];
    }
}

- (BOOL)closing {
    return _bureauClosing;
}

- (void)setClosing:(BOOL)closing {
    if (_bureauClosing != closing) {
        _bureauClosing = closing;
        [self bureauUpdateLoopsAfter:0];
    }
}

- (BOOL)dormant {
    return _bureauDormant;
}

- (void)setDormant:(BOOL)dormant {
    if (_bureauDormant != dormant) {
        _bureauDormant = dormant;
        [self bureauUpdateLoopsAfter:0];
    }
}

// Touch down on the row: the heart of the flame (or the ember) brightens at once
- (void)setPressed:(BOOL)pressed {
    [CATransaction begin];
    [CATransaction setAnimationDuration:(pressed ? 0.08 : 0.3)];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    _core.transform = pressed ? CATransform3DMakeScale(1.22, 1.22, 1) : CATransform3DIdentity;
    _ember.transform = pressed ? CATransform3DMakeScale(1.12, 1.12, 1) : CATransform3DIdentity;
    [CATransaction commit];
}

// A halo of light opens around the hearth and fades (lighting up, the tap that opens the PC)
- (void)bloom {
    CAKeyframeAnimation *light = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    light.values = @[@0, @1, @0];
    light.keyTimes = @[@0, @0.25, @1];
    light.duration = 0.7;
    [_halo addAnimation:light forKey:@"eclat"];
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        CAKeyframeAnimation *grow = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        grow.values = @[@0.5, @1.0, @1.25];
        grow.keyTimes = @[@0, @0.25, @1];
        grow.duration = 0.7;
        [_halo addAnimation:grow forKey:@"ampleur"];
    }
}

// The tap that opens the PC: light around the hearth and the flame leaps up, exactly as the
// opening transition starts from it
- (void)flare {
    [self bloom];
    CGFloat to = BureauRowFireScale(_bureauState);
    if (to == 0 || UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    CAKeyframeAnimation *leap = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    leap.values = @[@(to), @(to * 1.3), @(to * 1.3), @(to)];
    leap.keyTimes = @[@0, @0.25, @0.7, @1];
    leap.duration = 0.6;
    leap.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
                             [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                             [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    [_fire addAnimation:leap forKey:@"embrasement"];
}

- (CGPoint)flameBaseInView:(UIView *)view {
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    CGFloat k = side / 1024.0;
    CGPoint base = BureauHearthFlameBase();
    CGPoint local = CGPointMake((self.bounds.size.width - side) / 2 + base.x * k, (self.bounds.size.height - side) / 2 + base.y * k);
    return [self convertPoint:local toView:view];
}

- (CGFloat)flameScale {
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    CGFloat fire = BureauRowFireScale(_bureauState);
    return side / 1024.0 * (fire > 0 ? fire : 0.62);
}

- (UIColor *)flameColor {
    return [self bureauFlameColorFor:_bureauState];
}

- (UIColor *)coreColor {
    return [self bureauDark] ? BureauListCoreDark() : BureauListCoreLight();
}

- (UIColor *)stoneColor {
    return [self bureauDark] ? BureauListStoneDark() : BureauListStoneLight();
}

// Thicker stones at list size, so they stay readable
- (CGFloat)stoneWidth {
    return MIN(self.bounds.size.width, self.bounds.size.height) < 60 ? 56 : 40;
}

- (CGFloat)fireSize {
    return BureauRowFireScale(_bureauState);
}

- (UIColor *)emberColor {
    return [self bureauEmberColorFor:_bureauState];
}

// A hearth flying back lands here: its looping life starts again after a beat, so nothing jumps
// from the flying one; light around it when the session came back by choice
- (void)landWithLight:(BOOL)light {
    if (light) {
        [self bloom];
    }
    [self bureauUpdateLoopsAfter:0.35];
}

// PC removed: the fire goes out, then the whole hearth fades before the row leaves
- (void)putOut {
    _bureauWaking = NO;
    _bureauClosing = NO;
    _bureauDormant = NO;
    [self bureauUpdateLoopsAfter:0];
    if (BureauRowFireScale(_bureauState) > 0) {
        BureauLayerFade(_fire, 1, 0, 0.3, 0, @"fondu");
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _fire.opacity = 0;
        [CATransaction commit];
        [self bureauSmokeAfter:0.1 height:0.75];
    }
    [UIView animateWithDuration:0.25 delay:0.2 options:0 animations:^{
        self.alpha = 0;
    } completion:nil];
}
@end

// The flame of the icon as the window onto the PC picture, opening from the flame of the
// connection screen's hearth. Keyframed paths, so the edge stays sharp at every size.
@implementation BureauFlamePortal

// The journey from the small flame to the covering one. First a short flare in place (the powder
// thrown into the fire), then a steady zoom: the size grows geometrically and the base moves in
// proportion to the size, as a camera going into the flame would see it.
+ (NSArray *)bureauFrames:(BOOL)core smallBase:(CGPoint)b0 smallScale:(CGFloat)s0 bigBase:(CGPoint)b1 bigScale:(CGFloat)s1
                     hole:(CGRect)hole times:(NSArray<NSNumber *> **)times {
    NSMutableArray *paths = [NSMutableArray array];
    NSMutableArray<NSNumber *> *keyTimes = [NSMutableArray array];
    const CGFloat flareEnd = 0.2;
    const CGFloat flare = 1.3;
    CGFloat start = MAX(s0, 0.001);
    CGFloat bloom = start * flare;
    CGFloat end = MAX(s1, bloom * 1.01);
    for (NSUInteger i = 0; i <= 3; i++) {
        CGFloat u = (CGFloat)i / 3;
        CGFloat eased = 1 - (1 - u) * (1 - u);
        UIBezierPath *path = BureauFlameAt(b0, start * (1 + (flare - 1) * eased), core);
        if (!CGRectIsNull(hole)) {
            UIBezierPath *screen = [UIBezierPath bezierPathWithRect:hole];
            [screen appendPath:path];
            path = screen;
        }
        [paths addObject:(__bridge id)path.CGPath];
        [keyTimes addObject:@(flareEnd * u)];
    }
    const NSUInteger steps = 18;
    for (NSUInteger i = 1; i <= steps; i++) {
        CGFloat u = (CGFloat)i / steps;
        CGFloat p = u * u * (3 - 2 * u);
        CGFloat s = bloom * pow(end / bloom, p);
        CGFloat q = (s - bloom) / (end - bloom);
        CGPoint b = CGPointMake(b0.x + (b1.x - b0.x) * q, b0.y + (b1.y - b0.y) * q);
        UIBezierPath *path = BureauFlameAt(b, s, core);
        if (!CGRectIsNull(hole)) {
            UIBezierPath *screen = [UIBezierPath bezierPathWithRect:hole];
            [screen appendPath:path];
            path = screen;
        }
        [paths addObject:(__bridge id)path.CGPath];
        [keyTimes addObject:@(flareEnd + (1 - flareEnd) * u)];
    }
    if (times != NULL) {
        *times = keyTimes;
    }
    return paths;
}

// Luminous edge: a light line with an emerald glow around it
+ (CAShapeLayer *)bureauRimWithFrame:(CGRect)frame {
    CAShapeLayer *rim = [CAShapeLayer layer];
    rim.frame = frame;
    rim.fillColor = nil;
    rim.strokeColor = BureauCore().CGColor;
    rim.lineWidth = 1.5;
    rim.lineJoin = kCALineJoinRound;
    rim.shadowColor = BureauFlame().CGColor;
    rim.shadowOpacity = 1;
    rim.shadowRadius = 10;
    rim.shadowOffset = CGSizeZero;
    rim.opacity = 0;
    return rim;
}

+ (CAKeyframeAnimation *)bureauMove:(NSArray *)paths times:(NSArray<NSNumber *> *)times duration:(CFTimeInterval)duration {
    CAKeyframeAnimation *move = [CAKeyframeAnimation animationWithKeyPath:@"path"];
    move.values = paths;
    move.keyTimes = times;
    move.duration = duration;
    move.calculationMode = kCAAnimationLinear;
    return move;
}

+ (CAKeyframeAnimation *)bureauOpacity:(NSArray<NSNumber *> *)values times:(NSArray<NSNumber *> *)times duration:(CFTimeInterval)duration {
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = values;
    fade.keyTimes = times;
    fade.duration = duration;
    return fade;
}

+ (void)openHoleInVeil:(UIView *)veil smallBase:(CGPoint)base smallScale:(CGFloat)scale
              duration:(CFTimeInterval)duration completion:(void (^)(void))completion {
    CGRect bounds = veil.bounds;
    CGFloat big = BureauFlameCoverScale(bounds);
    CGPoint bigBase = BureauFlameCoverBase(bounds, big);
    NSArray<NSNumber *> *times = nil;
    NSArray *holes = [self bureauFrames:NO smallBase:base smallScale:scale bigBase:bigBase bigScale:big hole:bounds times:&times];
    NSArray *shapes = [self bureauFrames:NO smallBase:base smallScale:scale bigBase:bigBase bigScale:big hole:CGRectNull times:NULL];
    NSArray *hearts = [self bureauFrames:YES smallBase:base smallScale:scale bigBase:bigBase bigScale:big hole:CGRectNull times:NULL];
    CAShapeLayer *mask = [CAShapeLayer layer];
    mask.frame = bounds;
    mask.fillRule = kCAFillRuleEvenOdd;
    mask.path = (__bridge CGPathRef)holes.lastObject;
    // Under the veil, in the hole: the flame of the hearth (colour and core), fading as it opens
    CAShapeLayer *fill = [CAShapeLayer layer];
    fill.frame = veil.frame;
    fill.fillColor = BureauFlame().CGColor;
    fill.path = (__bridge CGPathRef)shapes.lastObject;
    fill.opacity = 0;
    CAShapeLayer *heart = [CAShapeLayer layer];
    heart.frame = veil.frame;
    heart.fillColor = BureauCore().CGColor;
    heart.path = (__bridge CGPathRef)hearts.lastObject;
    heart.opacity = 0;
    CAShapeLayer *rim = [self bureauRimWithFrame:veil.frame];
    rim.path = (__bridge CGPathRef)shapes.lastObject;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    veil.layer.mask = mask;
    [veil.superview.layer insertSublayer:fill below:veil.layer];
    [veil.superview.layer insertSublayer:heart above:fill];
    [veil.superview.layer insertSublayer:rim above:veil.layer];
    [CATransaction commit];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [fill removeFromSuperlayer];
        [heart removeFromSuperlayer];
        [rim removeFromSuperlayer];
        if (completion != nil) {
            completion();
        }
    }];
    [mask addAnimation:[self bureauMove:holes times:times duration:duration] forKey:@"portail"];
    [fill addAnimation:[self bureauMove:shapes times:times duration:duration] forKey:@"portail"];
    [rim addAnimation:[self bureauMove:shapes times:times duration:duration] forKey:@"portail"];
    [heart addAnimation:[self bureauMove:hearts times:times duration:duration] forKey:@"portail"];
    NSArray<NSNumber *> *swapTimes = @[@0, @0.22, @0.55, @1];
    [fill addAnimation:[self bureauOpacity:@[@1, @1, @0, @0] times:swapTimes duration:duration] forKey:@"fondu"];
    [heart addAnimation:[self bureauOpacity:@[@1, @1, @0, @0] times:swapTimes duration:duration] forKey:@"fondu"];
    [rim addAnimation:[self bureauOpacity:@[@0, @1, @1, @0] times:@[@0, @0.18, @0.7, @1] duration:duration] forKey:@"eclat"];
    [CATransaction commit];
}
@end

// Waiting sign of the whole app: a small flame that flickers
@implementation BureauFlameSpinnerView {
    CALayer *_fire;
    CAShapeLayer *_flame;
    CAShapeLayer *_core;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = @"En cours";
        self.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
        _fire = [CALayer layer];
        _flame = [CAShapeLayer layer];
        _core = [CAShapeLayer layer];
        [self.layer addSublayer:_fire];
        [_fire addSublayer:_flame];
        [_fire addSublayer:_core];
        [self bureauApplyColors];
    }
    return self;
}

- (CGSize)intrinsicContentSize {
    return CGSizeMake(20, 24);
}

- (void)bureauApplyColors {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _flame.fillColor = (dark ? BureauListFlameDark() : BureauListFlameLight()).CGColor;
    _core.fillColor = (dark ? BureauListCoreDark() : BureauListCoreLight()).CGColor;
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self bureauApplyColors];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // The flame alone (box 388...636 x 310...720 of the icon), as tall as the view
    CGFloat h = self.bounds.size.height;
    if (h < 1) {
        return;
    }
    CGFloat k = h / 420.0;
    CGPoint base = BureauHearthFlameBase();
    CGAffineTransform scale = CGAffineTransformMakeScale(k, k);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fire.bounds = CGRectMake(0, 0, 1024 * k, 1024 * k);
    _fire.anchorPoint = CGPointMake(base.x / 1024.0, base.y / 1024.0);
    _fire.position = CGPointMake(CGRectGetMidX(self.bounds), h - 2 * k);
    UIBezierPath *flame = BureauHearthFlamePath();
    [flame applyTransform:scale];
    _flame.frame = _fire.bounds;
    _flame.path = flame.CGPath;
    UIBezierPath *core = BureauHearthCorePath();
    [core applyTransform:scale];
    _core.frame = _fire.bounds;
    _core.path = core.CGPath;
    [CATransaction commit];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window == nil) {
        return;
    }
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        CAKeyframeAnimation *height = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
        height.values = @[@1.0, @1.14, @0.9, @1.08, @0.96, @1.0];
        height.duration = 0.9;
        height.repeatCount = HUGE_VALF;
        height.calculationMode = kCAAnimationCubic;
        height.removedOnCompletion = NO;
        [_fire addAnimation:height forKey:@"hauteur"];
        CAKeyframeAnimation *width = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
        width.values = @[@1.0, @0.93, @1.05, @0.96, @1.02, @1.0];
        width.duration = 0.75;
        width.repeatCount = HUGE_VALF;
        width.calculationMode = kCAAnimationCubic;
        width.removedOnCompletion = NO;
        [_fire addAnimation:width forKey:@"largeur"];
    }
    CABasicAnimation *glow = [CABasicAnimation animationWithKeyPath:@"opacity"];
    glow.fromValue = @1.0;
    glow.toValue = @0.55;
    glow.duration = 0.5;
    glow.autoreverses = YES;
    glow.repeatCount = HUGE_VALF;
    glow.removedOnCompletion = NO;
    [_core addAnimation:glow forKey:@"lueur"];
}
@end

// Haptics of the fire with Core Haptics: a swell for the flames of the transitions, a crackle
// when the fire is stoked. Plain impacts where Core Haptics is not available.
@implementation BureauHapticPlayer

+ (CHHapticEngine *)bureauEngine {
    static CHHapticEngine *engine;
    static BOOL tried;
    if (!tried) {
        tried = YES;
        if ([CHHapticEngine capabilitiesForHardware].supportsHaptics) {
            engine = [[CHHapticEngine alloc] initAndReturnError:nil];
            engine.playsHapticsOnly = YES;
            engine.autoShutdownEnabled = YES;
            __weak CHHapticEngine *weakEngine = engine;
            engine.resetHandler = ^{
                [weakEngine startAndReturnError:nil];
            };
        }
    }
    return engine;
}

+ (CHHapticEventParameter *)bureauParameter:(CHHapticEventParameterID)identifier value:(float)value {
    return [[CHHapticEventParameter alloc] initWithParameterID:identifier value:value];
}

+ (void)bureauPlay:(NSArray<CHHapticEvent *> *)events curves:(NSArray<CHHapticParameterCurve *> *)curves fallback:(void (^)(void))fallback {
    CHHapticEngine *engine = [self bureauEngine];
    if (engine == nil || ![engine startAndReturnError:nil]) {
        fallback();
        return;
    }
    CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:events parameterCurves:curves error:nil];
    id<CHHapticPatternPlayer> player = pattern != nil ? [engine createPlayerWithPattern:pattern error:nil] : nil;
    if (player == nil || ![player startAtTime:CHHapticTimeImmediate error:nil]) {
        fallback();
    }
}

+ (void)whooshRising:(BOOL)rising {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self whooshRising:rising];
        });
        return;
    }
    NSTimeInterval length = rising ? 0.55 : 0.5;
    CHHapticEvent *rush = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
                                                         parameters:@[[self bureauParameter:CHHapticEventParameterIDHapticIntensity value:0.7],
                                                                      [self bureauParameter:CHHapticEventParameterIDHapticSharpness value:0.18]]
                                                       relativeTime:0
                                                           duration:length];
    NSArray<CHHapticParameterCurveControlPoint *> *points = rising
        ? @[[[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:0 value:0.15],
            [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:length * 0.7 value:0.65],
            [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:length value:1.0]]
        : @[[[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:0 value:0.9],
            [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:length * 0.3 value:0.5],
            [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:length value:0.05]];
    CHHapticParameterCurve *curve = [[CHHapticParameterCurve alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl
                                                                          controlPoints:points
                                                                           relativeTime:0];
    NSMutableArray<CHHapticEvent *> *events = [NSMutableArray arrayWithObject:rush];
    if (rising) {
        [events addObject:[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticTransient
                                                         parameters:@[[self bureauParameter:CHHapticEventParameterIDHapticIntensity value:0.85],
                                                                      [self bureauParameter:CHHapticEventParameterIDHapticSharpness value:0.35]]
                                                       relativeTime:length]];
    }
    [self bureauPlay:events curves:@[curve] fallback:^{
        UIImpactFeedbackGenerator *soft = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft];
        [soft impactOccurredWithIntensity:0.6];
        if (rising) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(length * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [soft impactOccurred];
            });
        }
    }];
}

+ (void)crackle {
    NSArray<NSNumber *> *times = @[@0, @0.07, @0.16];
    NSArray<NSNumber *> *strengths = @[@0.55, @0.4, @0.25];
    NSMutableArray<CHHapticEvent *> *events = [NSMutableArray array];
    for (NSUInteger i = 0; i < times.count; i++) {
        [events addObject:[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticTransient
                                                         parameters:@[[self bureauParameter:CHHapticEventParameterIDHapticIntensity value:strengths[i].floatValue],
                                                                      [self bureauParameter:CHHapticEventParameterIDHapticSharpness value:0.7]]
                                                       relativeTime:times[i].doubleValue]];
    }
    [self bureauPlay:events curves:@[] fallback:^{
        BureauHaptic(BureauHapticKey);
    }];
}
@end

// The whole window under a hearth (re-lighting in place, closing from the home screen)
static __weak BureauHearthCover *BureauCurrentCover;

@implementation BureauHearthCover {
    BureauHearthView *_hearth;
    UILabel *_label;
    BOOL _bureauRelight;
    BOOL _leaving;
}

+ (BureauHearthCover *)current {
    return BureauCurrentCover;
}

+ (BureauHearthCover *)showWithText:(NSString *)text relight:(BOOL)relight {
    UIWindow *window = UIApplication.sharedApplication.delegate.window;
    if (window == nil) {
        return nil;
    }
    BureauHearthCover *cover = BureauCurrentCover;
    if (cover == nil) {
        cover = [[BureauHearthCover alloc] initWithFrame:window.bounds];
        cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        cover.alpha = 0;
        [window addSubview:cover];
        BureauFadeIn(BureauMotionMedium, ^{
            cover.alpha = 1;
        }, nil);
        BureauCurrentCover = cover;
    }
    cover->_bureauRelight = relight;
    cover->_label.text = text;
    // Never left on screen: past 20 s something went wrong and the list must show
    [NSObject cancelPreviousPerformRequestsWithTarget:cover selector:@selector(bureauTimeout) object:nil];
    [cover performSelector:@selector(bureauTimeout) withObject:nil afterDelay:20];
    return cover;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = BureauHearth();
        _hearth = [[BureauHearthView alloc] initWithFrame:CGRectZero];
        _hearth.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_hearth];
        _label = [[UILabel alloc] init];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.textColor = UIColor.whiteColor;
        _label.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        _label.textAlignment = NSTextAlignmentCenter;
        _label.numberOfLines = 0;
        [self addSubview:_label];
        // Same place and size as the hearth of the connection screen: one fades into the other
        NSLayoutConstraint *size = [_hearth.widthAnchor constraintEqualToConstant:96];
        size.priority = UILayoutPriorityDefaultHigh;
        [NSLayoutConstraint activateConstraints:@[
            size,
            [_hearth.widthAnchor constraintLessThanOrEqualToAnchor:self.heightAnchor multiplier:0.28],
            [_hearth.heightAnchor constraintEqualToAnchor:_hearth.widthAnchor],
            [_hearth.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_hearth.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-18],
            [_label.topAnchor constraintEqualToAnchor:_hearth.bottomAnchor constant:16],
            [_label.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_label.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor constant:-48],
        ]];
        [_hearth bureauStartFlicker];
    }
    return self;
}

- (BOOL)relight {
    return _bureauRelight;
}

- (void)calmDown {
    [_hearth bureauCalmDown];
}

- (void)extinguish {
    [_hearth bureauExtinguish];
}

- (void)bureauTimeout {
    [self hideAfter:0];
}

- (void)hideAfter:(NSTimeInterval)delay {
    if (_leaving) {
        return;
    }
    _leaving = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(bureauTimeout) object:nil];
    if (BureauCurrentCover == self) {
        BureauCurrentCover = nil;
    }
    [UIView animateWithDuration:BureauMotionMedium delay:delay options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}
@end

// Connection stages of moonlight-common-c (Connection.c, stageNames), in French for the alerts
static NSString *BureauStageName(const char *stageName) {
    NSString *name = stageName != NULL ? [NSString stringWithUTF8String:stageName] : nil;
    NSDictionary<NSString *, NSString *> *french = @{
        @"platform initialization": @"initialisation",
        @"name resolution": @"recherche de l'adresse",
        @"audio stream initialization": @"préparation du son",
        @"RTSP handshake": @"ouverture de la session",
        @"control stream initialization": @"préparation du contrôle",
        @"video stream initialization": @"préparation de l'image",
        @"input stream initialization": @"préparation des commandes",
        @"control stream establishment": @"connexion du contrôle",
        @"video stream establishment": @"connexion de l'image",
        @"audio stream establishment": @"connexion du son",
        @"input stream establishment": @"connexion des commandes",
    };
    return (name != nil ? french[name] : nil) ?: (name ?: @"?");
}

// The stream screen on display, for the reports sent by themselves (live figures)
static __weak StreamFrameViewController *BureauActiveStream;

// Liquid Glass on iOS 26+, dark material before
static UIVisualEffect *BureauGlass(void) {
    if (@available(iOS 26.0, *)) {
        return [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
}

// All keys and text leave in typing order (a concurrent queue could swap two fast keys)
static dispatch_queue_t BureauInputQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("moonlight.bureau.input", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    });
    return queue;
}
#endif

#if !TARGET_OS_TV
// Blocks kept in dictionaries must live on the heap
static id BureauSheetBlock(id block) {
    return [block copy];
}

// Settings of the session, as a sheet over the PC picture: an inset grouped list like the Settings
// app, switches for what is on or off, a pop-up for a choice, actions. Rows: @{t: title,
// s: subtitle, k: switch | menu | action, v: value, o: options [[label, value]], set: block(value),
// run: block(), close: closes the sheet first, more: a chevron}
@interface BureauSessionSettingsViewController : UITableViewController
@property (nonatomic, copy) NSArray<NSDictionary *> *(^build)(void);
@end

@implementation BureauSessionSettingsViewController {
    NSArray<NSDictionary *> *_sections;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Réglages de la session";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"OK" style:UIBarButtonItemStyleDone
                                                                             target:self action:@selector(bureauDone)];
    _sections = self.build != nil ? self.build() : @[];
}

- (void)bureauDone {
    [self dismissViewControllerAnimated:YES completion:nil];
}

// The menu rows are laid out for the text size: built again when it changes
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (UIContentSizeCategoryIsAccessibilityCategory(previousTraitCollection.preferredContentSizeCategory)
        != UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) {
        [self.tableView reloadData];
    }
}

// A switch or a choice changed: done at once (the switch already shows it), or once the sheet is
// closed when it reconnects the session or asks something first
- (void)bureauApply:(NSDictionary *)row value:(id)value {
    void (^set)(id) = row[@"set"];
    if (set == nil) {
        return;
    }
    if ([row[@"close"] boolValue]) {
        [self dismissViewControllerAnimated:YES completion:^{
            set(value);
        }];
    } else {
        set(value);
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[_sections[(NSUInteger)section][@"r"] count];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _sections[(NSUInteger)section][@"h"];
}

- (UIButton *)bureauPopUpFor:(NSDictionary *)row {
    __weak typeof(self) weakSelf = self;
    NSString *current = @"";
    NSMutableArray<UIMenuElement *> *choices = [NSMutableArray array];
    for (NSArray *option in row[@"o"]) {
        UIAction *choice = [UIAction actionWithTitle:option[0] image:nil identifier:nil handler:^(__kindof UIAction *action) {
            [weakSelf bureauApply:row value:option[1]];
        }];
        if ([option[1] isEqual:row[@"v"]]) {
            choice.state = UIMenuElementStateOn;
            current = option[0];
        }
        [choices addObject:choice];
    }
    UIButtonConfiguration *look = [UIButtonConfiguration plainButtonConfiguration];
    look.title = current;
    look.image = [UIImage systemImageNamed:@"chevron.up.chevron.down"
                         withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightMedium]];
    look.imagePlacement = NSDirectionalRectEdgeTrailing;
    look.imagePadding = 5;
    look.baseForegroundColor = UIColor.secondaryLabelColor;
    look.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 0);
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    button.menu = [UIMenu menuWithChildren:choices];
    button.showsMenuAsPrimaryAction = YES;
    [button sizeToFit];
    return button;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = _sections[(NSUInteger)indexPath.section][@"r"][(NSUInteger)indexPath.row];
    NSString *kind = row[@"k"];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = row[@"s"] != nil ? [UIListContentConfiguration subtitleCellConfiguration]
                                                           : [UIListContentConfiguration cellConfiguration];
    content.text = row[@"t"];
    content.secondaryText = row[@"s"];
    content.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    __weak typeof(self) weakSelf = self;
    if ([kind isEqualToString:@"switch"]) {
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = [row[@"v"] boolValue];
        toggle.onTintColor = BureauAccentOnDark();
        [toggle addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            [weakSelf bureauApply:row value:@(((UISwitch *)action.sender).isOn)];
        }] forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    } else if ([kind isEqualToString:@"menu"]) {
        UIButton *popUp = [self bureauPopUpFor:row];
        // Very large text: beside the value, the title was left a letter wide (0.12.0-alpha). The value
        // goes under the title and the whole row opens the menu, as in the settings of "Mes PC".
        if (UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) {
            content = [UIListContentConfiguration subtitleCellConfiguration];
            content.text = row[@"t"];
            content.secondaryText = popUp.configuration.title;
            content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            content.secondaryTextProperties.color = BureauAccentOnDark();
            cell.contentConfiguration = content;
            UIButton *whole = [UIButton buttonWithType:UIButtonTypeSystem];
            whole.translatesAutoresizingMaskIntoConstraints = NO;
            whole.menu = popUp.menu;
            whole.showsMenuAsPrimaryAction = YES;
            whole.accessibilityLabel = row[@"t"];
            whole.accessibilityValue = popUp.configuration.title;
            whole.accessibilityHint = @"Choisir une valeur";
            [cell.contentView addSubview:whole];
            [NSLayoutConstraint activateConstraints:@[
                [whole.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
                [whole.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
                [whole.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
                [whole.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            ]];
            return cell;
        }
        cell.accessoryView = popUp;
    } else {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        if ([row[@"more"] boolValue]) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            content.textProperties.color = BureauAccentOnDark();
        }
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = _sections[(NSUInteger)indexPath.section][@"r"][(NSUInteger)indexPath.row];
    if (![row[@"k"] isEqualToString:@"action"]) {
        return;
    }
    void (^run)(void) = row[@"run"];
    if ([row[@"close"] boolValue]) {
        [self dismissViewControllerAnimated:YES completion:run];
    } else if (run != nil) {
        run();
    }
}
@end

@interface StreamFrameViewController () <BureauHearthTransitionTarget>
@end
#endif

#define BUREAU_TRAIL_MAX 128

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;

    // Moonlight Bureau toolbar
    UIButton *_bureauHandle;
    UIVisualEffectView *_bureauBar;
    UIScrollView *_bureauKeysRow;
    UIView *_bureauDataPill;
    UILabel *_bureauDataLabel;
    CGFloat _bureauWheelStartDistance;
    CGFloat _bureauWheelStartZoom;
    CGPoint _bureauWheelTravel;
    int _bureauWheelMode; // 0 = undecided, 1 = scroll, 2 = zoom
    CADisplayLink *_bureauWheelFling;
    CGPoint _bureauWheelVelocity;   // screen points per second, after the fingers lift
    CFTimeInterval _bureauWheelLastTick;
    CGPoint _bureauWheelRemainder;  // sub-unit wheel amounts carried to the next event
    UIButton *_bureauMuteButton;
    NSTimer *_bureauDataTimer;
    NSMutableDictionary<NSString *, NSNumber *> *_bureauIfLast; // last counter per interface
    UIButton *_bureauDataButton;
    UIButton *_bureauPinButton;
    UIView *_bureauComposer;
    UITextView *_bureauTextView;
    NSLayoutConstraint *_bureauTextHeight;
    UILabel *_bureauPlaceholder;
    NSTimer *_bureauHideTimer;
    BOOL _bureauPinned;
    CGPoint _bureauCursor;
    BOOL _bureauCursorKnown;
    // Cursor as the picture shows it: the PC draws it, so it appears where it was sent one picture
    // delay later. The view follows this one (bureauFollowTick), not the one just sent.
    CGPoint _bureauViewCursor;
    CGPoint _bureauTrailPoint[BUREAU_TRAIL_MAX]; // sent positions not shown yet, oldest first
    CFTimeInterval _bureauTrailTime[BUREAU_TRAIL_MAX];
    NSUInteger _bureauTrailCount;
    CADisplayLink *_bureauFollowLink;
    CFTimeInterval _bureauPictureDelay;    // seconds, measured every second
    CFTimeInterval _bureauPictureDelayAt;
    CGPoint _bureauZoomAnchor;
    BOOL _bureauZoomAnchored;
    BOOL _bureauInBackground;
    NSDate *_bureauForegroundAt;
    CGFloat _bureauKeyboardOverlap; // height of the desktop hidden by the keyboard (+ composer)
    BOOL _bureauKeyboardShown;
    CGRect _bureauKeyboardFrame;    // in self.view coordinates, from the keyboard notifications
    UIButton *_bureauRotationButton;
    BureauKeyInput *_bureauKeyInput;
    UIButton *_bureauFab;
    NSLayoutConstraint *_bureauFabLeft;
    NSLayoutConstraint *_bureauFabRight;
    UIView *_bureauPrivacyBlur;
    UIView *_bureauDragRing;
    UIView *_bureauKeyRow;          // thin key row above the keyboard (nil accessory when folded)
    UIButton *_bureauKeyRowButton;  // small button above the menu button, unfolds the row
    NSTimer *_bureauDiagTimer;      // live figures every 5 s while the diagnostic mode is on
    NSTimeInterval _bureauStreamStart; // uptime when this screen was created (connection timings)
    BureauHearthView *_bureauHearth;   // hearth while connecting, nil once the picture is there
    UIView *_bureauToast;              // message on screen, replaced by the next one
    UIView *_bureauVeil;               // dark of the hearth over the picture until the first image
    UIButton *_bureauCancelButton;     // long wait: give up
    UIView *_bureauZoomPill;           // "×2,5" while zooming
    UILabel *_bureauZoomLabel;
    BOOL _bureauWeakFire;              // poor connection: the flame of the round button is low
    BOOL _bureauWeakToldOnce;
    BOOL _bureauFirstFrameSeen;
    BOOL _bureauFireOut;               // the connection failed: its fire is out, none flies back
#endif
}

#if !TARGET_OS_TV
// Accio PC: the bar of the list fades away as the opening starts instead of sliding up, gone
// before the hearth flying from the row passes under it; without a transition it simply goes
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    UINavigationController *nav = self.navigationController;
    if (nav == nil || nav.navigationBarHidden) {
        return;
    }
    id<UIViewControllerTransitionCoordinator> coordinator = self.transitionCoordinator;
    if (animated && coordinator != nil) {
        UINavigationBar *bar = nav.navigationBar;
        [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
            bar.alpha = 0;
        } completion:nil];
        [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            [nav setNavigationBarHidden:YES animated:NO];
            bar.alpha = 1;
        }];
    } else {
        [nav setNavigationBarHidden:YES animated:NO];
    }
}
#endif

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if !TARGET_OS_TV
    [self.navigationController setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    [self.navigationController setNeedsUpdateOfHomeIndicatorAutoHidden];
    [self.navigationController.parentViewController setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    [self.navigationController.parentViewController setNeedsUpdateOfHomeIndicatorAutoHidden];
#endif
    
#if !TARGET_OS_TV
    // Re-lit in place: the hearth over the window gives way to this screen's own hearth
    BureauHearthCover *cover = [BureauHearthCover current];
    if (cover.relight) {
        [cover hideAfter:0.05];
    }
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];
    
#if TARGET_OS_TV
    [self.navigationController setNavigationBarHidden:YES animated:YES];
#endif
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
#if !TARGET_OS_TV
    _bureauStreamStart = [NSProcessInfo processInfo].systemUptime;
    BureauActiveStream = self;
#endif
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
#else
    // Accio PC: the dark hearth of the icon behind the connection, French text
    self.view.backgroundColor = BureauHearth();
    [_stageLabel setText:@"Connexion au PC…"];
    _stageLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
#endif
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhiteLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = UIColor.whiteColor;
#endif
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.frame];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    // Moonlight Bureau: no left-edge swipe to disconnect (too easy to trigger by mistake);
    // disconnecting goes through the toolbar button, with a confirmation.
    // [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    // Accio PC (0.5.0-alpha): no tip under the hearth while connecting. The label stays for the
    // shared layout and its fades, never shown (nothing sets it visible again on iOS).
    _tipLabel.hidden = YES;
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Scroll and zoom in absolute touch mode.
    // Moonlight Bureau: also pinch-to-zoom in trackpad mode on iOS. There, two-finger
    // dragging stays the mouse wheel (no manual pan) and the zoomed view follows the
    // cursor tracked by RelativeTouchHandler.
    if (_settings.absoluteTouchMode || !TARGET_OS_TV) {
#if !TARGET_OS_TV
        BureauStreamScrollView *bureauScroll = [[BureauStreamScrollView alloc] initWithFrame:self.view.frame];
        bureauScroll.bureauNoBuiltInGestures = !_settings.absoluteTouchMode;
        _scrollView = bureauScroll;
#else
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#endif
#if !TARGET_OS_TV
        // Moonlight Bureau: no automatic insets for the notch / home bar. They differ between
        // portrait and landscape and shifted the image (with some play) after each rotation.
        // The only inset is ours, for the keyboard (bureauUpdateKeyboardOverlap).
        _scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        _scrollView.bounces = NO;
        _scrollView.alwaysBounceVertical = NO;
        _scrollView.alwaysBounceHorizontal = NO;
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
        if (!_settings.absoluteTouchMode) {
            _scrollView.panGestureRecognizer.enabled = NO;
            // No 150 ms delay before touches reach the trackpad handler
            _scrollView.delaysContentTouches = NO;
            [_scrollView setMaximumZoomScale:5.0f];
            [[NSNotificationCenter defaultCenter] addObserver:self
                                                     selector:@selector(trackpadCursorMoved:)
                                                         name:@"MoonlightBureauCursorMoved"
                                                       object:nil];
        }
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        if (_settings.absoluteTouchMode) {
            [_scrollView setMaximumZoomScale:10.0f];
        }
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
#if !TARGET_OS_TV
    // Accio PC: the dark of the hearth over the picture until the first image, then opened by the
    // fire from the hearth outwards (bureauRevealPicture)
    _bureauVeil = [[UIView alloc] initWithFrame:self.view.bounds];
    _bureauVeil.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _bureauVeil.backgroundColor = BureauHearth();
    _bureauVeil.userInteractionEnabled = NO;
    [self.view addSubview:_bureauVeil];
#endif
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];

#if !TARGET_OS_TV
    // Accio PC: the hearth replaces the spinner
    _spinner.hidden = YES;
    _bureauHearth = [[BureauHearthView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:_bureauHearth];
    for (UIView *v in @[_stageLabel, _spinner, _tipLabel, _bureauHearth]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
    }
    _stageLabel.numberOfLines = 0;
    UILayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    // Hearth (96 pt, at most 28 % of a short screen) just above the centre and the text under it:
    // hearth + text are centred, a longer text only grows downwards, the hearth never moves. Placed
    // on the view itself, not on its safe area: the bars that come and go while the session opens
    // never move it (the hearth flying from the PC's row lands exactly on it).
    NSLayoutConstraint *hearthSize = [_bureauHearth.widthAnchor constraintEqualToConstant:96];
    hearthSize.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        hearthSize,
        [_bureauHearth.widthAnchor constraintLessThanOrEqualToAnchor:self.view.heightAnchor multiplier:0.28],
        [_bureauHearth.heightAnchor constraintEqualToAnchor:_bureauHearth.widthAnchor],
        [_bureauHearth.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_bureauHearth.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-18],
        [_spinner.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_spinner.bottomAnchor constraintEqualToAnchor:_stageLabel.topAnchor constant:-14],
        [_stageLabel.topAnchor constraintEqualToAnchor:_bureauHearth.bottomAnchor constant:16],
        [_stageLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_stageLabel.widthAnchor constraintLessThanOrEqualToAnchor:safeArea.widthAnchor constant:-48],
        [_tipLabel.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_tipLabel.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor constant:-24],
        [_tipLabel.widthAnchor constraintLessThanOrEqualToAnchor:safeArea.widthAnchor constant:-48],
    ]];
    _tipLabel.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    [_bureauHearth bureauStartFlicker];
    // Touching the fire stokes it; a long wait makes it whirl and shows a way out
    _bureauHearth.userInteractionEnabled = YES;
    [_bureauHearth addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bureauStokeFire)]];
    __weak typeof(self) weakStream = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakStream bureauLongWait];
    });
    [self setupBureauToolbar];
#endif
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

#if !TARGET_OS_TV
// Moonlight Bureau: viewport of Chrome Remote Desktop's trackpad mode
// (Chromium remoting/client/input/trackpad_input_strategy.cc, ui/desktop_viewport.cc):
// - the center of the visible part is the cursor (SetViewportCenter after every pan and zoom
//   step), so the image moves under a still cursor; pinch-zoom turns around it (HandleZoom);
// - that center stays within the desktop itself, not the black bars around it
//   (GetViewportCenterBounds): at an edge the image stops and the cursor moves on;
// - in a direction where the zoomed desktop is not larger than the visible part, the center
//   is the desktop's center: the image does not move that way at all. In portrait the desktop
//   is a band across the screen; zoomed ×2 it still fits in the height, so only the horizontal
//   follows. Up to 0.8.3 the band also followed the cursor up and down, over the black bars:
//   the vertigo in portrait.
// The cursor followed is the one the picture shows (bureauFollowTick).
static CGFloat BureauViewportCenter(CGFloat cursor, CGFloat low, CGFloat high, CGFloat visible) {
    if (high - low <= visible) {
        return (low + high) / 2;
    }
    return MIN(MAX(cursor, low + visible / 2), high - visible / 2);
}

- (void)bureauCenterOnCursor {
    if (_scrollView == nil || !_bureauCursorKnown) {
        return;
    }
    BOOL zoomed = _scrollView.zoomScale > 1.01f;
    // Unzoomed and no keyboard: the whole desktop is on screen, nothing to follow
    if (!zoomed && _bureauKeyboardOverlap <= 0) {
        if (_scrollView.contentOffset.x != 0 || _scrollView.contentOffset.y != 0) {
            [_scrollView setContentOffset:CGPointZero animated:NO];
        }
        return;
    }
    CGPoint p = [_streamView convertPoint:_bureauViewCursor toView:_scrollView];
    // The desktop (picture without the black bars) in the scroll view's content
    CGSize videoSize = [_streamView getVideoAreaSize];
    CGRect video = CGRectMake((_streamView.bounds.size.width - videoSize.width) / 2,
                              (_streamView.bounds.size.height - videoSize.height) / 2,
                              videoSize.width, videoSize.height);
    video = [_streamView convertRect:video toView:_scrollView];
    CGSize full = _scrollView.bounds.size;
    // With the keyboard up, only the part above it is visible
    CGFloat visibleHeight = MAX(full.height - _bureauKeyboardOverlap, 1);
    CGFloat x = zoomed ? BureauViewportCenter(p.x, CGRectGetMinX(video), CGRectGetMaxX(video), full.width) - full.width / 2 : 0;
    CGFloat y;
    if (video.size.height <= visibleHeight) {
        // The desktop fits in the visible height (portrait): it stays centered, only lifted as
        // much as needed to clear the keyboard, and never follows the cursor up and down
        y = MAX(CGRectGetMidY(video) - full.height / 2, CGRectGetMaxY(video) - visibleHeight);
    } else if (!zoomed) {
        // Keyboard up, not zoomed: the desktop stays still and only slides up when the
        // cursor would go under the keyboard, just enough to keep it in sight (and back down
        // when it comes back up). Centering on it made the whole image follow every move.
        CGFloat margin = MIN(48, visibleHeight / 4);
        y = _scrollView.contentOffset.y;
        if (p.y - y > visibleHeight - margin) {
            y = p.y - visibleHeight + margin;
        }
        if (p.y - y < margin) {
            y = p.y - margin;
        }
        y = MIN(MAX(y, 0), _bureauKeyboardOverlap);
    } else {
        y = BureauViewportCenter(p.y, CGRectGetMinY(video), CGRectGetMaxY(video), visibleHeight) - visibleHeight / 2;
    }
    if (fabs(x - _scrollView.contentOffset.x) > 0.01 || fabs(y - _scrollView.contentOffset.y) > 0.01) {
        [_scrollView setContentOffset:CGPointMake(x, y) animated:NO];
    }
}

- (void)scrollViewWillBeginZooming:(UIScrollView *)scrollView withView:(UIView *)view {
    _bureauZoomAnchored = (scrollView == _scrollView && !_settings.absoluteTouchMode && _bureauCursorKnown);
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    if (scrollView == _scrollView && scrollView.isZooming) {
        [self bureauShowZoomLevel];
    }
    if (scrollView == _scrollView && _bureauZoomAnchored) {
        [self bureauCenterOnCursor];
    }
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView withView:(UIView *)view atScale:(CGFloat)scale {
    if (_bureauZoomAnchored) {
        [self bureauCenterOnCursor];
    }
    _bureauZoomAnchored = NO;
}

// Chrome Remote Desktop draws the cursor itself, at once, so it can keep it still in the middle
// while the image moves. Here the PC draws it in the picture, which arrives one picture delay
// later (network both ways, capture, encoding, display). Moving the view at once made the image
// jump ahead of its own cursor, which then caught up: the cursor swam around the middle at every
// movement. The view now follows the cursor as the picture shows it: the position sent one
// picture delay ago.
- (void)trackpadCursorMoved:(NSNotification *)notification {
    CGPoint point = [[notification.userInfo objectForKey:@"point"] CGPointValue];
    _bureauCursor = point;
    CFTimeInterval delay = [self bureauPictureDelay];
    if (!_bureauCursorKnown || delay <= 0) {
        // First position, or delay not measured yet: shown at once
        _bureauCursorKnown = YES;
        _bureauTrailCount = 0;
        [self bureauShowCursorAt:point];
        return;
    }
    if (_bureauTrailCount == BUREAU_TRAIL_MAX) {
        _bureauViewCursor = _bureauTrailPoint[0];
        memmove(_bureauTrailPoint, _bureauTrailPoint + 1, (BUREAU_TRAIL_MAX - 1) * sizeof(CGPoint));
        memmove(_bureauTrailTime, _bureauTrailTime + 1, (BUREAU_TRAIL_MAX - 1) * sizeof(CFTimeInterval));
        _bureauTrailCount--;
    }
    _bureauTrailPoint[_bureauTrailCount] = point;
    _bureauTrailTime[_bureauTrailCount] = CACurrentMediaTime();
    _bureauTrailCount++;
    if (_bureauFollowLink == nil) {
        _bureauFollowLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(bureauFollowTick:)];
        if (@available(iOS 15.0, *)) {
            _bureauFollowLink.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
        }
        [_bureauFollowLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
}

// Each screen refresh: the cursor of the picture about to be shown, between two sent positions
- (void)bureauFollowTick:(CADisplayLink *)link {
    CFTimeInterval shown = link.targetTimestamp - _bureauPictureDelay;
    NSUInteger drop = 0;
    while (_bureauTrailCount - drop >= 2 && _bureauTrailTime[drop + 1] <= shown) {
        drop++;
    }
    if (drop > 0) {
        _bureauTrailCount -= drop;
        memmove(_bureauTrailPoint, _bureauTrailPoint + drop, _bureauTrailCount * sizeof(CGPoint));
        memmove(_bureauTrailTime, _bureauTrailTime + drop, _bureauTrailCount * sizeof(CFTimeInterval));
    }
    if (_bureauTrailCount == 0) {
        [self bureauStopFollow];
        return;
    }
    if (_bureauTrailTime[0] > shown) {
        return; // not in the picture yet
    }
    CGPoint point = _bureauTrailPoint[0];
    if (_bureauTrailCount == 1) {
        _bureauTrailCount = 0;
        [self bureauStopFollow];
    } else {
        CGFloat f = (shown - _bureauTrailTime[0]) / MAX(_bureauTrailTime[1] - _bureauTrailTime[0], 0.0001);
        point = CGPointMake(point.x + (_bureauTrailPoint[1].x - point.x) * f,
                            point.y + (_bureauTrailPoint[1].y - point.y) * f);
    }
    [self bureauShowCursorAt:point];
}

- (void)bureauShowCursorAt:(CGPoint)point {
    _bureauViewCursor = point;
    // As in Chrome Remote Desktop, the view stays still while two fingers scroll
    if (_bureauWheelMode != 1) {
        [self bureauCenterOnCursor];
    }
    [self bureauPlaceDragRing];
}

- (void)bureauStopFollow {
    [_bureauFollowLink invalidate];
    _bureauFollowLink = nil;
}

// Time between sending a cursor position and seeing it in the picture, measured every second
- (CFTimeInterval)bureauPictureDelay {
    CFTimeInterval now = CACurrentMediaTime();
    if (now - _bureauPictureDelayAt >= 1) {
        _bureauPictureDelayAt = now;
        _bureauPictureDelay = [_streamMan bureauPictureDelay];
    }
    return _bureauPictureDelay;
}
#endif

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
#if !TARGET_OS_TV
        [_bureauDataTimer invalidate];
        _bureauDataTimer = nil;
        [_bureauDiagTimer invalidate];
        _bureauDiagTimer = nil;
        [self bureauStopWheelFling];
        [self bureauStopFollow];
        [self bureauFlushDataUsage];
#endif
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

- (void) returnToMainFrame {
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    [self.navigationController popToRootViewControllerAnimated:YES];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if !TARGET_OS_TV
    // Moonlight Bureau: the session stays open while inactive or in the background
    // (see applicationDidEnterBackground:), no 60-second limit
    [self bureauShowPrivacyBlur];
    if ((YES)) {
        return;
    }
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

#if !TARGET_OS_TV
- (void)bureauBackgroundExpired {
    Log(LOG_I, @"Moonlight Bureau: 30 minutes in the background, closing the session");
    _inactivityTimer = nil;
    [MainFrameViewController bureauRequestResume]; // coming back later still reconnects
    [self returnToMainFrame];
}
#endif

- (void)applicationDidBecomeActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    [self bureauHidePrivacyBlur];
    if (_bureauInBackground) {
        _bureauInBackground = NO;
        _bureauForegroundAt = [NSDate date];
        [MainFrameViewController bureauCancelResume];
        // Fresh display layer and full picture right away (VideoDecoderRenderer)
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauVideoReset" object:nil];
        AccioRequestIdrFrame();
        // Someone may have moved the mouse on the PC meanwhile
        [self bureauSyncCursorSoon];
    }
#endif
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
#if !TARGET_OS_TV
    // Moonlight Bureau: the stream stays connected in the background (UIBackgroundModes
    // audio: iOS keeps an app running while it plays sound; the PC's sound, or silence
    // when muted, keeps playing). Back in the app, the PC screen is still there.
    // After 30 minutes in the background the session is closed to save data and battery;
    // coming back then reconnects automatically. If iOS stops the app anyway (call,
    // another app taking the audio), the reconnection also happens on return.
    Log(LOG_I, @"Moonlight Bureau: staying connected in the background");
    _bureauInBackground = YES;
    [MainFrameViewController bureauRequestResume];
    [_inactivityTimer invalidate];
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:30 * 60
                                                        target:self
                                                      selector:@selector(bureauBackgroundExpired)
                                                      userInfo:nil
                                                       repeats:NO];
    if ((YES)) {
        return;
    }
#endif
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }

#if !TARGET_OS_TV
    // Moonlight Bureau: coming back to the app reconnects to the PC session
    [MainFrameViewController bureauRequestResume];
#endif
    [self returnToMainFrame];
}

- (void)edgeSwiped {
    Log(LOG_I, @"User swiped to end stream");
    
    [self returnToMainFrame];
}

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    BureauDiagEvent(@"connected", @{@"ms": @([self bureauSinceStart])});
    [MainFrameViewController bureauNoteLastHostAlive];
    dispatch_async(dispatch_get_main_queue(), ^{
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
#if TARGET_OS_TV
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
#else
        // Accio PC: the text fades, the hearth stays until the picture arrives
        BureauFadeOut(BureauMotionQuick, ^{
            self->_stageLabel.alpha = 0;
            self->_tipLabel.alpha = 0;
            self->_bureauCancelButton.alpha = 0;
        }, ^(BOOL finished) {
            self->_stageLabel.hidden = YES;
            self->_tipLabel.hidden = YES;
        });
#endif
#if !TARGET_OS_TV
        [self bureauSyncCursorSoon];
        [MainFrameViewController bureauUpdateQuitShortcut:YES];
        [self bureauDiagSessionStarted];
        if ([MainFrameViewController bureauSessionInDataMode]) {
            [self bureauShowToast:@"Mode données : image à 60 i/s, consommation réduite"];
        }
#endif

        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
        if (self->_settings.statsOverlay) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
    });
}

// Ports named by Moonlight ("TCP 47984"…), one row each, with the red dot of a problem
static NSArray<NSArray<NSString *> *> *BureauPortRows(unsigned int portFlags) {
    char ports[512];
    LiStringifyPortFlags(portFlags, "\n", ports, sizeof(ports));
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    for (NSString *line in [([NSString stringWithUTF8String:ports] ?: @"") componentsSeparatedByString:@"\n"]) {
        NSString *port = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (port.length > 0) {
            [rows addObject:@[port, @"", @"bad"]];
        }
    }
    return rows;
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);
    BureauDiagEvent(@"stream_end", @{@"err": @(errorCode)});
    if (errorCode != 0) {
        BureauDiagAnomaly(@"stream_cut", [NSString stringWithFormat:@"Connexion coupée par une erreur (code %d).", errorCode]);
    }
    
#if TARGET_OS_TV
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
#else
    // Native errors and ports have no GameStream equivalent. Do not probe a
    // third-party Moonlight server or delay teardown to diagnose another protocol.
    unsigned int portFlags = 0;
    unsigned int portTestResults = ML_TEST_RESULT_INCONCLUSIVE;
#endif
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;

#if !TARGET_OS_TV
        BOOL justBack = self->_bureauForegroundAt != nil && -[self->_bureauForegroundAt timeIntervalSinceNow] < 20;
        if (errorCode != ML_ERROR_GRACEFUL_TERMINATION && (self->_bureauInBackground || justBack)) {
            Log(LOG_I, @"Moonlight Bureau: connection lost while away, reconnecting");
            [MainFrameViewController bureauRequestResume];
            [self returnToMainFrame];
            return;
        }
#endif
        
        NSString* title;
        NSString* message;
        NSArray<NSArray<NSString *> *> *rows = nil;
        BOOL retry = NO;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Réseau bloqué";
            message = @"Le réseau de l'iPhone bloque la connexion au PC : la session risque de ne pas marcher sur ce réseau.";
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Aucune image reçue";
                    message = @"Le PC n'envoie pas d'image. Vérifie son pare-feu.";
                    if (portFlags != 0) {
                        message = @"Le PC n'envoie pas d'image. Vérifie ces ports dans son pare-feu :";
                        rows = BureauPortRows(portFlags);
                    }
                    break;

                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Connexion trop faible";
                    message = @"L'image n'arrive plus. Baisse la qualité dans les réglages ou change de réseau.";
                    retry = YES;
                    break;

                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Session non démarrée";
                    message = @"Le PC n'a pas pu ouvrir la session. Ferme une vidéo protégée ouverte sur le PC, ou redémarre-le.";
                    retry = YES;
                    break;

                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Image impossible à encoder";
                    message = @"Le PC n'arrive plus à encoder l'image. Essaie une autre définition, ou désactive le HDR sur le PC.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Connexion interrompue";
                    message = [NSString stringWithFormat:@"La connexion au PC a été coupée. (code %@)", errorString];
                    retry = YES;
                    break;
                }
            }
        }
        
#if !TARGET_OS_TV
        self->_bureauFireOut = YES;
        if (self->_bureauHearth != nil) {
            [self->_bureauHearth bureauExtinguish];
        } else {
            [self bureauShowLostConnection];
        }
        BureauHaptic(BureauHapticError);
#endif
        BureauMessageCard* conTermAlert = [BureauMessageCard cardWithTitle:title message:message];
        conTermAlert.alwaysDark = YES;
        conTermAlert.rows = rows;
        if (retry) {
            [conTermAlert addButton:@"Reconnecter" style:BureauMessagePrimary handler:^{
                [self bureauReconnect];
            }];
        }
        [conTermAlert addButton:(retry ? @"Fermer" : @"OK") style:BureauMessageCancel handler:^{
            [self returnToMainFrame];
        }];
#if TARGET_OS_TV
        [self presentViewController:conTermAlert animated:YES completion:nil];
#else
        [self bureauPresentAfterFire:conTermAlert];
#endif
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    BureauDiagEvent(@"stage", @{@"n": [NSString stringWithUTF8String:stageName] ?: @"", @"ms": @([self bureauSinceStart])});
    dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_TV
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
#endif
    });
}

- (void) stageComplete:(const char*)stageName {
    BureauDiagEvent(@"stage_ok", @{@"n": [NSString stringWithUTF8String:stageName] ?: @"", @"ms": @([self bureauSinceStart])});
}

- (long long)bureauSinceStart {
    return _bureauStreamStart > 0 ? (long long)(([NSProcessInfo processInfo].systemUptime - _bureauStreamStart) * 1000) : -1;
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
    BureauDiagAnomaly(@"stage_fail", [NSString stringWithFormat:@"Étape de connexion « %s » échouée (code %d, ports %d).", stageName, errorCode, portTestFlags]);
    
#if TARGET_OS_TV
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);
#else
    unsigned int portTestResults = ML_TEST_RESULT_INCONCLUSIVE;
    portTestFlags = 0;
#endif

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
#if TARGET_OS_TV
        NSString* message = [NSString stringWithFormat:@"%s failed with error %d", stageName, errorCode];
#else
        self->_bureauFireOut = YES;
        [self->_bureauHearth bureauExtinguish];
        BureauHaptic(BureauHapticError);
        NSString* message = [NSString stringWithFormat:@"La connexion au PC a échoué à l'étape « %@ ». (code %d)", BureauStageName(stageName), errorCode];
#endif
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nLe réseau de l'iPhone bloque la connexion au PC : essaie un autre réseau ou l'accès partout."];
        }
        NSArray<NSArray<NSString *> *> *rows = nil;
        if (portTestFlags != 0) {
            message = [message stringByAppendingString:@"\n\nPorts à vérifier dans le pare-feu du PC :"];
            rows = BureauPortRows(portTestFlags);
        }

        BureauMessageCard* alert = [BureauMessageCard cardWithTitle:@"Connexion impossible" message:message];
        alert.alwaysDark = YES;
        alert.rows = rows;
        [alert addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
            [self bureauReconnect];
        }];
        [alert addButton:@"Fermer" style:BureauMessageCancel handler:^{
            [self returnToMainFrame];
        }];
#if TARGET_OS_TV
        [self presentViewController:alert animated:YES completion:nil];
#else
        [self bureauPresentAfterFire:alert];
#endif
    });

    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    BureauDiagAnomaly(@"launch_fail", [NSString stringWithFormat:@"Lancement refusé : %@", message]);

    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        self->_bureauFireOut = YES;
        [self->_bureauHearth bureauExtinguish];
        BureauHaptic(BureauHapticError);
#endif
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        BOOL silent = [message hasPrefix:@"Le PC ne répond pas"];
        BureauMessageCard* alert = [BureauMessageCard cardWithTitle:(silent ? @"PC injoignable" : @"Session refusée") message:message];
        alert.alwaysDark = YES;
        if ([message containsString:@"n'est plus appairé"]) {
            alert.hearth = BureauFlameUnpaired;
        }
        if (silent) {
            [alert addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
                [self bureauReconnect];
            }];
        }
        [alert addButton:(silent ? @"Fermer" : @"OK") style:BureauMessageCancel handler:^{
            [self returnToMainFrame];
        }];
#if TARGET_OS_TV
        [self presentViewController:alert animated:YES completion:nil];
#else
        [self bureauPresentAfterFire:alert];
#endif
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);
    BureauDiagEvent(@"conn", @{@"s": @(status)});
    if (status == CONN_STATUS_POOR) {
        BureauDiagAnomaly(@"conn_poor", @"Moonlight signale une connexion de mauvaise qualité.");
    }

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        // Accio PC: nothing written over the PC; the flame of the round button lowers meanwhile
        [self bureauSetWeakFire:(status == CONN_STATUS_POOR)];
        if ((YES)) {
            return;
        }
#endif
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Slow connection to PC\nReduce your bitrate"];
                }
                else {
                    [self updateOverlayText:@"Poor connection to PC"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

#if !TARGET_OS_TV
#pragma mark Opening transition (BureauHearthTransitionTarget)

- (CGRect)bureauHearthFrameInView:(UIView *)view {
    if (_bureauHearth == nil || _bureauHearth.superview == nil) {
        return CGRectNull;
    }
    [self.view layoutIfNeeded];
    return [_bureauHearth convertRect:_bureauHearth.bounds toView:view];
}

// Where the hearth sits, also once the picture is there (the session flies back from there): the
// place its constraints give it, 96 pt or at most 28 % of the height, just above the centre
- (CGRect)bureauHearthPlaceInView:(UIView *)view {
    if (_bureauHearth != nil && _bureauHearth.superview != nil) {
        return [self bureauHearthFrameInView:view];
    }
    CGRect bounds = self.view.bounds;
    CGFloat side = MIN(96, bounds.size.height * 0.28);
    CGRect place = CGRectMake(CGRectGetMidX(bounds) - side / 2, CGRectGetMidY(bounds) - 18 - side / 2, side, side);
    return [self.view convertRect:place toView:view];
}

- (BOOL)bureauFireIsOut {
    return _bureauFireOut;
}

// Hidden while the hearth flies from the PC's row: the text, the round button and the tip. Shown
// again: they fade in once it has landed.
- (void)bureauSetControlsHidden:(BOOL)hidden {
    if (hidden) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(bureauFabSleep) object:nil];
        [_bureauFab.layer removeAllAnimations];
        [_tipLabel.layer removeAllAnimations];
        [_stageLabel.layer removeAllAnimations];
        _bureauFab.alpha = 0;
        _tipLabel.alpha = 0;
        _stageLabel.alpha = 0;
        return;
    }
    BureauFadeIn(BureauMotionMedium, ^{
        self->_stageLabel.alpha = 1;
        self->_tipLabel.alpha = 1;
    }, nil);
    [self bureauFabWake];
}

// Accio PC: the hearth flying from the PC's row has landed in this one
- (void)bureauHearthLand {
    [_bureauHearth bureauLand];
}

// Touching the hearth while waiting stokes the fire (nothing else)
- (void)bureauStokeFire {
    [_bureauHearth bureauStoke];
}

// Long wait (8 s without the picture): the fire slowly whirls and a way out appears
- (void)bureauLongWait {
    if (_bureauHearth == nil || _bureauFirstFrameSeen || _bureauCancelButton != nil || self.view.window == nil) {
        return;
    }
    [_bureauHearth bureauSetWhirl:YES];
    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:@"Annuler" forState:UIControlStateNormal];
    cancel.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [cancel setTitleColor:[UIColor colorWithWhite:1 alpha:0.8] forState:UIControlStateNormal];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    [cancel addTarget:self action:@selector(bureauCancelConnection) forControlEvents:UIControlEventTouchUpInside];
    cancel.alpha = 0;
    [self.view addSubview:cancel];
    [NSLayoutConstraint activateConstraints:@[
        [cancel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [cancel.topAnchor constraintEqualToAnchor:_stageLabel.bottomAnchor constant:22],
        [cancel.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    _bureauCancelButton = cancel;
    BureauFadeIn(BureauMotionMedium, ^{
        cancel.alpha = 1;
    }, nil);
}

- (void)bureauCancelConnection {
    BureauHaptic(BureauHapticTap);
    [self bureauDropCancel];
    [MainFrameViewController bureauCancelResume];
    [self returnToMainFrame];
}

- (void)bureauDropCancel {
    UIButton *cancel = _bureauCancelButton;
    _bureauCancelButton = nil;
    if (cancel != nil) {
        BureauFadeOut(BureauMotionQuick, ^{
            cancel.alpha = 0;
        }, ^(BOOL finished) {
            [cancel removeFromSuperview];
        });
    }
}

// First picture: the flame of the hearth opens onto the PC, the same flame as the icon and the
// opening (BureauFlamePortal)
- (void)bureauRevealPictureFrom:(BureauHearthView *)hearth {
    UIView *veil = _bureauVeil;
    _bureauVeil = nil;
    if (veil == nil) {
        return;
    }
    if (UIAccessibilityIsReduceMotionEnabled() || veil.window == nil || hearth == nil || hearth.window == nil) {
        BureauFade(0.3, ^{
            veil.alpha = 0;
        }, ^(BOOL finished) {
            [veil removeFromSuperview];
        });
        return;
    }
    CGPoint base = [hearth flameBaseInView:veil];
    CGFloat scale = [hearth flameScale];
    [hearth bureauHideFlame];
    [BureauFlamePortal openHoleInVeil:veil smallBase:base smallScale:scale duration:0.55 completion:^{
        [veil removeFromSuperview];
    }];
}

// Connection lost during the session (not chosen): the picture dims, a small fire turns red,
// sputters and dies down; the alert comes after
- (void)bureauShowLostConnection {
    if (self.view.window == nil) {
        return;
    }
    UIView *dim = [[UIView alloc] initWithFrame:self.view.bounds];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    dim.backgroundColor = [BureauHearth() colorWithAlphaComponent:0.78];
    dim.userInteractionEnabled = NO;
    dim.alpha = 0;
    [self.view addSubview:dim];
    CGFloat side = MIN(76, self.view.bounds.size.height * 0.24);
    BureauHearthView *hearth = [[BureauHearthView alloc] initWithFrame:CGRectMake(0, 0, side, side)];
    hearth.center = CGPointMake(CGRectGetMidX(dim.bounds), CGRectGetMidY(dim.bounds) - 18);
    hearth.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                              UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [dim addSubview:hearth];
    BureauFadeIn(BureauMotionMedium, ^{
        dim.alpha = 1;
    }, nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [hearth bureauExtinguish];
    });
}

// The fire tells it first (red, then an ember), the alert comes after
- (void)bureauPresentAfterFire:(UIViewController *)alert {
    // The haptic went with the fire; the words come once it is out (0.62 s), after a breath
    BureauPresentMessage(self, alert, BureauMotionAfterFireOut, BureauHapticNone);
}

#endif

- (void) videoContentShown {
#if !TARGET_OS_TV
    // The flame of the hearth opens onto the PC
    if (_bureauHearth != nil || _bureauVeil != nil) {
        BureauHearthView *hearth = _bureauHearth;
        _bureauHearth = nil;
        [self bureauRevealPictureFrom:hearth];
        [hearth bureauIgnite];
        BureauHaptic(BureauHapticLand);
    }
    [self bureauDropCancel];
#endif
    if (!_bureauFirstFrameSeen) {
        _bureauFirstFrameSeen = YES;
        long long ms = [self bureauSinceStart];
        BureauDiagEvent(@"first_frame", @{@"ms": @(ms)});
        BureauDiagStat(@"first_frame_ms", ms);
        if (ms > 8000) {
            BureauDiagAnomaly(@"slow_start", [NSString stringWithFormat:@"Première image après %.1f s.", ms / 1000.0]);
        }
    }
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
// All edges: a swipe from an edge (home at the bottom, notifications at the top) first goes to
// the PC as a mouse move; the system gesture needs a second swipe. Moonlight Bureau: this only
// works since the navigation and reveal controllers forward it to this screen (end of file).
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

// Moonlight Bureau: the stream follows the phone (portrait or landscape, like Chrome Remote
// Desktop), or stays locked in the orientation chosen with the toolbar's lock button.
static NSString *const BUREAU_ORIENTATION_LOCK_KEY = @"MoonlightBureauOrientationLock";

- (UIInterfaceOrientationMask)bureauOrientationLock {
    return (UIInterfaceOrientationMask)[[NSUserDefaults standardUserDefaults] integerForKey:BUREAU_ORIENTATION_LOCK_KEY];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIInterfaceOrientationMask lock = [self bureauOrientationLock];
    return lock != 0 ? lock : UIInterfaceOrientationMaskAllButUpsideDown;
}

- (void)bureauApplyOrientationLock {
    UIInterfaceOrientationMask lock = [self bureauOrientationLock];
    [self bureauSetIcon:_bureauRotationButton symbol:(lock != 0 ? @"lock.rotation" : @"lock.rotation.open")
                   tint:(lock != 0 ? UIColor.systemYellowColor : UIColor.whiteColor)];
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        [self.navigationController setNeedsUpdateOfSupportedInterfaceOrientations];
        if (lock != 0) {
            UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:lock];
            [self.view.window.windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:nil];
        }
    }
}

// Lock in the current orientation, or unlock
- (void)bureauToggleOrientationLock {
    UIInterfaceOrientationMask lock = 0;
    if ([self bureauOrientationLock] == 0) {
        UIInterfaceOrientation current = self.view.window.windowScene.interfaceOrientation;
        lock = UIInterfaceOrientationIsPortrait(current) ? UIInterfaceOrientationMaskPortrait : UIInterfaceOrientationMaskLandscape;
    }
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)lock forKey:BUREAU_ORIENTATION_LOCK_KEY];
    [self bureauApplyOrientationLock];
    [self bureauShowToast:(lock != 0 ? @"Orientation verrouillée" : @"Orientation libre")
                     icon:(lock != 0 ? @"lock.rotation" : @"lock.rotation.open") fromCenter:NO];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [_scrollView setZoomScale:1.0 animated:NO];
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self bureauFitStreamView];
    }];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self bureauFitStreamView];
    [self bureauUpdateKeyboardOverlap];
}

- (void)bureauKeyboardChanged:(NSNotification *)notification {
    [self bureauUpdateKeyRowButton];
    CGRect screenFrame = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    UIScreen *screen = self.view.window.screen ?: UIScreen.mainScreen;
    CGRect frame = [self.view convertRect:screenFrame fromCoordinateSpace:screen.coordinateSpace];
    // Shown = on screen with a real height (an undocked/floating or hidden keyboard does not count)
    _bureauKeyboardShown = frame.size.height > 60 && CGRectGetMinY(frame) < self.view.bounds.size.height - 1
                           && CGRectGetMaxY(frame) >= self.view.bounds.size.height - 1;
    _bureauKeyboardFrame = frame;
    [self bureauWithKeyboardAnimation:notification changes:^{
        [self bureauUpdateKeyboardOverlap];
    }];
}

// As Chrome Remote Desktop (host_view_controller.mm), the desktop slides with the keyboard
// itself: same duration and curve, instead of jumping once the keyboard is in place
- (void)bureauWithKeyboardAnimation:(NSNotification *)notification changes:(void (^)(void))changes {
    double duration = [notification.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    NSInteger curve = [notification.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    if (duration <= 0) {
        changes();
        return;
    }
    [UIView animateWithDuration:duration
                          delay:0
                        options:((UIViewAnimationOptions)curve << 16) | UIViewAnimationOptionBeginFromCurrentState
                     animations:changes
                     completion:nil];
}

- (void)bureauKeyboardHidden:(NSNotification *)notification {
    [self bureauUpdateKeyRowButton];
    _bureauKeyboardShown = NO;
    [self bureauWithKeyboardAnimation:notification changes:^{
        [self bureauUpdateKeyboardOverlap];
    }];
}

// Part of the screen covered by the iOS keyboard and, when shown, the composer above it
- (void)bureauUpdateKeyboardOverlap {
    if (_scrollView == nil || _settings.absoluteTouchMode) {
        return;
    }
    CGFloat overlap = 0;
    if (_bureauKeyboardShown) {
        CGFloat top = CGRectGetMinY(_bureauKeyboardFrame);
        if (_bureauComposer != nil && !_bureauComposer.hidden) {
            top = MIN(top, _bureauComposer.frame.origin.y);
        }
        overlap = MAX(0, CGRectGetMaxY([_scrollView convertRect:_scrollView.bounds toView:self.view]) - top);
    }
    if (fabs(overlap - _bureauKeyboardOverlap) < 0.5) {
        return;
    }
    _bureauKeyboardOverlap = overlap;
    UIEdgeInsets insets = _scrollView.contentInset;
    insets.bottom = overlap;
    _scrollView.contentInset = insets;
    [self bureauCenterOnCursor];
}

// Area of the picture: whole screen ("whole screen" mode), or the safe area ("visible edges":
// clear of the Dynamic Island, the rounded corners and the home indicator, so every edge of
// the PC is visible). The stream resolution has the same shape as this area.
- (CGRect)bureauPictureArea {
    CGSize full = [DataManager bureauFullScreenSize];
    if (self.streamConfig.width >= (int)full.width && self.streamConfig.height >= (int)full.height) {
        return self.view.bounds;
    }
    CGRect safe = UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
    return safe.size.width > 100 && safe.size.height > 100 ? safe : self.view.bounds;
}

// Stream view = picture area at zoom 1 (the scroll view was sized once at creation)
- (void)bureauFitStreamView {
    CGRect area = [self bureauPictureArea];
    if (_scrollView == nil) {
        _streamView.frame = area;
        return;
    }
    if (!CGRectEqualToRect(_scrollView.frame, area)) {
        _scrollView.frame = area;
    }
    CGSize size = _scrollView.bounds.size;
    if (_scrollView.zoomScale <= 1.001f &&
        (!CGSizeEqualToSize(_streamView.frame.size, size) || !CGSizeEqualToSize(_scrollView.contentSize, size))) {
        // New size (rotation): whole desktop on screen, no leftover offset from the other
        // orientation, then follow the cursor again if the keyboard covers part of it
        _streamView.frame = CGRectMake(0, 0, size.width, size.height);
        _scrollView.contentSize = size;
        _scrollView.contentOffset = CGPointZero;
        [_streamView setNeedsLayout];
        // Positions of the other orientation: none left to show
        _bureauTrailCount = 0;
        _bureauViewCursor = _bureauCursor;
        [self bureauCenterOnCursor];
    }
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

#if !TARGET_OS_TV
#pragma mark - Moonlight Bureau toolbar
// Translucent toolbar in the spirit of Chrome Remote Desktop: a small handle at the top
// shows/hides it, it hides itself after a few seconds unless pinned. It gives a text
// composer above the iOS keyboard (accents, dictation and autocorrect are composed on the
// phone and sent as Unicode, so the PC keyboard layout and dead keys don't matter), common
// keys and shortcuts, paste from the iPhone, zoom reset and disconnect.

static const short BUREAU_VK_BACK = 0x08, BUREAU_VK_TAB = 0x09, BUREAU_VK_RETURN = 0x0D,
                   BUREAU_VK_ESCAPE = 0x1B, BUREAU_VK_LEFT = 0x25, BUREAU_VK_UP = 0x26,
                   BUREAU_VK_RIGHT = 0x27, BUREAU_VK_DOWN = 0x28, BUREAU_VK_DELETE = 0x2E,
                   BUREAU_VK_LWIN = 0x5B, BUREAU_VK_LSHIFT = 0xA0, BUREAU_VK_LCONTROL = 0xA2,
                   BUREAU_VK_LMENU = 0xA4, BUREAU_VK_V = 0x56, BUREAU_VK_C = 0x43;
static NSString *const BUREAU_KEYROW_FOLDED_KEY = @"MoonlightBureauKeyRowFolded";

- (UIButton *)bureauButtonWithSymbol:(NSString *)symbol title:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    if (symbol != nil) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium];
        [button setImage:[UIImage systemImageNamed:symbol withConfiguration:config] forState:UIControlStateNormal];
    }
    if (title != nil && symbol == nil) {
        [button setTitle:title forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    }
    button.accessibilityLabel = title;
    button.tintColor = UIColor.whiteColor;
    [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    // 10 pt each side of a title. Deprecated since iOS 15 for buttons without UIButtonConfiguration,
    // still applied to them; a configuration would change the look of the whole toolbar
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    button.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
#pragma clang diagnostic pop
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintEqualToConstant:40].active = YES;
    [button.widthAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    return button;
}

- (void)bureauFabWake {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(bureauFabSleep) object:nil];
    BureauFadeIn(BureauMotionQuick, ^{
        self->_bureauFab.alpha = 1;
        self->_bureauKeyRowButton.alpha = 1;
    }, nil);
    [self performSelector:@selector(bureauFabSleep) withObject:nil afterDelay:4];
}

- (void)bureauFabSleep {
    BureauFade(BureauMotionMedium, ^{
        self->_bureauFab.alpha = 0.4;
        self->_bureauKeyRowButton.alpha = 0.6;
    }, nil);
}

// Accio PC: pressing the round button sinks it a little, it springs back
- (void)bureauFabPressed {
    if (UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    [UIView animateWithDuration:BureauMotionPress delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        self->_bureauFab.transform = CGAffineTransformMakeScale(0.9, 0.9);
    } completion:^(BOOL finished) {
        // Back in place without bouncing
        BureauSpring(BureauMotionMedium, ^{
            self->_bureauFab.transform = CGAffineTransformIdentity;
        }, nil);
    }];
}

// Poor connection: the flame of the round button lowers while it lasts (said once in words)
- (void)bureauSetWeakFire:(BOOL)weak {
    if (_bureauFab == nil || weak == _bureauWeakFire) {
        return;
    }
    _bureauWeakFire = weak;
    UIImage *glyph = BureauFlameGlyph(22, weak ? 0.62 : 1);
    [UIView transitionWithView:_bureauFab duration:BureauMotionMedium options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:^{
        UIButtonConfiguration *config = self->_bureauFab.configuration;
        if (config != nil) {
            config.image = glyph;
            self->_bureauFab.configuration = config;
        } else {
            [self->_bureauFab setImage:glyph forState:UIControlStateNormal];
        }
    } completion:nil];
    if (weak && !_bureauWeakToldOnce) {
        _bureauWeakToldOnce = YES;
        [self bureauShowToast:@"Connexion faible" icon:@"wifi.exclamationmark" fromCenter:NO];
    }
}

// What leaves for the PC (pasted text, sent text) rises and dissolves into the picture
- (void)bureauSendFlight:(NSString *)text fromComposer:(BOOL)fromComposer {
    if (UIAccessibilityIsReduceMotionEnabled() || self.view.window == nil || text.length == 0) {
        return;
    }
    NSString *shown = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (shown.length > 42) {
        shown = [[shown substringToIndex:40] stringByAppendingString:@"…"];
    }
    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:BureauGlass()];
    pill.layer.cornerRadius = 16;
    pill.clipsToBounds = YES;
    pill.userInteractionEnabled = NO;
    UILabel *label = [[UILabel alloc] init];
    label.text = shown;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    [label sizeToFit];
    CGFloat width = MIN(label.bounds.size.width, self.view.bounds.size.width - 80);
    CGSize size = CGSizeMake(width + 28, label.bounds.size.height + 16);
    pill.frame = CGRectMake(0, 0, size.width, size.height);
    label.frame = CGRectMake(14, 8, width, size.height - 16);
    [pill.contentView addSubview:label];
    CGPoint start;
    if (fromComposer && _bureauComposer != nil && !_bureauComposer.hidden) {
        CGRect composer = _bureauComposer.frame;
        start = CGPointMake(CGRectGetMidX(composer), CGRectGetMinY(composer) - size.height / 2 - 6);
    } else {
        CGFloat bottom = self.view.bounds.size.height - self.view.safeAreaInsets.bottom;
        if (_bureauKeyboardShown) {
            bottom = MIN(bottom, CGRectGetMinY(_bureauKeyboardFrame));
        }
        start = CGPointMake(CGRectGetMidX(self.view.bounds), bottom - 70);
    }
    CGRect area = [self bureauPictureArea];
    CGPoint end = CGPointMake(CGRectGetMidX(area), CGRectGetMidY(area) - area.size.height * 0.1);
    pill.center = start;
    pill.alpha = 0;
    [self.view addSubview:pill];
    [UIView animateKeyframesWithDuration:0.7 delay:0 options:UIViewKeyframeAnimationOptionCalculationModeCubic animations:^{
        [UIView addKeyframeWithRelativeStartTime:0 relativeDuration:0.18 animations:^{
            pill.alpha = 1;
        }];
        [UIView addKeyframeWithRelativeStartTime:0.15 relativeDuration:0.85 animations:^{
            pill.center = end;
            pill.transform = CGAffineTransformMakeScale(0.55, 0.55);
        }];
        [UIView addKeyframeWithRelativeStartTime:0.55 relativeDuration:0.45 animations:^{
            pill.alpha = 0;
        }];
    } completion:^(BOOL finished) {
        [pill removeFromSuperview];
    }];
}

// While zooming: "×2,5" at the top, gone a moment after the fingers stop
- (void)bureauShowZoomLevel {
    if (_bureauZoomPill == nil) {
        UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:BureauGlass()];
        pill.layer.cornerRadius = 15;
        pill.clipsToBounds = YES;
        pill.userInteractionEnabled = NO;
        pill.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *label = [[UILabel alloc] init];
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [pill.contentView addSubview:label];
        [self.view addSubview:pill];
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:pill.contentView.leadingAnchor constant:12],
            [label.trailingAnchor constraintEqualToAnchor:pill.contentView.trailingAnchor constant:-12],
            [label.topAnchor constraintEqualToAnchor:pill.contentView.topAnchor constant:6],
            [label.bottomAnchor constraintEqualToAnchor:pill.contentView.bottomAnchor constant:-6],
            [pill.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [pill.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        ]];
        pill.alpha = 0;
        _bureauZoomPill = pill;
        _bureauZoomLabel = label;
    }
    static NSNumberFormatter *format;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        format = [[NSNumberFormatter alloc] init];
        format.locale = [NSLocale localeWithLocaleIdentifier:@"fr_FR"];
        format.minimumFractionDigits = 0;
        format.maximumFractionDigits = 1;
    });
    _bureauZoomLabel.text = [NSString stringWithFormat:@"×%@", [format stringFromNumber:@(_scrollView.zoomScale)] ?: @"1"];
    [self.view bringSubviewToFront:_bureauZoomPill];
    UIView *pill = _bureauZoomPill;
    if (pill.alpha < 1) {
        BureauFadeIn(BureauMotionQuick, ^{
            pill.alpha = 1;
        }, nil);
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(bureauHideZoomLevel) object:nil];
    [self performSelector:@selector(bureauHideZoomLevel) withObject:nil afterDelay:0.9];
}

- (void)bureauHideZoomLevel {
    UIView *pill = _bureauZoomPill;
    BureauFadeOut(BureauMotionQuick, ^{
        pill.alpha = 0;
    }, nil);
}

- (void)setupBureauToolbar {
    // Like Chrome Remote Desktop (remoting/ios/app/host_view_controller.mm): one small round
    // button in a bottom corner, which rides above the keyboard; everything else is in its menu,
    // so almost nothing covers the PC screen. Side (left/right) chosen in the menu, remembered.
    _bureauFab = [UIButton buttonWithType:UIButtonTypeSystem];
    _bureauFab.translatesAutoresizingMaskIntoConstraints = NO;
    // Accio PC: the flame of the icon instead of the three dots
    [_bureauFab setImage:BureauFlameGlyph(22, 1) forState:UIControlStateNormal];
    _bureauFab.tintColor = UIColor.whiteColor;
    _bureauFab.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.55];
    _bureauFab.layer.cornerRadius = 22;
    _bureauFab.layer.borderWidth = 0.5;
    _bureauFab.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.25].CGColor;
    _bureauFab.accessibilityLabel = @"Menu";
    __weak typeof(self) weakSelf = self;
    // Built at each opening, so every title says the current state
    _bureauFab.menu = [UIMenu menuWithChildren:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        StreamFrameViewController *strongSelf = weakSelf;
        completion(strongSelf != nil ? [strongSelf bureauMenuElements] : @[]);
    }]]];
    _bureauFab.showsMenuAsPrimaryAction = YES;
    if (@available(iOS 16.0, *)) {
        _bureauFab.preferredMenuElementOrder = UIContextMenuConfigurationElementOrderFixed;
    }
    if (@available(iOS 26.0, *)) {
        UIButtonConfiguration *glass = [UIButtonConfiguration glassButtonConfiguration];
        glass.image = BureauFlameGlyph(22, 1);
        glass.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        glass.baseForegroundColor = UIColor.whiteColor;
        _bureauFab.configuration = glass;
        _bureauFab.backgroundColor = nil;
        _bureauFab.layer.borderWidth = 0;
    }
    // Fades after a few seconds without use, so it hides less of the PC; back at the first touch
    [_bureauFab addTarget:self action:@selector(bureauFabWake) forControlEvents:UIControlEventTouchDown];
    [_bureauFab addTarget:self action:@selector(bureauFabPressed) forControlEvents:UIControlEventTouchDown];
    [self.view addSubview:_bureauFab];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    _bureauFabLeft = [_bureauFab.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12];
    _bureauFabRight = [_bureauFab.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12];
    [NSLayoutConstraint activateConstraints:@[
        [_bureauFab.widthAnchor constraintEqualToConstant:44],
        [_bureauFab.heightAnchor constraintEqualToConstant:44],
        // Above the keyboard (and its key row) when it is open, else above the home bar
        [_bureauFab.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-12],
    ]];
    [self bureauPlaceFab];
    [self bureauFabWake];

    [self setupBureauKeyInput];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauToggleKeyboard)
                                                 name:@"MoonlightBureauToggleKeyboard" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauDragStarted)
                                                 name:@"MoonlightBureauDragStarted" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauDragEnded)
                                                 name:@"MoonlightBureauDragEnded" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauNetworkCostChanged)
                                                 name:@"MoonlightBureauNetworkCostChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauStopForQuit)
                                                 name:@"MoonlightBureauStopStreamForQuit" object:nil];

    // Phone-side mute, remembered between sessions
    BureauSetAudioMuted([[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_MUTED_KEY]);
    [self bureauRefreshMuteTile];

    // Data counter: first reading = starting point, then saved every 15 s and at the end
    [self bureauFlushDataUsage];
    _bureauDataTimer = [NSTimer scheduledTimerWithTimeInterval:15 target:self selector:@selector(bureauFlushDataUsage) userInfo:nil repeats:YES];

    // Two-finger drag = mouse wheel (vertical and horizontal), measured on screen
    UIPanGestureRecognizer *wheel = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(bureauWheel:)];
    wheel.minimumNumberOfTouches = 2;
    wheel.maximumNumberOfTouches = 2;
    wheel.cancelsTouchesInView = NO;
    wheel.delaysTouchesBegan = NO;
    wheel.delaysTouchesEnded = NO;
    wheel.delegate = (id<UIGestureRecognizerDelegate>)self;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauTouchBegan:)
                                                 name:@"MoonlightBureauTouchBegan" object:nil];
    // Keyboard position from iOS's own notifications (Apple: UIKeyboardWillChangeFrame /
    // UIKeyboardWillHide). keyboardLayoutGuide kept a height without any keyboard (home bar,
    // notch), so the desktop moved up with an empty strip and followed the mouse.
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauKeyboardChanged:)
                                                 name:UIKeyboardWillChangeFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauKeyboardHidden:)
                                                 name:UIKeyboardWillHideNotification object:nil];
    if (!_settings.absoluteTouchMode) {
        // A UIView created in code accepts a single finger by default (multipleTouchEnabled = NO):
        // the second finger never reached the stream view, so neither this wheel nor the old
        // two-finger scroll could work. The recognizer sits on the scroll view (multi-touch).
        _streamView.multipleTouchEnabled = YES;
        _scrollView.multipleTouchEnabled = YES;
        // The scroll view's own pinch started on any two-finger move and dragged / rubber-banded
        // the whole image while scrolling. Zoom is done by bureauWheel: instead, only when the
        // fingers clearly spread apart or come together, pivoting on the cursor.
        _scrollView.pinchGestureRecognizer.enabled = NO;
        _scrollView.bouncesZoom = NO;
        [(_scrollView ?: _streamView) addGestureRecognizer:wheel];
    }

    [self setupBureauComposer];
    [self bureauApplyOrientationLock];
}

- (UIButton *)bureauDisconnectButton {
    UIButton *button = [self bureauButtonWithSymbol:@"xmark.circle.fill" title:@"Déconnecter" action:@selector(bureauDisconnect)];
    button.tintColor = UIColor.systemRedColor;
    return button;
}

- (void)bureauSetIcon:(UIButton *)button symbol:(NSString *)symbol tint:(UIColor *)tint {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium];
    [button setImage:[UIImage systemImageNamed:symbol withConfiguration:config] forState:UIControlStateNormal];
    button.tintColor = tint;
}

#pragma mark Mute (phone only)

- (void)bureauToggleMute {
    BOOL muted = ![[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_MUTED_KEY];
    [[NSUserDefaults standardUserDefaults] setBool:muted forKey:BUREAU_MUTED_KEY];
    BureauSetAudioMuted(muted);
    [self bureauRefreshMuteTile];
    [self bureauShowToast:(muted ? @"Son coupé" : @"Son rétabli") icon:(muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill") fromCenter:NO];
}

- (void)bureauRefreshMuteTile {
    BOOL muted = [[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_MUTED_KEY];
    [self bureauSetIcon:_bureauMuteButton symbol:(muted ? @"speaker.slash.fill" : @"speaker.wave.2")
                   tint:(muted ? UIColor.systemRedColor : UIColor.whiteColor)];
    _bureauMuteButton.accessibilityLabel = muted ? @"Remettre le son sur l'iPhone" : @"Couper le son sur l'iPhone";
}

#pragma mark Data used

// What the phone really exchanged on its network interfaces while a session is open:
// cellular (pdp_ip*) and Wi-Fi (en*), received + sent, headers, error correction and
// VPN included. Tunnels (utun*, Tailscale) are skipped, their traffic is already counted
// on the real interface. Includes the little that other apps exchange during the session.
// The system counters are 32-bit: read every 15 s, so they cannot wrap twice in between.
- (void)bureauReadInterfaces:(unsigned long long *)cellular wifi:(unsigned long long *)wifi {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) {
        Log(LOG_W, @"Moonlight Bureau: getifaddrs failed (%d)", errno);
        return;
    }
    if (_bureauIfLast == nil) {
        _bureauIfLast = [NSMutableDictionary dictionary];
    }
    BOOL baseline = _bureauIfLast.count == 0;
    for (struct ifaddrs *ifa = list; ifa != NULL; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr == NULL || ifa->ifa_addr->sa_family != AF_LINK || ifa->ifa_data == NULL) {
            continue;
        }
        BOOL isCell = strncmp(ifa->ifa_name, "pdp_ip", 6) == 0;
        BOOL isWifi = strncmp(ifa->ifa_name, "en", 2) == 0;
        if (!isCell && !isWifi) {
            continue;
        }
        const struct if_data *d = (const struct if_data *)ifa->ifa_data;
        uint32_t now = d->ifi_ibytes + d->ifi_obytes; // wraps like the counters themselves
        NSString *name = [NSString stringWithUTF8String:ifa->ifa_name];
        NSNumber *last = _bureauIfLast[name];
        _bureauIfLast[name] = @(now);
        if (baseline || last == nil) {
            continue;
        }
        uint32_t delta = now - (uint32_t)last.unsignedIntValue;
        if (isCell) {
            *cellular += delta;
        } else {
            *wifi += delta;
        }
    }
    freeifaddrs(list);
}

// Saved per hour, 31 days kept: { hour: { "c": cellular, "w": wifi } }
- (void)bureauFlushDataUsage {
    unsigned long long cellular = 0, wifi = 0;
    [self bureauReadInterfaces:&cellular wifi:&wifi];
    if (cellular == 0 && wifi == 0) {
        return;
    }
    NSMutableDictionary *usage = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:BUREAU_DATA_KEY] mutableCopy] ?: [NSMutableDictionary dictionary];
    long long hour = (long long)floor([[NSDate date] timeIntervalSince1970] / 3600);
    NSString *key = [NSString stringWithFormat:@"%lld", hour];
    NSDictionary *old = usage[key];
    usage[key] = @{
        @"c": @([old[@"c"] unsignedLongLongValue] + cellular),
        @"w": @([old[@"w"] unsignedLongLongValue] + wifi),
    };
    for (NSString *k in usage.allKeys) {
        if (hour - [k longLongValue] > 31 * 24) {
            [usage removeObjectForKey:k];
        }
    }
    [[NSUserDefaults standardUserDefaults] setObject:usage forKey:BUREAU_DATA_KEY];
}

- (NSArray<NSArray<NSString *> *> *)bureauDataRows {
    [self bureauFlushDataUsage];
    NSDictionary *usage = [[NSUserDefaults standardUserDefaults] dictionaryForKey:BUREAU_DATA_KEY];
    long long hour = (long long)floor([[NSDate date] timeIntervalSince1970] / 3600);
    unsigned long long cell[3] = {0, 0, 0}, wifi[3] = {0, 0, 0};
    long long limits[3] = {24, 7 * 24, 30 * 24};
    for (NSString *k in usage) {
        long long age = hour - [k longLongValue];
        for (int i = 0; i < 3; i++) {
            if (age < limits[i]) {
                cell[i] += [usage[k][@"c"] unsignedLongLongValue];
                wifi[i] += [usage[k][@"w"] unsignedLongLongValue];
            }
        }
    }
    NSByteCountFormatter *f = [[NSByteCountFormatter alloc] init];
    f.countStyle = NSByteCountFormatterCountStyleDecimal;
    NSArray<NSString *> *periods = @[@"24 h", @"7 jours", @"30 jours"];
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        [rows addObject:@[periods[i], [f stringFromByteCount:(long long)cell[i]], [f stringFromByteCount:(long long)wifi[i]]]];
    }
    return rows;
}

- (void)bureauShowDataUsage {
    BureauMessageCard *alert = [BureauMessageCard cardWithTitle:@"Données consommées" message:nil];
    alert.symbol = @"chart.bar";
    alert.alwaysDark = YES;
    alert.rowsHeader = @[@"Réseau mobile", @"Wi-Fi"];
    alert.rows = [self bureauDataRows];
    [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
    // Over the sheet of the session settings when it is open
    BureauPresentMessage(self, alert, 0, BureauHapticNone);
}

#pragma mark Two-finger wheel

// One finger already drives the cursor: a second finger landing must not start the wheel or
// the zoom (the cursor and the view jumped)
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if ([gestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]] &&
        ((UIPanGestureRecognizer *)gestureRecognizer).minimumNumberOfTouches == 2 &&
        BureauTrackpadSingleFingerLock) {
        return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

static CGFloat BureauTouchDistance(UIGestureRecognizer *g) {
    if (g.numberOfTouches < 2) {
        return 0;
    }
    CGPoint a = [g locationOfTouch:0 inView:nil];
    CGPoint b = [g locationOfTouch:1 inView:nil];
    return hypot(a.x - b.x, a.y - b.y);
}

// Like Chrome Remote Desktop (remoting/client/ui/gesture_interpreter.cc): the finger movement
// is mapped to the desktop (divided by the zoom) and sent as wheel; after the fingers lift,
// the scroll goes on with a fling that slows down exponentially (time constant 250 ms).
static const CGFloat BUREAU_WHEEL_PER_POINT = 10;       // 120 = one notch every 12 points
static const CFTimeInterval BUREAU_SCROLL_FLING_T = 0.25;
static const CGFloat BUREAU_SCROLL_FLING_MIN = 40;       // points per second

- (void)bureauSendWheel:(CGPoint)screenDelta {
    CGFloat zoom = MAX(_scrollView.zoomScale, 1);
    CGFloat dy = screenDelta.y / zoom * BUREAU_WHEEL_PER_POINT + _bureauWheelRemainder.y;
    CGFloat dx = -screenDelta.x / zoom * BUREAU_WHEEL_PER_POINT + _bureauWheelRemainder.x;
    short vertical = (short)MAX(MIN(trunc(dy), 32767), -32767);
    short horizontal = (short)MAX(MIN(trunc(dx), 32767), -32767);
    _bureauWheelRemainder = CGPointMake(dx - horizontal, dy - vertical);
    if (vertical != 0) {
        AccioSendHighResScrollEvent(vertical);
    }
    if (horizontal != 0) {
        AccioSendHighResHScrollEvent(horizontal);
    }
}

- (void)bureauStopWheelFling {
    [_bureauWheelFling invalidate];
    _bureauWheelFling = nil;
}

// A new touch stops the wheel fling (and tells the trackpad not to click)
- (void)bureauTouchBegan:(NSNotification *)notification {
    if (_bureauWheelFling != nil) {
        [self bureauStopWheelFling];
        ((NSMutableDictionary *)notification.userInfo)[@"stopped"] = @YES;
    }
}

// The video size is known a moment after the first frame; until then the position is unknown
- (void)bureauSyncCursorSoon {
    if (_settings.absoluteTouchMode) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    for (NSNumber *delay in @[@0.3, @1.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            StreamFrameViewController *strongSelf = weakSelf;
            if (strongSelf != nil) {
                [strongSelf->_streamView bureauSyncCursor];
            }
        });
    }
}

- (void)bureauWheelFlingTick:(CADisplayLink *)link {
    CFTimeInterval now = link.timestamp;
    CFTimeInterval dt = MIN(now - _bureauWheelLastTick, 0.05);
    _bureauWheelLastTick = now;
    CGFloat decay = exp(-dt / BUREAU_SCROLL_FLING_T);
    // Distance covered during dt by v(t) = v0 * e^(-t/T)
    CGPoint step = CGPointMake(_bureauWheelVelocity.x * BUREAU_SCROLL_FLING_T * (1 - decay),
                               _bureauWheelVelocity.y * BUREAU_SCROLL_FLING_T * (1 - decay));
    _bureauWheelVelocity = CGPointMake(_bureauWheelVelocity.x * decay, _bureauWheelVelocity.y * decay);
    [self bureauSendWheel:step];
    if (hypot(_bureauWheelVelocity.x, _bureauWheelVelocity.y) < BUREAU_SCROLL_FLING_MIN) {
        [self bureauStopWheelFling];
    }
}

- (void)bureauWheel:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) {
        [self bureauStopWheelFling];
        _bureauWheelMode = 0;
        _bureauWheelStartDistance = BureauTouchDistance(pan);
        _bureauWheelStartZoom = _scrollView.zoomScale;
        _bureauWheelTravel = CGPointZero;
        _bureauWheelRemainder = CGPointZero;
        [pan setTranslation:CGPointZero inView:nil];
        return;
    }
    if (pan.state != UIGestureRecognizerStateChanged) {
        if (_bureauWheelMode == 2 && _scrollView.zoomScale < 1.1) {
            if (_scrollView.zoomScale > 1.001f) {
                BureauHaptic(BureauHapticSelection); // snaps back to 100 %
            }
            [_scrollView setZoomScale:1.0 animated:YES];
            [_scrollView setContentOffset:CGPointZero animated:YES];
        }
        if (_bureauWheelMode == 1) {
            if (pan.state == UIGestureRecognizerStateEnded) {
                CGPoint v = [pan velocityInView:nil];
                // Keep only the main direction, like the wheel itself
                v = fabs(v.y) >= fabs(v.x) ? CGPointMake(0, v.y) : CGPointMake(v.x, 0);
                if (hypot(v.x, v.y) > BUREAU_SCROLL_FLING_MIN * 4) {
                    _bureauWheelVelocity = v;
                    _bureauWheelFling = [CADisplayLink displayLinkWithTarget:self selector:@selector(bureauWheelFlingTick:)];
                    _bureauWheelLastTick = CACurrentMediaTime();
                    [_bureauWheelFling addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
                }
            }
        }
        _bureauWheelMode = 0;
        return;
    }
    CGPoint t = [pan translationInView:nil];
    [pan setTranslation:CGPointZero inView:nil];

    if (_bureauWheelMode == 0) {
        _bureauWheelTravel.x += t.x;
        _bureauWheelTravel.y += t.y;
        CGFloat travel = hypot(_bureauWheelTravel.x, _bureauWheelTravel.y);
        CGFloat spread = fabs(BureauTouchDistance(pan) - _bureauWheelStartDistance);
        // Zoom recognised after 18 points of spread (30 up to 0.8.3: it started late)
        if (spread > 18 && spread > travel * 1.5) {
            _bureauWheelMode = 2; // fingers move apart/together: zoom
            _bureauWheelStartDistance = BureauTouchDistance(pan); // no jump when zoom starts
        } else if (travel > 8 && travel > spread * 1.5) {
            _bureauWheelMode = 1; // fingers move together: wheel
            t = _bureauWheelTravel;
        } else {
            return; // nothing moves until the gesture is clear
        }
    }
    if (_bureauWheelMode == 2) {
        // Zoom = finger spread ratio, pivot on the cursor (the view follows it)
        CGFloat distance = BureauTouchDistance(pan);
        if (distance > 1 && _bureauWheelStartDistance > 1) {
            CGFloat target = _bureauWheelStartZoom * distance / _bureauWheelStartDistance;
            target = MAX(_scrollView.minimumZoomScale, MIN(_scrollView.maximumZoomScale, target));
            // Exactly the spread of the fingers, at every event (Chrome Remote Desktop: the
            // pinch's own scale, step after step). Up to 0.8.3 it went halfway there at each event
            // and only past 1 %: the zoom trailed behind the fingers in small steps. Under 0.1 %
            // (fingers held still), nothing: no trembling.
            if (fabs(target / _scrollView.zoomScale - 1) > 0.001) {
                [_scrollView setZoomScale:target animated:NO];
                [self bureauCenterOnCursor];
                [self bureauShowZoomLevel];
            }
        }
        return;
    }
    if (_bureauWheelMode != 1) {
        return;
    }
    // Main direction only, so a vertical scroll does not drift sideways
    [self bureauSendWheel:(fabs(t.y) >= fabs(t.x) ? CGPointMake(0, t.y) : CGPointMake(t.x, 0))];
}

- (void)setupBureauComposer {
    // Composer pinned on top of the iOS keyboard (keyboardLayoutGuide, iOS 15+), same look as
    // the toolbar (dark blur), one compact line that grows with the text up to 3 lines
    UIVisualEffectView *composer = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    composer.translatesAutoresizingMaskIntoConstraints = NO;
    composer.hidden = YES;
    _bureauComposer = composer;
    [self.view addSubview:_bureauComposer];

    UIButton *hideKeyboard = [self bureauButtonWithSymbol:@"keyboard.chevron.compact.down" title:@"Fermer le clavier" action:@selector(bureauHideComposer)];
    UIButton *backspace = [self bureauButtonWithSymbol:@"delete.left" title:@"Retour arrière sur le PC" action:@selector(bureauSendBackspace)];
    UIButton *enter = [self bureauButtonWithSymbol:@"return" title:@"Envoyer puis Entrée" action:@selector(bureauSendWithEnter)];
    UIButton *send = [self bureauButtonWithSymbol:@"paperplane.fill" title:@"Envoyer" action:@selector(bureauSendText)];
    send.tintColor = BureauAccentOnDark();

    _bureauTextView = [[UITextView alloc] init];
    _bureauTextView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    _bureauTextView.layer.cornerRadius = 17;
    _bureauTextView.layer.cornerCurve = kCACornerCurveContinuous;
    _bureauTextView.textColor = UIColor.whiteColor;
    _bureauTextView.tintColor = UIColor.whiteColor;
    _bureauTextView.font = [UIFont systemFontOfSize:16];
    _bureauTextView.keyboardAppearance = UIKeyboardAppearanceDark;
    _bureauTextView.scrollEnabled = YES;
    _bureauTextView.textContainerInset = UIEdgeInsetsMake(8, 10, 8, 10);
    _bureauTextView.textContainer.lineFragmentPadding = 0;
    _bureauTextView.delegate = (id<UITextViewDelegate>)self;
    if (@available(iOS 17.0, *)) {
        _bureauTextView.inlinePredictionType = UITextInlinePredictionTypeNo;
    }
    _bureauPlaceholder = [[UILabel alloc] init];
    _bureauPlaceholder.text = @"Texte à envoyer…";
    _bureauPlaceholder.textColor = [UIColor colorWithWhite:1 alpha:0.4];
    _bureauPlaceholder.font = [UIFont systemFontOfSize:16];
    _bureauPlaceholder.translatesAutoresizingMaskIntoConstraints = NO;
    [_bureauTextView addSubview:_bureauPlaceholder];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[hideKeyboard, _bureauTextView, backspace, enter, send]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 2;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [composer.contentView addSubview:row];

    // Fixed height that follows the text (a scrolling text view has no height of its own:
    // between a minimum and a maximum, Auto Layout gave it the maximum)
    _bureauTextHeight = [_bureauTextView.heightAnchor constraintEqualToConstant:34];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_bureauComposer.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_bureauComposer.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_bureauComposer.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [row.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:4],
        [row.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-4],
        [row.topAnchor constraintEqualToAnchor:composer.contentView.topAnchor constant:2],
        [row.bottomAnchor constraintEqualToAnchor:composer.contentView.bottomAnchor constant:-2],
        _bureauTextHeight,
        [_bureauPlaceholder.leadingAnchor constraintEqualToAnchor:_bureauTextView.leadingAnchor constant:10],
        [_bureauPlaceholder.centerYAnchor constraintEqualToAnchor:_bureauTextView.topAnchor constant:17],
    ]];
    [_bureauTextView setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
}

- (void)bureauFitComposerHeight {
    CGFloat width = _bureauTextView.bounds.size.width;
    if (width < 10) {
        return;
    }
    CGFloat fit = [_bureauTextView sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height;
    CGFloat height = MIN(MAX(ceil(fit), 34), 84); // 1 to 3 lines, then it scrolls
    if (fabs(_bureauTextHeight.constant - height) > 0.5) {
        _bureauTextHeight.constant = height;
        [self.view layoutIfNeeded];
        [self bureauUpdateKeyboardOverlap];
    }
}

#pragma mark Menu

- (void)bureauPlaceFab {
    BOOL left = [[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauFabLeft"];
    _bureauFabLeft.active = left;
    _bureauFabRight.active = !left;
}

- (UIAction *)bureauAction:(NSString *)title symbol:(NSString *)symbol handler:(void (^)(void))handler {
    return [self bureauAction:title image:(symbol != nil ? [UIImage systemImageNamed:symbol] : nil) handler:handler];
}

- (UIAction *)bureauAction:(NSString *)title image:(UIImage *)image handler:(void (^)(void))handler {
    return [UIAction actionWithTitle:title image:image identifier:nil handler:^(__kindof UIAction *action) {
        handler();
    }];
}

// First symbol name this iOS knows among `names` (newer names first)
- (NSString *)bureauSymbolName:(NSArray<NSString *> *)names {
    for (NSString *name in names) {
        if ([UIImage systemImageNamed:name] != nil) {
            return name;
        }
    }
    return names.lastObject;
}

- (UIImage *)bureauSymbol:(NSArray<NSString *> *)names {
    return [UIImage systemImageNamed:[self bureauSymbolName:names]];
}

// One icon per meaning, in the menu and in the key row: the iPhone's text to the PC, the PC's
// text to the iPhone, the PC's clipboard, writing with correction
- (NSArray<NSString *> *)bureauSymbolToPC {
    return @[@"iphone.and.arrow.right.outward", @"iphone.and.arrow.forward"];
}

- (NSArray<NSString *> *)bureauSymbolToPhone {
    return @[@"iphone.and.arrow.right.inward", @"arrow.down.doc"];
}

- (UIAction *)bureauShortcut:(NSString *)title symbol:(NSString *)symbol key:(short)vk modifiers:(char)modifiers {
    __weak typeof(self) weakSelf = self;
    return [self bureauAction:title symbol:symbol handler:^{
        BureauHaptic(BureauHapticKey);
        [weakSelf bureauSendKey:vk modifiers:modifiers];
    }];
}

// The round button's menu (0.1.0-alpha), after Apple's guidelines for menus: the most used first,
// related actions together and each group saying what it acts on, one row of buttons at the top,
// one icon per meaning, submenus one level deep, settings in a sheet of their own.
//   1. Putting text on the PC: keyboard, writing with correction, the iPhone's text (3 buttons)
//   2. "Sur le PC": copy, paste, cut, undo (Ctrl+C/V/X/Z), one row of icons
//   3. "Vers l'iPhone": the PC's selection, or the PC's clipboard as it is (no Ctrl+C: terminals)
//   4. 100 % zoom while zoomed, Windows shortcuts, the settings of the session
//   5. Disconnect
- (NSArray<UIMenuElement *> *)bureauMenuElements {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *menu = [NSMutableArray array];

    // 1. Putting text on the PC
    BOOL keyboardOpen = _bureauKeyInput.isFirstResponder;
    UIMenu *text = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
        // Names that say the difference (0.1.2-alpha): every key goes to the PC at once, or a text
        // written and corrected on the iPhone, sent in one go
        [self bureauAction:(keyboardOpen ? @"Fermer le clavier" : @"Clavier direct")
                    symbol:(keyboardOpen ? @"keyboard.chevron.compact.down" : @"keyboard")
                   handler:^{ [weakSelf bureauToggleKeyboard]; }],
        [self bureauAction:@"Rédiger…" symbol:@"square.and.pencil" handler:^{ [weakSelf bureauShowComposer]; }],
        // Two short lines in a large button, even with large text ("Coller de" / "l'iPhone"): a
        // longer title was cut ("Coller depuis l'iP...", 0.1.0-alpha)
        [self bureauAction:@"Coller de l'iPhone" image:[self bureauSymbol:[self bureauSymbolToPC]]
                   handler:^{ [weakSelf bureauPasteFromPhone]; }],
    ]];
    if (@available(iOS 16.0, *)) {
        text.preferredElementSize = UIMenuElementSizeMedium;
    }
    [menu addObject:text];

    // 2. Editing on the PC: four keys that go together, as icons
    NSArray<UIMenuElement *> *edit = @[
        [self bureauShortcut:@"Copier" symbol:@"doc.on.doc" key:'C' modifiers:MODIFIER_CTRL],
        [self bureauShortcut:@"Coller" symbol:@"doc.on.clipboard" key:'V' modifiers:MODIFIER_CTRL],
        [self bureauShortcut:@"Couper" symbol:@"scissors" key:'X' modifiers:MODIFIER_CTRL],
        [self bureauShortcut:@"Annuler" symbol:@"arrow.uturn.backward" key:'Z' modifiers:MODIFIER_CTRL],
    ];
    UIMenu *editing = nil;
    if (@available(iOS 17.0, *)) {
        editing = [UIMenu menuWithTitle:@"Sur le PC" image:nil identifier:nil
                                options:(UIMenuOptionsDisplayInline | UIMenuOptionsDisplayAsPalette) children:edit];
    } else {
        editing = [UIMenu menuWithTitle:@"Sur le PC" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:edit];
        if (@available(iOS 16.0, *)) {
            editing.preferredElementSize = UIMenuElementSizeSmall;
        }
    }
    [menu addObject:editing];

    // 3. Getting text to the iPhone
    [menu addObject:[UIMenu menuWithTitle:@"Vers l'iPhone" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
        [self bureauAction:@"Copier la sélection" image:[self bureauSymbol:[self bureauSymbolToPhone]]
                   handler:^{ [weakSelf bureauCopyFromPC:YES]; }],
        [self bureauAction:@"Copier le presse-papiers" image:[self bureauSymbol:@[@"clipboard", @"doc.text"]]
                   handler:^{ [weakSelf bureauCopyFromPC:NO]; }],
    ]]];

    // 4. The rest, one level down
    NSMutableArray<UIMenuElement *> *more = [NSMutableArray array];
    if (_scrollView.zoomScale > 1.01f) {
        [more addObject:[self bureauAction:@"Zoom 100 %" symbol:@"arrow.down.right.and.arrow.up.left" handler:^{ [weakSelf bureauResetZoom]; }]];
    }
    [more addObject:[self bureauShortcutsMenu]];
    [more addObject:[self bureauAction:@"Réglages de la session…" symbol:@"gearshape" handler:^{ [weakSelf bureauShowSessionSettings]; }]];
    [menu addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:more]];

    // 5. The way out
    UIAction *disconnect = [self bureauAction:@"Se déconnecter" symbol:@"xmark.circle" handler:^{ [weakSelf bureauDisconnect]; }];
    disconnect.attributes = UIMenuElementAttributesDestructive;
    [menu addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[disconnect]]];
    return menu;
}

// Windows shortcuts, one level down, grouped by what they act on: the windows, the text, the system
- (UIMenu *)bureauShortcutsMenu {
    UIMenu *windows = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
        [self bureauShortcut:@"Changer de fenêtre (Alt+Tab)" symbol:@"rectangle.on.rectangle" key:BUREAU_VK_TAB modifiers:MODIFIER_ALT],
        [self bureauShortcut:@"Afficher le bureau" symbol:@"menubar.dock.rectangle" key:'D' modifiers:MODIFIER_META],
        [self bureauShortcut:@"Fermer la fenêtre (Alt+F4)" symbol:@"xmark.square" key:0x73 modifiers:MODIFIER_ALT],
    ]];
    UIMenu *text = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
        [self bureauShortcut:@"Tout sélectionner" symbol:[self bureauSymbolName:@[@"selection.pin.in.out", @"checklist"]] key:'A' modifiers:MODIFIER_CTRL],
        [self bureauShortcut:@"Rechercher" symbol:@"magnifyingglass" key:'F' modifiers:MODIFIER_CTRL],
    ]];
    UIMenu *system = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
        [self bureauShortcut:@"Menu Démarrer" symbol:@"square.grid.2x2" key:BUREAU_VK_LWIN modifiers:0],
        [self bureauShortcut:@"Capture d'écran" symbol:@"camera.viewfinder" key:'S' modifiers:(MODIFIER_META | MODIFIER_SHIFT)],
        [self bureauShortcut:@"Gestionnaire des tâches" symbol:@"cpu" key:BUREAU_VK_ESCAPE modifiers:(MODIFIER_CTRL | MODIFIER_SHIFT)],
    ]];
    return [UIMenu menuWithTitle:@"Raccourcis Windows" image:[UIImage systemImageNamed:@"command"] identifier:nil options:0
                        children:@[windows, text, system]];
}

// The settings of the session, in a sheet over the PC picture
- (void)bureauShowSessionSettings {
    if (self.presentedViewController != nil) {
        return;
    }
    BureauSessionSettingsViewController *settings = [[BureauSessionSettingsViewController alloc] init];
    __weak typeof(self) weakSelf = self;
    settings.build = ^NSArray<NSDictionary *> *{
        StreamFrameViewController *strongSelf = weakSelf;
        return strongSelf != nil ? [strongSelf bureauSessionSettingsSections] : @[];
    };
    UINavigationController *sheet = [[UINavigationController alloc] initWithRootViewController:settings];
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    // Dark like the rest of the session, whatever the appearance of the phone
    sheet.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UISheetPresentationController *presentation = sheet.sheetPresentationController;
    presentation.detents = @[[UISheetPresentationControllerDetent mediumDetent], [UISheetPresentationControllerDetent largeDetent]];
    presentation.prefersGrabberVisible = YES;
    [self presentViewController:sheet animated:YES completion:nil];
}

// Rows of the sheet. Each block reads the state when it runs (nothing kept from the moment the
// sheet opened); what reconnects the session or asks first closes the sheet before.
- (NSArray<NSDictionary *> *)bureauSessionSettingsSections {
    __weak typeof(self) weakSelf = self;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL dataOn = [MainFrameViewController bureauSessionInDataMode];
    NSString *dataNote = !dataOn ? @"60 i/s, moins de données"
        : ([MainFrameViewController bureauDataModeChoice] > 0 ? @"Activé à la main" : @"Automatique en 4G/5G");
    NSMutableArray<NSDictionary *> *sections = [NSMutableArray arrayWithArray:@[
        @{@"h": @"Son et image",
          @"r": @[
              @{@"t": @"Son sur l'iPhone", @"k": @"switch", @"v": @(![defaults boolForKey:BUREAU_MUTED_KEY]),
                @"set": BureauSheetBlock(^(NSNumber *v) {
                    if ([v boolValue] == [[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_MUTED_KEY]) {
                        [weakSelf bureauToggleMute];
                    }
                })},
              @{@"t": @"Verrouiller l'orientation", @"k": @"switch", @"v": @([self bureauOrientationLock] != 0),
                @"set": BureauSheetBlock(^(NSNumber *v) {
                    if ([v boolValue] != ([weakSelf bureauOrientationLock] != 0)) {
                        [weakSelf bureauToggleOrientationLock];
                    }
                })},
              @{@"t": @"Image", @"k": @"menu", @"close": @YES,
                @"o": @[@[@"Bords visibles", @NO], @[@"Écran entier", @YES]],
                @"v": @([DataManager bureauImageIsFullScreen]),
                @"set": BureauSheetBlock(^(NSNumber *v) {
                    if ([v boolValue] != [DataManager bureauImageIsFullScreen]) {
                        [weakSelf bureauSwitchImageMode];
                    }
                })},
          ]},
        @{@"h": @"Réseau",
          @"r": @[
              @{@"t": @"Mode données", @"s": dataNote, @"k": @"switch", @"v": @(dataOn), @"close": @YES,
                @"set": BureauSheetBlock(^(NSNumber *v) {
                    BOOL on = [MainFrameViewController bureauSessionInDataMode];
                    if ([v boolValue] && !on) {
                        [weakSelf bureauEnableDataMode];
                    } else if (![v boolValue] && on) {
                        [weakSelf bureauAskDisableDataMode];
                    }
                })},
              @{@"t": @"Données consommées", @"k": @"action", @"more": @YES,
                @"run": BureauSheetBlock(^{ [weakSelf bureauShowDataUsage]; })},
          ]},
        @{@"h": @"Commandes",
          @"r": @[
              @{@"t": @"Bouton à gauche", @"k": @"switch", @"v": @([defaults boolForKey:@"MoonlightBureauFabLeft"]),
                @"set": BureauSheetBlock(^(NSNumber *v) {
                    StreamFrameViewController *strongSelf = weakSelf;
                    [[NSUserDefaults standardUserDefaults] setBool:[v boolValue] forKey:@"MoonlightBureauFabLeft"];
                    [strongSelf bureauPlaceFab];
                    BureauSpring(BureauMotionStandard, ^{
                        [strongSelf.view layoutIfNeeded];
                    }, nil);
                })},
              @{@"t": @"Barre de touches", @"k": @"switch", @"v": @(![defaults boolForKey:BUREAU_KEYROW_FOLDED_KEY]),
                @"set": BureauSheetBlock(^(NSNumber *v) {
                    [weakSelf bureauSetKeyRowFolded:![v boolValue]];
                })},
          ]},
    ]];
    if (BureauDiagEnabled()) {
        [sections addObject:@{@"h": @"Dépannage",
                              @"r": @[
                                  @{@"t": @"Envoyer un diagnostic", @"k": @"action", @"close": @YES,
                                    @"run": BureauSheetBlock(^{ [weakSelf bureauSendDiagnostic]; })},
                              ]}];
    }
    return sections;
}

#pragma mark Direct keyboard

- (void)setupBureauKeyInput {
    _bureauKeyInput = [[BureauKeyInput alloc] initWithFrame:CGRectZero];
    __weak typeof(self) weakSelf = self;
    _bureauKeyInput.onText = ^(NSString *text) {
        [weakSelf bureauTypeText:text];
    };
    _bureauKeyInput.onBackspace = ^{
        [weakSelf bureauSendKey:BUREAU_VK_BACK modifiers:0];
    };
    [self.view addSubview:_bureauKeyInput];

    // One thin row above the keyboard: close, keys the iPhone keyboard lacks, paste, and the
    // switch to typing with correction. It scrolls sideways on a narrow screen.
    UIVisualEffectView *row = [[UIVisualEffectView alloc] initWithEffect:BureauGlass()];
    row.frame = CGRectMake(0, 0, MAX(self.view.bounds.size.width, 320), 40);
    row.autoresizingMask = UIViewAutoresizingFlexibleWidth;

    UIButton *close = [self bureauButtonWithSymbol:@"keyboard.chevron.compact.down" title:@"Fermer le clavier" action:@selector(bureauHideKeyboard)];
    UIButton *corrected = [self bureauButtonWithSymbol:@"square.and.pencil" title:@"Rédiger" action:@selector(bureauShowComposer)];
    UIButton *paste = [self bureauButtonWithSymbol:[self bureauSymbolName:[self bureauSymbolToPC]] title:@"Coller de l'iPhone" action:@selector(bureauPasteFromPhone)];
    NSArray *keys = @[
        @[@"Échap", @(BUREAU_VK_ESCAPE), @0], @[@"Tab", @(BUREAU_VK_TAB), @0], @[@"⊞", @(BUREAU_VK_LWIN), @0],
        @[@"←", @(BUREAU_VK_LEFT), @0], @[@"↑", @(BUREAU_VK_UP), @0], @[@"↓", @(BUREAU_VK_DOWN), @0], @[@"→", @(BUREAU_VK_RIGHT), @0],
        @[@"Suppr", @(BUREAU_VK_DELETE), @0],
    ];
    UIStackView *keysStack = [[UIStackView alloc] init];
    keysStack.axis = UILayoutConstraintAxisHorizontal;
    keysStack.spacing = 0;
    keysStack.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSArray *key in keys) {
        UIButton *b = [self bureauButtonWithSymbol:nil title:key[0] action:@selector(bureauKeyButton:)];
        b.tag = ([key[1] intValue] & 0xFF) | ([key[2] intValue] << 8);
        [keysStack addArrangedSubview:b];
    }
    [keysStack addArrangedSubview:paste];
    UIScrollView *keysScroll = [[UIScrollView alloc] init];
    keysScroll.showsHorizontalScrollIndicator = NO;
    keysScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [keysScroll addSubview:keysStack];

    UIButton *fold = [self bureauButtonWithSymbol:@"chevron.down" title:@"Réduire la barre de touches" action:@selector(bureauFoldKeyRow)];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[close, keysScroll, corrected, fold]];
    line.axis = UILayoutConstraintAxisHorizontal;
    line.alignment = UIStackViewAlignmentCenter;
    line.spacing = 2;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [row.contentView addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [keysStack.leadingAnchor constraintEqualToAnchor:keysScroll.contentLayoutGuide.leadingAnchor],
        [keysStack.trailingAnchor constraintEqualToAnchor:keysScroll.contentLayoutGuide.trailingAnchor],
        [keysStack.topAnchor constraintEqualToAnchor:keysScroll.contentLayoutGuide.topAnchor],
        [keysStack.bottomAnchor constraintEqualToAnchor:keysScroll.contentLayoutGuide.bottomAnchor],
        [keysStack.heightAnchor constraintEqualToAnchor:keysScroll.frameLayoutGuide.heightAnchor],
        [keysScroll.heightAnchor constraintEqualToConstant:40],
        [line.leadingAnchor constraintEqualToAnchor:row.contentView.safeAreaLayoutGuide.leadingAnchor constant:2],
        [line.trailingAnchor constraintEqualToAnchor:row.contentView.safeAreaLayoutGuide.trailingAnchor constant:-2],
        [line.topAnchor constraintEqualToAnchor:row.contentView.topAnchor],
        [line.bottomAnchor constraintEqualToAnchor:row.contentView.bottomAnchor],
    ]];
    [keysScroll setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    _bureauKeyRow = row;

    // Folded: no row at all (the keyboard takes the least room), only a small round button
    // above the menu button to bring the row back
    _bureauKeyRowButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _bureauKeyRowButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    [_bureauKeyRowButton setImage:[UIImage systemImageNamed:@"chevron.up" withConfiguration:config] forState:UIControlStateNormal];
    _bureauKeyRowButton.tintColor = UIColor.whiteColor;
    _bureauKeyRowButton.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.55];
    _bureauKeyRowButton.layer.cornerRadius = 18;
    _bureauKeyRowButton.layer.borderWidth = 0.5;
    _bureauKeyRowButton.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.25].CGColor;
    _bureauKeyRowButton.accessibilityLabel = @"Afficher la barre de touches";
    _bureauKeyRowButton.hidden = YES;
    [_bureauKeyRowButton addTarget:self action:@selector(bureauUnfoldKeyRow) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_bureauKeyRowButton];
    [NSLayoutConstraint activateConstraints:@[
        [_bureauKeyRowButton.widthAnchor constraintEqualToConstant:36],
        [_bureauKeyRowButton.heightAnchor constraintEqualToConstant:36],
        [_bureauKeyRowButton.centerXAnchor constraintEqualToAnchor:_bureauFab.centerXAnchor],
        [_bureauKeyRowButton.bottomAnchor constraintEqualToAnchor:_bureauFab.topAnchor constant:-10],
    ]];
    [self bureauSetKeyRowFolded:[[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_KEYROW_FOLDED_KEY]];
}

- (void)bureauFoldKeyRow {
    [self bureauSetKeyRowFolded:YES];
}

- (void)bureauUnfoldKeyRow {
    [self bureauSetKeyRowFolded:NO];
}

// Remembered between sessions. The keyboard redraws at once, the picture follows it.
- (void)bureauSetKeyRowFolded:(BOOL)folded {
    [[NSUserDefaults standardUserDefaults] setBool:folded forKey:BUREAU_KEYROW_FOLDED_KEY];
    _bureauKeyInput.bureauAccessory = folded ? nil : _bureauKeyRow;
    if (_bureauKeyInput.isFirstResponder) {
        [_bureauKeyInput reloadInputViews];
    }
    [self bureauUpdateKeyRowButton];
}

- (void)bureauUpdateKeyRowButton {
    if (_bureauKeyInput.isFirstResponder) {
        [self bureauFabWake];
    }
    BOOL folded = [[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_KEYROW_FOLDED_KEY];
    BOOL show = folded && _bureauKeyInput.isFirstResponder && !_bureauFab.hidden;
    if (show && _bureauKeyRowButton.hidden) {
        _bureauKeyRowButton.alpha = 0;
        _bureauKeyRowButton.hidden = NO;
        BureauFade(BureauMotionQuick, ^{
            self->_bureauKeyRowButton.alpha = 1;
        }, nil);
    } else if (!show) {
        _bureauKeyRowButton.hidden = YES;
    }
    if (show) {
        [self.view bringSubviewToFront:_bureauKeyRowButton];
    }
}

// One typed key or a dictated / pasted string
- (void)bureauTypeText:(NSString *)text {
    if ([text isEqualToString:@"\n"]) {
        [self bureauSendKey:BUREAU_VK_RETURN modifiers:0];
    } else if ([text isEqualToString:@"\t"]) {
        [self bureauSendKey:BUREAU_VK_TAB modifiers:0];
    } else if (text.length > 0) {
        [self bureauSendTextToPC:text];
    }
}

- (void)bureauToggleKeyboard {
    if (_bureauKeyInput.isFirstResponder) {
        [self bureauHideKeyboard];
    } else {
        [self bureauShowKeyboard];
    }
}

- (void)bureauShowKeyboard {
    if (!_bureauComposer.hidden) {
        _bureauComposer.hidden = YES;
        [self bureauRevealFab];
    }
    [_bureauKeyInput becomeFirstResponder];
    [self bureauUpdateKeyRowButton];
}

// The stream view takes the focus back, so a Bluetooth keyboard keeps typing on the PC
- (void)bureauHideKeyboard {
    [_bureauKeyInput resignFirstResponder];
    [_streamView becomeFirstResponder];
    [self bureauUpdateKeyRowButton];
}

#pragma mark Drag feedback

// Like Chrome Remote Desktop (trackpad_input_strategy.cc, kDragFeedbackRadius): a small ring
// on the cursor while a long press drags, so it is clear the button is held
- (void)bureauDragStarted {
    if (_bureauDragRing == nil) {
        _bureauDragRing = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
        _bureauDragRing.userInteractionEnabled = NO;
        _bureauDragRing.layer.cornerRadius = 15;
        _bureauDragRing.layer.borderWidth = 2;
        // Emerald ring with a light heart, like the fire of the icon
        _bureauDragRing.layer.borderColor = BureauAccentOnDark().CGColor;
        _bureauDragRing.backgroundColor = [BureauCore() colorWithAlphaComponent:0.28];
        [self.view addSubview:_bureauDragRing];
    }
    [self bureauPlaceDragRing];
    _bureauDragRing.alpha = 0;
    _bureauDragRing.transform = CGAffineTransformMakeScale(1.6, 1.6);
    [self.view bringSubviewToFront:_bureauDragRing];
    BureauSpring(BureauMotionQuick, ^{
        self->_bureauDragRing.alpha = 1;
        self->_bureauDragRing.transform = CGAffineTransformIdentity;
    }, nil);
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        CABasicAnimation *beat = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        beat.fromValue = @1.0;
        beat.toValue = @1.14;
        beat.duration = 0.55;
        beat.autoreverses = YES;
        beat.repeatCount = HUGE_VALF;
        beat.beginTime = CACurrentMediaTime() + BureauMotionQuick;
        beat.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_bureauDragRing.layer addAnimation:beat forKey:@"battement"];
    }
    BureauHaptic(BureauHapticTap);
}

- (void)bureauDragEnded {
    if (_bureauDragRing != nil && _bureauDragRing.alpha > 0) {
        BureauHaptic(BureauHapticKey); // the button of the PC is released
    }
    [_bureauDragRing.layer removeAnimationForKey:@"battement"];
    BureauFadeOut(BureauMotionQuick, ^{
        self->_bureauDragRing.alpha = 0;
    }, nil);
}

- (void)bureauPlaceDragRing {
    if (_bureauDragRing == nil || !_bureauCursorKnown) {
        return;
    }
    // On the cursor of the picture, which it circles
    _bureauDragRing.center = [_streamView convertPoint:_bureauViewCursor toView:self.view];
}

#pragma mark Privacy in the app switcher

// Like Chrome Remote Desktop: when the app leaves the screen, the PC picture is blurred, so
// the app switcher does not show the desktop
- (void)bureauShowPrivacyBlur {
    if (_bureauPrivacyBlur != nil) {
        return;
    }
    // Accio PC: the app switcher shows the banked fire, not the PC
    UIView *banked = [[UIView alloc] initWithFrame:self.view.bounds];
    banked.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    banked.backgroundColor = BureauHearth();
    CGFloat side = MIN(84, self.view.bounds.size.height * 0.25);
    BureauHearthView *hearth = [[BureauHearthView alloc] initWithFrame:CGRectMake(0, 0, side, side)];
    hearth.center = CGPointMake(CGRectGetMidX(banked.bounds), CGRectGetMidY(banked.bounds) - 18);
    hearth.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                              UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [hearth bureauSetBanked];
    [banked addSubview:hearth];
    [self.view addSubview:banked];
    _bureauPrivacyBlur = banked;
}

- (void)bureauHidePrivacyBlur {
    UIView *blur = _bureauPrivacyBlur;
    _bureauPrivacyBlur = nil;
    if (blur == nil) {
        return;
    }
    BureauFadeOut(BureauMotionQuick, ^{
        blur.alpha = 0;
    }, ^(BOOL finished) {
        [blur removeFromSuperview];
    });
}

#pragma mark Actions

- (void)bureauResetZoom {
    BureauHaptic(BureauHapticSelection);
    [_scrollView setZoomScale:1.0 animated:YES];
}

// Confirmation against mis-taps. The stream stops, the session on the PC is closed, and the app
// shows the PC's app list: launching "Desktop" again starts a new session. The app stays open
// (builds 45-52 closed it, which was confusing).
- (void)bureauDisconnect {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Se déconnecter ?"
                                                                    message:@"La session sur le PC se ferme. Pour y revenir, touche « Desktop »."
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Se déconnecter" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        Log(LOG_I, @"Moonlight Bureau: disconnect, closing the PC session");
        BureauDiagEvent(@"disconnect", nil);
        [MainFrameViewController bureauNoteLastHostAlive];
        [MainFrameViewController bureauCancelResume];
        // Accio PC: the session goes back into the flame of its PC's row (BureauHearthAnimator)
        [MainFrameViewController bureauExpectLanding];
        [self returnToMainFrame];
        [MainFrameViewController bureauCloseSessionOnPC];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)bureauKeyButton:(UIButton *)sender {
    BureauHaptic(BureauHapticKey);
    short vk = sender.tag & 0xFF;
    char modifiers = (char)((sender.tag >> 8) & 0xFF);
    [self bureauSendKey:vk modifiers:modifiers];
}

// Paste: the whole text at once (PC clipboard + Ctrl+V), line breaks kept as they are. A
// paste inserts them as new lines in a text field: they never act as Enter, so a chat app
// does not send the message halfway. Only final line breaks are dropped.
- (void)bureauPasteFromPhone {
    // Nothing to paste: said without reading the clipboard (iOS then asks nothing)
    if (!UIPasteboard.generalPasteboard.hasStrings) {
        BureauHaptic(BureauHapticWarning);
        [self bureauShowToast:@"Le presse-papiers de l'iPhone est vide"];
        return;
    }
    NSString *text = UIPasteboard.generalPasteboard.string;
    if (text == nil) {
        // Text there, but iOS did not give it: refused at its question, or refused for good
        BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Collage refusé par iOS"
                                                           message:@"Pour coller sans que iOS le demande, choisis « Autoriser » dans « Coller depuis d'autres apps », dans les réglages d'Accio PC."];
        card.symbol = @"doc.on.clipboard";
        card.alwaysDark = YES;
        [card addButton:@"Ouvrir les réglages" style:BureauMessagePrimary handler:^{
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
        }];
        [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
        BureauPresentMessage(self, card, 0, BureauHapticWarning);
        return;
    }
    text = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
            stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    // Nothing but blanks: nothing to paste
    if ([text rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet].invertedSet].location == NSNotFound) {
        // An information, not a question: a message at the top, like an empty clipboard on the PC
        BureauHaptic(BureauHapticWarning);
        [self bureauShowToast:@"Le presse-papiers de l'iPhone est vide"];
        return;
    }
    // Final line breaks only (a final space is part of the text)
    while ([text hasSuffix:@"\n"]) {
        text = [text substringToIndex:text.length - 1];
    }
    BureauHaptic(BureauHapticKey);
    [self bureauPasteText:text];
}

// The PC clipboard helper (mutual TLS, port = Sunshine HTTP port - 3), by every way to the PC:
// the stream's own address, then the home address when the iPhone is on that network, then the
// relay of "Accès partout". They are tried at once (BureauHelperRace).
- (NSArray<NSArray *> *)bureauHelperTargets {
    NSMutableArray<NSArray *> *targets = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    void (^add)(NSString *) = ^(NSString *hostPort) {
        NSString *address = [Utils addressPortStringToAddress:hostPort];
        unsigned short port = (unsigned short)([Utils addressPortStringToPort:hostPort] - 3);
        NSString *key = [NSString stringWithFormat:@"%@|%u", address, port];
        if (address.length == 0 || [seen containsObject:key]) {
            return;
        }
        [seen addObject:key];
        [targets addObject:@[address, @(port)]];
    };
    add(self.streamConfig.host ?: @"");
    for (NSString *hostPort in self.streamConfig.bureauAddresses) {
        if ([DiscoveryWorker bureauIsOnPhoneNetwork:[Utils addressPortStringToAddress:hostPort] ?: @""]) {
            add(hostPort);
        }
    }
    for (NSString *hostPort in self.streamConfig.bureauAddresses) {
        if ([hostPort hasPrefix:@"127.0.0.1:"]) {
            add(hostPort);
        }
    }
    return targets;
}

- (void)bureauPasteText:(NSString *)text {
    NSArray<NSArray *> *targets = [self bureauHelperTargets];
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    // Usually done at once; when the PC is slow to answer, say that the paste is on its way
    __block BOOL pending = YES;
    BureauAfter(0.8, ^{
        if (pending) {
            [self bureauShowToast:@"Collage sur le PC…"];
        }
    });
    dispatch_async(BureauInputQueue(), ^{
        NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
        NSString *via = nil;
        BOOL sent = BureauSendToPCClipboard(targets, self.streamConfig.serverCert, data, &via);
        BureauDiagEvent(@"clip", @{@"op": @"paste", @"ok": @(sent), @"via": BureauHelperWayName(via), @"ways": @(targets.count),
                                   @"ms": @(round(([NSProcessInfo processInfo].systemUptime - start) * 1000))});
        if (sent) {
            usleep(50 * 1000);
            [self bureauKeyPressSync:BUREAU_VK_V modifiers:MODIFIER_CTRL];
            dispatch_async(dispatch_get_main_queue(), ^{
                pending = NO;
                // Said like the copy the other way: a message at the top that stays long enough to read
                BureauHaptic(BureauHapticSuccess);
                [self bureauShowToast:[NSString stringWithFormat:@"Collé sur le PC (%@)", BureauCharacters(text)]
                                 icon:@"arrow.up.doc.fill" fromCenter:NO];
            });
            return;
        }
        Log(LOG_W, @"Moonlight Bureau: PC clipboard helper unreachable (%lu ways)", (unsigned long)targets.count);
        BureauDiagAnomaly(@"clip_helper", @"Service copier-coller du PC injoignable au moment de coller.");
        dispatch_async(dispatch_get_main_queue(), ^{
            pending = NO;
            // "Collage sur le PC…" gives way to the question
            UIView *waiting = self->_bureauToast;
            if (waiting != nil) {
                self->_bureauToast = nil;
                BureauFadeOut(BureauMotionQuick, ^{
                    waiting.alpha = 0;
                }, ^(BOOL finished) {
                    [waiting removeFromSuperview];
                });
            }
            [self bureauOfferTypedPaste:text];
        });
    });
}

// PC -> iPhone. With the selection: Ctrl+C on the PC first, then its clipboard is fetched.
- (void)bureauCopyFromPC:(BOOL)copySelection {
    NSArray<NSArray *> *allTargets = [self bureauHelperTargets];
    dispatch_async(BureauInputQueue(), ^{
        NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
        NSArray<NSArray *> *targets = allTargets;
        NSString *via = nil;
        BOOL nothingSelected = NO;
        if (copySelection && targets.count > 0) {
            // Ctrl+C, then wait until the PC clipboard really changes (up to 1.5 s): ready as
            // soon as the PC app has copied, and an unchanged clipboard means nothing was
            // selected (before, its old content was taken as if it were the selection)
            long long before = BureauFetchPCClipboardSequence(targets, self.streamConfig.serverCert, &via);
            targets = BureauHelperTargetsVia(targets, via);
            [self bureauKeyPressSync:BUREAU_VK_C modifiers:MODIFIER_CTRL];
            if (before < 0) {
                usleep(300 * 1000); // helper without the change counter
            } else {
                nothingSelected = YES;
                for (int i = 0; i < 15; i++) {
                    usleep(100 * 1000);
                    long long now = BureauFetchPCClipboardSequence(targets, self.streamConfig.serverCert, NULL);
                    if (now >= 0 && now != before) {
                        nothingSelected = NO;
                        usleep(50 * 1000); // some apps write several formats one after another
                        break;
                    }
                }
            }
        }
        NSString *text = nil;
        if (nothingSelected) {
            text = @"";
        } else if (targets.count > 0) {
            text = BureauFetchPCClipboard(targets, self.streamConfig.serverCert, &via);
        }
        BureauDiagEvent(@"clip", @{@"op": @"copy", @"ok": @(text != nil), @"via": BureauHelperWayName(via), @"ways": @(allTargets.count),
                                   @"ms": @(round(([NSProcessInfo processInfo].systemUptime - start) * 1000))});
        dispatch_async(dispatch_get_main_queue(), ^{
            if (text == nil) {
                BureauDiagAnomaly(@"clip_helper", @"Service copier-coller du PC injoignable au moment de copier.");
                BureauMessageCard *alert = [BureauMessageCard cardWithTitle:@"Copie indisponible"
                                                      message:@"Le PC n'a pas répondu : son service de copier-coller n'est pas lancé."];
                alert.symbol = @"doc.on.clipboard";
                alert.alwaysDark = YES;
                [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
                BureauPresentMessage(self, alert, 0, BureauHapticError);
            } else if (text.length == 0) {
                BureauHaptic(BureauHapticWarning);
                [self bureauShowToast:(copySelection ? @"Rien de sélectionné sur le PC" : @"Le presse-papiers du PC est vide")];
            } else {
                UIPasteboard.generalPasteboard.string = text;
                BureauHaptic(BureauHapticSuccess);
                // Accio! What comes from the PC flies out of the picture towards you
                [self bureauShowToast:[NSString stringWithFormat:@"Copié sur l'iPhone (%@)", BureauCharacters(text)]
                                 icon:@"arrow.down.doc.fill" fromCenter:YES];
            }
        });
    });
}

// Short message at the top, gone by itself
- (void)bureauShowToast:(NSString *)text {
    [self bureauShowToast:text icon:nil fromCenter:NO];
}

// With a symbol, the symbol pops in. From the centre: the message flies up out of the PC picture
// towards you (what comes from the PC to the iPhone).
- (void)bureauShowToast:(NSString *)text icon:(NSString *)symbol fromCenter:(BOOL)fromCenter {
    UIVisualEffectView *box = [[UIVisualEffectView alloc] initWithEffect:BureauGlass()];
    box.layer.cornerRadius = 14;
    box.clipsToBounds = YES;
    box.userInteractionEnabled = NO;
    box.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    UIImageView *icon = nil;
    if (symbol != nil) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
        icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:config]];
        icon.tintColor = UIColor.whiteColor;
        [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [icon setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:(icon != nil ? @[icon, label] : @[label])];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [box.contentView addSubview:row];
    // One message at a time: the previous one gives way
    UIView *previous = _bureauToast;
    if (previous != nil) {
        BureauFadeOut(BureauMotionQuick, ^{
            previous.alpha = 0;
        }, ^(BOOL finished) {
            [previous removeFromSuperview];
        });
    }
    _bureauToast = box;
    [self.view addSubview:box];
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-16],
        [row.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:9],
        [row.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-9],
        [box.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [box.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [box.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor constant:-40],
    ]];
    // A capsule of glass, rounder rectangle when the text takes two lines
    [self.view layoutIfNeeded];
    box.layer.cornerRadius = MIN(CGRectGetHeight(box.bounds) / 2, 22);
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    box.alpha = 0;
    if (!still && fromCenter) {
        [self.view layoutIfNeeded];
        CGRect area = [self bureauPictureArea];
        CGFloat dx = CGRectGetMidX(area) - box.center.x;
        CGFloat dy = CGRectGetMidY(area) - box.center.y;
        box.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.5, 0.5), CGAffineTransformMakeTranslation(dx, dy));
        [UIView animateKeyframesWithDuration:0.6 delay:0 options:UIViewKeyframeAnimationOptionCalculationModeCubic animations:^{
            [UIView addKeyframeWithRelativeStartTime:0 relativeDuration:0.3 animations:^{
                box.alpha = 1;
            }];
            [UIView addKeyframeWithRelativeStartTime:0 relativeDuration:0.55 animations:^{
                box.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.85, 0.85),
                                                        CGAffineTransformMakeTranslation(dx * 0.35, dy * 0.3 - 24));
            }];
            [UIView addKeyframeWithRelativeStartTime:0.55 relativeDuration:0.45 animations:^{
                box.transform = CGAffineTransformIdentity;
            }];
        } completion:nil];
    } else {
        if (!still) {
            box.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.96, 0.96), CGAffineTransformMakeTranslation(0, -8));
        }
        BureauSpring(BureauMotionMedium, ^{
            box.alpha = 1;
            box.transform = CGAffineTransformIdentity;
        }, nil);
    }
    if (icon != nil && !still) {
        // The icon opens as the message lands, without bouncing
        icon.transform = CGAffineTransformMakeScale(0.4, 0.4);
        [UIView animateWithDuration:BureauMotionMedium delay:BureauMotionBreath usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
            icon.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
    __weak UIView *weakBox = box;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *leaving = weakBox;
        if (leaving == nil || leaving.superview == nil) {
            return;
        }
        [UIView animateWithDuration:BureauMotionQuick delay:0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^{
            leaving.alpha = 0;
            if (!still) {
                leaving.transform = CGAffineTransformMakeTranslation(0, -6);
            }
        } completion:^(BOOL finished) {
            [leaving removeFromSuperview];
            StreamFrameViewController *strongSelf = weakSelf;
            if (strongSelf != nil && strongSelf->_bureauToast == leaving) {
                strongSelf->_bureauToast = nil;
            }
        }];
    });
}

#pragma mark Diagnostic

// Start of a session: what was asked, what the screen shows, and a check that the picture
// fills the view (the black bars of builds 44-54 were a resolution mismatch)
- (void)bureauDiagSessionStarted {
    if (!BureauDiagEnabled()) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self bureauCheckOverlays];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CGSize area = [self->_streamView getVideoAreaSize];
        CGSize view = self->_streamView.bounds.size;
        CGSize video = self->_streamView.bureauVideoSize;
        BureauDiagEvent(@"stream", @{@"w": @(self.streamConfig.width), @"h": @(self.streamConfig.height),
                                     @"video_w": @(video.width), @"video_h": @(video.height),
                                     @"fps": @(self.streamConfig.frameRate), @"kbps": @(self.streamConfig.bitRate),
                                     @"data": @([MainFrameViewController bureauSessionInDataMode]),
                                     @"view": @[@(view.width), @(view.height)], @"area": @[@(round(area.width)), @(round(area.height))]});
        // Expected: the stream fitted in the view (the side bands of "visible edges" are normal)
        CGFloat fit = MIN(view.width / MAX(video.width, 1), view.height / MAX(video.height, 1));
        CGSize expected = CGSizeMake(video.width * fit, video.height * fit);
        if (area.width > 1 && (fabs(area.width - expected.width) > 4 || fabs(area.height - expected.height) > 4)) {
            BureauDiagAnomaly(@"picture", [NSString stringWithFormat:@"Image de %.0f×%.0f pt au lieu de %.0f×%.0f pt pour un flux %.0f×%.0f dans une vue %.0f×%.0f pt.",
                                           area.width, area.height, expected.width, expected.height,
                                           video.width, video.height, view.width, view.height]);
        }
    });
    [_bureauDiagTimer invalidate];
    _bureauDiagTimer = [NSTimer scheduledTimerWithTimeInterval:5 target:self selector:@selector(bureauDiagTick) userInfo:nil repeats:YES];
}

// Every 5 s: frame rate, losses, latency, with automatic thresholds
- (void)bureauDiagTick {
    if (!BureauDiagEnabled()) {
        return;
    }
    NSDictionary *live = [_streamMan bureauDiagStats];
    if (live == nil) {
        return;
    }
    for (NSString *key in @[@"fps", @"rx_fps", @"drop_pct", @"rtt", @"rtt_var", @"host_ms"]) {
        if (live[key] != nil) {
            BureauDiagStat(key, [live[key] doubleValue]);
        }
    }
    if ([live[@"drop_pct"] doubleValue] > 3) {
        BureauDiagAnomaly(@"net_drop", [NSString stringWithFormat:@"Images perdues par le réseau : %@ %%.", live[@"drop_pct"]]);
    }
    if ([live[@"rtt"] doubleValue] > 150) {
        BureauDiagAnomaly(@"rtt_high", [NSString stringWithFormat:@"Latence réseau élevée : %@ ms.", live[@"rtt"]]);
    }
}

+ (NSDictionary *)bureauCurrentLiveFigures {
    StreamFrameViewController *stream = BureauActiveStream;
    return stream != nil ? [stream bureauLiveFigures] : nil;
}

- (NSDictionary *)bureauLiveFigures {
    NSMutableDictionary *extra = [NSMutableDictionary dictionaryWithDictionary:[_streamMan bureauDiagStats] ?: @{}];
    extra[@"w"] = @(self.streamConfig.width);
    extra[@"h"] = @(self.streamConfig.height);
    extra[@"video_w"] = @(_streamView.bureauVideoSize.width);
    extra[@"video_h"] = @(_streamView.bureauVideoSize.height);
    extra[@"req_fps"] = @(self.streamConfig.frameRate);
    extra[@"kbps"] = @(self.streamConfig.bitRate);
    extra[@"data"] = @([MainFrameViewController bureauSessionInDataMode]);
    extra[@"zoom"] = @(round(_scrollView.zoomScale * 100) / 100);
    extra[@"follow_ms"] = @(round(_bureauPictureDelay * 1000));
    extra[@"kb"] = @(_bureauKeyInput.isFirstResponder);
    extra[@"since_ms"] = @([self bureauSinceStart]);
    CGRect area = _scrollView.frame;
    extra[@"area"] = @[@(round(area.origin.x)), @(round(area.origin.y)), @(round(area.size.width)), @(round(area.size.height))];
    CGRect fab = _bureauFab.frame;
    extra[@"fab"] = @[@(round(fab.origin.x)), @(round(fab.origin.y)), @(round(fab.size.width)), @(round(fab.size.height)), @(round(_bureauFab.alpha * 100) / 100)];
    return extra;
}

// Automatic check: the menu button stays inside the safe area (never under the Dynamic Island,
// the corners or the home bar)
- (void)bureauCheckOverlays {
    if (!BureauDiagEnabled() || _bureauFab == nil || _bureauFab.superview == nil) {
        return;
    }
    CGRect safe = UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
    if (!CGRectContainsRect(CGRectInset(safe, -1, -1), _bureauFab.frame)) {
        BureauDiagAnomaly(@"ui_fab", [NSString stringWithFormat:@"Bouton rond hors de la zone sûre : %@ (zone %@).",
                                      NSStringFromCGRect(_bureauFab.frame), NSStringFromCGRect(safe)]);
    }
}

// Session menu: report with the live figures of this session
- (void)bureauSendDiagnostic {
    [MainFrameViewController bureauRunDiagnosticForHost:nil extra:[self bureauLiveFigures]];
}

#pragma mark Image mode

// The PC screen size changes: a resumed session would keep the old virtual screen, so the PC
// session is closed and a new one starts by itself
- (void)bureauSwitchImageMode {
    [BureauHearthCover showWithText:@"Changement d'image…" relight:YES];
    BOOL toFull = ![DataManager bureauImageIsFullScreen];
    [DataManager bureauSetImageFullScreen:toFull];
    BureauDiagEvent(@"image", @{@"full": @(toFull)});
    [MainFrameViewController bureauNoteLastHostAlive];
    [MainFrameViewController bureauCancelResume];
    [self returnToMainFrame];
    [MainFrameViewController bureauRestartSessionForNewResolution];
}

#pragma mark Data mode

// Changing frame rate or bitrate needs a new connection: the PC session stays open and the
// app reconnects to it at once (same path as coming back from the background)
- (void)bureauReconnect {
    BureauDiagEvent(@"reconnect", nil);
    [MainFrameViewController bureauNoteLastHostAlive];
    [BureauHearthCover showWithText:@"Reconnexion…" relight:YES];
    [MainFrameViewController bureauRequestResume];
    [self returnToMainFrame];
}

- (void)bureauAskDisableDataMode {
    // On Wi-Fi nothing to warn about: back to automatic (off on Wi-Fi) at once
    if (![MainFrameViewController bureauOnMobileData]) {
        [MainFrameViewController bureauSetDataModeChoice:0];
        [self bureauReconnect];
        return;
    }
    TemporarySettings *settings = [[[DataManager alloc] init] getSettings];
    int fps = MIN([settings.framerate intValue], (int)[UIScreen mainScreen].maximumFramesPerSecond);
    double mbps = [settings.bitrate intValue] / 1000.0;
    double dataMbps = [MainFrameViewController bureauDataModeBitrate] / 1000.0;
    NSString *message = [NSString stringWithFormat:@"%d i/s, jusqu'à %.0f Go/h (%.0f en mode données).", fps, mbps * 0.45, ceil(dataMbps * 0.45)];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Désactiver le mode données ?"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Garder le mode données" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Désactiver" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [MainFrameViewController bureauSetDataModeChoice:-1];
        [self bureauReconnect];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)bureauEnableDataMode {
    // Mobile data: back to automatic (on); Wi-Fi: on by choice, kept until switched off
    [MainFrameViewController bureauSetDataModeChoice:([MainFrameViewController bureauOnMobileData] ? 0 : 1)];
    [self bureauReconnect];
}

// Wi-Fi <-> mobile data during a session: propose the matching quality, never forced
- (void)bureauNetworkCostChanged {
    if (self.presentedViewController != nil) {
        return;
    }
    BOOL mobile = [MainFrameViewController bureauOnMobileData];
    BOOL dataMode = [MainFrameViewController bureauSessionInDataMode];
    NSString *title = nil;
    NSString *message = nil;
    NSInteger choice = [MainFrameViewController bureauDataModeChoice];
    if (mobile && !dataMode && choice >= 0) {
        title = @"Données mobiles";
        message = @"Passer en mode données ? La connexion redémarre.";
    } else if (!mobile && dataMode && choice == 0) {
        title = @"Wi-Fi retrouvé";
        message = @"Repasser en pleine qualité ? La connexion redémarre.";
    } else {
        return;
    }
    BureauMessageCard *alert = [BureauMessageCard cardWithTitle:title message:message];
    alert.symbol = mobile ? @"antenna.radiowaves.left.and.right" : @"wifi";
    alert.alwaysDark = YES;
    [alert addButton:@"Reconnecter" style:BureauMessagePrimary handler:^{
        [self bureauReconnect];
    }];
    [alert addButton:@"Plus tard" style:BureauMessageCancel handler:nil];
    BureauPresentMessage(self, alert, 0, BureauHapticWarning);
}

// Home-screen "Déconnecter le PC" while this stream is open: stop it first
- (void)bureauStopForQuit {
    [MainFrameViewController bureauCancelResume];
    [self returnToMainFrame];
}

// Never a silent switch to key-by-key typing: it is slower and can mix letters up
- (void)bureauOfferTypedPaste:(NSString *)text {
    BureauMessageCard *alert = [BureauMessageCard cardWithTitle:@"Collage d'un coup indisponible"
                                          message:@"Le PC n'a pas répondu : son service de copier-coller n'est pas lancé. Le texte peut être tapé touche par touche, plus lentement."];
    alert.symbol = @"doc.on.clipboard";
    alert.alwaysDark = YES;
    [alert addButton:@"Taper le texte" style:BureauMessagePrimary handler:^{
        [self bureauSendTextToPC:text];
    }];
    [alert addButton:@"Annuler" style:BureauMessageCancel handler:nil];
    BureauPresentMessage(self, alert, 0, BureauHapticWarning);
}

#pragma mark Composer

- (void)bureauShowComposer {
    _bureauFab.hidden = YES;
    if (_bureauComposer.hidden) {
        _bureauComposer.alpha = 0;
    }
    _bureauComposer.hidden = NO;
    [self.view bringSubviewToFront:_bureauComposer];
    [_bureauTextView becomeFirstResponder];
    [self.view layoutIfNeeded];
    [self bureauFitComposerHeight];
    [self.view setNeedsLayout];
    // It rises with the keyboard and fades in on the way
    BureauFade(BureauMotionQuick, ^{
        self->_bureauComposer.alpha = 1;
    }, nil);
}

- (void)bureauHideComposer {
    [_bureauTextView resignFirstResponder];
    [_streamView becomeFirstResponder];
    [self bureauComposerGone];
    [self.view setNeedsLayout];
}

// The composer leaves with the keyboard, fading on the way down; the round button comes back
- (void)bureauComposerGone {
    if (_bureauComposer.hidden) {
        return;
    }
    [self bureauRevealFab];
    BureauFade(BureauMotionQuick, ^{
        self->_bureauComposer.alpha = 0;
    }, ^(BOOL finished) {
        // Not if it was opened again meanwhile
        if (self->_bureauComposer.alpha < 0.01 && !self->_bureauTextView.isFirstResponder) {
            self->_bureauComposer.hidden = YES;
        }
    });
}

- (void)bureauRevealFab {
    if (_bureauFab.hidden) {
        _bureauFab.alpha = 0;
        _bureauFab.hidden = NO;
    }
    [self bureauFabWake];
}

// Keyboard closed by any means (swipe, other app...): hide the composer too
- (void)textViewDidEndEditing:(UITextView *)textView {
    if (textView == _bureauTextView && !_bureauTextView.isFirstResponder) {
        [self bureauComposerGone];
    }
}

- (void)textViewDidChange:(UITextView *)textView {
    if (textView == _bureauTextView) {
        [self bureauFitComposerHeight];
        _bureauPlaceholder.hidden = textView.text.length > 0;
    }
}

- (void)bureauTakeComposedText:(void (^)(NSString *text))handler {
    // A word still being composed (marked text) is committed first
    [_bureauTextView unmarkText];
    NSString *text = _bureauTextView.text ?: @"";
    // Tell the keyboard the text changed, so its suggestions do not refer to the old text
    [_bureauTextView.inputDelegate textWillChange:_bureauTextView];
    _bureauTextView.text = @"";
    [_bureauTextView.inputDelegate textDidChange:_bureauTextView];
    [self bureauFitComposerHeight];
    _bureauPlaceholder.hidden = NO;
    handler(text);
}

- (void)bureauSendText {
    [self bureauTakeComposedText:^(NSString *text) {
        if (text.length > 0) {
            BureauHaptic(BureauHapticKey);
            [self bureauSendFlight:text fromComposer:YES];
            [self bureauSendTextToPC:text];
        }
    }];
}

- (void)bureauSendWithEnter {
    BureauHaptic(BureauHapticKey);
    [self bureauTakeComposedText:^(NSString *text) {
        if (text.length > 0) {
            [self bureauSendFlight:text fromComposer:YES];
            [self bureauSendTextToPC:text];
        }
        [self bureauSendKey:BUREAU_VK_RETURN modifiers:0];
    }];
}

- (void)bureauSendBackspace {
    BureauHaptic(BureauHapticKey);
    [self bureauSendKey:BUREAU_VK_BACK modifiers:0];
}

#pragma mark Sending to the PC

// Text is sent as Unicode. A line break becomes Shift+Enter: a new line in editors and
// chat apps, not a "send" or "validate". Each event carries at most 32 UTF-8 bytes
// (UTF8_TEXT_EVENT_MAX_COUNT), so chunks never split a character.
- (void)bureauSendTextToPC:(NSString *)text {
    NSString *normalized = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                            stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray<NSString *> *lines = [normalized componentsSeparatedByString:@"\n"];
    dispatch_async(BureauInputQueue(), ^{
        for (NSUInteger i = 0; i < lines.count; i++) {
            if (i > 0) {
                [self bureauKeyPressSync:BUREAU_VK_RETURN modifiers:MODIFIER_SHIFT];
            }
            NSString *line = lines[i];
            NSMutableString *chunk = [NSMutableString string];
            NSUInteger chunkBytes = 0;
            NSUInteger index = 0;
            while (index < line.length) {
                NSRange range = [line rangeOfComposedCharacterSequenceAtIndex:index];
                NSString *character = [line substringWithRange:range];
                NSUInteger bytes = [character lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
                if (chunkBytes + bytes > 32 && chunk.length > 0) {
                    AccioSendUtf8TextEvent(chunk.UTF8String, (unsigned int)chunkBytes);
                    [chunk setString:@""];
                    chunkBytes = 0;
                }
                if (bytes <= 32) {
                    [chunk appendString:character];
                    chunkBytes += bytes;
                }
                index = NSMaxRange(range);
            }
            if (chunkBytes > 0) {
                AccioSendUtf8TextEvent(chunk.UTF8String, (unsigned int)chunkBytes);
            }
            usleep(10 * 1000);
        }
    });
}

- (void)bureauSendKey:(short)vk modifiers:(char)modifiers {
    dispatch_async(BureauInputQueue(), ^{
        [self bureauKeyPressSync:vk modifiers:modifiers];
    });
}

// Presses the modifiers, then the key, then releases everything (background thread only)
- (void)bureauKeyPressSync:(short)vk modifiers:(char)modifiers {
    short modifierKeys[4] = { BUREAU_VK_LCONTROL, BUREAU_VK_LSHIFT, BUREAU_VK_LMENU, BUREAU_VK_LWIN };
    char modifierFlags[4] = { MODIFIER_CTRL, MODIFIER_SHIFT, MODIFIER_ALT, MODIFIER_META };
    char held = 0;
    for (int i = 0; i < 4; i++) {
        if (modifiers & modifierFlags[i]) {
            held |= modifierFlags[i];
            AccioSendKeyboardEvent(0x8000 | modifierKeys[i], KEY_ACTION_DOWN, held);
        }
    }
    // Let Windows register the modifiers before the key (Ctrl+C was sometimes taken as C)
    if (modifiers != 0) {
        usleep(40 * 1000);
    }
    AccioSendKeyboardEvent(0x8000 | vk, KEY_ACTION_DOWN, modifiers);
    usleep(30 * 1000);
    AccioSendKeyboardEvent(0x8000 | vk, KEY_ACTION_UP, modifiers);
    if (modifiers != 0) {
        usleep(40 * 1000);
    }
    for (int i = 3; i >= 0; i--) {
        if (modifiers & modifierFlags[i]) {
            held &= ~modifierFlags[i];
            AccioSendKeyboardEvent(0x8000 | modifierKeys[i], KEY_ACTION_UP, held);
        }
    }
}
#endif

@end

#if !TARGET_OS_TV
// Moonlight Bureau: containers ask the visible screen which orientations it supports
// (navigation controller -> top screen, reveal controller -> front screen).
@implementation UINavigationController (MoonlightBureauOrientation)
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return self.topViewController ? self.topViewController.supportedInterfaceOrientations : UIInterfaceOrientationMaskLandscape;
}
// Same for system edge gestures and the home indicator (Apple: the container asks its child)
- (UIViewController *)childViewControllerForScreenEdgesDeferringSystemGestures {
    return self.topViewController;
}
- (UIViewController *)childViewControllerForHomeIndicatorAutoHidden {
    return self.topViewController;
}
@end

#import "SWRevealViewController.h"
@implementation SWRevealViewController (MoonlightBureauOrientation)
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return self.frontViewController ? self.frontViewController.supportedInterfaceOrientations : UIInterfaceOrientationMaskLandscape;
}
- (UIViewController *)childViewControllerForScreenEdgesDeferringSystemGestures {
    return self.frontViewController;
}
- (UIViewController *)childViewControllerForHomeIndicatorAutoHidden {
    return self.frontViewController;
}
@end
#endif
