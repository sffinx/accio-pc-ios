#import "BureauDegrade.h"
#import "BureauTrame.h"

// Les couleurs d’Accio sont définies en sRGB. Les convertir avant de prémultiplier
// évite notamment de mélanger un blanc monochrome avec du noir transparent.
static BOOL lireCouleurs(NSArray *colors, NSArray<NSNumber *> *positions,
                         CGColorSpaceRef space, BureauTable *table) {
    NSUInteger count = colors.count;
    if (count < 2 || count > 16 || (positions.count && positions.count != count)) return NO;
    BureauStop stops[16] = {0};
    for (NSUInteger i = 0; i < count; ++i) {
        CGFloat t = positions.count ? positions[i].doubleValue : (CGFloat)i / (count - 1);
        CGColorRef color = CGColorCreateCopyByMatchingToColorSpace(space, kCGRenderingIntentDefault,
                                                                   (__bridge CGColorRef)colors[i], NULL);
        if (!color) return NO;
        const CGFloat *rgba = CGColorGetComponents(color);
        stops[i].position = t;
        for (int c = 0; c < 3; ++c) stops[i].v[c] = rgba[c] * rgba[3];
        stops[i].v[3] = rgba[3];
        CGColorRelease(color);
    }
    BureauPreparerTable(table, stops, count);
    return YES;
}

static UIImage *trame(CGSize size, CGFloat scale, NSArray *colors, NSArray<NSNumber *> *positions,
                      BureauForme forme, CGPoint start, CGPoint end) {
    CGFloat largeur = round(size.width * scale), hauteur = round(size.height * scale);
    if (!(largeur >= 1 && hauteur >= 1 && largeur <= 8192 && hauteur <= 8192 &&
          largeur * hauteur <= 16777216)) return nil;
    int w = (int)largeur, h = (int)hauteur;
    // Le cache est partagé entre la page et la partie identique sous la barre d’état.
    static NSCache<NSArray *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.totalCostLimit = 32 * 1024 * 1024;
        cache.countLimit = 32;
    });
    NSArray *key = @[@(w), @(h), @(forme), colors ?: @[], positions ?: @[],
                     [NSValue valueWithCGPoint:start], [NSValue valueWithCGPoint:end]];
    UIImage *prior = [cache objectForKey:key];
    if (prior) return prior;

    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!space) return nil;
    BureauTable table;
    if (!lireCouleurs(colors, positions, space, &table)) {
        CGColorSpaceRelease(space);
        return nil;
    }
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 4 * w, space,
                                              kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    uint8_t *bytes = CGBitmapContextGetData(ctx);
    float cx = start.x * w, cy = start.y * h;
    float dx = (end.x - start.x) * w, dy = (end.y - start.y) * h;
    const BureauTable *lut = &table;
    // Uniquement lors d’un changement de taille ou de palette, jamais dans la boucle vidéo.
    void (^ligne)(size_t) = ^(size_t y) {
        BureauTracerLigne(lut, forme, w, (int)y, cx, cy, dx, dy, bytes + 4 * w * y);
    };
    if (w * h >= 512 * 512) {
        dispatch_apply(h, DISPATCH_APPLY_AUTO, ligne);
    } else {
        for (int y = 0; y < h; ++y) ligne(y);
    }
    CGImageRef ref = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!ref) return nil;
    UIImage *image = [UIImage imageWithCGImage:ref];
    CGImageRelease(ref);
    [cache setObject:image forKey:key cost:4 * w * h];
    return image;
}

@implementation BureauDegrade
- (instancetype)init {
    if ((self = [super init])) {
        _startPoint = CGPointMake(0.5, 0);
        _endPoint = CGPointMake(0.5, 1);
        _type = kCAGradientLayerAxial;
        self.opaque = NO;
        self.needsDisplayOnBoundsChange = YES;
        self.contentsScale = [UIGraphicsImageRendererFormat preferredFormat].scale;
    }
    return self;
}

- (instancetype)initWithLayer:(id)layer {
    if ((self = [super initWithLayer:layer]) && [layer isKindOfClass:BureauDegrade.class]) {
        BureauDegrade *source = layer;
        _colors = source.colors;
        _locations = source.locations;
        _type = source.type;
        _startPoint = source.startPoint;
        _endPoint = source.endPoint;
    }
    return self;
}

- (void)setColors:(NSArray *)colors {
    if ([_colors isEqualToArray:colors]) return;
    _colors = [colors copy];
    [self setNeedsDisplay];
}
- (void)setLocations:(NSArray<NSNumber *> *)locations {
    if ([_locations isEqualToArray:locations]) return;
    _locations = [locations copy];
    [self setNeedsDisplay];
}
- (void)setType:(CAGradientLayerType)type {
    if ([_type isEqualToString:type]) return;
    _type = [type copy];
    [self setNeedsDisplay];
}
- (void)setStartPoint:(CGPoint)p {
    if (CGPointEqualToPoint(p, _startPoint)) return;
    _startPoint = p;
    [self setNeedsDisplay];
}
- (void)setEndPoint:(CGPoint)p {
    if (CGPointEqualToPoint(p, _endPoint)) return;
    _endPoint = p;
    [self setNeedsDisplay];
}

- (void)display {
    BureauForme forme = [_type isEqualToString:kCAGradientLayerRadial] ? BureauRayon :
        [_type isEqualToString:kCAGradientLayerConic] ? BureauAngle : BureauAxe;
    UIImage *image = trame(self.bounds.size, self.contentsScale, _colors, _locations,
                           forme, _startPoint, _endPoint);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.contents = (__bridge id)image.CGImage;
    [CATransaction commit];
}
@end

void BureauPeindreDegrade(CGContextRef ctx, CGRect zone, NSArray *colors,
                          NSArray<NSNumber *> *positions, BOOL radial) {
    CGAffineTransform m = CGContextGetCTM(ctx);
    CGSize pixels = CGSizeMake(zone.size.width * hypot(m.a, m.b), zone.size.height * hypot(m.c, m.d));
    UIImage *image = trame(pixels, 1, colors, positions, radial ? BureauRayon : BureauAxe,
                           radial ? CGPointMake(0.5, 0.5) : CGPointZero, CGPointMake(1, 1));
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, zone.origin.x, CGRectGetMaxY(zone));
    CGContextScaleCTM(ctx, 1, -1);
    if (image) CGContextDrawImage(ctx, (CGRect){CGPointZero, zone.size}, image.CGImage);
    CGContextRestoreGState(ctx);
}
