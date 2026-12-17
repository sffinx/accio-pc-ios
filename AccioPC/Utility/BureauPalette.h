//
//  BureauPalette.h
//  Accio PC
//
//  Visual identity: a hearth with the emerald flame of Floo powder. One hue (OKLCH 158) for every
//  colour, only lightness and chroma change. Source of truth = the OKLCH values in the comments;
//  the sRGB numbers are their exact conversion (design/palette_oklch.py, which also checks the
//  sRGB gamut and the contrasts). All colours are inside sRGB, so the icon PNG (sRGB) and the app
//  show the very same colours.
//  Header only (not in the Xcode project): import it by relative path.
//

#import <UIKit/UIKit.h>

static inline UIColor *BureauSRGB(CGFloat r, CGFloat g, CGFloat b) {
    return [UIColor colorWithRed:r green:g blue:b alpha:1];
}

static inline UIColor *BureauLightDark(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
    }];
}

// Accent on surfaces that stay dark in both appearances (session controls over the PC picture)
// oklch(0.78 0.16 158) #43D58F
static inline UIColor *BureauAccentOnDark(void) {
    return BureauSRGB(0.2614, 0.8371, 0.5616);
}

// Un liseré d’un pixel physique, y compris à 3×. Les contours de sélection restent plus épais.
static inline CGFloat BureauHairline(UIView *view) {
    CGFloat scale = view.traitCollection.displayScale;
    return 1.0 / (scale > 0 ? scale : [UIGraphicsImageRendererFormat preferredFormat].scale);
}

static inline UIColor *BureauGlassEdge(void) {
    return [BureauSRGB(0.65, 0.88, 0.76) colorWithAlphaComponent:0.23];
}

// Accent of the interface (buttons, menus, switches, selection).
// Light oklch(0.515 0.118 158) #097B4C: 5.3:1 on white, 4.75:1 on the grouped grey.
// Dark  oklch(0.78 0.16 158)   #43D58F: 9.1:1 on #1C1C1E.
static inline UIColor *BureauAccent(void) {
    return BureauLightDark(BureauSRGB(0.0342, 0.4830, 0.2999), BureauAccentOnDark());
}

// Text on the accent: white on the light accent (5.3:1), the hearth on the dark one (9.8:1)
static inline UIColor *BureauOnAccent(void) {
    return BureauLightDark(UIColor.whiteColor, BureauSRGB(0.0603, 0.0842, 0.0695));
}

// Icon and connection screen (always dark)
static inline UIColor *BureauFlame(void) { return BureauSRGB(0.1437, 0.8175, 0.5267); }  // oklch(0.76 0.17 158)  #25D086
static inline UIColor *BureauCore(void)  { return BureauSRGB(0.7711, 0.9810, 0.8531); }  // oklch(0.94 0.07 158)  #C5FADA
static inline UIColor *BureauHearth(void) { return BureauSRGB(0.0603, 0.0842, 0.0695); } // oklch(0.19 0.012 158) #0F1512
static inline UIColor *BureauStone(void) { return BureauSRGB(0.3282, 0.3673, 0.3426); }  // oklch(0.47 0.016 158) #545E57

// States of the flame in the PC list, light cell (white) / dark cell (#1C1C1E)
typedef NS_ENUM(NSInteger, BureauFlameState) {
    BureauFlameOffline = 0,   // grey ember
    BureauFlameSearching,     // greenish ember
    BureauFlameUnpaired,      // small grey flame: the PC is there but not linked
    BureauFlameOnline,        // pilot light: small flame
    BureauFlameSession,       // full fire: a session is open
};

// oklch(0.76 0.012) #ABB3AE, (0.60 0.14) #02985F 3.7:1, (0.90 0.075) #B5EECB,
// (0.64 0.016) #858F88 3.3:1, (0.66 0.08) #67A17F 3.0:1
static inline UIColor *BureauListStoneLight(void)  { return BureauSRGB(0.6710, 0.7037, 0.6827); }
static inline UIColor *BureauListFlameLight(void)  { return BureauSRGB(0.0066, 0.5977, 0.3720); }
static inline UIColor *BureauListCoreLight(void)   { return BureauSRGB(0.7083, 0.9325, 0.7972); }
static inline UIColor *BureauListEmberLight(void)  { return BureauSRGB(0.5197, 0.5617, 0.5349); }
static inline UIColor *BureauListSearchLight(void) { return BureauSRGB(0.4023, 0.6328, 0.4999); }
// oklch(0.50 0.014) #5D6660, (0.76 0.17) #25D086 8.5:1, (0.94 0.07) #C5FADA,
// (0.56 0.016) #6D7771 3.7:1, (0.66 0.075) #6AA081 5.7:1
static inline UIColor *BureauListStoneDark(void)   { return BureauSRGB(0.3644, 0.3991, 0.3771); }
static inline UIColor *BureauListFlameDark(void)   { return BureauFlame(); }
static inline UIColor *BureauListCoreDark(void)    { return BureauCore(); }
static inline UIColor *BureauListEmberDark(void)   { return BureauSRGB(0.4277, 0.4684, 0.4425); }
static inline UIColor *BureauListSearchDark(void)  { return BureauSRGB(0.4153, 0.6293, 0.5047); }

// Failure: the same fire turning red, hue 27 with the lightness steps of the emerald tokens.
// oklch(0.64 0.20 27) #ED4B43 5.0:1 on the hearth, (0.90 0.052 27) #FFD2CC, (0.50 0.15 27) #A83630
static inline UIColor *BureauFailFlame(void) { return BureauSRGB(0.9293, 0.2931, 0.2641); }
static inline UIColor *BureauFailCore(void)  { return BureauSRGB(0.9999, 0.8222, 0.7985); }
static inline UIColor *BureauFailEmber(void) { return BureauSRGB(0.6585, 0.2137, 0.1899); }
// Smoke oklch(0.62 0.01 158) #818884, cold ember of a fire put out oklch(0.40 0.012 158) #434A45
static inline UIColor *BureauSmoke(void)     { return BureauSRGB(0.5075, 0.5334, 0.5168); }
static inline UIColor *BureauColdEmber(void) { return BureauSRGB(0.2610, 0.2891, 0.2713); }

#pragma mark "Écran du PC" scene (0.12.0-alpha)

// The iPhone and the PC's screen drawn small in the settings, one scene per mode. Light / dark.
// Stage oklch(0.965 0.005) #F1F4F2 / (0.215 0.010) #161B18
static inline UIColor *BureauScreenStage(void) {
    return BureauLightDark(BureauSRGB(0.9442, 0.9586, 0.9492), BureauSRGB(0.0852, 0.1055, 0.0928));
}
// Body of both devices (0.985 0.003) #F8FBF9 / (0.30 0.012) #29302B; their outline is the list's
// ember (l_braise 3.0:1, d_braise 3.8:1 on the stage)
static inline UIColor *BureauScreenDevice(void) {
    return BureauLightDark(BureauSRGB(0.9743, 0.9830, 0.9774), BureauSRGB(0.1608, 0.1871, 0.1705));
}
static inline UIColor *BureauScreenDeviceLine(void) {
    return BureauLightDark(BureauListEmberLight(), BureauListEmberDark());
}
// Wallpaper of the desktop, top left to bottom right: (0.82 0.095) #8ED7AD → (0.62 0.120) #389C6A /
// (0.62 0.115) #3D9B6B → (0.38 0.075) #164E33
static inline UIColor *BureauScreenWall1(void) {
    return BureauLightDark(BureauSRGB(0.5569, 0.8440, 0.6773), BureauSRGB(0.2406, 0.6070, 0.4200));
}
static inline UIColor *BureauScreenWall2(void) {
    return BureauLightDark(BureauSRGB(0.2187, 0.6101, 0.4150), BureauSRGB(0.0874, 0.3065, 0.1986));
}
// A window: white / (0.94 0.015) #E3EEE7; its title bar (0.90 0.040) #C9E7D4 / (0.80 0.050) #A4C8B2;
// its lines of text (0.92 0.015) #DDE8E1 / (0.85 0.020) #C4D2C9
static inline UIColor *BureauScreenWindow(void) {
    return BureauLightDark(UIColor.whiteColor, BureauSRGB(0.8916, 0.9348, 0.9071));
}
static inline UIColor *BureauScreenWindowBar(void) {
    return BureauLightDark(BureauSRGB(0.7883, 0.9042, 0.8315), BureauSRGB(0.6418, 0.7844, 0.6965));
}
static inline UIColor *BureauScreenWindowLine(void) {
    return BureauLightDark(BureauSRGB(0.8659, 0.9088, 0.8813), BureauSRGB(0.7669, 0.8233, 0.7873));
}
// Taskbar (0.98 0.006) #F5FAF7 at 85 % / (0.21 0.015) #131A16 at 88 %; its icons (0.60 0.100) #459269 /
// (0.80 0.060) #9ECAAF
static inline UIColor *BureauScreenTaskbar(void) {
    return BureauLightDark([BureauSRGB(0.9618, 0.9791, 0.9679) colorWithAlphaComponent:0.85],
                           [BureauSRGB(0.0729, 0.1038, 0.0849) colorWithAlphaComponent:0.88]);
}
static inline UIColor *BureauScreenTaskIcon(void) {
    return BureauLightDark(BureauSRGB(0.2709, 0.5734, 0.4119), BureauSRGB(0.6193, 0.7922, 0.6869));
}
// A screen that is off: the hearth / (0.15 0.008) #080C0A, with a faint white reflection
static inline UIColor *BureauScreenOff(void) {
    return BureauLightDark(BureauHearth(), BureauSRGB(0.0332, 0.0479, 0.0386));
}
// Light of the chosen scene behind the iPhone: the list's flame
static inline UIColor *BureauScreenGlow(void) {
    return BureauLightDark(BureauListFlameLight(), BureauListFlameDark());
}

#pragma mark Hearth geometry (same as design/accio-pc-icone.svg, 1024 x 1024 space)

// The whole drawing is moved 20 up in the icon (optical centre): applied here too
static const CGFloat BureauHearthShift = -20;

static inline UIBezierPath *BureauHearthArchPath(void) {
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(300, 790)];
    [p addLineToPoint:CGPointMake(300, 500)];
    [p addArcWithCenter:CGPointMake(512, 500) radius:212 startAngle:M_PI endAngle:2 * M_PI clockwise:YES];
    [p addLineToPoint:CGPointMake(724, 790)];
    [p moveToPoint:CGPointMake(244, 790)];
    [p addLineToPoint:CGPointMake(780, 790)];
    [p applyTransform:CGAffineTransformMakeTranslation(0, BureauHearthShift)];
    return p;
}

static inline UIBezierPath *BureauHearthFlamePath(void) {
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(512, 330)];
    [p addCurveToPoint:CGPointMake(636, 580) controlPoint1:CGPointMake(556, 410) controlPoint2:CGPointMake(636, 456)];
    [p addCurveToPoint:CGPointMake(512, 740) controlPoint1:CGPointMake(636, 672) controlPoint2:CGPointMake(580, 740)];
    [p addCurveToPoint:CGPointMake(388, 580) controlPoint1:CGPointMake(444, 740) controlPoint2:CGPointMake(388, 672)];
    [p addCurveToPoint:CGPointMake(452, 418) controlPoint1:CGPointMake(388, 500) controlPoint2:CGPointMake(428, 466)];
    [p addCurveToPoint:CGPointMake(504, 496) controlPoint1:CGPointMake(464, 470) controlPoint2:CGPointMake(486, 494)];
    [p addCurveToPoint:CGPointMake(512, 330) controlPoint1:CGPointMake(494, 444) controlPoint2:CGPointMake(488, 386)];
    [p closePath];
    [p applyTransform:CGAffineTransformMakeTranslation(0, BureauHearthShift)];
    return p;
}

static inline UIBezierPath *BureauHearthCorePath(void) {
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(512, 500)];
    [p addCurveToPoint:CGPointMake(572, 630) controlPoint1:CGPointMake(540, 546) controlPoint2:CGPointMake(572, 572)];
    [p addCurveToPoint:CGPointMake(512, 712) controlPoint1:CGPointMake(572, 680) controlPoint2:CGPointMake(545, 712)];
    [p addCurveToPoint:CGPointMake(452, 632) controlPoint1:CGPointMake(479, 712) controlPoint2:CGPointMake(452, 680)];
    [p addCurveToPoint:CGPointMake(512, 500) controlPoint1:CGPointMake(452, 588) controlPoint2:CGPointMake(486, 560)];
    [p closePath];
    [p applyTransform:CGAffineTransformMakeTranslation(0, BureauHearthShift)];
    return p;
}

// Ember lying on the hearth floor (offline, searching)
static inline UIBezierPath *BureauHearthEmberPath(void) {
    // Low mound sunk a little into the floor line: readable even at list size
    return [UIBezierPath bezierPathWithOvalInRect:CGRectMake(512 - 110, 790 + BureauHearthShift - 88, 220, 68)];
}

// Bottom centre of the flame: small flames grow from here
static inline CGPoint BureauHearthFlameBase(void) {
    return CGPointMake(512, 740 + BureauHearthShift);
}

// One state of the list icon, drawn at `side` points with the given colours. The stone line is a
// bit thicker than in the app icon so it stays readable at list size.
static inline UIImage *BureauDrawFlameState(BureauFlameState state, CGFloat side, BOOL dark) {
    UIColor *stoneColor = dark ? BureauListStoneDark() : BureauListStoneLight();
    UIColor *flameColor = dark ? BureauListFlameDark() : BureauListFlameLight();
    UIColor *coreColor = dark ? BureauListCoreDark() : BureauListCoreLight();
    UIColor *emberColor = dark ? BureauListEmberDark() : BureauListEmberLight();
    UIColor *searchColor = dark ? BureauListSearchDark() : BureauListSearchLight();
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGFloat k = side / 1024.0;
        CGAffineTransform scale = CGAffineTransformMakeScale(k, k);
        UIBezierPath *arch = BureauHearthArchPath();
        [arch applyTransform:scale];
        arch.lineWidth = 56 * k;
        arch.lineCapStyle = kCGLineCapRound;
        [stoneColor setStroke];
        [arch stroke];
        if (state == BureauFlameOffline || state == BureauFlameSearching) {
            UIBezierPath *ember = BureauHearthEmberPath();
            [ember applyTransform:scale];
            [(state == BureauFlameSearching ? searchColor : emberColor) setFill];
            [ember fill];
            return;
        }
        // Pilot light (online, unpaired): 62 % of the fire, grown from the flame base.
        // The list stone line is thicker than the icon's: the full fire is 88 % so its tip
        // never touches the arch
        CGFloat f = state == BureauFlameSession ? 0.88 : 0.62;
        CGPoint base = BureauHearthFlameBase();
        CGAffineTransform grow = CGAffineTransformConcat(CGAffineTransformMakeTranslation(-base.x, -base.y),
                                 CGAffineTransformConcat(CGAffineTransformMakeScale(f, f),
                                                         CGAffineTransformMakeTranslation(base.x, base.y)));
        UIBezierPath *flame = BureauHearthFlamePath();
        [flame applyTransform:grow];
        [flame applyTransform:scale];
        [(state == BureauFlameUnpaired ? emberColor : flameColor) setFill];
        [flame fill];
        if (state != BureauFlameUnpaired) {
            UIBezierPath *core = BureauHearthCorePath();
            [core applyTransform:grow];
            [core applyTransform:scale];
            [coreColor setFill];
            [core fill];
        }
    }];
}

// List icon for a state, light and dark versions in one image asset: the image view switches by
// itself when the appearance changes. Cached (the list redraws its rows often).
static inline UIImage *BureauFlameStateImage(BureauFlameState state, CGFloat side) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
    });
    NSString *key = [NSString stringWithFormat:@"%ld-%.1f", (long)state, side];
    UIImageAsset *asset = [cache objectForKey:key];
    if (asset == nil) {
        UITraitCollection *lightTraits = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight];
        UITraitCollection *darkTraits = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
        asset = [[UIImageAsset alloc] init];
        // Original colours (never tinted), registered as such so the asset link is kept
        [asset registerImage:[BureauDrawFlameState(state, side, NO) imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal]
         withTraitCollection:lightTraits];
        [asset registerImage:[BureauDrawFlameState(state, side, YES) imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal]
         withTraitCollection:darkTraits];
        [cache setObject:asset forKey:key];
    }
    return [asset imageWithTraitCollection:[UITraitCollection currentTraitCollection]];
}
