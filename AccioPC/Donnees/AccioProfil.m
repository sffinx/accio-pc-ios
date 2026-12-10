#include "../Compatibility/InstallationIdentity.h"
// Profil d'Accio PC : réglages de départ adaptés à l'écran du téléphone, et leurs corrections
// appliquées une seule fois lors des mises à jour.

#import <UIKit/UIKit.h>
#import "AccioStore.h"

@implementation AccioStore (Bureau)

#pragma mark - Accio PC default profile

static NSString* const BUREAU_PROFILE_KEY = AccioKeyProfileV1;
static NSString* const AccioCleCodecAutomatique = @"AccioCodecAutomatiqueV1";

// Safe-area size of this screen in landscape, in physical pixels (same rule as the
// "Safe Area" resolution in Settings): long side minus the notch / Dynamic Island insets.
+ (CGSize) bureauSafeAreaSize {
    // Landscape safe area of this screen, in physical pixels: long side minus the Dynamic Island
    // insets on both sides, short side minus the home indicator (21 pt on Face ID iPhones in
    // landscape). Before build 62 the home indicator was ignored: the bottom of the PC (taskbar)
    // went under it.
    UIScreen* screen = [UIScreen mainScreen];
    CGFloat scale = screen.scale;
    CGFloat longSide = MAX(screen.bounds.size.width, screen.bounds.size.height) * scale;
    CGFloat shortSide = MIN(screen.bounds.size.width, screen.bounds.size.height) * scale;
    UIWindow* window = UIApplication.sharedApplication.delegate.window;
    UIEdgeInsets insets = window.safeAreaInsets;
    BOOL landscape = window.bounds.size.width > window.bounds.size.height;
    CGFloat side = landscape ? MAX(insets.left, insets.right) : insets.top;
    // Same value in both orientations (portrait reports 34 pt, landscape 20 pt on iOS 27):
    // otherwise the size depended on how the phone was held, and the settings showed a
    // "custom" resolution
    CGFloat bottom = insets.bottom > 0 ? (landscape ? insets.bottom : 20) : 0;
    CGFloat width = floor((longSide - 2 * side * scale) / 2) * 2;
    CGFloat height = floor((shortSide - bottom * scale) / 2) * 2;
    return CGSizeMake(width, height);
}

// Whole screen in landscape, in physical pixels (2796x1290 on an iPhone 15 Pro Max): the picture
// fills the screen, under the Dynamic Island and the rounded corners, instead of the safe area
// with black bars on both sides.
+ (CGSize) bureauFullScreenSize {
    UIScreen* screen = [UIScreen mainScreen];
    CGFloat scale = screen.scale;
    CGFloat longSide = MAX(screen.bounds.size.width, screen.bounds.size.height) * scale;
    CGFloat shortSide = MIN(screen.bounds.size.width, screen.bounds.size.height) * scale;
    return CGSizeMake(floor(longSide / 2) * 2, floor(shortSide / 2) * 2);
}

- (void) applyBureauProfile {
    CGSize size = [AccioStore bureauSafeAreaSize];
    NSInteger framerate = [UIScreen mainScreen].maximumFramesPerSecond > 62 ? 120 : 60;
    [self changeSettings:^(AccioSettings *s) {
        s.bitrate = @30000;               // 30 Mb/s (lower it on cellular)
        s.framerate = @(framerate);
        s.height = @((NSInteger)size.height);
        s.width = @((NSInteger)size.width);
        s.audioConfig = @2;               // stereo
        s.onscreenControls = @0;          // no on-screen controller
        s.optimizeGames = YES;            // lets the host virtual display match the phone
        s.multiController = NO;
        s.swapABXYButtons = NO;
        s.playAudioOnPC = NO;
        s.preferredCodec = AccioCodecAuto;   // AV1 when both ends can, else HEVC
        s.useFramePacing = YES;           // smoothest video
        s.enableHdr = NO;
        s.btMouseSupport = NO;
        s.absoluteTouchMode = NO;         // touchpad
        s.statsOverlay = NO;
    }];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:BUREAU_PROFILE_KEY];
}

// Applied once (fresh install or first launch of this version); later changes are kept.
- (void) applyBureauProfileIfNeeded {
    if (![[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_PROFILE_KEY]) {
        [self applyBureauProfile];
    }
    // Once (0.17.0): HEVC, the former recommended format, becomes Automatic. Automatic offers
    // the same HEVC and H.264, plus AV1 when the iPhone proves it decodes it.
    if (![[NSUserDefaults standardUserDefaults] boolForKey:AccioCleCodecAutomatique]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioCleCodecAutomatique];
        if ([self settings].preferredCodec == AccioCodecHEVC) {
            [self changeSettings:^(AccioSettings *s) { s.preferredCodec = AccioCodecAuto; }];
        }
    }
    // Once (build 58): back to "visible edges". The whole screen of builds 55-57 hid the PC's
    // edges under the Dynamic Island and the rounded corners; it stays one tap away.
    // Once (build 64): 2442x1226 of build 62-63 (portrait guess of the home indicator) becomes
    // the real landscape value
    if (![[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyVisibleEdgesV4]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioKeyVisibleEdgesV4];
        AccioSettings* cur = [self settings];
        CGSize safe = [AccioStore bureauSafeAreaSize];
        if ([cur.width intValue] == (int)safe.width && [cur.height intValue] != (int)safe.height &&
            abs([cur.height intValue] - (int)safe.height) <= 8) {
            [self bureauSaveResolution:safe];
        }
    }
    // Once (build 62): "visible edges" also keeps clear of the home indicator
    if (![[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyVisibleEdgesV3]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioKeyVisibleEdgesV3];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioKeyVisibleEdgesV2];
        AccioSettings* cur = [self settings];
        CGSize safe = [AccioStore bureauSafeAreaSize];
        CGSize full = [AccioStore bureauFullScreenSize];
        if ([cur.width intValue] == (int)safe.width && [cur.height intValue] == (int)full.height && safe.height < full.height) {
            [self bureauSaveResolution:safe];
        }
    }
    if (![[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyVisibleEdgesV2]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioKeyVisibleEdgesV2];
        if ([AccioStore bureauImageIsFullScreen]) {
            [self bureauSaveResolution:[AccioStore bureauSafeAreaSize]];
        }
    }
}

// Changes only the resolution, every other setting kept
- (void) bureauSaveResolution:(CGSize)size {
    [self changeSettings:^(AccioSettings *s) {
        s.height = @((NSInteger)size.height);
        s.width = @((NSInteger)size.width);
    }];
}

// Whole screen (picture under the Dynamic Island and the corners) or visible edges (safe area,
// narrow black bands on the sides)
+ (BOOL) bureauImageIsFullScreen {
    AccioSettings* cur = [AccioStore.shared settings];
    CGSize full = [AccioStore bureauFullScreenSize];
    return [cur.width intValue] == (int)full.width && [cur.height intValue] == (int)full.height;
}

+ (void) bureauSetImageFullScreen:(BOOL)fullScreen {
    [AccioStore.shared bureauSaveResolution:(fullScreen ? [AccioStore bureauFullScreenSize] : [AccioStore bureauSafeAreaSize])];
}

@end
