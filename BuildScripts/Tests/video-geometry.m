#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <stdatomic.h>

static unsigned events;
static void BureauDiagEvent(NSString *name, NSDictionary *fields) {
    NSCAssert([name isEqualToString:@"native_video_size"] && [fields[@"w"] doubleValue] > 0,
              @"Dimensions réelles absentes du diagnostic");
    events++;
}

@interface ViewBase : NSObject
- (void)layoutSubviews;
@end
@implementation ViewBase
- (void)layoutSubviews {}
@end

@interface AccioVueFlux : ViewBase {
    float _proportions;
}
@property CGRect bounds;
@property (strong) CALayer *layer;
@property (readonly) CGSize bureauVideoSize;
@property unsigned layouts;
- (void)bureauSetVideoSize:(CGSize)size;
- (CGSize)tailleImage;
- (CGRect)cadreImage;
- (CGPoint)pointDansImage:(CGPoint)point;
- (void)setNeedsLayout;
- (void)layoutIfNeeded;
- (void)placerCalqueCurseur;
@end
@implementation AccioVueFlux
- (void)setNeedsLayout { self.layouts++; }
- (void)layoutIfNeeded { [self layoutSubviews]; }
- (void)placerCalqueCurseur {}
#include "view-under-test.inc"
@end

@interface Renderer : NSObject {
@public
    AccioVueFlux *_vue;
    BOOL _nativeConnection;
    CMVideoFormatDescriptionRef _description;
    float _proportions;
    atomic_bool _arret;
}
- (void)bureauApplyNativeVideoGeometry;
@end
@implementation Renderer
#include "renderer-under-test.inc"
@end

static void format(Renderer *renderer, int width, int height, NSDictionary *extensions) {
    if (renderer->_description) CFRelease(renderer->_description);
    renderer->_description = NULL;
    OSStatus status = CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_HEVC,
        width, height, (__bridge CFDictionaryRef)extensions, &renderer->_description);
    NSCAssert(status == noErr, @"Format synthétique CoreMedia refusé");
    [renderer bureauApplyNativeVideoGeometry];
}

static void near(CGFloat actual, CGFloat expected) {
    NSCAssert(fabs(actual - expected) < 0.001, @"Géométrie incorrecte : %.6f != %.6f", actual, expected);
}

static void checkArea(AccioVueFlux *view, CGSize expected) {
    CGSize area = [view tailleImage];
    near(area.width, expected.width);
    near(area.height, expected.height);
    CALayer *picture = view.layer.sublayers.firstObject;
    near(picture.bounds.size.width, expected.width);
    near(picture.bounds.size.height, expected.height);
    near(picture.position.x, CGRectGetMidX(view.bounds));
    near(picture.position.y, CGRectGetMidY(view.bounds));
    // Both the physical mouse and absolute touch use these existing coordinates.
    CGPoint first = [view pointDansImage:CGPointMake(-100, -100)];
    CGPoint last = [view pointDansImage:CGPointMake(10000, 10000)];
    near(first.x, 0); near(first.y, 0);
    near(last.x, expected.width); near(last.y, expected.height);
}

#include "keyboard-under-test.inc"

int main(void) {
    @autoreleasepool {
        CGSize sizes[] = {CGSizeMake(390, 844), CGSizeMake(844, 390), CGSizeMake(1024, 1366)};
        for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); ++i) {
            CGSize s = sizes[i];
            CGRect zone = CGRectMake(0, 0, s.width, s.height);
            NSCAssert(BureauClavierAncre(CGRectMake(0, s.height - 230, s.width, 230), zone, 34), @"Clavier ancré ignoré");
            NSCAssert(!BureauClavierAncre(CGRectMake(0, s.height - 34, s.width, 34), zone, 34), @"Barre d’accueil confondue avec le clavier");
            NSCAssert(!BureauClavierAncre(CGRectMake(0, s.height, s.width, 230), zone, 0), @"Clavier hors de la fenêtre");
            NSCAssert(!BureauClavierAncre(CGRectMake(50, 40, 260, 180), zone, 0), @"Clavier flottant");
        }
        AccioVueFlux *view = [AccioVueFlux new];
        view.bounds = CGRectMake(0, 0, 814, 410);
        view.layer = [CALayer layer];
        CALayer *video = [CALayer layer];
        video.name = @"AccioVideo";
        [view.layer addSublayer:video];
        [view bureauSetVideoSize:CGSizeMake(2442, 1230)];
        Renderer *renderer = [Renderer new];
        renderer->_vue = view;
        renderer->_nativeConnection = YES;
        [renderer bureauApplyNativeVideoGeometry]; // No format yet.
        NSCAssert(events == 0, @"Format absent pris en compte");

        // The reported build 152 failure: requested phone mode, actual 16:9 desktop.
        format(renderer, 2560, 1440, nil);
        checkArea(view, CGSizeMake(410 * 16.0 / 9.0, 410));
        near(renderer->_proportions, 16.0 / 9.0);
        NSCAssert(events == 1, @"Changement non enregistré");
        unsigned layouts = view.layouts;
        [renderer bureauApplyNativeVideoGeometry];
        NSCAssert(view.layouts == layouts && events == 1, @"Travail répété sans changement");

        // Rotation and zoom retain the same video-relative coordinate system.
        view.bounds = CGRectMake(0, 0, 410, 814);
        [view layoutSubviews];
        checkArea(view, CGSizeMake(410, 410 * 9.0 / 16.0));
        view.layer.affineTransform = CGAffineTransformMakeScale(3, 3);
        [view layoutSubviews];
        checkArea(view, CGSizeMake(410, 410 * 9.0 / 16.0));
        near(view.layer.affineTransform.a, 3);

        // A virtual screen matching the phone still fills the original picture area.
        view.bounds = CGRectMake(0, 0, 814, 410);
        format(renderer, 2442, 1230, nil);
        checkArea(view, CGSizeMake(814, 410));
        [view bureauSetVideoSize:CGSizeMake(NAN, 1)];
        [view bureauSetVideoSize:CGSizeMake(1, INFINITY)];
        [view bureauSetVideoSize:CGSizeMake(0, 1)];
        checkArea(view, CGSizeMake(814, 410));

        // CoreMedia presentation dimensions include pixel aspect and visible crop.
        format(renderer, 2560, 1440, @{
            (__bridge NSString *)kCMFormatDescriptionExtension_PixelAspectRatio: @{
                (__bridge NSString *)kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: @2,
                (__bridge NSString *)kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: @1}});
        near(view.bureauVideoSize.width / view.bureauVideoSize.height, 32.0 / 9.0);
        format(renderer, 2560, 1440, @{
            (__bridge NSString *)kCMFormatDescriptionExtension_CleanAperture: @{
                (__bridge NSString *)kCMFormatDescriptionKey_CleanApertureWidth: @2400,
                (__bridge NSString *)kCMFormatDescriptionKey_CleanApertureHeight: @1200,
                (__bridge NSString *)kCMFormatDescriptionKey_CleanApertureHorizontalOffset: @0,
                (__bridge NSString *)kCMFormatDescriptionKey_CleanApertureVerticalOffset: @0}});
        near(view.bureauVideoSize.width / view.bureauVideoSize.height, 2);

        // Model-independent windows: small phones, tablets, split view and ultrawide hosts.
        CGSize windows[] = {{320, 568}, {568, 320}, {1024, 768}, {768, 1024}, {507, 1024}};
        CGSize desktops[] = {{1920, 1080}, {2732, 2048}, {1080, 1920}, {3440, 1440}, {1280, 1024}};
        for (unsigned w = 0; w < sizeof(windows) / sizeof(*windows); ++w) {
            for (unsigned d = 0; d < sizeof(desktops) / sizeof(*desktops); ++d) {
                view.bounds = CGRectMake(0, 0, windows[w].width, windows[w].height);
                format(renderer, (int)desktops[d].width, (int)desktops[d].height, nil);
                [view layoutSubviews];
                CGFloat scale = MIN(windows[w].width / desktops[d].width, windows[w].height / desktops[d].height);
                checkArea(view, CGSizeMake(desktops[d].width * scale, desktops[d].height * scale));
            }
        }

        // The tvOS/legacy decoder is not modified by the native adaptation.
        renderer->_nativeConnection = NO;
        format(renderer, 1920, 1080, nil);
        near(view.bureauVideoSize.width / view.bureauVideoSize.height, 1.25);
        CFRelease(renderer->_description);
        puts("Géométrie validée : écran réel, rotation, zoom, pointeur, recadrage et pixels.");
    }
    return 0;
}
