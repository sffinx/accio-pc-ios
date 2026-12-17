// Banc UIKit isolé. Les vues de production sont extraites par test-rendu.py.
#import "BureauDegrade.h"
#import "BureauPalette.h"
#import "Vues.h"

static void planche(CGSize size, int scale, BOOL dark) {
    NSInteger style = dark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    UITraitCollection *traits = [UITraitCollection traitCollectionWithTraitsFromCollections:@[
        [UITraitCollection traitCollectionWithUserInterfaceStyle:style],
        [UITraitCollection traitCollectionWithDisplayScale:scale]]];
    [traits performAsCurrentTraitCollection:^{
        BureauGradientView *page = [[BureauGradientView alloc] initWithFrame:(CGRect){CGPointZero,size}];
        BureauDegrade *ground = (BureauDegrade *)page.layer;
        ground.contentsScale = scale;
        ground.type = kCAGradientLayerRadial;
        ground.startPoint = CGPointMake(.5,.3);
        ground.endPoint = CGPointMake(1.15,1);
        UIColor *middle = dark ? BureauSRGB(.0941,.1255,.1098) : BureauSRGB(.9686,.9725,.9686);
        ground.colors = @[(id)middle.CGColor,(id)BureauPageGround().CGColor];
        [ground displayIfNeeded];
        assert(ground.contents && CGImageGetWidth((__bridge CGImageRef)ground.contents) == size.width*scale);
        BureauTopShadeView *shade = [[BureauTopShadeView alloc] initWithFrame:CGRectMake(0,0,size.width,64)];
        [page addSubview:shade];
        shade.ground.startPoint = ground.startPoint;
        shade.ground.endPoint = ground.endPoint;
        shade.ground.contentsScale = scale;
        shade.ground.colors = ground.colors;
        [shade setNeedsLayout];
        [shade layoutIfNeeded];
        [shade.ground displayIfNeeded];
        assert(shade.ground.contents == ground.contents);
        BureauDegrade *halo = [BureauDegrade layer];
        halo.frame = CGRectMake(size.width/2-102,18,204,204);
        halo.startPoint = CGPointMake(.5,.5);
        halo.endPoint = CGPointMake(1,1);
        halo.type = kCAGradientLayerRadial;
        halo.contentsScale = scale;
        UIColor *accent = BureauAccent();
        halo.colors = @[(id)[accent colorWithAlphaComponent:.32].CGColor,(id)UIColor.clearColor.CGColor];
        [ground addSublayer:halo];
        [halo displayIfNeeded];
        assert(halo.contents);
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
        f.scale = scale;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:f];
        UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [ground renderInContext:ctx.CGContext];
            [BureauDrawFlameState(BureauFlameSession,112,dark) drawAtPoint:CGPointMake(size.width/2-56,64)];
            for (int i=0; i<=4; ++i) {
                [BureauDrawFlameState(i,40,dark) drawAtPoint:CGPointMake(size.width/2-140+i*60,185)];
            }
            int cols = size.width < 630 ? 2 : 4;
            for (int i=0; i<4; ++i) {
                CGRect frame = CGRectMake(size.width/2-cols*77+154*(i%cols),250+104*(i/cols),150,94);
                BureauScreenSceneView *scene = [[BureauScreenSceneView alloc] initWithFrame:frame];
                scene.mode = i;
                scene.glow = YES;
                CGContextSaveGState(ctx.CGContext);
                CGContextTranslateCTM(ctx.CGContext,frame.origin.x,frame.origin.y);
                CGContextClipToRect(ctx.CGContext,scene.bounds);
                [scene drawRect:scene.bounds];
                CGContextRestoreGState(ctx.CGContext);
            }
        }];
        NSString *nom = [NSString stringWithFormat:@"Documents/%d-%d-%d-%d.png",
                         (int)size.width,(int)size.height,scale,dark];
        if (![UIImagePNGRepresentation(image) writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:nom]
                                              atomically:YES]) abort();
    }];
}

@interface Banc : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation Banc
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
    dispatch_async(dispatch_get_main_queue(), ^{
        const int tailles[][3]={{375,667,2},{393,852,3},{430,932,3},{1024,1366,2}};
        for (int i=0; i<4; ++i) for (int d=0; d<2; ++d) for (int r=0; r<2; ++r) @autoreleasepool {
            planche(CGSizeMake(tailles[i][r],tailles[i][1-r]),tailles[i][2],d);
        }
    });
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass(Banc.class)); }
}
