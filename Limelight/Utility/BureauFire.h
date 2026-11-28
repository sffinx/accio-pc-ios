//
//  BureauFire.h
//  Accio PC
//
//  The fire of the identity, alive: the hearth of the connection screen, the small hearth of each
//  PC row, the wall of flames of the transitions, the waiting flame, sparks and smoke. Floo powder
//  for those who know: powder thrown into the fire, emerald flames higher than you, the whirl of
//  the journey, soot on arrival. Nothing is written, everything is in the motion.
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

// Soft round particle (sparks, embers, powder), white so that each cell gives its colour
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

// Pseudo-random but always the same heights for flame tongues (no flicker from one build to the next)
static inline NSArray<NSNumber *> *BureauFlameHeights(NSUInteger count, CGFloat maximum, CGFloat minimumRatio, CGFloat seed) {
    NSMutableArray<NSNumber *> *heights = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        double v = sin((double)i * 12.9898 + seed * 78.233) * 43758.5453;
        v = v - floor(v);
        [heights addObject:@(maximum * (minimumRatio + (1 - minimumRatio) * v))];
    }
    return heights;
}

// Wall of flames: pointed tongues standing on the line `base`, tips raised by `heights`, closed
// down to `bottom`. Paths with the same number of tongues can be animated into one another.
static inline UIBezierPath *BureauFlameWallPath(CGFloat width, CGFloat base, CGFloat bottom, NSArray<NSNumber *> *heights) {
    UIBezierPath *path = [UIBezierPath bezierPath];
    NSUInteger count = MAX(heights.count, (NSUInteger)1);
    CGFloat w = (width + 4) / count;
    [path moveToPoint:CGPointMake(-2, bottom)];
    [path addLineToPoint:CGPointMake(-2, base)];
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat x0 = -2 + i * w;
        CGFloat x1 = x0 + w;
        CGFloat xm = (x0 + x1) / 2;
        CGFloat h = i < heights.count ? heights[i].doubleValue : 0;
        [path addCurveToPoint:CGPointMake(xm + w * 0.08, base - h)
                controlPoint1:CGPointMake(x0 + w * 0.30, base - h * 0.15)
                controlPoint2:CGPointMake(xm - w * 0.12, base - h * 0.70)];
        [path addCurveToPoint:CGPointMake(x1, base)
                controlPoint1:CGPointMake(xm + w * 0.02, base - h * 0.55)
                controlPoint2:CGPointMake(x1 - w * 0.25, base - h * 0.12)];
    }
    [path addLineToPoint:CGPointMake(width + 2, bottom)];
    [path closePath];
    return path;
}

// Circle of radius `radius` whose edge is made of flames licking outwards. Same number of points
// at every radius, so a growing ring can be animated.
static inline void BureauAppendFlameRing(UIBezierPath *path, CGPoint center, CGFloat radius, NSUInteger tongues, CGFloat phase) {
    NSUInteger steps = tongues * 12;
    for (NSUInteger i = 0; i <= steps; i++) {
        CGFloat a = (CGFloat)i / steps * 2 * M_PI;
        CGFloat wave = sin(tongues * a + phase);
        CGFloat lick = pow(MAX(0.0, wave), 3) * 0.11 + 0.025 * sin(tongues * 2.3 * a + phase * 1.7);
        CGFloat r = radius * (1 + lick);
        CGPoint point = CGPointMake(center.x + r * cos(a), center.y + r * sin(a));
        if (i == 0) {
            [path moveToPoint:point];
        } else {
            [path addLineToPoint:point];
        }
    }
    [path closePath];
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

// Flame of the icon as a one-colour glyph (round button of the session): outline with the core
// cut out. `fire` 1 = full, smaller = a weaker fire (poor connection).
static inline UIImage *BureauFlameGlyph(CGFloat height, CGFloat fire) {
    CGFloat side = height;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        // Flame box in the icon space: x 388...636, y 310...720 (drawing moved up by 20)
        CGFloat k = side / 430.0;
        CGPoint base = BureauHearthFlameBase();
        CGAffineTransform t = CGAffineTransformMakeTranslation(-base.x, -base.y);
        t = CGAffineTransformConcat(t, CGAffineTransformMakeScale(fire * k, fire * k));
        t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(side / 2, side - 8 * k));
        UIBezierPath *flame = BureauHearthFlamePath();
        [flame applyTransform:t];
        UIBezierPath *core = BureauHearthCorePath();
        [core applyTransform:t];
        [flame appendPath:core];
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

// Hearth of the connection screen (dark background): flickers with a glow on the stones and a
// few rising embers, flares up and fades on the first picture, turns red and dies down on a
// failure, calms down to a cold ember on a chosen end
@interface BureauHearthView : UIView
- (void)bureauStartFlicker;
- (void)bureauIgnite;                  // first picture: flare up and fade (removes itself)
- (void)bureauExtinguish;              // failure: red sputter, red ember, smoke
- (void)bureauCalmDown;                // chosen end: the flame sinks into a cold ember, smoke
- (void)bureauLand;                    // the flames of the opening fall into it: short flare
- (void)bureauStoke;                   // touched while waiting: sparks and a flare
- (void)bureauSetWhirl:(BOOL)on;       // long wait: slow green vortex behind the fire
- (void)bureauSetBanked;               // no flame, only a faint ember (app switcher, offline preview)
@end

// Small hearth of a PC row, colours of the list (light and dark)
@interface BureauRowHearthView : UIView
@property (nonatomic, readonly) BureauFlameState state;
@property (nonatomic) BOOL waking;     // "Réveil…": the ember is blown on
@property (nonatomic) BOOL closing;    // "Déconnexion…": the pilot light breathes
@property (nonatomic) BOOL dormant;    // empty list: the ember glows very slowly
- (void)setState:(BureauFlameState)state animated:(BOOL)animated;
- (void)setPressed:(BOOL)pressed;
- (void)throwPowder;                   // the tap that opens the PC
- (void)putOut;                        // PC removed: flame out, smoke
- (void)puffSmoke;                     // a wisp of smoke rises (a session went back into this hearth)
@end

// Wall of emerald flames rising over a whole view (opening a session, chosen disconnection)
@interface BureauFlameCurtainView : UIView
- (void)riseWithDuration:(NSTimeInterval)duration completion:(void (^)(void))completion;
// Once risen: the dark clears while the light of the flames falls into `point`
- (void)fallIntoPoint:(CGPoint)point duration:(NSTimeInterval)duration completion:(void (^)(void))completion;
@end

// Waiting sign of the whole app: a small flickering flame
@interface BureauFlameSpinnerView : UIView
@end

// Richer haptics of the fire (Core Haptics), plain impacts where it is not available
@interface BureauHapticPlayer : NSObject
+ (void)whooshRising:(BOOL)rising;     // flames of the transitions: swells up, or dies away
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
