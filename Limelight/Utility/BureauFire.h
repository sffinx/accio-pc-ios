//
//  BureauFire.h
//  Accio PC
//
//  The fire of the identity, alive: the hearth of the connection screen, the small hearth of each
//  PC row, the waiting flame, sparks and smoke, and the changes of scene. A session opens from the
//  hearth of its PC's row: that hearth flies to the middle of the screen, its fire catching on the
//  way, while the dark of the icon opens around it and becomes the screen. The PC picture then
//  appears through the flame of that hearth (the flame of the icon used as a window), and goes
//  back into the flame of the row when the session ends. For those who know Floo powder: you go
//  through the green flame. Nothing is written, everything is in the motion.
//  Interfaces and small drawing helpers here; the classes are implemented once, in
//  StreamFrameViewController.m. Header only otherwise: import it by relative path.
//

#import <UIKit/UIKit.h>
#import "BureauPalette.h"

#pragma mark Shared drawing

// Reduce Motion or Low Power Mode: no particles, no swirl
static inline BOOL BureauFireLite(void) {
    return UIAccessibilityIsReduceMotionEnabled() || [NSProcessInfo processInfo].lowPowerModeEnabled;
}

// Soft round particle (sparks, embers), white so that each cell gives its colour
static inline UIImage *BureauSparkImage(void) {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(16, 16) format:format];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
            CGFloat components[8] = {1, 1, 1, 1, 1, 1, 1, 0};
            CGFloat locations[2] = {0, 1};
            CGGradientRef gradient = CGGradientCreateWithColorComponents(space, components, locations, 2);
            CGContextDrawRadialGradient(ctx.CGContext, gradient, CGPointMake(8, 8), 0, CGPointMake(8, 8), 8, 0);
            CGGradientRelease(gradient);
            CGColorSpaceRelease(space);
        }];
    });
    return image;
}

// One kind of particle: rises (upwards) unless told otherwise, fades over its life
static inline CAEmitterCell *BureauSparkCell(UIColor *color, float birthRate, float lifetime, CGFloat velocity, CGFloat scale) {
    CAEmitterCell *cell = [CAEmitterCell emitterCell];
    cell.contents = (__bridge id)BureauSparkImage().CGImage;
    cell.color = color.CGColor;
    cell.birthRate = birthRate;
    cell.lifetime = lifetime;
    cell.lifetimeRange = lifetime * 0.4f;
    cell.velocity = velocity;
    cell.velocityRange = velocity * 0.45;
    cell.emissionLongitude = -M_PI_2;
    cell.emissionRange = M_PI / 7;
    cell.scale = scale;
    cell.scaleRange = scale * 0.4;
    cell.scaleSpeed = -scale * 0.5;
    cell.alphaSpeed = -1.0f / lifetime;
    return cell;
}

// A thin wisp of smoke rising from `base` (in `layer` coordinates), gone by itself
static inline void BureauSmokeWisp(CALayer *layer, CGPoint base, CGFloat height, UIColor *color) {
    if (layer == nil || UIAccessibilityIsReduceMotionEnabled() || height < 2) {
        return;
    }
    CAShapeLayer *wisp = [CAShapeLayer layer];
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:base];
    [path addCurveToPoint:CGPointMake(base.x + height * 0.08, base.y - height * 0.5)
            controlPoint1:CGPointMake(base.x - height * 0.22, base.y - height * 0.18)
            controlPoint2:CGPointMake(base.x + height * 0.26, base.y - height * 0.32)];
    [path addCurveToPoint:CGPointMake(base.x - height * 0.04, base.y - height)
            controlPoint1:CGPointMake(base.x - height * 0.10, base.y - height * 0.68)
            controlPoint2:CGPointMake(base.x + height * 0.14, base.y - height * 0.84)];
    wisp.path = path.CGPath;
    wisp.fillColor = nil;
    wisp.strokeColor = color.CGColor;
    wisp.lineWidth = MAX(1.0, height * 0.07);
    wisp.lineCap = kCALineCapRound;
    wisp.strokeEnd = 0;
    wisp.opacity = 0;
    [layer addSublayer:wisp];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [wisp removeFromSuperlayer];
    }];
    CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    draw.fromValue = @0;
    draw.toValue = @1;
    draw.duration = 0.5;
    draw.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    CABasicAnimation *lift = [CABasicAnimation animationWithKeyPath:@"strokeStart"];
    lift.fromValue = @0;
    lift.toValue = @1;
    lift.beginTime = 0.25;
    lift.duration = 0.6;
    lift.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    rise.fromValue = @0;
    rise.toValue = @(-height * 0.35);
    rise.duration = 0.85;
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = @[@0, @0.75, @0.5, @0];
    fade.keyTimes = @[@0, @0.2, @0.6, @1];
    fade.duration = 0.85;
    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[draw, lift, rise, fade];
    group.duration = 0.85;
    group.fillMode = kCAFillModeForwards;
    group.removedOnCompletion = NO;
    [wisp addAnimation:group forKey:@"fumee"];
    [CATransaction commit];
}

// Flame (or its light core) of the icon, placed by the base point of the flame, `scale` points per
// unit of the icon (1024 units = the whole icon)
static inline UIBezierPath *BureauFlameAt(CGPoint base, CGFloat scale, BOOL core) {
    UIBezierPath *path = core ? BureauHearthCorePath() : BureauHearthFlamePath();
    CGPoint origin = BureauHearthFlameBase();
    CGAffineTransform t = CGAffineTransformMakeTranslation(-origin.x, -origin.y);
    t = CGAffineTransformConcat(t, CGAffineTransformMakeScale(scale, scale));
    t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(base.x, base.y));
    [path applyTransform:t];
    return path;
}

// Largest circle inside the flame (computed from its curves): radius 117.6 units, centre 126.5
// units above the base point. Used to make the flame cover a whole screen.
static const CGFloat BureauFlameInnerRadius = 117.6;
static const CGFloat BureauFlameInnerLift = 126.5;

static inline CGFloat BureauFlameCoverScale(CGRect rect) {
    return (hypot(rect.size.width, rect.size.height) / 2 + 24) / BureauFlameInnerRadius;
}

static inline CGPoint BureauFlameCoverBase(CGRect rect, CGFloat scale) {
    return CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect) + BureauFlameInnerLift * scale);
}

// Flame of the icon as a one-colour glyph (round button of the session): outline with the core
// cut out. `fire` 1 = full, smaller = a weaker fire (poor connection).
static inline UIImage *BureauFlameGlyph(CGFloat height, CGFloat fire) {
    CGFloat side = height;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        // Flame box in the icon space: x 388...636, y 310...720 (drawing moved up by 20)
        CGFloat k = side / 430.0;
        CGPoint base = CGPointMake(side / 2, side - 8 * k);
        UIBezierPath *flame = BureauFlameAt(base, fire * k, NO);
        [flame appendPath:BureauFlameAt(base, fire * k, YES)];
        flame.usesEvenOddFillRule = YES;
        [UIColor.blackColor setFill];
        [flame fill];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// Transparent image that keeps the place of the live hearth in a list row
static inline UIImage *BureauClearImage(CGFloat side) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {}];
}

#pragma mark Live views (implemented in StreamFrameViewController.m)

@class BureauRowHearthView;

// Hearth of the connection screen (dark background): flickers with a glow on the stones and a
// few rising embers, gives its flame to the picture when it arrives, turns red and dies down on a
// failure, calms down to a cold ember on a chosen end
@interface BureauHearthView : UIView
- (void)bureauStartFlicker;
- (void)bureauIgnite;                  // the picture is there: the stones fade (removes itself)
- (void)bureauHideFlame;               // the flame is taken over by the transition
- (void)bureauExtinguish;              // failure: red sputter, red ember, smoke
- (void)bureauCalmDown;                // chosen end: the flame sinks into a cold ember, smoke
- (void)bureauLand;                    // the hearth flying from the row lands in it: flare, sparks
- (void)bureauStoke;                   // touched while waiting: sparks and a flare
- (void)bureauSetWhirl:(BOOL)on;       // long wait: slow green vortex behind the fire
- (void)bureauSetBanked;               // no flame, only a faint ember (app switcher, offline preview)
- (CGPoint)flameBaseInView:(UIView *)view;
- (CGFloat)flameScale;                 // points per unit of the icon
// Opening: starts with the look of the PC row's hearth it flies from (colours, size of the fire,
// thicker stones) and takes its own on the way; the caller moves it. Row nil: only the fire grows.
- (void)bureauFlyFromRow:(BureauRowHearthView *)row duration:(CFTimeInterval)duration;
@end

// Small hearth of a PC row, colours of the list (light and dark)
@interface BureauRowHearthView : UIView
@property (nonatomic, readonly) BureauFlameState state;
@property (nonatomic) BOOL waking;     // "Réveil…": the ember is blown on
@property (nonatomic) BOOL closing;    // "Déconnexion…": the pilot light breathes
@property (nonatomic) BOOL dormant;    // empty list: the ember glows very slowly
- (void)setState:(BureauFlameState)state animated:(BOOL)animated;
- (void)setPressed:(BOOL)pressed;
- (void)bloom;                         // a halo of light opens around the hearth and fades
- (void)flare;                         // the tap that opens the PC: the flame leaps, light around it
- (void)putOut;                        // PC removed: flame out, smoke
- (void)puffSmoke;                     // a wisp of smoke rises (a session went back into this hearth)
- (CGPoint)flameBaseInView:(UIView *)view;
- (CGFloat)flameScale;                 // points per unit of the icon, for the current state
- (UIColor *)flameColor;               // resolved for the current appearance
- (UIColor *)coreColor;
- (UIColor *)stoneColor;
- (CGFloat)stoneWidth;                 // its stone line, in units of the icon (thicker when small)
- (CGFloat)fireSize;                   // its fire as a part of the full one, 0 for an ember
@end

// The flame of the icon as the window between two scenes. It grows from a small flame (a hearth's
// flame, given by its base point and scale) until it covers the view, or shrinks back into it:
// first a short flare in place, then a steady zoom into the flame. The edge glows emerald; at the
// small end the window is the flame itself (its colour and core), so it starts or ends exactly as
// the flame it comes from or goes into.
@interface BureauFlamePortal : NSObject
// `view` is seen only inside the flame (it is masked), above what lies behind it
+ (void)maskView:(UIView *)view opening:(BOOL)opening smallBase:(CGPoint)base smallScale:(CGFloat)scale
           flame:(UIColor *)flame core:(UIColor *)core duration:(CFTimeInterval)duration completion:(void (^)(void))completion;
// `veil` gets a flame-shaped hole that grows: what lies under the veil shows through
+ (void)openHoleInVeil:(UIView *)veil smallBase:(CGPoint)base smallScale:(CGFloat)scale
              duration:(CFTimeInterval)duration completion:(void (^)(void))completion;
@end

// Waiting sign of the whole app: a small flickering flame
@interface BureauFlameSpinnerView : UIView
@end

// Richer haptics of the fire (Core Haptics), plain impacts where it is not available
@interface BureauHapticPlayer : NSObject
+ (void)whooshRising:(BOOL)rising;     // the transitions: swells up, or dies away
+ (void)crackle;                       // fire stoked
@end

// The whole window under a hearth: while the session is re-lit in place (data mode, image) and
// while the home-screen action closes the PC session, so the list never shows in between
@interface BureauHearthCover : UIView
+ (BureauHearthCover *)showWithText:(NSString *)text relight:(BOOL)relight;
+ (BureauHearthCover *)current;
@property (nonatomic, readonly) BOOL relight;
- (void)calmDown;                      // chosen end: the flame sinks into a cold ember
- (void)extinguish;                    // failure: red
- (void)hideAfter:(NSTimeInterval)delay;
@end
