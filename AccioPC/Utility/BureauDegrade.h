#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Les arrêts sont les mêmes que dans Core Animation. Seul le fond est calculé ici.
// L’opacité, les rotations et les transitions restent composées par Core Animation.
@interface BureauDegrade : CALayer
@property (nonatomic, copy) NSArray *colors;
@property (nonatomic, copy) NSArray<NSNumber *> *locations;
@property (nonatomic, copy) CAGradientLayerType type;
@property (nonatomic) CGPoint startPoint;
@property (nonatomic) CGPoint endPoint;
@end

// Vignettes, illustrations des modes d’écran et particules.
void BureauPeindreDegrade(CGContextRef ctx, CGRect zone, NSArray *colors,
                          NSArray<NSNumber *> *positions, BOOL radial);
