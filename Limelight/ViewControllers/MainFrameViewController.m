//  MainFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import ImageIO;

#import "MainFrameViewController.h"
#if !TARGET_OS_TV
#import "../Stream/TailscaleBridge.h"
#endif
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Connection.h"
#import "StreamManager.h"
#import "Utils.h"
#import "UIComputerView.h"
#import "UIAppView.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import "WakeOnLanManager.h"
#import "AppListResponse.h"
#import "ServerInfoResponse.h"
#import "StreamFrameViewController.h"
#import "LoadingFrameViewController.h"
#import "ComputerScrollView.h"
#import "TemporaryApp.h"
#import "IdManager.h"
#import "ConnectionHelper.h"

#if !TARGET_OS_TV
#import "SettingsViewController.h"
#else
#import <sys/utsname.h>
#endif

#import <VideoToolbox/VideoToolbox.h>
#if !TARGET_OS_TV
#import <Network/Network.h>
#include <os/proc.h>
#include <sys/utsname.h>
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauPalette.h"
#import "../Utility/BureauMotion.h"
#import "../Utility/BureauFire.h"
#import "HttpResponse.h"
#import "HttpRequest.h"

static __weak MainFrameViewController *BureauMainFrame;
static NSString *BureauClosingHostUUID; // PC whose session is being closed: its row says so
static BOOL BureauLandingExpected;      // chosen disconnection: a soft tap when the screen lands in its row
static CFTimeInterval BureauLandedAt;   // when a session last landed back in its row
static void (^BureauLandingWaiter)(void); // the PC's answer, waiting for the session to land in its row

static void BureauReleaseLandingWaiter(void) {
    void (^waiter)(void) = BureauLandingWaiter;
    BureauLandingWaiter = nil;
    if (waiter != nil) {
        waiter();
    }
}

// The PC's answer to a disconnection shows in its row once the session flying back there has
// landed, a beat after it: the fire goes out in the row, never under the transition, and the two
// taps never come together. Never more than 1.5 s late.
static void BureauAfterLanding(void (^then)(void)) {
    if (BureauLandingExpected) {
        BureauLandingWaiter = then;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BureauReleaseLandingWaiter();
        });
        return;
    }
    CFTimeInterval wait = BureauLandedAt + 0.35 - CACurrentMediaTime();
    if (wait > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), then);
    } else {
        then();
    }
}
static BOOL BureauPathKnown, BureauPathExpensive, BureauPathConstrained, BureauSessionDataMode, BureauPathWifi, BureauPathCell;
// 0 = automatic (on with mobile data), 1 = on by choice (any network, e.g. weak Wi-Fi),
// -1 = off by choice (forgotten back on an ordinary Wi-Fi)
static NSString *const BUREAU_DATA_CHOICE_KEY = @"MoonlightBureauDataModeChoice";
#endif

#include <Limelight.h>

#if !TARGET_OS_TV
// Moonlight Bureau: gradient background whose layer always has the view's size (rotation
// included). A sublayer kept the old width after a rotation: a lighter band cut on one side.
@interface BureauGradientView : UIView
@end
@implementation BureauGradientView
+ (Class)layerClass {
    return [CAGradientLayer class];
}
@end
#endif


#if !TARGET_OS_TV
#pragma mark - Moonlight Bureau: native settings sheet

// Blocks kept in dictionaries must live on the heap
static id BureauCopy(id block) {
    return [block copy];
}

// Liquid Glass on iOS 26+, system material before
static UIVisualEffect *BureauGlassEffect(void) {
    if (@available(iOS 26.0, *)) {
        return [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
}

// Réglages as an iOS sheet (inset grouped list, pop-up choices like the Settings app), saved
// at each change. Replaces the side panel of Moonlight, which slid the whole screen sideways.
@interface BureauSettingsViewController : UITableViewController
@end

@implementation BureauSettingsViewController {
    TemporarySettings *_s;
    NSArray<NSDictionary *> *_sections;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Réglages";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"OK" style:UIBarButtonItemStyleDone
                                                                             target:self action:@selector(bureauClose)];
    _s = [[[DataManager alloc] init] getSettings];
    [self bureauBuild];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bureauBuild];
    [self.tableView reloadData];
}

- (void)bureauClose {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)bureauSave {
    [[[DataManager alloc] init] saveSettingsWithBitrate:[_s.bitrate integerValue]
                                              framerate:[_s.framerate integerValue]
                                                 height:[_s.height integerValue]
                                                  width:[_s.width integerValue]
                                            audioConfig:[_s.audioConfig integerValue]
                                       onscreenControls:[_s.onscreenControls integerValue]
                                          optimizeGames:_s.optimizeGames
                                        multiController:_s.multiController
                                        swapABXYButtons:_s.swapABXYButtons
                                              audioOnPC:_s.playAudioOnPC
                                         preferredCodec:_s.preferredCodec
                                         useFramePacing:_s.useFramePacing
                                              enableHdr:_s.enableHdr
                                         btMouseSupport:_s.btMouseSupport
                                      absoluteTouchMode:_s.absoluteTouchMode
                                           statsOverlay:_s.statsOverlay];
}

// Rows: @{t: title, k: kind (menu, switch, action, value), o: options [[label, value]], v: current value,
// set: block(value), run: block(), val: text on the right, red: destructive}
- (void)bureauBuild {
    __weak typeof(self) weakSelf = self;
    TemporarySettings *s = _s;
    CGSize full = [DataManager bureauFullScreenSize];
    CGSize safe = [DataManager bureauSafeAreaSize];
    BOOL isFull = [s.width intValue] == (int)full.width && [s.height intValue] == (int)full.height;
    BOOL isSafe = [s.width intValue] == (int)safe.width && [s.height intValue] == (int)safe.height;
    NSMutableArray *display = [NSMutableArray arrayWithArray:@[@[@"Bords visibles", @0], @[@"Écran entier", @1]]];
    if (!isFull && !isSafe) {
        [display addObject:@[[NSString stringWithFormat:@"%@ × %@", s.width, s.height], @2]];
    }
    NSMutableArray *fps = [NSMutableArray arrayWithArray:@[@[@"30 images/s", @30], @[@"60 images/s", @60]]];
    if ([UIScreen mainScreen].maximumFramesPerSecond >= 120) {
        [fps addObject:@[@"120 images/s", @120]];
    }
    int mbps = (int)lround([s.bitrate intValue] / 1000.0);
    NSArray *rates = @[@10, @20, @30, @50, @80];
    NSNumber *rate = @10;
    for (NSNumber *r in rates) {
        if (abs([r intValue] - mbps) < abs([rate intValue] - mbps)) {
            rate = r;
        }
    }
    NSMutableArray *rateOptions = [NSMutableArray array];
    for (NSNumber *r in rates) {
        [rateOptions addObject:@[[NSString stringWithFormat:@"%@ Mb/s", r], r]];
    }

    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    NSDictionary *ts = [self bureauTailscale];
    NSString *tsState = [ts[@"state"] isKindOfClass:[NSString class]] ? ts[@"state"] : @"";
    NSString *tsText = [ts[@"forwarding"] boolValue] ? @"Actif" :
        ([tsState isEqualToString:@"NeedsLogin"] ? @"Connexion requise" :
         ([tsState isEqualToString:@"Running"] ? @"Aucun PC joignable" : @"Démarrage…"));

    _sections = @[
        @{@"h": @"Image",
          @"f": [NSString stringWithFormat:@"%.0f Go/h au plus à %d Mb/s.", mbps * 0.45, mbps],
          @"r": @[
              @{@"t": @"Affichage", @"k": @"menu", @"o": display, @"v": @(isFull ? 1 : (isSafe ? 0 : 2)),
                @"set": BureauCopy(^(NSNumber *v) {
                    if ([v intValue] == 2) { return; }
                    CGSize size = [v intValue] == 1 ? full : safe;
                    s.width = @((int)size.width);
                    s.height = @((int)size.height);
                })},
              @{@"t": @"Fluidité", @"k": @"menu", @"o": fps, @"v": @([s.framerate intValue]),
                @"set": BureauCopy(^(NSNumber *v) { s.framerate = v; })},
              @{@"t": @"Qualité maximale", @"k": @"menu", @"o": rateOptions, @"v": rate,
                @"set": BureauCopy(^(NSNumber *v) { s.bitrate = @([v intValue] * 1000); })},
              @{@"t": @"Format vidéo", @"k": @"menu",
                @"o": @[@[@"HEVC (recommandé)", @(CODEC_PREF_HEVC)], @[@"H.264", @(CODEC_PREF_H264)], @[@"Automatique", @(CODEC_PREF_AUTO)]],
                @"v": @((int)s.preferredCodec),
                @"set": BureauCopy(^(NSNumber *v) { s.preferredCodec = [v intValue]; })},
              @{@"t": @"Image régulière", @"k": @"switch", @"v": @(s.useFramePacing),
                @"set": BureauCopy(^(NSNumber *v) { s.useFramePacing = [v boolValue]; })},
          ]},
        @{@"h": @"Données mobiles",
          @"f": @"60 i/s et 6 Mb/s au plus.",
          @"r": @[
              @{@"t": @"Mode données", @"k": @"menu",
                @"o": @[@[@"Automatique", @0], @[@"Toujours", @1], @[@"Jamais", @(-1)]],
                @"v": @([MainFrameViewController bureauDataModeChoice]),
                @"set": BureauCopy(^(NSNumber *v) { [MainFrameViewController bureauSetDataModeChoice:[v integerValue]]; })},
          ]},
        @{@"h": @"Contrôle",
          @"r": @[
              @{@"t": @"Toucher", @"k": @"menu", @"o": @[@[@"Pavé tactile", @NO], @[@"Toucher direct", @YES]], @"v": @(s.absoluteTouchMode),
                @"set": BureauCopy(^(NSNumber *v) { s.absoluteTouchMode = [v boolValue]; })},
              @{@"t": @"Son", @"k": @"menu", @"o": @[@[@"Sur l'iPhone", @NO], @[@"Sur le PC", @YES]], @"v": @(s.playAudioOnPC),
                @"set": BureauCopy(^(NSNumber *v) { s.playAudioOnPC = [v boolValue]; })},
          ]},
        @{@"h": @"Session",
          @"r": @[
              @{@"t": @"Fermer la session en quittant", @"k": @"switch",
                @"v": @([[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauQuitOnKill"]),
                @"set": BureauCopy(^(NSNumber *v) { [[NSUserDefaults standardUserDefaults] setBool:[v boolValue] forKey:@"MoonlightBureauQuitOnKill"]; })},
          ]},
        @{@"h": @"Accès à distance",
          @"r": @[
              @{@"t": @"Tailscale", @"k": @"value", @"val": tsText,
                @"run": BureauCopy(^{ [BureauMainFrame bureauShowTailscale]; })},
          ]},
        @{@"h": @"Dépannage",
          @"f": [NSString stringWithFormat:@"Accio PC %@ (%@)",
                 info[@"CFBundleShortVersionString"] ?: @"", info[@"CFBundleVersion"] ?: @""],
          @"r": @[
              @{@"t": @"Mode diagnostic", @"k": @"switch", @"v": @(BureauDiagEnabled()),
                @"set": BureauCopy(^(NSNumber *v) { BureauDiagSetEnabled([v boolValue]); })},
              @{@"t": @"Lancer un diagnostic complet", @"k": @"action",
                @"run": BureauCopy(^{ [MainFrameViewController bureauRunDiagnosticForHost:nil extra:nil]; })},
              @{@"t": @"Rétablir les réglages recommandés", @"k": @"action", @"red": @YES,
                @"run": BureauCopy(^{ [weakSelf bureauConfirmReset]; })},
          ]},
    ];
}

- (NSDictionary *)bureauTailscale {
    char *raw = MBTailscaleStatus();
    if (raw == NULL) {
        return @{};
    }
    NSDictionary *ts = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:raw length:strlen(raw)] options:0 error:nil];
    free(raw);
    return [ts isKindOfClass:[NSDictionary class]] ? ts : @{};
}

- (void)bureauChanged {
    [self bureauSave];
    [self bureauBuild];
    [UIView performWithoutAnimation:^{
        [self.tableView reloadData];
    }];
}

- (void)bureauConfirmReset {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Rétablir les réglages recommandés ?"
                                                                   message:@"Bords visibles, 120 images/s, 30 Mb/s, HEVC, pavé tactile, son sur l'iPhone."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Rétablir" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [[[DataManager alloc] init] applyBureauProfile];
        self->_s = [[[DataManager alloc] init] getSettings];
        [self bureauBuild];
        [self.tableView reloadData];
        BureauHaptic(BureauHapticSuccess);
        [MainFrameViewController bureauShowDone:@"Réglages rétablis"];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [_sections[section][@"r"] count];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _sections[section][@"h"];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _sections[section][@"f"];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = _sections[indexPath.section][@"r"][indexPath.row];
    NSString *kind = row[@"k"];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = [kind isEqualToString:@"value"] ? [UIListContentConfiguration valueCellConfiguration] : [cell defaultContentConfiguration];
    content.text = row[@"t"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if ([kind isEqualToString:@"menu"]) {
        void (^set)(NSNumber *) = row[@"set"];
        NSMutableArray *actions = [NSMutableArray array];
        __weak typeof(self) weakSelf = self;
        for (NSArray *option in row[@"o"]) {
            UIAction *action = [UIAction actionWithTitle:option[0] image:nil identifier:nil handler:^(UIAction *a) {
                set(option[1]);
                [weakSelf bureauChanged];
            }];
            action.state = [option[1] isEqual:row[@"v"]] ? UIMenuElementStateOn : UIMenuElementStateOff;
            [actions addObject:action];
        }
        UIButtonConfiguration *conf = [UIButtonConfiguration plainButtonConfiguration];
        conf.indicator = UIButtonConfigurationIndicatorPopup;
        conf.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 0);
        UIButton *button = [UIButton buttonWithConfiguration:conf primaryAction:nil];
        button.menu = [UIMenu menuWithChildren:actions];
        button.showsMenuAsPrimaryAction = YES;
        button.changesSelectionAsPrimaryAction = YES;
        [button sizeToFit];
        cell.accessoryView = button;
        cell.accessibilityHint = @"Choisir une valeur";
    } else if ([kind isEqualToString:@"switch"]) {
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = [row[@"v"] boolValue];
        void (^set)(NSNumber *) = row[@"set"];
        __weak typeof(self) weakSelf = self;
        __weak UISwitch *weakToggle = toggle;
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *a) {
            set(@(weakToggle.on));
            [weakSelf bureauChanged];
        }] forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    } else if ([kind isEqualToString:@"action"]) {
        content.textProperties.color = [row[@"red"] boolValue] ? UIColor.systemRedColor : self.view.tintColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else if ([kind isEqualToString:@"value"]) {
        content.secondaryText = row[@"val"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = _sections[indexPath.section][@"r"][indexPath.row];
    void (^run)(void) = row[@"run"];
    if (run != nil) {
        run();
    }
}
@end
#endif

#if !TARGET_OS_TV
#pragma mark - Accio PC: session transition

// The session opens from the hearth of its PC's row: that hearth flies to the middle of the screen
// while the dark of the icon opens around it, like an app from its icon on the home screen, and it
// lands as the hearth of the connection screen. It ends the same way back: the screen shrinks into
// the dark of the icon, which flies back on the same arc into the row. The list itself never
// moves. With Reduce Motion, a fade.

// Easing of what moves on screen, cubic-bezier(0.4, 0, 0.2, 1): it leaves gently, travels and
// settles softly. Progress (0 to 1) at the time t (0 to 1).
static CGFloat BureauEaseStandard(CGFloat t) {
    if (t <= 0) {
        return 0;
    }
    if (t >= 1) {
        return 1;
    }
    const CGFloat x1 = 0.4;
    const CGFloat x2 = 0.2;
    CGFloat lo = 0;
    CGFloat hi = 1;
    CGFloat s = t;
    for (int i = 0; i < 30; i++) {
        CGFloat x = 3 * (1 - s) * (1 - s) * s * x1 + 3 * (1 - s) * s * s * x2 + s * s * s;
        if (fabs(x - t) < 1e-6) {
            break;
        }
        if (x < t) {
            lo = s;
        } else {
            hi = s;
        }
        CGFloat slope = 3 * (1 - s) * (1 - s) * x1 + 6 * (1 - s) * s * (x2 - x1) + 3 * s * s * (1 - x2);
        CGFloat next = slope > 1e-6 ? s - (x - t) / slope : -1;
        s = (next > lo && next < hi) ? next : (lo + hi) / 2;
    }
    return 3 * (1 - s) * s * s + s * s * s;
}

static CAKeyframeAnimation *BureauKeyframes(NSString *keyPath, NSArray *values, NSArray<NSNumber *> *times, CFTimeInterval duration) {
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:keyPath];
    animation.values = values;
    animation.keyTimes = times;
    animation.duration = duration;
    return animation;
}

// The arc between a PC's row and the middle of the screen, the same both ways: the straight line,
// bowed towards the top of the screen (8 % of its length, 36 pt at most). Tossed into the hearth
// from a row above it, rising like a flame from a row below.
static CGPoint BureauArcBow(CGPoint row, CGPoint middle) {
    CGFloat dx = middle.x - row.x;
    CGFloat dy = middle.y - row.y;
    CGFloat length = hypot(dx, dy);
    if (length <= 1) {
        return CGPointZero;
    }
    CGPoint normal = CGPointMake(dy / length, -dx / length);
    if (normal.y > 0 || (normal.y == 0 && normal.x < 0)) {
        normal = CGPointMake(-normal.x, -normal.y);
    }
    CGFloat depth = MIN(length * 0.08, 36);
    return CGPointMake(normal.x * depth, normal.y * depth);
}

// Point of the arc at u: 0 in the row, 1 in the middle
static CGPoint BureauArcPoint(CGPoint row, CGPoint middle, CGPoint bow, CGFloat u) {
    CGFloat lift = 4 * u * (1 - u);
    return CGPointMake(row.x + (middle.x - row.x) * u + bow.x * lift, row.y + (middle.y - row.y) * u + bow.y * lift);
}

// Corners of the dark of the icon at a size: an app icon's when small, about the screen's when large
static CGFloat BureauTileCorner(CGFloat width, CGFloat height) {
    return MIN(MIN(width, height) * 0.2237, 44);
}

@interface BureauHearthAnimator : NSObject <UIViewControllerAnimatedTransitioning>
@property (nonatomic) BOOL opening;
@property (nonatomic, copy) BureauRowHearthView *(^rowHearth)(void); // hearth of the PC's row, nil if not on screen
@end

@implementation BureauHearthAnimator

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)context {
    // As long as the haptic swell (BureauHapticPlayer): its last tap is the landing of the opening
    return [context isAnimated] ? (self.opening ? 0.55 : 0.5) : 0;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
    UIViewController *fromVC = [context viewControllerForKey:UITransitionContextFromViewControllerKey];
    UIViewController *toVC = [context viewControllerForKey:UITransitionContextToViewControllerKey];
    UIView *fromView = [context viewForKey:UITransitionContextFromViewKey] ?: fromVC.view;
    UIView *toView = [context viewForKey:UITransitionContextToViewKey] ?: toVC.view;
    toView.frame = [context finalFrameForViewController:toVC];
    if (self.opening) {
        [self bureauOpen:context from:fromView to:toView target:toVC];
    } else {
        [self bureauClose:context from:fromView to:toView target:fromVC];
    }
}

// The hearth of the PC's row and its square in the container, if it is on screen
- (BureauRowHearthView *)bureauRowIn:(UIView *)container square:(CGRect *)square {
    BureauRowHearthView *row = self.rowHearth != nil ? self.rowHearth() : nil;
    if (row == nil || row.window == nil) {
        return nil;
    }
    CGFloat side = MIN(row.bounds.size.width, row.bounds.size.height);
    CGPoint center = [row convertPoint:CGPointMake(CGRectGetMidX(row.bounds), CGRectGetMidY(row.bounds)) toView:container];
    *square = CGRectMake(center.x - side / 2, center.y - side / 2, side, side);
    return row;
}

// The hearth of the PC's row flies to the middle on a gentle arc, growing as it travels and its
// fire catching, while the dark of the icon opens around it (from an app icon to the whole
// screen). It lands as the hearth of the connection screen: a flare, sparks, the last haptic tap.
- (void)bureauOpen:(id<UIViewControllerContextTransitioning>)context from:(UIView *)fromView to:(UIView *)toView target:(UIViewController *)toVC {
    UIView *container = context.containerView;
    NSTimeInterval duration = [self transitionDuration:context];
    id<BureauHearthTransitionTarget> target = [toVC conformsToProtocol:@protocol(BureauHearthTransitionTarget)] ? (id<BureauHearthTransitionTarget>)toVC : nil;
    [container addSubview:toView];
    [target bureauSetControlsHidden:YES];
    [toView layoutIfNeeded];
    void (^finish)(void) = ^{
        toView.alpha = 1;
        [container bringSubviewToFront:toView];
        BOOL done = ![context transitionWasCancelled];
        [context completeTransition:done];
        [target bureauSetControlsHidden:NO];
    };
    // Re-lit in place: the hearth over the whole window already hides everything
    if ([BureauHearthCover current] != nil) {
        finish();
        return;
    }
    CGRect hearth = target != nil ? [target bureauHearthFrameInView:container] : CGRectNull;
    if (duration == 0 || UIAccessibilityIsReduceMotionEnabled() || CGRectIsNull(hearth) || hearth.size.width < 1) {
        // Reduce Motion: the session simply fades in
        toView.alpha = 0;
        [UIView animateWithDuration:(duration > 0 ? 0.3 : 0) animations:^{
            toView.alpha = 1;
        } completion:^(BOOL finished) {
            finish();
        }];
        return;
    }
    // Where it flies from: the hearth of the PC's row, else a smaller hearth in the middle
    CGFloat side = MIN(hearth.size.width, hearth.size.height);
    CGRect from = CGRectInset(hearth, side * 0.2, side * 0.2);
    BureauRowHearthView *row = [self bureauRowIn:container square:&from];
    CGPoint start = CGPointMake(CGRectGetMidX(from), CGRectGetMidY(from));
    CGPoint end = CGPointMake(CGRectGetMidX(hearth), CGRectGetMidY(hearth));
    CGPoint bow = BureauArcBow(start, end);
    // The dark of the icon: from the row's hearth (an app icon) to the whole screen. Its edges end
    // 14 pt past the screen (0.3 of its 44 pt corners), so its rounded corners never show.
    CGRect cover = CGRectInset(container.bounds, -14, -14);
    CGPoint middle = CGPointMake(CGRectGetMidX(cover), CGRectGetMidY(cover));
    CGFloat startScale = from.size.width / side;
    // One progress for all of it: the hearth grows as it travels, the dark with it
    const NSUInteger steps = 32;
    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    NSMutableArray *hearthPlaces = [NSMutableArray array];
    NSMutableArray *hearthSizes = [NSMutableArray array];
    NSMutableArray *tilePlaces = [NSMutableArray array];
    NSMutableArray *tileSizes = [NSMutableArray array];
    NSMutableArray *tileCorners = [NSMutableArray array];
    for (NSUInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / steps;
        CGFloat u = BureauEaseStandard(t);
        CGFloat width = from.size.width + (cover.size.width - from.size.width) * u;
        CGFloat height = from.size.height + (cover.size.height - from.size.height) * u;
        [times addObject:@(t)];
        [hearthPlaces addObject:[NSValue valueWithCGPoint:BureauArcPoint(start, end, bow, u)]];
        [hearthSizes addObject:@(startScale + (1 - startScale) * u)];
        [tilePlaces addObject:[NSValue valueWithCGPoint:BureauArcPoint(start, middle, bow, u)]];
        [tileSizes addObject:[NSValue valueWithCGRect:CGRectMake(0, 0, width, height)]];
        [tileCorners addObject:@(BureauTileCorner(width, height))];
    }
    // Behind, the list recedes a little
    UIView *scrim = [[UIView alloc] initWithFrame:container.bounds];
    scrim.backgroundColor = BureauHearth();
    scrim.alpha = 0;
    scrim.userInteractionEnabled = NO;
    [container insertSubview:scrim belowSubview:toView];
    // The session screen shows once the hearth has landed: until then, the dark and the flying
    // hearth are exactly what it looks like
    toView.alpha = 0;
    UIView *tile = [[UIView alloc] initWithFrame:cover];
    tile.backgroundColor = BureauHearth();
    tile.userInteractionEnabled = NO;
    tile.layer.cornerRadius = BureauTileCorner(cover.size.width, cover.size.height);
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    [container addSubview:tile];
    BureauHearthView *flier = [[BureauHearthView alloc] initWithFrame:hearth];
    [container addSubview:flier];
    [flier setNeedsLayout];
    [flier layoutIfNeeded];
    // The hearth leaves its row (hidden, not faded: a refresh of the list sets its alpha)
    row.hidden = YES;
    BureauDiagEvent(@"tr_open", @{@"c": @[@((int)container.bounds.size.width), @((int)container.bounds.size.height)],
                                  @"row": @(row != nil)});
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        toView.alpha = 1;
        [flier removeFromSuperview];
        [tile removeFromSuperview];
        [scrim removeFromSuperview];
        row.hidden = NO;
        [CATransaction commit];
        BureauDiagEvent(@"tr_open_end", nil);
        [target bureauHearthLand];
        finish();
    }];
    [flier.layer addAnimation:BureauKeyframes(@"position", hearthPlaces, times, duration) forKey:@"envol"];
    [flier.layer addAnimation:BureauKeyframes(@"transform.scale", hearthSizes, times, duration) forKey:@"envol-taille"];
    [tile.layer addAnimation:BureauKeyframes(@"position", tilePlaces, times, duration) forKey:@"envol"];
    [tile.layer addAnimation:BureauKeyframes(@"bounds", tileSizes, times, duration) forKey:@"envol-taille"];
    [tile.layer addAnimation:BureauKeyframes(@"cornerRadius", tileCorners, times, duration) forKey:@"envol-coins"];
    // The dark comes out from behind the hearth
    [tile.layer addAnimation:BureauKeyframes(@"opacity", @[@0, @1, @1], @[@0, @0.18, @1], duration) forKey:@"envol-fondu"];
    if (row == nil) {
        [flier.layer addAnimation:BureauKeyframes(@"opacity", @[@0, @1, @1], @[@0, @0.25, @1], duration) forKey:@"envol-fondu"];
    }
    [flier bureauFlyFromRow:row duration:duration];
    [CATransaction commit];
    [UIView animateWithDuration:duration delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        scrim.alpha = 0.25;
    } completion:nil];
    [BureauHapticPlayer whooshRising:YES];
}

// The session goes back the way it came: the screen shrinks into the dark of the icon (rounded
// corners growing), which flies back on the same arc into the row. Over the picture, the picture
// fills the shrinking dark (an app going back into its icon), then fades into it and the hearth
// appears; on the connection screen the hearth is already there and the screen shrinks around it.
// Near the row the hearth takes the row's look and the dark goes back behind it. After a failure
// the fire is out: only the dark goes back. Without a visible row, it shrinks into the middle.
- (void)bureauClose:(id<UIViewControllerContextTransitioning>)context from:(UIView *)fromView to:(UIView *)toView target:(UIViewController *)fromVC {
    UIView *container = context.containerView;
    NSTimeInterval duration = [self transitionDuration:context];
    id<BureauHearthTransitionTarget> target = [fromVC conformsToProtocol:@protocol(BureauHearthTransitionTarget)] ? (id<BureauHearthTransitionTarget>)fromVC : nil;
    // Re-lit in place or closed from the home screen: the hearth over the window hides it all
    if ([BureauHearthCover current] != nil) {
        duration = 0;
    }
    if (fromView.superview == container) {
        [container insertSubview:toView belowSubview:fromView];
    } else {
        [container insertSubview:toView atIndex:0];
    }
    [toView layoutIfNeeded];
    CGRect hearth = target != nil ? [target bureauHearthPlaceInView:container] : CGRectNull;
    UIView *picture = nil;
    if (duration > 0 && !UIAccessibilityIsReduceMotionEnabled() && fromView.window != nil && !CGRectIsNull(hearth) && hearth.size.width >= 1) {
        picture = [fromView snapshotViewAfterScreenUpdates:NO];
    }
    if (picture == nil) {
        // Reduce Motion: the session simply fades out
        [UIView animateWithDuration:(duration > 0 ? 0.3 : 0) animations:^{
            fromView.alpha = 0;
        } completion:^(BOOL finished) {
            BOOL done = ![context transitionWasCancelled];
            if (!done) {
                fromView.alpha = 1;
            }
            [self bureauLanded:nil done:done];
            [context completeTransition:done];
        }];
        return;
    }
    // Where it flies back to: the hearth of the PC's row, else a smaller hearth in the middle
    CGFloat side = MIN(hearth.size.width, hearth.size.height);
    CGRect to = CGRectInset(hearth, side * 0.2, side * 0.2);
    BureauRowHearthView *row = [self bureauRowIn:container square:&to];
    CGRect screen = fromView.frame;
    CGPoint home = CGPointMake(CGRectGetMidX(to), CGRectGetMidY(to));
    CGPoint place = CGPointMake(CGRectGetMidX(hearth), CGRectGetMidY(hearth));
    CGPoint middle = CGPointMake(CGRectGetMidX(screen), CGRectGetMidY(screen));
    CGPoint bow = BureauArcBow(home, place);
    BOOL hearthShown = !CGRectIsNull([target bureauHearthFrameInView:container]);
    BOOL fire = row != nil && ![target bureauFireIsOut];
    CGFloat endScale = to.size.width / side;
    const NSUInteger steps = 32;
    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    NSMutableArray *hearthPlaces = [NSMutableArray array];
    NSMutableArray *hearthSizes = [NSMutableArray array];
    NSMutableArray *tilePlaces = [NSMutableArray array];
    NSMutableArray *tileSizes = [NSMutableArray array];
    NSMutableArray *tileCorners = [NSMutableArray array];
    NSMutableArray *picturePlaces = [NSMutableArray array];
    NSMutableArray *pictureSizes = [NSMutableArray array];
    for (NSUInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / steps;
        CGFloat u = BureauEaseStandard(t);
        CGFloat v = 1 - u;  // the arc of the opening, the other way
        CGFloat width = to.size.width + (screen.size.width - to.size.width) * v;
        CGFloat height = to.size.height + (screen.size.height - to.size.height) * v;
        CGFloat scale = endScale + (1 - endScale) * v;
        CGPoint tileCenter = BureauArcPoint(home, middle, bow, v);
        CGPoint hearthCenter = BureauArcPoint(home, place, bow, v);
        [times addObject:@(t)];
        [hearthPlaces addObject:[NSValue valueWithCGPoint:hearthCenter]];
        [hearthSizes addObject:@(scale)];
        [tilePlaces addObject:[NSValue valueWithCGPoint:tileCenter]];
        [tileSizes addObject:[NSValue valueWithCGRect:CGRectMake(0, 0, width, height)]];
        // Square corners at first (the screen's own corners round them), an app icon's at the end
        [tileCorners addObject:@(BureauTileCorner(width, height) * MIN(1, u / 0.12))];
        if (hearthShown) {
            // The screen keeps its hearth on the flying one
            [pictureSizes addObject:@(scale)];
            [picturePlaces addObject:[NSValue valueWithCGPoint:CGPointMake(width / 2 + hearthCenter.x - tileCenter.x - (place.x - middle.x) * scale,
                                                                           height / 2 + hearthCenter.y - tileCenter.y - (place.y - middle.y) * scale)]];
        } else {
            // The picture fills the dark, as an app going back into its icon
            [pictureSizes addObject:@(MAX(width / screen.size.width, height / screen.size.height))];
            [picturePlaces addObject:[NSValue valueWithCGPoint:CGPointMake(width / 2, height / 2)]];
        }
    }
    // The list behind comes forward again
    UIView *scrim = [[UIView alloc] initWithFrame:container.bounds];
    scrim.backgroundColor = BureauHearth();
    scrim.alpha = 0.25;
    scrim.userInteractionEnabled = NO;
    [container insertSubview:scrim aboveSubview:toView];
    // The dark of the icon, holding the screen; at the end of the animations it is at its last
    // state (nothing shows between the last frame and the clean-up)
    UIView *tile = [[UIView alloc] initWithFrame:to];
    tile.backgroundColor = BureauHearth();
    tile.clipsToBounds = YES;
    tile.userInteractionEnabled = NO;
    tile.alpha = 0;
    tile.layer.cornerRadius = BureauTileCorner(to.size.width, to.size.height);
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    picture.userInteractionEnabled = NO;
    picture.bounds = CGRectMake(0, 0, screen.size.width, screen.size.height);
    picture.center = CGPointMake(screen.size.width / 2, screen.size.height / 2);
    picture.alpha = 0;
    [tile addSubview:picture];
    [container addSubview:tile];
    fromView.hidden = YES;
    BureauHearthView *flier = nil;
    if (fire) {
        flier = [[BureauHearthView alloc] initWithFrame:hearth];
        [container addSubview:flier];
        [flier setNeedsLayout];
        [flier layoutIfNeeded];
        flier.layer.position = home;
        flier.layer.transform = CATransform3DMakeScale(endScale, endScale, 1);
        row.hidden = YES;
    }
    BureauDiagEvent(@"tr_close", @{@"c": @[@((int)container.bounds.size.width), @((int)container.bounds.size.height)],
                                   @"row": @(row != nil), @"fire": @(fire), @"hearth": @(hearthShown)});
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        BOOL done = ![context transitionWasCancelled];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [tile removeFromSuperview];
        [flier removeFromSuperview];
        [scrim removeFromSuperview];
        row.hidden = NO;
        if (done) {
            // The session screen leaves now and stays hidden. Shown again until UIKit took it
            // away, it came back over the list for half a second when the list then turned from
            // landscape to portrait (build 73).
            [fromView removeFromSuperview];
        } else {
            fromView.hidden = NO;
        }
        [CATransaction commit];
        BureauDiagEvent(@"tr_close_end", @{@"done": @(done)});
        [self bureauLanded:(flier != nil ? row : nil) done:done];
        [context completeTransition:done];
    }];
    [tile.layer addAnimation:BureauKeyframes(@"position", tilePlaces, times, duration) forKey:@"retour"];
    [tile.layer addAnimation:BureauKeyframes(@"bounds", tileSizes, times, duration) forKey:@"retour-taille"];
    [tile.layer addAnimation:BureauKeyframes(@"cornerRadius", tileCorners, times, duration) forKey:@"retour-coins"];
    // The dark goes back behind the hearth as it lands
    [tile.layer addAnimation:BureauKeyframes(@"opacity", @[@1, @1, @0], @[@0, @(row != nil ? 0.72 : 0.6), @1], duration) forKey:@"retour-fondu"];
    [picture.layer addAnimation:BureauKeyframes(@"position", picturePlaces, times, duration) forKey:@"retour"];
    [picture.layer addAnimation:BureauKeyframes(@"transform.scale", pictureSizes, times, duration) forKey:@"retour-taille"];
    // The screen fades into the dark: at once around a hearth that flies back, slowly around a
    // fire that went out, mid-way for the picture
    NSArray<NSNumber *> *fade = hearthShown ? (fire ? @[@0, @0.05, @0.35, @1] : @[@0, @0.3, @0.8, @1]) : @[@0, @0.15, @0.5, @1];
    [picture.layer addAnimation:BureauKeyframes(@"opacity", @[@1, @1, @0, @0], fade, duration) forKey:@"retour-fondu"];
    if (flier != nil) {
        [flier.layer addAnimation:BureauKeyframes(@"position", hearthPlaces, times, duration) forKey:@"retour"];
        [flier.layer addAnimation:BureauKeyframes(@"transform.scale", hearthSizes, times, duration) forKey:@"retour-taille"];
        if (!hearthShown) {
            // Over the picture, the hearth appears as the picture fades
            [flier.layer addAnimation:BureauKeyframes(@"opacity", @[@0, @0, @1, @1], @[@0, @0.25, @0.55, @1], duration) forKey:@"retour-fondu"];
        }
        [flier bureauFlyToRow:row duration:duration];
    }
    [CATransaction commit];
    [UIView animateWithDuration:duration delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        scrim.alpha = 0;
    } completion:nil];
    [BureauHapticPlayer whooshRising:NO];
}

// Back in its row: the hearth there takes over (with light when the session came back by choice)
// and a soft tap; the PC's answer, the fire calming down with smoke, comes a beat later
- (void)bureauLanded:(BureauRowHearthView *)row done:(BOOL)done {
    BOOL chosen = done && BureauLandingExpected;
    [row landWithLight:chosen];
    if (chosen) {
        BureauHaptic(BureauHapticLand);
    }
    BureauLandingExpected = NO;
    BureauLandedAt = CACurrentMediaTime();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BureauReleaseLandingWaiter();
    });
}

@end

@interface MainFrameViewController () <UINavigationControllerDelegate>
@end

// Transparent image that keeps the place of the live hearth in a PC row
static UIImage *BureauRowPlaceholder(void) {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        image = BureauClearImage(36);
    });
    return image;
}

// A row of the list. A live view (hearth of a PC, globe of the remote access) sits exactly where
// the row's image is: the row keeps an invisible image of the same size, so iOS lays it out as
// before, and the live view can light up, go out or breathe. It is inside the content view, so
// it follows a swipe.
@interface BureauListCell : UICollectionViewListCell
@property (nonatomic, copy) NSString *bureauRowID;        // what the cell shows: "pc:<uuid>", "remote", "add"
@property (nonatomic, copy) NSString *bureauGlyphState;   // last state shown by the globe
@property (nonatomic, strong) UIView *bureauOverlay;      // live view over the row's image, or nil
@property (nonatomic, readonly) BureauRowHearthView *bureauHearth;
@property (nonatomic, readonly) UIImageView *bureauGlyph;
@end

@implementation BureauListCell {
    BureauRowHearthView *_hearthView;
    UIImageView *_glyphView;
}

- (BureauRowHearthView *)bureauHearth {
    if (_hearthView == nil) {
        _hearthView = [[BureauRowHearthView alloc] initWithFrame:CGRectMake(0, 0, 36, 36)];
    }
    return _hearthView;
}

- (UIImageView *)bureauGlyph {
    if (_glyphView == nil) {
        _glyphView = [[UIImageView alloc] init];
        _glyphView.contentMode = UIViewContentModeCenter;
        _glyphView.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular];
        _glyphView.isAccessibilityElement = NO;
    }
    return _glyphView;
}

- (void)setBureauOverlay:(UIView *)overlay {
    if (_bureauOverlay != overlay) {
        [_bureauOverlay removeFromSuperview];
        _bureauOverlay = overlay;
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIView *overlay = self.bureauOverlay;
    if (overlay == nil) {
        return;
    }
    UIView *content = self.contentView;
    if (overlay.superview != content) {
        [overlay removeFromSuperview];
        [content addSubview:overlay];
    } else {
        [content bringSubviewToFront:overlay];
    }
    [content layoutIfNeeded];
    CGRect place = CGRectNull;
    if ([content isKindOfClass:[UIListContentView class]]) {
        UILayoutGuide *guide = ((UIListContentView *)content).imageLayoutGuide;
        if (guide != nil && guide.layoutFrame.size.width > 1) {
            place = guide.layoutFrame;
        }
    }
    if (CGRectIsNull(place)) {
        place = CGRectMake(content.layoutMargins.left, CGRectGetMidY(content.bounds) - 18, 36, 36);
    }
    CGSize size = overlay == _hearthView ? CGSizeMake(36, 36) : place.size;
    overlay.bounds = CGRectMake(0, 0, size.width, size.height);
    overlay.center = CGPointMake(CGRectGetMidX(place), CGRectGetMidY(place));
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (self.bureauOverlay != nil && self.bureauOverlay == _hearthView) {
        [_hearthView setPressed:highlighted];
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _hearthView.alpha = 1;
    _hearthView.hidden = NO;
    [_hearthView setPressed:NO];
}
@end

// Empty list: a large hearth whose ember glows very slowly, above the "Ajouter un PC" row
@interface BureauEmptyCell : UICollectionViewListCell
@end

@implementation BureauEmptyCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        BureauRowHearthView *hearth = [[BureauRowHearthView alloc] initWithFrame:CGRectMake(0, 0, 108, 108)];
        hearth.translatesAutoresizingMaskIntoConstraints = NO;
        hearth.dormant = YES;
        [self.contentView addSubview:hearth];
        NSLayoutConstraint *height = [self.contentView.heightAnchor constraintEqualToConstant:156];
        height.priority = UILayoutPriorityRequired - 1;
        [NSLayoutConstraint activateConstraints:@[
            height,
            [hearth.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [hearth.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [hearth.widthAnchor constraintEqualToConstant:108],
            [hearth.heightAnchor constraintEqualToConstant:108],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = @"Aucun PC";
        self.accessibilityTraits = UIAccessibilityTraitStaticText;
    }
    return self;
}
@end

// Long press on a PC: a preview of its hearth (alive when the PC is on), its name and state;
// touching the preview opens the PC
@interface BureauHostPreviewController : UIViewController
- (instancetype)initWithName:(NSString *)name status:(NSString *)status flame:(BureauFlameState)flame;
@end

@implementation BureauHostPreviewController {
    NSString *_name;
    NSString *_status;
    BureauFlameState _flame;
}

- (instancetype)initWithName:(NSString *)name status:(NSString *)status flame:(BureauFlameState)flame {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _name = [name copy];
        _status = [status copy];
        _flame = flame;
        self.preferredContentSize = CGSizeMake(280, 236);
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = BureauHearth();
    BureauHearthView *hearth = [[BureauHearthView alloc] initWithFrame:CGRectZero];
    hearth.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *name = [[UILabel alloc] init];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.text = _name;
    name.textColor = UIColor.whiteColor;
    name.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    name.textAlignment = NSTextAlignmentCenter;
    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.text = _status;
    status.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    status.font = [UIFont systemFontOfSize:15];
    status.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:hearth];
    [self.view addSubview:name];
    [self.view addSubview:status];
    [NSLayoutConstraint activateConstraints:@[
        [hearth.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [hearth.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:22],
        [hearth.widthAnchor constraintEqualToConstant:112],
        [hearth.heightAnchor constraintEqualToConstant:112],
        [name.topAnchor constraintEqualToAnchor:hearth.bottomAnchor constant:12],
        [name.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [name.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [status.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:4],
        [status.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [status.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
    ]];
    if (_flame == BureauFlameOnline || _flame == BureauFlameSession) {
        [hearth bureauStartFlicker];
    } else {
        [hearth bureauSetBanked];
    }
}
@end
#endif

@implementation MainFrameViewController {
    NSOperationQueue* _opQueue;
    TemporaryHost* _selectedHost;
    BOOL _showHiddenApps;
    NSString* _uniqueId;
    NSData* _clientCert;
    DiscoveryManager* _discMan;
    AppAssetManager* _appManager;
    StreamConfiguration* _streamConfig;
    UIAlertController* _pairAlert;
    LoadingFrameViewController* _loadingFrame;
    UIScrollView* hostScrollView;
    FrontViewPosition currentPosition;
    NSArray* _sortedAppList;
    NSCache* _boxArtCache;
    bool _background;
    // Moonlight Bureau: launch the PC's app as soon as its list is known (shortcut, resume)
    NSDate* _bureauAutoLaunchUntil;
    NSArray<TemporaryHost*>* _bureauHostRows;   // PCs shown in the list, in order
    NSString* _bureauListSignature;             // what the rows showed at the last refresh
#if !TARGET_OS_TV
    NSTimer* _bureauTailscaleTimer;
    UIBarButtonItem* _bureauTailscaleItem;
    NSDictionary* _bureauTailscale;
    BOOL _bureauTailscaleLoginShown;
    BOOL _bureauTailscaleWasForwarding;
    NSMutableDictionary<NSString*, NSString*>* _bureauRowSignatures; // what each visible row shows
    NSString* _bureauSessionHostUUID;   // PC of the open session: its row takes the screen back
    NSDictionary<NSString *, NSArray *> *_bureauHeldRows; // other PCs' rows, held while a session closes
    NSMutableSet<NSString *> *_bureauQuietRows;            // rows let go: their change shows quietly
    NSUInteger _bureauHoldGeneration;
    NSMutableDictionary<NSString*, NSDate*>* _bureauWakeUntil; // PCs being woken up, until when
#endif
#if !TARGET_OS_TV
    CAGradientLayer* _bureauBackground;
    CGFloat _bureauHostsWidth;
#endif
#if TARGET_OS_TV
    UITapGestureRecognizer* _menuRecognizer;
#endif
}
static NSMutableSet* hostList;

- (void)startPairing:(NSString *)PIN {
    // Needs to be synchronous to ensure the alert is shown before any potential
    // failure callback could be invoked.
    dispatch_sync(dispatch_get_main_queue(), ^{
        self->_pairAlert = [UIAlertController alertControllerWithTitle:@"Appairage"
                                                               message:[NSString stringWithFormat:@"Code à saisir sur le PC : %@\n\nAvec Sunshine : dans son interface web (page PIN), ou par l'agent sur le PC.", PIN]
                                                        preferredStyle:UIAlertControllerStyleAlert];
        [self->_pairAlert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
            self->_pairAlert = nil;
            [self->_discMan startDiscovery];
            [self hideLoadingFrame: ^{
                [self showHostSelectionView];
            }];
        }]];
        [[self activeViewController] presentViewController:self->_pairAlert animated:YES completion:nil];
    });
}

- (void)displayPairingFailureDialog:(NSString *)message {
    UIAlertController* failedDialog = [UIAlertController alertControllerWithTitle:@"Appairage échoué"
                                                                          message:message
                                                                   preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:failedDialog];
    [failedDialog addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    
    [_discMan startDiscovery];
    
    [self hideLoadingFrame: ^{
        [self showHostSelectionView];
#if !TARGET_OS_TV
        BureauHaptic(BureauHapticError);
#endif
        [[self activeViewController] presentViewController:failedDialog animated:YES completion:nil];
    }];
}

- (void)pairFailed:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_pairAlert != nil) {
            [self->_pairAlert dismissViewControllerAnimated:YES completion:^{
                [self displayPairingFailureDialog:message];
            }];
            self->_pairAlert = nil;
        }
    });
}

- (void)pairSuccessful:(NSData*)serverCert {
    dispatch_async(dispatch_get_main_queue(), ^{
        // Store the cert from pairing with the host
        self->_selectedHost.serverCert = serverCert;
#if !TARGET_OS_TV
        BureauHaptic(BureauHapticSuccess);
#endif
        
        [self->_pairAlert dismissViewControllerAnimated:YES completion:nil];
        self->_pairAlert = nil;
        
        [self->_discMan startDiscovery];
        [self alreadyPaired];
    });
}

- (void)disableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:nil];
    [self->_upButton setImage:nil];
    // Moonlight Bureau: an untitled bar button still draws an empty glass capsule on iOS 26+
    if (@available(iOS 16.0, *)) {
        self->_upButton.hidden = YES;
    }
#endif
}

- (void)enableUpButton {
#if !TARGET_OS_TV
    if (YES) {
        [self disableUpButton]; // the list never leaves the screen on iOS
        return;
    }
    [self->_upButton setTitle:@"Mes PC"];
    [self->_upButton setImage:[UIImage systemImageNamed:@"chevron.left"]];
    if (@available(iOS 16.0, *)) {
        self->_upButton.hidden = NO;
    }
#endif
}

- (void)updateTitle {
#if !TARGET_OS_TV
    if (YES) {
        self.title = @"Mes PC";
        return;
    }
#endif
    if (_selectedHost != nil) {
        self.title = _selectedHost.name;
    }
    else if ([hostList count] == 0) {
        self.title = @"Recherche des PC…";
    }
    else {
        self.title = @"Mes PC";
    }
}

- (void)alreadyPaired {
    BOOL usingCachedAppList = false;
    
    // Capture the host here because it can change once we
    // leave the main thread
    TemporaryHost* host = _selectedHost;
    if (host == nil) {
        [self hideLoadingFrame: nil];
        return;
    }
    
    if ([host.appList count] > 0) {
        usingCachedAppList = true;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host != self->_selectedHost) {
                [self hideLoadingFrame: nil];
                return;
            }
            
            [self updateAppsForHost:host];
            [self hideLoadingFrame: nil];
        });
    }
    Log(LOG_I, @"Using cached app list: %d", usingCachedAppList);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Exempt this host from discovery while handling the applist query
        [self->_discMan pauseDiscoveryForHost:host];
        
        AppListResponse* appListResp = [ConnectionHelper getAppListForHost:host];
        
        [self->_discMan resumeDiscoveryForHost:host];

        if (![appListResp isStatusOk] || [appListResp getAppList] == nil) {
            Log(LOG_W, @"Failed to get applist: %@", appListResp.statusMessage);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connexion interrompue"
                                                                                      message:appListResp.statusMessage
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                [Utils addHelpOptionToDialog:applistAlert];
                [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [self hideLoadingFrame: ^{
                    [self showHostSelectionView];
#if !TARGET_OS_TV
                    BureauHaptic(BureauHapticError);
#endif
                    [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                }];
                host.state = StateOffline;
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self updateApplist:[appListResp getAppList] forHost:host];

                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                [self updateAppsForHost:host];
                [self->_appManager stopRetrieving];
                [self->_appManager retrieveAssetsFromHost:host];
                [self hideLoadingFrame: ^{
                    [self bureauAutoLaunchIfPending:host];
                }];
            });
        }
    });
}

- (void) updateAppEntry:(TemporaryApp*)app forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];

    for (TemporaryApp* savedApp in newHostAppList) {
        if ([app.id isEqualToString:savedApp.id]) {
            savedApp.name = app.name;
            savedApp.hdrSupported = app.hdrSupported;
            savedApp.hidden = app.hidden;
            
            host.appList = newHostAppList;

            [database updateAppsForExistingHost:host];
            return;
        }
    }
}
    
- (void) updateApplist:(NSSet*) newList forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];
    
    for (TemporaryApp* app in newList) {
        BOOL appAlreadyInList = NO;
        for (TemporaryApp* savedApp in newHostAppList) {
            if ([app.id isEqualToString:savedApp.id]) {
                savedApp.name = app.name;
                savedApp.hdrSupported = app.hdrSupported;
                // Don't propagate hidden, because we want the local data to prevail
                appAlreadyInList = YES;
                break;
            }
        }
        if (!appAlreadyInList) {
            app.host = host;
            [newHostAppList addObject:app];
        }
    }
    
    BOOL appWasRemoved;
    do {
        appWasRemoved = NO;
        
        for (TemporaryApp* app in newHostAppList) {
            appWasRemoved = YES;
            for (TemporaryApp* mergedApp in newList) {
                if ([mergedApp.id isEqualToString:app.id]) {
                    appWasRemoved = NO;
                    break;
                }
            }
            if (appWasRemoved) {
                // Removing the app mutates the list we're iterating (which isn't legal).
                // We need to jump out of this loop and restart enumeration.
                
                [newHostAppList removeObject:app];
                
                // It's important to remove the app record from the database
                // since we'll have a constraint violation now that appList
                // doesn't have this app in it.
                [database removeApp:app];
                
                break;
            }
        }
        
        // Keep looping until the list is no longer being mutated
    } while (appWasRemoved);
    
    host.appList = newHostAppList;

    [database updateAppsForExistingHost:host];
    
    // This host may be eligible for a shortcut now that the app list
    // has been populated
    [self updateHostShortcuts];
}

- (void)showHostSelectionView {
#if !TARGET_OS_TV
    BureauHearthCover *cover = [BureauHearthCover current];
    if (cover.relight) {
        [cover hideAfter:0];
    }
#endif
#if TARGET_OS_TV
    // Remove the menu button intercept to allow the app to exit
    // when at the host selection view.
    [self.navigationController.view removeGestureRecognizer:_menuRecognizer];
#endif
    
    [_appManager stopRetrieving];
    _showHiddenApps = NO;
    _selectedHost = nil;
    _sortedAppList = nil;
    
    [self updateTitle];
    [self disableUpButton];

#if !TARGET_OS_TV
    [self bureauReloadList];
#else
    [self.collectionView reloadData];
    [self.view addSubview:hostScrollView];
#endif
}

- (void) receivedAssetForApp:(TemporaryApp*)app {
    // Update the box art cache now so we don't have to do it
    // on the main thread
    [self updateBoxArtCacheForApp:app];

    dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_TV
        [self.collectionView reloadData];
#else
        [self bureauReloadList];
#endif
    });
}

- (void)displayDnsFailedDialog {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Erreur réseau"
                                                                   message:@"Adresse du PC introuvable."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) hostClicked:(TemporaryHost *)host view:(UIView *)view {
    // Treat clicks on offline hosts to be long clicks
    // This shows the context menu with wake, delete, etc. rather
    // than just hanging for a while and failing as we would in this
    // code path.
    if (host.state != StateOnline && view != nil) {
        [self hostLongClicked:host view:view];
        return;
    }
    
    Log(LOG_D, @"Clicked host: %@", host.name);
    _selectedHost = host;
    [self updateTitle];
    [self enableUpButton];
#if !TARGET_OS_TV
    // A quiet refresh leaves the gear usable (the list stays on screen)
    if (view != nil) {
        [self disableNavigation];
    }
#else
    [self disableNavigation];
#endif
    
#if TARGET_OS_TV
    // Intercept the menu key to go back to the host page
    [self.navigationController.view addGestureRecognizer:_menuRecognizer];
#endif
    
    // If we are online, paired, and have a cached app list, skip straight
    // to the app grid without a loading frame. This is the fast path that users
    // should hit most. Check for a valid view because we don't want to hit the fast
    // path after coming back from streaming, since we need to fetch serverinfo too
    // so that our active game data is correct.
    if (host.state == StateOnline && host.pairState == PairStatePaired && host.appList.count > 0 && view != nil) {
        [self alreadyPaired];
        return;
    }
    
    void (^showLoading)(void (^)(void)) = ^(void (^work)(void)) {
#if !TARGET_OS_TV
        // Moonlight Bureau: a refresh nobody asked for (back from a session, relay up) runs
        // quietly; the list row shows the state
        if (view == nil) {
            work();
            return;
        }
#endif
        [self showLoadingFrame:work];
    };
    showLoading(^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Wait for the PC's status to be known
            while (host.state == StateUnknown) {
                sleep(1);
            }
            
            // Don't bother polling if the server is already offline
            if (host.state == StateOffline) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }
            
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
            
            // Exempt this host from discovery while handling the serverinfo request
            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
            [self->_discMan resumeDiscoveryForHost:host];
            
            if (![serverInfoResp isStatusOk]) {
                Log(LOG_W, @"Failed to get server info: %@", serverInfoResp.statusMessage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (host != self->_selectedHost) {
                        [self hideLoadingFrame:nil];
                        return;
                    }
                    
                    UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connexion impossible"
                                                                            message:serverInfoResp.statusMessage
                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                    [Utils addHelpOptionToDialog:applistAlert];
                    [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    
                    // Only display an alert if this was the result of a real
                    // user action, not just passively entering the foreground again
                    [self hideLoadingFrame: ^{
                        [self showHostSelectionView];
                        if (view != nil) {
#if !TARGET_OS_TV
                            BureauHaptic(BureauHapticError);
#endif
                            [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                        }
                    }];
                    
                    host.state = StateOffline;
                });
            } else {
                // Update the host object with this data
                [serverInfoResp populateHost:host];
                if (host.pairState == PairStatePaired) {
                    Log(LOG_I, @"Already Paired");
                    [self alreadyPaired];
                }
                // Only pair when this was the result of explicit user action
                else if (view != nil) {
                    Log(LOG_I, @"Trying to pair");
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
                    [self->_opQueue addOperation:pMan];
                }
                else {
                    // Not user action, so just return to host screen
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [self showHostSelectionView];
                        }];
                    });
                }
            }
        });
    });
}

- (UIViewController*) activeViewController {
    UIViewController *topController = [UIApplication sharedApplication].keyWindow.rootViewController;

    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }

    return topController;
}

- (void)hostLongClicked:(TemporaryHost *)host view:(UIView *)view {
    Log(LOG_D, @"Long clicked host: %@", host.name);
    NSString* message;
    
    switch (host.state) {
        case StateOffline:
            message = @"Hors ligne";
            break;
            
        case StateOnline:
            if (host.pairState == PairStatePaired) {
                message = @"En ligne - appairé";
            }
            else {
                message = @"En ligne - non appairé";
            }
            break;
        
        case StateUnknown:
            message = @"Connecting";
            break;
            
        default:
            break;
    }
    
    UIAlertController* longClickAlert = [UIAlertController alertControllerWithTitle:host.name message:message preferredStyle:UIAlertControllerStyleActionSheet];
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Réveiller le PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            UIAlertController* wolAlert = [UIAlertController alertControllerWithTitle:@"Wake-On-LAN" message:@"" preferredStyle:UIAlertControllerStyleAlert];
            [wolAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            if (host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"]) {
                wolAlert.message = @"Host MAC unknown, unable to send WOL Packet";
            } else {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [WakeOnLanManager wakeHost:host];
                });
                wolAlert.message = @"Successfully sent wake-up request. It may take a few moments for the PC to wake. If it never wakes up, ensure it's properly configured for Wake-on-LAN.";
            }
            [[self activeViewController] presentViewController:wolAlert animated:YES completion:nil];
        }]];
    }
    else if (host.pairState == PairStatePaired) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Voir toutes les applis" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            self->_showHiddenApps = YES;
            [self hostClicked:host view:view];
        }]];
        
#if !TARGET_OS_TV
        if (host.isNvidiaServerSoftware) {
            [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
            }]];
        }
#endif
    }
#if !TARGET_OS_TV
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Diagnostic complet" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [MainFrameViewController bureauRunDiagnosticForHost:host extra:nil];
    }]];
    [longClickAlert addAction:[UIAlertAction actionWithTitle:(BureauDiagEnabled() ? @"Couper le mode diagnostic" : @"Activer le mode diagnostic")
                                                       style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [MainFrameViewController bureauToggleDiagnosticMode];
    }]];
#endif
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Tester le réseau" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                // Perform the network test on a GCD worker thread. It may take a while.
                unsigned int portTestResult = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
                dispatch_sync(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        NSString* message;
                        
                        if (portTestResult == 0) {
                            message = @"Ce réseau ne bloque pas la connexion au PC.";
                        }
                        else if (portTestResult == ML_TEST_RESULT_INCONCLUSIVE) {
                            message = @"Test impossible : les serveurs de test ne répondent pas. Vérifier la connexion Internet.";
                        }
                        else {
                            char blockedPorts[512];
                            LiStringifyPortFlags(portTestResult, "\n", blockedPorts, sizeof(blockedPorts));
                            message = [NSString stringWithFormat:@"Ce réseau bloque la connexion directe au PC. Tailscale passe quand même.\n\nPorts bloqués :\n%s", blockedPorts];
                        }
                        
                        UIAlertController* netTestAlert = [UIAlertController alertControllerWithTitle:@"Test réseau terminé" message:message preferredStyle:UIAlertControllerStyleAlert];
                        [netTestAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        [[self activeViewController] presentViewController:netTestAlert animated:YES completion:nil];
                    }];
                });
            });
        }];
    }]];
#if !TARGET_OS_TV
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
        }]];
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Aide à la connexion" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
        }]];
    }
#endif
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Retirer ce PC" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self->_discMan removeHostFromDiscovery:host];
        DataManager* dataMan = [[DataManager alloc] init];
        [dataMan removeHost:host];
        @synchronized(hostList) {
            [hostList removeObject:host];
            [self updateAllHosts:[hostList allObjects]];
        }
        
    }]];
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    
    // these two lines are required for iPad support of UIAlertSheet
    longClickAlert.popoverPresentationController.sourceView = view;
    
    longClickAlert.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:longClickAlert animated:YES completion:nil];
}

- (void) addHostClicked {
    Log(LOG_D, @"Clicked add host");
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:@"Ajouter un PC" message:@"Adresse IP du PC (Tailscale : 100.x.x.x)" preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        NSString* hostAddress = [((UITextField*)[[alertController textFields] objectAtIndex:0]).text trim];
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                [self->_discMan discoverHost:hostAddress withCallback:^(TemporaryHost* host, NSString* error){
                    if (host != nil) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                @synchronized(hostList) {
                                    [hostList addObject:host];
                                }
                                [self updateHosts];
                            }];
                        });
                    } else {
                        unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443,
                                                                                ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
                        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
                            error = [error stringByAppendingString:@"\n\nCe réseau bloque la connexion au PC."];
                        }
                        
                        UIAlertController* hostNotFoundAlert = [UIAlertController alertControllerWithTitle:@"Ajouter un PC" message:error preferredStyle:UIAlertControllerStyleAlert];
                        [Utils addHelpOptionToDialog:hostNotFoundAlert];
                        [hostNotFoundAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                [[self activeViewController] presentViewController:hostNotFoundAlert animated:YES completion:nil];
                            }];
                        });
                    }
                }];
            });
        }];
    }]];
    [alertController addTextFieldWithConfigurationHandler:nil];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) prepareToStreamApp:(TemporaryApp *)app {
    if (app.host.uuid != nil) {
        [[NSUserDefaults standardUserDefaults] setObject:app.host.uuid forKey:@"MoonlightBureauLastHost"];
    }
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.host = app.host.activeAddress;
    _streamConfig.httpsPort = app.host.httpsPort;
    _streamConfig.appID = app.id;
    _streamConfig.appName = app.name;
    _streamConfig.serverCert = app.host.serverCert;
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];
    
    _streamConfig.frameRate = [streamSettings.framerate intValue];
    if (@available(iOS 10.3, *)) {
        // Don't stream more FPS than the display can show
        if (_streamConfig.frameRate > [UIScreen mainScreen].maximumFramesPerSecond) {
            _streamConfig.frameRate = (int)[UIScreen mainScreen].maximumFramesPerSecond;
            Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", _streamConfig.frameRate);
        }
    }
    
    _streamConfig.height = [streamSettings.height intValue];
    _streamConfig.width = [streamSettings.width intValue];
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    struct utsname systemInfo;
    uname(&systemInfo);
    if (strcmp(systemInfo.machine, "AppleTV5,3") == 0 && _streamConfig.height >= 2160) {
        Log(LOG_W, @"4K streaming not supported on Apple TV HD");
        _streamConfig.width = 1920;
        _streamConfig.height = 1080;
    }
#endif
    
    _streamConfig.bitRate = [streamSettings.bitrate intValue];
#if !TARGET_OS_TV
    // Moonlight Bureau data mode, decided at each connection. Same definition (text stays
    // sharp); 60 images/s instead of 120 (a desktop does not need more, and it halves the
    // frames to send); bitrate ceiling lowered. A still desktop costs almost nothing in HEVC:
    // the ceiling only matters for video and scrolling.
    BureauSessionDataMode = [MainFrameViewController bureauDataModeWanted];
    if (BureauSessionDataMode) {
        _streamConfig.frameRate = MIN(_streamConfig.frameRate, 60);
        _streamConfig.bitRate = MIN(_streamConfig.bitRate, [MainFrameViewController bureauDataModeBitrate]);
        Log(LOG_I, @"Moonlight Bureau: data mode, %d FPS, %d kb/s", _streamConfig.frameRate, _streamConfig.bitRate);
    }
    [[NSUserDefaults standardUserDefaults] setObject:[NSString stringWithFormat:@"%@x%@@%@", streamSettings.width, streamSettings.height, streamSettings.framerate]
                                              forKey:@"MoonlightBureauSessionSize"];
    BureauDiagEvent(@"prepare", @{@"app": app.name ?: @"", @"w": @(_streamConfig.width), @"h": @(_streamConfig.height),
                                  @"fps": @(_streamConfig.frameRate), @"kbps": @(_streamConfig.bitRate), @"data": @(BureauSessionDataMode)});
#endif
    _streamConfig.optimizeGameSettings = streamSettings.optimizeGames;
    _streamConfig.playAudioOnPC = streamSettings.playAudioOnPC;
    _streamConfig.useFramePacing = streamSettings.useFramePacing;
    _streamConfig.swapABXYButtons = streamSettings.swapABXYButtons;
    
    // multiController must be set before calling getConnectedGamepadMask
    _streamConfig.multiController = streamSettings.multiController;
    _streamConfig.gamepadMask = [ControllerSupport getConnectedGamepadMask:_streamConfig];
    
    // Probe for supported channel configurations
    int physicalOutputChannels = (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels;
    Log(LOG_I, @"Audio device supports %d channels", physicalOutputChannels);
    
    int numberOfChannels = MIN([streamSettings.audioConfig intValue], physicalOutputChannels);
    Log(LOG_I, @"Selected number of audio channels %d", numberOfChannels);
    if (numberOfChannels >= 8) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }
    
    _streamConfig.serverCodecModeSupport = app.host.serverCodecModeSupport;
    
    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
            // Fall-through
            
        case CODEC_PREF_AUTO:
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through
            
        case CODEC_PREF_H264:
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }
    
    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((_streamConfig.width > 4096 || _streamConfig.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
        
        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }
    
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
#endif
}

- (void)appLongClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Long clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif

    TemporaryApp* currentApp = [self findRunningApp:app.host];
    
    NSString* message;
    
    if (currentApp == nil || [app.id isEqualToString:currentApp.id]) {
        if (app.hidden) {
            message = @"Hidden";
        }
        else {
            message = @"";
        }
    }
    else {
        message = [NSString stringWithFormat:@"%@ is currently running", currentApp.name];
    }
    
    UIAlertController* alertController = [UIAlertController
                                          alertControllerWithTitle: app.name
                                          message:message
                                          preferredStyle:UIAlertControllerStyleActionSheet];
    
    [alertController addAction:[UIAlertAction
                                actionWithTitle:currentApp == nil ? @"Lancer" : ([app.id isEqualToString:currentApp.id] ? @"Reprendre" : @"Reprendre l'appli en cours") style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        if (currentApp != nil) {
            Log(LOG_I, @"Resuming application: %@", currentApp.name);
            [self prepareToStreamApp:currentApp];
        }
        else {
            Log(LOG_I, @"Launching application: %@", app.name);
            [self prepareToStreamApp:app];
        }

        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }]];
    
    if (currentApp != nil) {
        [alertController addAction:[UIAlertAction actionWithTitle:
                                    [app.id isEqualToString:currentApp.id] ? @"Quitter l'appli" : @"Quitter l'appli en cours et lancer" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action){
                                        Log(LOG_I, @"Quitting application: %@", currentApp.name);
                                        [self showLoadingFrame: ^{
                                            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                                                HttpManager* hMan = [[HttpManager alloc] initWithHost:app.host];
                                                HttpResponse* quitResponse = [[HttpResponse alloc] init];
                                                HttpRequest* quitRequest = [HttpRequest requestForResponse: quitResponse withUrlRequest:[hMan newQuitAppRequest]];
                                                
                                                // Exempt this host from discovery while handling the quit operation
                                                [self->_discMan pauseDiscoveryForHost:app.host];
                                                [hMan executeRequestSynchronously:quitRequest];
                                                if (quitResponse.statusCode == 200) {
                                                    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                                                    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                                                        fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                                                    if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
                                                        // On newer GFE versions, the quit request succeeds even though the app doesn't
                                                        // really quit if another client tries to kill your app. We'll patch the response
                                                        // to look like the old error in that case, so the UI behaves.
                                                        quitResponse.statusCode = 599;
                                                    }
                                                    else if ([serverInfoResp isStatusOk]) {
                                                        // Update the host object with this info
                                                        [serverInfoResp populateHost:app.host];
                                                    }
                                                }
                                                [self->_discMan resumeDiscoveryForHost:app.host];

                                                // If it fails, display an error and stop the current operation
                                                if (quitResponse.statusCode != 200) {
                                                    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Impossible de quitter l'appli"
                                                                                                message:@"Si l'appli a été lancée depuis un autre appareil, il faut la quitter depuis celui-ci."
                                                                                         preferredStyle:UIAlertControllerStyleAlert];
                                                    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        [self updateAppsForHost:app.host];
                                                        [self hideLoadingFrame: ^{
                                                            [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                                                        }];
                                                    });
                                                }
                                                else {
                                                    app.host.currentGame = @"0";
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        // If it succeeds and we're to start streaming, segue to the stream
                                                        if (![app.id isEqualToString:currentApp.id]) {
                                                            [self prepareToStreamApp:app];
                                                            [self hideLoadingFrame: ^{
                                                                [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                                                            }];
                                                        }
                                                        else {
                                                            // Otherwise, just hide the loading icon
                                                            [self hideLoadingFrame:nil];
                                                        }
                                                    });
                                                }
                                            });
                                        }];
                                        
                                    }]];
    }

    if (currentApp == nil || ![app.id isEqualToString:currentApp.id] || app.hidden) {
        [alertController addAction:[UIAlertAction actionWithTitle:app.hidden ? @"Afficher l'appli" : @"Masquer l'appli"
                                                            style:app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive
                                                          handler:^(UIAlertAction* action) {
            app.hidden = !app.hidden;
            [self updateAppEntry:app forHost:app.host];
            
            // Don't call updateAppsForHost because that will nuke this
            // app immediately if we're not showing hidden apps.
        }]];
    }
    
    [alertController addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];

    // these two lines are required for iPad support of UIAlertSheet
    alertController.popoverPresentationController.sourceView = view;
    
    alertController.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) appClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif
    
    if ([self findRunningApp:app.host]) {
        // If there's a running app, display a menu
        [self appLongClicked:app view:view];
    } else {
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }
}

- (TemporaryApp*) findRunningApp:(TemporaryHost*)host {
    for (TemporaryApp* app in host.appList) {
        if ([app.id isEqualToString:host.currentGame]) {
            return app;
        }
    }
    return nil;
}

#if !TARGET_OS_TV
- (void)revealController:(SWRevealViewController *)revealController didMoveToPosition:(FrontViewPosition)position {
    // If we moved back to the center position, we should save the settings
    if (position == FrontViewPositionLeft) {
        [(SettingsViewController*)[revealController rearViewController] saveSettings];
#if !TARGET_OS_TV
        // Moonlight Bureau: back from the settings, the PC cards (or the app tiles) are laid
        // out again from scratch; they could stay missing after the panel closed
        [self bureauReloadList];
#endif
    }
    
    currentPosition = position;
}
#endif

#if TARGET_OS_TV
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [self appClicked:_sortedAppList[indexPath.row] view:nil];
}
#endif

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
    if ([segue.destinationViewController isKindOfClass:[StreamFrameViewController class]]) {
        StreamFrameViewController* streamFrame = segue.destinationViewController;
        streamFrame.streamConfig = _streamConfig;
#if !TARGET_OS_TV
        // The session grows from the flame of this PC's row, and goes back into it
        _bureauSessionHostUUID = _selectedHost.uuid;
#endif
    }
}

- (void) showLoadingFrame:(void (^)(void))completion {
    [_loadingFrame showLoadingFrame:completion];
}

- (void) hideLoadingFrame:(void (^)(void))completion {
    [self enableNavigation];
    [_loadingFrame dismissLoadingFrame:completion];
}

- (void)adjustScrollViewForSafeArea:(UIScrollView*)view {
    if (@available(iOS 11.0, *)) {
        if (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) {
            view.contentInset = UIEdgeInsetsMake(0, 20, 0, 20);
        }
    }
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
#if !TARGET_OS_TV
    // The list handles the safe areas itself: the extra 20 pt of Moonlight's grid shifted it
    // sideways after a rotation
    self.collectionView.contentInset = UIEdgeInsetsZero;
    if (self.collectionView.contentOffset.x != 0) {
        self.collectionView.contentOffset = CGPointMake(0, self.collectionView.contentOffset.y);
    }
    if (YES) {
        return;
    }
#endif
    [self adjustScrollViewForSafeArea:self.collectionView];
    [self adjustScrollViewForSafeArea:self->hostScrollView];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
#if !TARGET_OS_TV
    BureauMainFrame = self;
    self.navigationController.delegate = self;
#endif
        
#if !TARGET_OS_TV
    // Set the side bar button action. When it's tapped, it'll show the sidebar.
    [_settingsButton setTarget:self.revealViewController];
    [_settingsButton setAction:@selector(revealToggle:)];
    
    // Set the host name button action. When it's tapped, it'll show the host selection view.
    [_upButton setTarget:self];
    [_upButton setAction:@selector(showHostSelectionView)];
    [self disableUpButton];
    
    // Set the gesture
    // Moonlight Bureau: the gradient runs under the (transparent) navigation bar too
    self.extendedLayoutIncludesOpaqueBars = YES;
    self.edgesForExtendedLayout = UIRectEdgeAll;
    self.navigationController.navigationBar.translucent = YES;

    // Moonlight Bureau: in-app Tailscale status (green: connected, orange: login needed)
    _bureauTailscaleItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"network"]
                                                            style:UIBarButtonItemStylePlain
                                                           target:self
                                                           action:@selector(bureauShowTailscale)];
    _bureauTailscaleItem.accessibilityLabel = @"Accès à distance";
    NSArray *rightItems = self.navigationItem.rightBarButtonItems ?: @[];
    self.navigationItem.rightBarButtonItems = [rightItems arrayByAddingObject:_bureauTailscaleItem];
    _bureauTailscaleTimer = [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(bureauPollTailscale) userInfo:nil repeats:YES];
    [self bureauPollTailscale];

    // Moonlight Bureau: no sideways swipe (it moved the whole screen); gear button only
    [_settingsButton setTitle:nil];
    [_settingsButton setImage:[UIImage systemImageNamed:@"gearshape"]];
    _settingsButton.accessibilityLabel = @"Réglages";
    
    // Get callbacks associated with the viewController
    [self.revealViewController setDelegate:self];
    
    // Disable bounce-back on reveal VC otherwise the settings will snap closed
    // if the user drags all the way off the screen opposite the settings pane.
    self.revealViewController.bounceBackOnOverdraw = NO;
#else
    // The settings button will direct the user into the Settings app on tvOS
    [_settingsButton setTarget:self];
    [_settingsButton setAction:@selector(openTvSettings:)];
    
    // Restore focus on the selected app on view controller pop navigation
    self.restoresFocusAfterTransition = NO;
    self.collectionView.remembersLastFocusedIndexPath = YES;
    
    _menuRecognizer = [[UITapGestureRecognizer alloc] init];
    [_menuRecognizer addTarget:self action: @selector(showHostSelectionView)];
    _menuRecognizer.allowedPressTypes = [[NSArray alloc] initWithObjects:[NSNumber numberWithLong:UIPressTypeMenu], nil];
    
    self.navigationController.navigationBar.titleTextAttributes = [NSDictionary dictionaryWithObject:[UIColor whiteColor] forKey:NSForegroundColorAttributeName];
#endif
    
    _loadingFrame = [self.storyboard instantiateViewControllerWithIdentifier:@"loadingFrame"];
    
    // Set the current position to the center
    currentPosition = FrontViewPositionLeft;
    
    // Set up crypto
    [CryptoManager generateKeyPairUsingSSL];
    _uniqueId = [IdManager getUniqueId];
    _clientCert = [CryptoManager readCertFromFile];

    _appManager = [[AppAssetManager alloc] initWithCallback:self];
    _opQueue = [[NSOperationQueue alloc] init];
    
    // Only initialize the host picker list once
    if (hostList == nil) {
        hostList = [[NSMutableSet alloc] init];
    }
    
    _boxArtCache = [[NSCache alloc] init];
        
    hostScrollView = [[ComputerScrollView alloc] init];
    hostScrollView.frame = CGRectMake(0, self.navigationController.navigationBar.frame.origin.y + self.navigationController.navigationBar.frame.size.height, self.view.frame.size.width, self.view.frame.size.height / 2);
    [hostScrollView setShowsHorizontalScrollIndicator:NO];
    hostScrollView.delaysContentTouches = NO;
    
    self.collectionView.delaysContentTouches = NO;
    self.collectionView.allowsMultipleSelection = NO;
#if !TARGET_OS_TV
    self.collectionView.multipleTouchEnabled = NO;
#else
    // This is the only way to get long press events on a UICollectionViewCell :(
    UILongPressGestureRecognizer* cellLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCollectionViewLongPress:)];
    cellLongPress.delaysTouchesBegan = YES;
    [self.collectionView addGestureRecognizer:cellLongPress];
#endif
    
    [self retrieveSavedHosts];
    _discMan = [[DiscoveryManager alloc] initWithHosts:[hostList allObjects] andCallback:self];
        
#if !TARGET_OS_TV
    [self bureauSetupList];
#endif
    if ([hostList count] == 1) {
        // Fetches the app list in the background (no screen change on iOS): one tap connects
        [self hostClicked:[hostList anyObject] view:nil];
    }
    else {
        [self updateTitle];
#if TARGET_OS_TV
        [self.view addSubview:hostScrollView];
#endif
    }
}

#if TARGET_OS_TV
-(void)handleCollectionViewLongPress:(UILongPressGestureRecognizer *)gestureRecognizer
{
    // FIXME: Something is delaying touches so we only get to the Begin state
    // before we actually want to signal the long press.
    if (gestureRecognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    
    CGPoint point = [gestureRecognizer locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (indexPath != nil) {
        [self appLongClicked:_sortedAppList[indexPath.row] view:nil];
    }
}

- (void)openTvSettings:(id)sender
{
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
}
#endif

-(void)beginForegroundRefresh
{
    if (!_background) {
        // This will kick off box art caching
        [self updateHosts];
        
        // Reset state first so we can rediscover hosts that were deleted before
        [_discMan resetDiscoveryState];
        [_discMan startDiscovery];
        
        // This will refresh the applist when a paired host is selected
        if (_selectedHost != nil && _selectedHost.pairState == PairStatePaired) {
            [self hostClicked:_selectedHost view:nil];
        }
    }
}

-(void)handlePendingShortcutAction
{
    // Check if we have a pending shortcut action
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pcUuidToLoad != nil) {
        // Find the host it corresponds to
        TemporaryHost* matchingHost = nil;
        NSString* wanted = delegate.pcUuidToLoad;
        if ([wanted isEqualToString:@"*"]) {
            // "Bureau du PC": last PC streamed from, otherwise the first paired one
            wanted = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"];
        }
        @synchronized (hostList) {
            for (TemporaryHost* host in hostList) {
                if (wanted != nil && [host.uuid isEqualToString:wanted]) {
                    matchingHost = host;
                    break;
                }
            }
            if (matchingHost == nil && [delegate.pcUuidToLoad isEqualToString:@"*"]) {
                for (TemporaryHost* host in hostList) {
                    if (host.pairState == PairStatePaired || host.appList.count > 0) {
                        matchingHost = host;
                        break;
                    }
                }
            }
        }
        
        // Clear the pending shortcut action
        delegate.pcUuidToLoad = nil;
        
        // Complete the request
        if (delegate.shortcutCompletionHandler != nil) {
            delegate.shortcutCompletionHandler(matchingHost != nil);
            delegate.shortcutCompletionHandler = nil;
        }
        
        // Moonlight Bureau: the home-screen shortcut connects straight to the PC
        // (running app, otherwise "Desktop"), instead of only opening its app list
        if (matchingHost != nil) {
            _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:60];
            [self hostClicked:matchingHost view:nil];
        }
    }
}

#pragma mark Moonlight Bureau: in-app Tailscale

- (void)bureauPollTailscale {
    char *raw = MBTailscaleStatus();
    if (raw == NULL) {
        return;
    }
    NSData *data = [NSData dataWithBytes:raw length:strlen(raw)];
    free(raw);
    NSDictionary *ts = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![ts isKindOfClass:[NSDictionary class]]) {
        return;
    }
    if (ts[@"direct"] != nil && ![ts[@"direct"] isEqual:_bureauTailscale[@"direct"]]) {
        BureauDiagEvent(@"ts_path", @{@"direct": ts[@"direct"], @"relay": ts[@"relay"] ?: @""});
    }
    if (![ts[@"state"] isEqual:_bureauTailscale[@"state"]] || ![ts[@"forwarding"] isEqual:_bureauTailscale[@"forwarding"]] ||
        ![ts[@"target"] isEqual:_bureauTailscale[@"target"]]) {
        BureauDiagEvent(@"ts", @{@"s": ts[@"state"] ?: @"", @"f": ts[@"forwarding"] ?: @NO, @"pc": ts[@"targetName"] ?: @""});
    }
    _bureauTailscale = ts;
    [self bureauReloadList];
    BOOL forwarding = [ts[@"forwarding"] boolValue];
    NSString *state = ts[@"state"];
    NSString *authURL = ts[@"authURL"];
    _bureauTailscaleItem.tintColor = forwarding ? BureauAccent()
        : ([state isEqualToString:@"NeedsLogin"] ? UIColor.systemOrangeColor : [UIColor colorWithWhite:1 alpha:0.5]);

    if (forwarding) {
        [self bureauUseRelayAddress];
        if (!_bureauTailscaleWasForwarding) {
            // Relay just came up (login done, app restarted): look for the PCs again right
            // away, otherwise the phone PC stayed "Hors ligne" until the app was reopened
            Log(LOG_I, @"Moonlight Bureau: Tailscale relay up, refreshing PCs");
            [_discMan stopDiscovery];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!self->_background) {
                    [self->_discMan resetDiscoveryState];
                    [self->_discMan startDiscovery];
                    if (self->_selectedHost != nil && self->_selectedHost.pairState == PairStatePaired) {
                        [self hostClicked:self->_selectedHost view:nil];
                    }
                }
            });
        }
    }
    _bureauTailscaleWasForwarding = forwarding;
    // First launch: ask once for the Tailscale login (then it is remembered)
    if ([state isEqualToString:@"NeedsLogin"] && authURL.length > 0 && !_bureauTailscaleLoginShown &&
        ![[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauRemoteAsked"] &&
        self.navigationController.topViewController == self && self.presentedViewController == nil &&
        self.view.window != nil) {
        _bureauTailscaleLoginShown = YES;
        [self bureauShowTailscale];
    }
}

// Paired PCs get the relay address 127.0.0.1:<their Sunshine HTTP port>; their
// other addresses stay, so the Tailscale app (VPN) or the home network still work as well.
- (void)bureauUseRelayAddress {
    @synchronized (hostList) {
        for (TemporaryHost *host in hostList) {
            // Only PCs already paired with this phone; port = the PC's Sunshine HTTP port
            // (pairing state is only known once the PC answers, which needs the relay: the
            // certificate saved at pairing says it instead)
            if (host.serverCert == nil) {
                continue;
            }
            NSString *port = nil;
            for (NSString *a in @[host.activeAddress ?: @"", host.address ?: @"", host.localAddress ?: @"", host.externalAddress ?: @""]) {
                if ([a hasSuffix:@":48989"]) {
                    port = @"48989";
                    break;
                }
            }
            port = port ?: @"47989";
            NSString *hostRelay = [@"127.0.0.1:" stringByAppendingString:port];
            if ([host.address isEqualToString:hostRelay]) {
                continue;
            }
            Log(LOG_I, @"Moonlight Bureau: %@ reachable through the in-app Tailscale relay", host.name);
            host.address = hostRelay;
            [[[DataManager alloc] init] updateHost:host];
        }
    }
}

// Always a fresh link: an old one stays stuck on the error of a failed attempt (wrong account)
- (void)bureauOpenFreshTailscaleLogin {
    // A few seconds while Tailscale prepares the link: say so, with a spinner
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:@"Ouverture de la connexion…"
                                                                  message:@"La page de connexion Tailscale s'ouvre dans quelques secondes.\n\n\n"
                                                           preferredStyle:UIAlertControllerStyleAlert];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [spinner startAnimating];
    [wait.view addSubview:spinner];
    [NSLayoutConstraint activateConstraints:@[
        [spinner.centerXAnchor constraintEqualToAnchor:wait.view.centerXAnchor],
        [spinner.bottomAnchor constraintEqualToAnchor:wait.view.bottomAnchor constant:-24],
    ]];
    [[self activeViewController] presentViewController:wait animated:YES completion:nil];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char *raw = MBTailscaleLogin();
        NSString *url = raw != NULL ? [NSString stringWithUTF8String:raw] : @"";
        free(raw);
        dispatch_async(dispatch_get_main_queue(), ^{
            [wait dismissViewControllerAnimated:YES completion:^{
                if (url.length > 0) {
                    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil];
                } else {
                    [self bureauShowTailscale]; // already connected, or no link: show the state
                }
            }];
        });
    });
}

// Remote access window, written for anyone: what it does, what to do on the phone and on the
// PC, who is connected, and how to sign out.
- (void)bureauShowTailscale {
    NSDictionary *ts = _bureauTailscale ?: @{};
    NSString *state = ts[@"state"] ?: @"";
    NSString *account = ts[@"account"] ?: @"";
    NSString *pcName = ts[@"targetName"] ?: @"";
    BOOL connected = [state isEqualToString:@"Running"];
    BOOL ready = [ts[@"forwarding"] boolValue];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauRemoteAsked"];

    NSString *title;
    NSString *message;
    if (ready) {
        title = @"Accès à distance activé";
        message = [NSString stringWithFormat:@"PC : %@\nCompte : %@", pcName, account];
    } else if (connected) {
        title = @"Accès à distance";
        message = [NSString stringWithFormat:@"Aucun PC joignable avec le compte %@.\nSur le PC : allumé, Tailscale connecté au même compte, Sunshine lancé.", account];
    } else if ([state isEqualToString:@"NeedsLogin"]) {
        title = @"Accès à distance";
        message = @"Utilise le même compte Tailscale que sur le PC (tailscale.com/download).";
    } else {
        title = @"Accès à distance";
        message = @"Démarrage en cours…";
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    if ([state isEqualToString:@"NeedsLogin"]) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Se connecter" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self bureauOpenFreshTailscaleLogin];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Plus tard" style:UIAlertActionStyleCancel handler:nil]];
    } else {
        if (connected) {
            [alert addAction:[UIAlertAction actionWithTitle:@"Se déconnecter" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
                [self bureauConfirmTailscaleLogout];
            }]];
        }
        [alert addAction:[UIAlertAction actionWithTitle:@"Fermer" style:UIAlertActionStyleCancel handler:nil]];
    }
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void)bureauConfirmTailscaleLogout {
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"Se déconnecter ?"
                                                                    message:@"Tu ne pourras plus joindre ton PC hors de chez toi tant que tu ne te reconnectes pas."
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Se déconnecter" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            MBTailscaleLogout();
            dispatch_async(dispatch_get_main_queue(), ^{
                [self bureauPollTailscale];
            });
        });
    }]];
    [[self activeViewController] presentViewController:confirm animated:YES completion:nil];
}

#pragma mark Moonlight Bureau: data mode


// Watches the network: mobile data or a phone hotspot ("expensive"), or iOS Low Data Mode
// ("constrained"). Back on an ordinary Wi-Fi, a "mode off" choice is forgotten, so the
// mode is on again next time on mobile data.
+ (void)bureauStartNetworkWatch {
    static nw_path_monitor_t monitor;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(monitor, dispatch_get_main_queue());
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            BOOL expensive = nw_path_is_expensive(path);
            BOOL constrained = nw_path_is_constrained(path);
            BureauPathWifi = nw_path_uses_interface_type(path, nw_interface_type_wifi);
            BureauPathCell = nw_path_uses_interface_type(path, nw_interface_type_cellular);
            BureauDiagEvent(@"net", @{@"ok": @(nw_path_get_status(path) == nw_path_status_satisfied), @"exp": @(expensive),
                                      @"con": @(constrained), @"wifi": @(BureauPathWifi), @"cell": @(BureauPathCell)});
            BOOL wasMobile = BureauPathExpensive || BureauPathConstrained;
            BOOL known = BureauPathKnown;
            BureauPathExpensive = expensive;
            BureauPathConstrained = constrained;
            BureauPathKnown = YES;
            if (!expensive && !constrained && [MainFrameViewController bureauDataModeChoice] < 0) {
                [MainFrameViewController bureauSetDataModeChoice:0];
            }
            if (known && wasMobile != (expensive || constrained)) {
                [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauNetworkCostChanged" object:nil];
            }
        });
        nw_path_monitor_start(monitor);
        [MainFrameViewController bureauWatchAnomalies];
    });
}

+ (BOOL)bureauOnMobileData {
    return BureauPathExpensive || BureauPathConstrained;
}

+ (NSInteger)bureauDataModeChoice {
    return [[NSUserDefaults standardUserDefaults] integerForKey:BUREAU_DATA_CHOICE_KEY];
}

+ (void)bureauSetDataModeChoice:(NSInteger)choice {
    [[NSUserDefaults standardUserDefaults] setInteger:choice forKey:BUREAU_DATA_CHOICE_KEY];
}

+ (BOOL)bureauDataModeWanted {
    NSInteger choice = [self bureauDataModeChoice];
    return choice > 0 || (choice == 0 && [self bureauOnMobileData]);
}

+ (BOOL)bureauSessionInDataMode {
    return BureauSessionDataMode;
}

// kb/s: 6 Mb/s is enough for a sharp 1290p desktop in HEVC at 60 images/s; 4 Mb/s when iOS
// Low Data Mode is on
+ (int)bureauDataModeBitrate {
    return BureauPathConstrained ? 4000 : 6000;
}

#pragma mark Moonlight Bureau: close the PC session from the home screen

static NSString *const BUREAU_QUIT_TYPE = @"BureauQuit";

+ (UIApplicationShortcutItem *)bureauQuitShortcutItem {
    return [[UIApplicationShortcutItem alloc] initWithType:BUREAU_QUIT_TYPE
                                            localizedTitle:@"Déconnecter le PC"
                                         localizedSubtitle:@"Ferme la session ouverte à distance"
                                                      icon:[UIApplicationShortcutIcon iconWithSystemImageName:@"xmark.circle"]
                                                  userInfo:nil];
}

+ (void)bureauUpdateQuitShortcut:(BOOL)sessionOpen {
    NSMutableArray *items = [NSMutableArray array];
    for (UIApplicationShortcutItem *item in [UIApplication sharedApplication].shortcutItems) {
        if (![item.type isEqualToString:BUREAU_QUIT_TYPE]) {
            [items addObject:item];
        }
    }
    if (sessionOpen) {
        [items insertObject:[self bureauQuitShortcutItem] atIndex:0];
    }
    [UIApplication sharedApplication].shortcutItems = items;
}

+ (UIViewController *)bureauTopViewController {
    UIViewController *top = [UIApplication sharedApplication].delegate.window.rootViewController;
    while (top.presentedViewController != nil) {
        top = top.presentedViewController;
    }
    return top;
}

// Small "working" box drawn straight on the window: an alert could not be presented while the
// stream screen was closing (no message, and the app never went back to the home screen)
+ (UIView *)bureauShowBusy:(NSString *)text {
    UIWindow *window = [UIApplication sharedApplication].delegate.window;
    UIVisualEffectView *box = [[UIVisualEffectView alloc] initWithEffect:BureauGlassEffect()];
    box.layer.cornerRadius = 16;
    box.clipsToBounds = YES;
    box.translatesAutoresizingMaskIntoConstraints = NO;
    BureauFlameSpinnerView *spinner = [[BureauFlameSpinnerView alloc] initWithFrame:CGRectMake(0, 0, 18, 22)];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [spinner.widthAnchor constraintEqualToConstant:18].active = YES;
    [spinner.heightAnchor constraintEqualToConstant:22].active = YES;
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.textColor = UIColor.labelColor;
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, label]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.spacing = 10;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [box.contentView addSubview:stack];
    [window addSubview:box];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-18],
        [stack.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:14],
        [stack.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-14],
        [box.centerXAnchor constraintEqualToAnchor:window.centerXAnchor],
        [box.centerYAnchor constraintEqualToAnchor:window.centerYAnchor],
    ]];
    box.alpha = 0;
    box.transform = CGAffineTransformMakeScale(0.94, 0.94);
    [UIView animateWithDuration:0.35 delay:0.25 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
        box.alpha = 1;
        box.transform = CGAffineTransformIdentity;
    } completion:nil];
    return box;
}

+ (void)bureauHideBusy:(UIView *)box {
    if (box == nil) {
        return;
    }
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        box.alpha = 0;
        box.transform = CGAffineTransformMakeScale(0.96, 0.96);
    } completion:^(BOOL finished) {
        [box removeFromSuperview];
    }];
}

+ (void)bureauExpectLanding {
    BureauLandingExpected = YES;
}

// Something done: a check mark draws itself in a small glass box, gone by itself
+ (void)bureauShowDone:(NSString *)text {
    UIWindow *window = [UIApplication sharedApplication].delegate.window;
    if (window == nil) {
        return;
    }
    UIVisualEffectView *box = [[UIVisualEffectView alloc] initWithEffect:BureauGlassEffect()];
    box.layer.cornerRadius = 16;
    box.clipsToBounds = YES;
    box.userInteractionEnabled = NO;
    box.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *mark = [[UIView alloc] init];
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    CAShapeLayer *check = [CAShapeLayer layer];
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(3, 11.5)];
    [path addLineToPoint:CGPointMake(8.5, 17)];
    [path addLineToPoint:CGPointMake(19, 5)];
    check.frame = CGRectMake(0, 0, 22, 22);
    check.path = path.CGPath;
    check.fillColor = nil;
    check.strokeColor = [BureauAccent() resolvedColorWithTraitCollection:window.traitCollection].CGColor;
    check.lineWidth = 2.6;
    check.lineCap = kCALineCapRound;
    check.lineJoin = kCALineJoinRound;
    [mark.layer addSublayer:check];
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.textColor = UIColor.labelColor;
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[mark, label]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.spacing = 10;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [box.contentView addSubview:stack];
    [window addSubview:box];
    [NSLayoutConstraint activateConstraints:@[
        [mark.widthAnchor constraintEqualToConstant:22],
        [mark.heightAnchor constraintEqualToConstant:22],
        [stack.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-18],
        [stack.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:14],
        [stack.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-14],
        [box.centerXAnchor constraintEqualToAnchor:window.centerXAnchor],
        [box.centerYAnchor constraintEqualToAnchor:window.centerYAnchor],
    ]];
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    box.alpha = 0;
    if (!still) {
        box.transform = CGAffineTransformMakeScale(0.94, 0.94);
    }
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
        box.alpha = 1;
        box.transform = CGAffineTransformIdentity;
    } completion:nil];
    CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    draw.fromValue = @0;
    draw.toValue = @1;
    draw.duration = still ? 0.01 : 0.35;
    draw.beginTime = CACurrentMediaTime() + 0.12;
    draw.fillMode = kCAFillModeBackwards;
    draw.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [check addAnimation:draw forKey:@"trace"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self bureauHideBusy:box];
    });
}

// Asks the last PC to close its session (Sunshine /cancel). The in-app Tailscale relay when the
// PC has one (it works everywhere; a home address on 4G/5G only costs time), otherwise its other
// addresses. Up to 25 s while Tailscale starts; 8 s per try instead of the usual 60.
+ (void)bureauSendQuitToLastPC:(void (^)(BOOL answered, BOOL closed))done {
    NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"];
    TemporaryHost *host = nil;
    for (TemporaryHost *h in [[[DataManager alloc] init] getHosts]) {
        if ((uuid != nil && [h.uuid isEqualToString:uuid]) || (uuid == nil && h.pairState == PairStatePaired)) {
            host = h;
            break;
        }
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *addresses = [NSMutableArray array];
        for (NSString *a in @[host.address ?: @"", host.localAddress ?: @"", host.externalAddress ?: @""]) {
            if ([a hasPrefix:@"127.0.0.1:"]) {
                [addresses addObject:a];
            }
        }
        if (addresses.count == 0) {
            for (NSString *a in @[host.localAddress ?: @"", host.address ?: @"", host.externalAddress ?: @""]) {
                if (a.length > 0 && ![addresses containsObject:a]) {
                    [addresses addObject:a];
                }
            }
        }
        BOOL answered = NO, closed = NO;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:25];
        while (host != nil && !answered && [deadline timeIntervalSinceNow] > 0) {
            for (NSString *address in addresses) {
                host.activeAddress = address;
                HttpManager *hMan = [[HttpManager alloc] initWithHost:host];
                NSMutableURLRequest *quit = [[hMan newQuitAppRequest] mutableCopy];
                if (quit == nil) {
                    continue;
                }
                quit.timeoutInterval = 8;
                HttpResponse *response = [[HttpResponse alloc] init];
                [hMan executeRequestSynchronously:[HttpRequest requestForResponse:response withUrlRequest:quit]];
                if (response.statusCode >= 100 && response.statusCode != EHOSTDOWN) {
                    answered = YES;
                    closed = [response isStatusOk];
                    break;
                }
            }
            if (!answered) {
                [NSThread sleepForTimeInterval:1.0];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (answered) {
                [self bureauUpdateQuitShortcut:NO];
                [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauSessionClosed" object:nil];
            }
            done(answered, closed);
        });
    });
}

// "Se déconnecter" in the session, "Déconnecter le PC" in the list: the PC session is closed. The
// PC's row shows "Déconnexion…" (the session's fire still burns, it breathes), then its new state
// once the PC has answered: the fire calms down to the pilot light with a wisp of smoke. When the
// session is flying back into the row, the answer waits for it to land. The working box is drawn
// only without the list.
+ (void)bureauCloseSessionOnPC {
    NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"];
    MainFrameViewController *list = BureauMainFrame;
    BureauClosingHostUUID = (list != nil) ? uuid : nil;
    [list bureauHoldOtherRowsExcept:uuid];
    [list bureauReloadList];
    UIView *busy = (list == nil || uuid == nil) ? [self bureauShowBusy:@"Déconnexion…"] : nil;
    [self bureauSendQuitToLastPC:^(BOOL answered, BOOL closed) {
        BureauDiagEvent(@"quit_answer", @{@"ok": @(answered), @"closed": @(closed)});
        BureauAfterLanding(^{
            BureauClosingHostUUID = nil;
            [BureauMainFrame bureauReleaseRowsAfter:2.5];
            [self bureauHideBusy:busy];
            if (answered) {
                if (closed && uuid != nil) {
                    // The PC said so: the row shows it at once, the next search confirms it
                    @synchronized (hostList) {
                        for (TemporaryHost *h in hostList) {
                            if ([h.uuid isEqualToString:uuid]) {
                                h.currentGame = @"0";
                            }
                        }
                    }
                }
                BureauHaptic(BureauHapticSuccess);
                [BureauMainFrame bureauReloadList];
                return;
            }
            [BureauMainFrame bureauReloadList];
            BureauHaptic(BureauHapticError);
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"PC injoignable"
                message:@"L'image est coupée, mais le PC n'a pas répondu : sa session est peut-être restée ouverte. Elle se fermera à la prochaine connexion ou avec l'appui long sur l'icône de l'appli."
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [[self bureauTopViewController] presentViewController:alert animated:YES completion:nil];
        });
    }];
}

// Home-screen action "Déconnecter le PC": iOS always opens the app for it. It stops a running
// stream, closes the PC session, then goes back to the home screen by itself.
+ (void)bureauQuitSessionFromShortcut {
    static BOOL running = NO;
    if (running) {
        return; // second tap while the first one works
    }
    running = YES;
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauStopStreamForQuit" object:nil];
    // Accio PC: the fire of the PC goes out over the whole screen, then back to the home screen
    BureauHearthCover *cover = [BureauHearthCover showWithText:@"Déconnexion du PC…" relight:NO];
    [self bureauSendQuitToLastPC:^(BOOL answered, BOOL closed) {
        running = NO;
        if (closed) {
            [cover calmDown];
            BureauHaptic(BureauHapticSuccess);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIApplication *app = UIApplication.sharedApplication;
                SEL suspend = NSSelectorFromString(@"suspend");
                if ([app respondsToSelector:suspend]) {
                    ((void (*)(id, SEL))[app methodForSelector:suspend])(app, suspend);
                }
                [cover hideAfter:0.4];
            });
            return;
        }
        [cover extinguish];
        BureauHaptic(BureauHapticError);
        [cover hideAfter:0.8];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"PC non déconnecté"
            message:(answered ? @"Le PC a refusé la demande : sa session est peut-être déjà fermée."
                              : @"Le PC ne répond pas. Vérifie qu'il est allumé et que l'accès à distance est connecté.")
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[self bureauTopViewController] presentViewController:alert animated:YES completion:nil];
        });
    }];
}

#pragma mark Moonlight Bureau: native PC list

// The main screen is an iOS list (inset grouped, like Settings): one row per PC with its state,
// one row to add a PC, one row for remote access. iOS lays it out (rotation, safe areas, text
// size): no hand-placed cards any more, so nothing can overlap or leave the screen.
- (void)bureauSetupList {
    UICollectionLayoutListConfiguration *config = [[UICollectionLayoutListConfiguration alloc] initWithAppearance:UICollectionLayoutListAppearanceInsetGrouped];
    config.footerMode = UICollectionLayoutListFooterModeNone;
    __weak typeof(self) weakSelf = self;
    config.trailingSwipeActionsConfigurationProvider = ^UISwipeActionsConfiguration *(NSIndexPath *indexPath) {
        return [weakSelf bureauSwipeActionsAt:indexPath];
    };
    self.collectionView.collectionViewLayout = [UICollectionViewCompositionalLayout layoutWithListConfiguration:config];
    [self.collectionView registerClass:[BureauListCell class] forCellWithReuseIdentifier:@"BureauRow"];
    [self.collectionView registerClass:[BureauEmptyCell class] forCellWithReuseIdentifier:@"BureauEmpty"];
    [self.collectionView registerClass:[UICollectionViewListCell class] forSupplementaryViewOfKind:UICollectionElementKindSectionFooter withReuseIdentifier:@"BureauFooter"];
    self.collectionView.backgroundView = nil;
    self.collectionView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    // Still screen: no rubber band (the list moves only when it is longer than the screen), no
    // sideways offset (the old 20 pt insets of Moonlight's grid shifted it), small fixed title
    self.collectionView.alwaysBounceVertical = NO;
    self.collectionView.alwaysBounceHorizontal = NO;
    self.collectionView.contentInset = UIEdgeInsetsZero;
    self.collectionView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationController.navigationBar.prefersLargeTitles = NO;
    // Gear on the right, nothing else: remote access and the PC list are in the page itself
    _settingsButton.target = self;
    _settingsButton.action = @selector(bureauShowSettings);
    self.navigationItem.leftBarButtonItems = @[];
    self.navigationItem.rightBarButtonItems = @[_settingsButton];
    [hostScrollView removeFromSuperview];
    [self bureauReloadList];
}

- (void)bureauShowSettings {
    [self bureauTurnGear];
    BureauSettingsViewController *settings = [[BureauSettingsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)bureauPullToRefresh:(UIRefreshControl *)refresh {
    [_discMan resetDiscoveryState];
    [_discMan startDiscovery];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [refresh endRefreshing];
        [self bureauReloadList];
    });
}

// What the rows show; when it changes, only the rows that changed are redrawn, each one fading
// into its new state (an open menu or a swipe in progress is not interrupted by a full reload)
// A session closes: the rows of the other PCs keep what they show until the PC has answered, and a
// little after. The search for PCs that starts again then can make them go out and light up again
// (build 74), which looked as if they were part of it: only the PC's own row reacts.
- (void)bureauHoldOtherRowsExcept:(NSString *)uuid {
    NSMutableDictionary<NSString *, NSArray *> *held = [NSMutableDictionary dictionary];
    for (TemporaryHost *h in _bureauHostRows) {
        if (h.uuid.length == 0 || [h.uuid isEqualToString:uuid]) {
            continue;
        }
        NSString *status = nil;
        BureauFlameState flame = [self bureauFlameForHost:h status:&status];
        held[h.uuid] = @[status ?: @"", @(flame)];
    }
    // Set even when empty: the globe of the remote access holds its bounce too
    _bureauHeldRows = held;
    // Never held for long, whatever happens to the answer
    [self bureauReleaseRowsAfter:12];
}

// Lets the held rows go after `delay` (the latest call wins); what changed meanwhile shows quietly
- (void)bureauReleaseRowsAfter:(NSTimeInterval)delay {
    if (_bureauHeldRows == nil) {
        return;
    }
    NSUInteger generation = ++_bureauHoldGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MainFrameViewController *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf->_bureauHoldGeneration != generation || strongSelf->_bureauHeldRows == nil) {
            return;
        }
        if (strongSelf->_bureauQuietRows == nil) {
            strongSelf->_bureauQuietRows = [NSMutableSet set];
        }
        [strongSelf->_bureauQuietRows addObjectsFromArray:strongSelf->_bureauHeldRows.allKeys];
        strongSelf->_bureauHeldRows = nil;
        [strongSelf bureauReloadList];
    });
}

- (BOOL)bureauHostIsClosing:(TemporaryHost *)h {
    return BureauClosingHostUUID != nil && [h.uuid isEqualToString:BureauClosingHostUUID];
}

- (NSString *)bureauRowSignature:(TemporaryHost *)h {
    return [NSString stringWithFormat:@"%@|%@|%d|%d|%@|%d|%d|%d", h.uuid ?: @"", h.name ?: @"", h.state, h.pairState,
            h.currentGame ?: @"", [self bureauHostIsClosing:h], [self bureauHostIsWaking:h],
            h.uuid != nil && _bureauHeldRows[h.uuid] != nil];
}

- (BOOL)bureauHostIsWaking:(TemporaryHost *)h {
    NSDate *until = h.uuid != nil ? _bureauWakeUntil[h.uuid] : nil;
    return until != nil && [until timeIntervalSinceNow] > 0;
}

// "Réveiller le PC": the row says "Réveil…" and its ember is blown on until the PC answers (90 s at most)
- (void)bureauStartWaking:(TemporaryHost *)host {
    if (host.uuid == nil) {
        return;
    }
    if (_bureauWakeUntil == nil) {
        _bureauWakeUntil = [NSMutableDictionary dictionary];
    }
    _bureauWakeUntil[host.uuid] = [NSDate dateWithTimeIntervalSinceNow:90];
    [self bureauReloadList];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(91 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf bureauReloadList];
    });
}

// State of a PC as its row shows it (text and fire)
- (BureauFlameState)bureauFlameForHost:(TemporaryHost *)host status:(NSString **)status {
    // Another PC's row while a session closes: what it showed
    NSArray *held = host.uuid != nil ? _bureauHeldRows[host.uuid] : nil;
    if (held != nil) {
        if (status != NULL) {
            *status = held[0];
        }
        return (BureauFlameState)[held[1] integerValue];
    }
    BOOL closing = [self bureauHostIsClosing:host];
    BOOL waking = !closing && host.state != StateOnline && [self bureauHostIsWaking:host];
    NSString *text;
    BureauFlameState flame;
    if (closing) {
        // The session burns until the PC has closed it: then the fire calms down, with smoke
        text = @"Déconnexion…";
        flame = BureauFlameSession;
    } else if (waking) {
        text = @"Réveil…";
        flame = host.state == StateOffline ? BureauFlameOffline : BureauFlameSearching;
    } else if (host.state == StateOnline && host.pairState != PairStatePaired) {
        text = @"Non appairé";
        flame = BureauFlameUnpaired;
    } else if (host.state == StateOnline && [self bureauSessionOpen:host]) {
        text = @"Session ouverte";
        flame = BureauFlameSession;
    } else if (host.state == StateOnline) {
        text = @"En ligne";
        flame = BureauFlameOnline;
    } else if (host.state == StateOffline) {
        text = @"Hors ligne";
        flame = BureauFlameOffline;
    } else {
        text = @"Recherche…";
        flame = BureauFlameSearching;
    }
    if (status != NULL) {
        *status = text;
    }
    return flame;
}

// Visible row of a PC, if any
- (BureauListCell *)bureauCellForHost:(TemporaryHost *)host {
    NSUInteger index = [_bureauHostRows indexOfObjectIdenticalTo:host];
    if (index == NSNotFound) {
        return nil;
    }
    UICollectionViewCell *cell = [self.collectionView cellForItemAtIndexPath:[NSIndexPath indexPathForItem:index inSection:0]];
    return [cell isKindOfClass:[BureauListCell class]] ? (BureauListCell *)cell : nil;
}

- (BOOL)bureauIsEmptyCard:(NSIndexPath *)path {
    return path.section == 0 && path.item == 0 && _bureauHostRows.count == 0;
}

// The gear turns as the settings open (symbol effect of iOS 18, looked up at run time)
- (void)bureauTurnGear {
    if (@available(iOS 18.0, *)) {
        Class rotate = NSClassFromString(@"NSSymbolRotateEffect");
        SEL make = NSSelectorFromString(@"effect");
        SEL add = NSSelectorFromString(@"addSymbolEffect:");
        if (rotate != nil && [rotate respondsToSelector:make] && [_settingsButton respondsToSelector:add]) {
            id effect = ((id (*)(id, SEL))[rotate methodForSelector:make])(rotate, make);
            if (effect != nil) {
                ((void (*)(id, SEL, id))[_settingsButton methodForSelector:add])(_settingsButton, add, effect);
            }
        }
    }
}


- (NSString *)bureauRemoteSignature {
    return [NSString stringWithFormat:@"ts:%@|%@", _bureauTailscale[@"state"] ?: @"", _bureauTailscale[@"forwarding"] ?: @""];
}

- (NSString *)bureauListSignature {
    NSMutableString *sig = [NSMutableString string];
    for (TemporaryHost *h in _bureauHostRows) {
        [sig appendFormat:@"%@;", [self bureauRowSignature:h]];
    }
    [sig appendString:[self bureauRemoteSignature]];
    return sig;
}

- (NSString *)bureauSignatureAt:(NSIndexPath *)path {
    if (path.section == 1) {
        return [self bureauRemoteSignature];
    }
    if (path.item < (NSInteger)_bureauHostRows.count) {
        return [self bureauRowSignature:_bureauHostRows[path.item]];
    }
    return @"add";
}

- (NSString *)bureauRowKey:(NSIndexPath *)path {
    return [NSString stringWithFormat:@"%ld.%ld", (long)path.section, (long)path.item];
}

- (void)bureauConfigureCell:(UICollectionViewListCell *)cell at:(NSIndexPath *)indexPath {
    if (indexPath.section == 1) {
        [self bureauConfigureRemoteRow:cell];
    } else if (indexPath.item < (NSInteger)_bureauHostRows.count) {
        [self bureauConfigureHostRow:cell host:_bureauHostRows[indexPath.item]];
    } else {
        [self bureauConfigureAddRow:cell];
    }
    if (_bureauRowSignatures == nil) {
        _bureauRowSignatures = [NSMutableDictionary dictionary];
    }
    _bureauRowSignatures[[self bureauRowKey:indexPath]] = [self bureauSignatureAt:indexPath];
}

// Visible rows whose content changed fade into their new state (state, flame, accessories)
- (void)bureauRefreshVisibleRows {
    for (NSIndexPath *path in self.collectionView.indexPathsForVisibleItems) {
        if ([self bureauIsEmptyCard:path] || [_bureauRowSignatures[[self bureauRowKey:path]] isEqualToString:[self bureauSignatureAt:path]]) {
            continue;
        }
        UICollectionViewListCell *cell = (UICollectionViewListCell *)[self.collectionView cellForItemAtIndexPath:path];
        if (![cell isKindOfClass:[BureauListCell class]]) {
            continue;
        }
        // The live hearth (or globe) of the row shows the change itself; the text follows
        [self bureauConfigureCell:cell at:path];
    }
}

// PCs that appear or leave slide in and out like in any iOS list, when the others keep their
// order; NO when it cannot be done safely (then a plain reload)
- (BOOL)bureauAnimateRowsFrom:(NSArray *)old to:(NSArray *)hosts {
    if (old.count == 0 || hosts.count == 0 || _bureauListSignature == nil || self.collectionView.window == nil || self.collectionView.numberOfSections < 1
        || [self.collectionView numberOfItemsInSection:0] != (NSInteger)old.count + 1) {
        return NO;
    }
    NSMutableArray<NSIndexPath *> *deleted = [NSMutableArray array];
    NSMutableArray<NSIndexPath *> *inserted = [NSMutableArray array];
    NSMutableArray *keptOld = [NSMutableArray array];
    NSMutableArray *keptNew = [NSMutableArray array];
    for (NSUInteger i = 0; i < old.count; i++) {
        if ([hosts indexOfObjectIdenticalTo:old[i]] == NSNotFound) {
            [deleted addObject:[NSIndexPath indexPathForItem:i inSection:0]];
        } else {
            [keptOld addObject:old[i]];
        }
    }
    for (NSUInteger i = 0; i < hosts.count; i++) {
        if ([old indexOfObjectIdenticalTo:hosts[i]] == NSNotFound) {
            [inserted addObject:[NSIndexPath indexPathForItem:i inSection:0]];
        } else {
            [keptNew addObject:hosts[i]];
        }
    }
    if (keptOld.count != keptNew.count) {
        return NO;
    }
    for (NSUInteger i = 0; i < keptOld.count; i++) {
        if (keptOld[i] != keptNew[i]) {
            return NO;
        }
    }
    // Kept rows are not redrawn by the update: forgotten here, they fade into their state after it
    [_bureauRowSignatures removeAllObjects];
    [self.collectionView performBatchUpdates:^{
        self->_bureauHostRows = hosts;
        [self.collectionView deleteItemsAtIndexPaths:deleted];
        [self.collectionView insertItemsAtIndexPaths:inserted];
    } completion:^(BOOL finished) {
        [self bureauRefreshVisibleRows];
    }];
    return YES;
}

- (void)bureauReloadList {
    NSArray *hosts;
    @synchronized (hostList) {
        hosts = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
    }
    NSArray *old = _bureauHostRows ?: @[];
    BOOL sameRows = hosts.count == old.count;
    for (NSUInteger i = 0; sameRows && i < hosts.count; i++) {
        sameRows = hosts[i] == old[i];
    }
    if (!sameRows) {
        if (![self bureauAnimateRowsFrom:old to:hosts]) {
            _bureauHostRows = hosts;
            [_bureauRowSignatures removeAllObjects];
            [self.collectionView reloadData];
        }
        _bureauListSignature = [self bureauListSignature];
        return;
    }
    NSString *sig = [self bureauListSignature];
    if (_bureauListSignature == nil) {
        _bureauListSignature = sig;
        [self.collectionView reloadData];
    } else if (![sig isEqualToString:_bureauListSignature]) {
        _bureauListSignature = sig;
        [self bureauRefreshVisibleRows];
    }
}

// Visible row of a PC by its identifier, if any
- (BureauListCell *)bureauCellForHostUUID:(NSString *)uuid {
    if (uuid == nil) {
        return nil;
    }
    for (TemporaryHost *h in _bureauHostRows) {
        if ([h.uuid isEqualToString:uuid]) {
            return [self bureauCellForHost:h];
        }
    }
    return nil;
}

// Session screen: opens from the hearth of its PC's row, flies back into it when it ends
- (id<UIViewControllerAnimatedTransitioning>)navigationController:(UINavigationController *)navigationController
                                  animationControllerForOperation:(UINavigationControllerOperation)operation
                                               fromViewController:(UIViewController *)fromVC
                                                 toViewController:(UIViewController *)toVC {
    BOOL opening = operation == UINavigationControllerOperationPush && fromVC == self && [toVC isKindOfClass:[StreamFrameViewController class]];
    BOOL closing = operation == UINavigationControllerOperationPop && toVC == self && [fromVC isKindOfClass:[StreamFrameViewController class]];
    if (!opening && !closing) {
        return nil;
    }
    BureauHearthAnimator *animator = [[BureauHearthAnimator alloc] init];
    animator.opening = opening;
    NSString *uuid = _bureauSessionHostUUID;
    __weak typeof(self) weakSelf = self;
    animator.rowHearth = ^BureauRowHearthView *{
        BureauListCell *row = [weakSelf bureauCellForHostUUID:uuid];
        return row.bureauOverlay == row.bureauHearth ? row.bureauHearth : nil;
    };
    return animator;
}

- (BOOL)bureauSessionOpen:(TemporaryHost *)host {
    return host.currentGame.length > 0 && ![host.currentGame isEqualToString:@"0"];
}

- (void)bureauConfigureHostRow:(UICollectionViewListCell *)cell host:(TemporaryHost *)host {
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.text = host.name;
    // Accio PC: the live hearth of the row tells the state (BureauRowHearthView): ember (offline),
    // breathing ember (searching), ember blown on (waking), grey pilot light (not paired), green
    // pilot light (online), flickering fire (session open), breathing fire (closing)
    NSString *status = nil;
    BureauFlameState flame = [self bureauFlameForHost:host status:&status];
    BOOL closing = [self bureauHostIsClosing:host];
    c.secondaryText = status;
    c.image = BureauRowPlaceholder();
    c.imageProperties.maximumSize = CGSizeMake(36, 36);
    c.imageProperties.reservedLayoutSize = CGSizeMake(40, 40);
    c.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    c.textToSecondaryTextVerticalPadding = 3;
    c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(10, 0, 10, 0);
    cell.contentConfiguration = c;
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", host.name, status];
    if ([cell isKindOfClass:[BureauListCell class]]) {
        BureauListCell *row = (BureauListCell *)cell;
        NSString *rowID = [@"pc:" stringByAppendingString:host.uuid ?: @""];
        BOOL sameRow = [row.bureauRowID isEqualToString:rowID];
        row.bureauRowID = rowID;
        BureauRowHearthView *hearth = row.bureauHearth;
        row.bureauOverlay = hearth;
        hearth.alpha = 1;
        hearth.closing = closing;
        hearth.waking = !closing && host.state != StateOnline && [self bureauHostIsWaking:host];
        BOOL quiet = host.uuid != nil && [_bureauQuietRows containsObject:host.uuid];
        if (quiet) {
            [_bureauQuietRows removeObject:host.uuid];
        }
        if (sameRow && hearth.state != flame) {
            BureauDiagEvent(@"row", @{@"pc": host.name ?: @"", @"from": @(hearth.state), @"to": @(flame), @"quiet": @(quiet)});
        }
        if (quiet && sameRow && hearth.state != flame && hearth.window != nil) {
            // Let go after a disconnection: the change shows without the light or the smoke of
            // something happening to this PC
            [UIView transitionWithView:hearth duration:0.3 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:^{
                [hearth setState:flame animated:NO];
            } completion:nil];
        } else {
            [hearth setState:flame animated:(sameRow && !quiet)];
        }
    }

    NSMutableArray *accessories = [NSMutableArray array];
    UIButton *more = [UIButton buttonWithType:UIButtonTypeSystem];
    [more setImage:[UIImage systemImageNamed:@"ellipsis.circle" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20]] forState:UIControlStateNormal];
    more.frame = CGRectMake(0, 0, 44, 44);
    __weak typeof(self) weakSelf = self;
    more.menu = [UIMenu menuWithChildren:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        UIMenu *menu = [weakSelf bureauMenuForHost:host];
        completion(menu != nil ? @[menu] : @[]);
    }]]];
    more.showsMenuAsPrimaryAction = YES;
    more.accessibilityLabel = [NSString stringWithFormat:@"Options de %@", host.name];
    [accessories addObject:[[UICellAccessoryCustomView alloc] initWithCustomView:more placement:UICellAccessoryPlacementTrailing]];
    cell.accessories = accessories;
}

- (void)bureauConfigureRemoteRow:(UICollectionViewListCell *)cell {
    NSDictionary *ts = _bureauTailscale ?: @{};
    NSString *state = [ts[@"state"] isKindOfClass:[NSString class]] ? ts[@"state"] : @"";
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.text = @"Accès à distance";
    UIColor *tint;
    NSString *shown;
    if ([ts[@"forwarding"] boolValue]) {
        c.secondaryText = @"Actif";
        tint = BureauAccent();
        shown = @"actif";
    } else if ([state isEqualToString:@"NeedsLogin"]) {
        c.secondaryText = @"Connexion requise";
        tint = UIColor.systemOrangeColor;
        shown = @"connexion";
    } else if ([state isEqualToString:@"Running"]) {
        c.secondaryText = @"Aucun PC joignable";
        tint = UIColor.systemOrangeColor;
        shown = @"injoignable";
    } else {
        c.secondaryText = @"Démarrage…";
        tint = UIColor.secondaryLabelColor;
        shown = @"demarrage";
    }
    // Invisible image: it keeps the layout of the row; the live globe is drawn over it
    c.image = [UIImage systemImageNamed:@"network"];
    c.imageProperties.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular];
    c.imageProperties.reservedLayoutSize = CGSizeMake(40, 40);
    c.imageProperties.tintColor = UIColor.clearColor;
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    c.textToSecondaryTextVerticalPadding = 3;
    cell.contentConfiguration = c;
    cell.accessories = @[[[UICellAccessoryDisclosureIndicator alloc] init]];
    if (![cell isKindOfClass:[BureauListCell class]]) {
        return;
    }
    BureauListCell *row = (BureauListCell *)cell;
    BOOL sameRow = [row.bureauRowID isEqualToString:@"remote"];
    row.bureauRowID = @"remote";
    UIImageView *globe = row.bureauGlyph;
    globe.image = [UIImage systemImageNamed:@"network"];
    globe.tintColor = tint;
    row.bureauOverlay = globe;
    // Starting: the globe pulses. Becoming active: one bounce.
    if ([shown isEqualToString:@"demarrage"]) {
        if ([globe.layer animationForKey:@"attente"] == nil) {
            CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
            pulse.fromValue = @1.0;
            pulse.toValue = @0.35;
            pulse.duration = 0.8;
            pulse.autoreverses = YES;
            pulse.repeatCount = HUGE_VALF;
            pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            pulse.removedOnCompletion = NO;
            [globe.layer addAnimation:pulse forKey:@"attente"];
        }
    } else {
        [globe.layer removeAnimationForKey:@"attente"];
        if ([shown isEqualToString:@"actif"] && sameRow && row.bureauGlyphState != nil && _bureauHeldRows == nil
            && ![row.bureauGlyphState isEqualToString:@"actif"] && !UIAccessibilityIsReduceMotionEnabled()) {
            CAKeyframeAnimation *bounce = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
            bounce.values = @[@1.0, @1.28, @0.92, @1.0];
            bounce.keyTimes = @[@0, @0.35, @0.7, @1];
            bounce.duration = 0.55;
            [globe.layer addAnimation:bounce forKey:@"rebond"];
        }
    }
    row.bureauGlyphState = shown;
}

- (void)bureauConfigureAddRow:(UICollectionViewListCell *)cell {
    if ([cell isKindOfClass:[BureauListCell class]]) {
        ((BureauListCell *)cell).bureauOverlay = nil;
        ((BureauListCell *)cell).bureauRowID = @"add";
    }
    UIListContentConfiguration *c = [UIListContentConfiguration cellConfiguration];
    c.text = @"Ajouter un PC";
    c.image = [UIImage systemImageNamed:@"plus.circle.fill"];
    c.imageProperties.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular];
    c.imageProperties.reservedLayoutSize = CGSizeMake(40, 30);
    c.textProperties.color = self.view.tintColor;
    cell.contentConfiguration = c;
    cell.accessories = @[];
}

// One tap: straight into the PC (its open session, else "Desktop"), no app grid in between
- (void)bureauOpenHost:(TemporaryHost *)host view:(UIView *)view {
    UIView *anchor = view ?: self.view;
    if (host.state == StateOffline) {
        [self bureauOfflineAlert:host];
        return;
    }
    if (host.state != StateOnline || host.pairState != PairStatePaired) {
        // Still searching (waits for the answer) or pairing; once paired, connects by itself
        _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:180];
        [self hostClicked:host view:anchor];
        return;
    }
    BureauHaptic(BureauHapticTap);
    [[self bureauCellForHost:host].bureauHearth flare];
    // A session opened with other picture settings: the PC keeps its old virtual screen on a
    // resume, so the session is closed and a new one starts with the current settings
    TemporarySettings *now = [[[DataManager alloc] init] getSettings];
    NSString *wanted = [NSString stringWithFormat:@"%@x%@@%@", now.width, now.height, now.framerate];
    NSString *opened = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauSessionSize"];
    if ([self bureauSessionOpen:host] && opened != nil && ![opened isEqualToString:wanted] && ![MainFrameViewController bureauSessionInDataMode]) {
        BureauDiagEvent(@"restart_for_settings", @{@"was": opened, @"now": wanted});
        _selectedHost = host;
        if (host.uuid != nil) {
            [[NSUserDefaults standardUserDefaults] setObject:host.uuid forKey:@"MoonlightBureauLastHost"];
        }
        [MainFrameViewController bureauRestartSessionForNewResolution];
        return;
    }
    TemporaryApp *app = [self findRunningApp:host];
    if (app == nil) {
        for (TemporaryApp *candidate in host.appList) {
            if ([candidate.name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame) {
                app = candidate;
            }
        }
    }
    if (app == nil && host.appList.count == 1) {
        app = host.appList.anyObject;
    }
    BureauDiagEvent(@"open", @{@"pc": host.name ?: @"", @"app": app.name ?: @"", @"known": @(host.appList.count)});
    if (app != nil) {
        [_appManager stopRetrieving];
        _selectedHost = host;
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
        return;
    }
    // App list not known yet: fetch it, then connect by itself
    _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:60];
    [self hostClicked:host view:anchor];
}

- (void)bureauOfflineAlert:(TemporaryHost *)host {
    BureauHaptic(BureauHapticWarning);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ est hors ligne", host.name]
        message:nil
        preferredStyle:UIAlertControllerStyleAlert];
    if (host.mac != nil && ![host.mac isEqualToString:@"00:00:00:00:00:00"]) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Réveiller le PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                [WakeOnLanManager wakeHost:host];
            });
            BureauHaptic(BureauHapticTap);
            [BureauMainFrame bureauStartWaking:host];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Diagnostic complet" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [MainFrameViewController bureauRunDiagnosticForHost:host extra:nil];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (UIMenu *)bureauMenuForHost:(TemporaryHost *)host {
    if (host == nil) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    BOOL online = host.state == StateOnline;
    BOOL paired = host.pairState == PairStatePaired;
    BOOL session = [self bureauSessionOpen:host];
    NSMutableArray *main = [NSMutableArray array];
    if (online && paired) {
        [main addObject:[UIAction actionWithTitle:(session ? @"Reprendre la session" : @"Se connecter")
                                            image:[UIImage systemImageNamed:@"play.fill"] identifier:nil
                                          handler:^(UIAction *a) { [weakSelf bureauOpenHost:host view:nil]; }]];
        NSMutableArray *apps = [NSMutableArray array];
        for (TemporaryApp *app in [[host.appList allObjects] sortedArrayUsingSelector:@selector(compareName:)]) {
            if (app.hidden) {
                continue;
            }
            [apps addObject:[UIAction actionWithTitle:app.name image:nil identifier:nil handler:^(UIAction *a) {
                [weakSelf appClicked:app view:nil];
            }]];
        }
        if (apps.count > 1) {
            [main addObject:[UIMenu menuWithTitle:@"Ouvrir une appli" image:[UIImage systemImageNamed:@"square.grid.2x2"] identifier:nil options:0 children:apps]];
        }
        if (session) {
            UIAction *close = [UIAction actionWithTitle:@"Déconnecter le PC" image:[UIImage systemImageNamed:@"xmark.circle"] identifier:nil
                                                handler:^(UIAction *a) { [weakSelf bureauConfirmCloseSession:host]; }];
            close.attributes = UIMenuElementAttributesDestructive;
            [main addObject:close];
        }
    } else if (online) {
        [main addObject:[UIAction actionWithTitle:@"Appairer" image:[UIImage systemImageNamed:@"lock.open"] identifier:nil
                                          handler:^(UIAction *a) { [weakSelf hostClicked:host view:weakSelf.view]; }]];
    } else if (host.state == StateOffline && host.mac != nil && ![host.mac isEqualToString:@"00:00:00:00:00:00"]) {
        [main addObject:[UIAction actionWithTitle:@"Réveiller le PC" image:[UIImage systemImageNamed:@"power"] identifier:nil
                                          handler:^(UIAction *a) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                [WakeOnLanManager wakeHost:host];
            });
            BureauHaptic(BureauHapticTap);
            [BureauMainFrame bureauStartWaking:host];
        }]];
    }
    UIMenu *help = [UIMenu menuWithTitle:@"Dépannage" image:[UIImage systemImageNamed:@"stethoscope"] identifier:nil options:0 children:@[
        [UIAction actionWithTitle:@"Diagnostic complet" image:[UIImage systemImageNamed:@"waveform.path.ecg"] identifier:nil
                          handler:^(UIAction *a) { [MainFrameViewController bureauRunDiagnosticForHost:host extra:nil]; }],
        [UIAction actionWithTitle:(BureauDiagEnabled() ? @"Couper le mode diagnostic" : @"Activer le mode diagnostic")
                            image:[UIImage systemImageNamed:@"list.bullet.clipboard"] identifier:nil
                          handler:^(UIAction *a) { [MainFrameViewController bureauToggleDiagnosticMode]; }],
        [UIAction actionWithTitle:@"Tester le réseau" image:[UIImage systemImageNamed:@"antenna.radiowaves.left.and.right"] identifier:nil
                          handler:^(UIAction *a) { [weakSelf bureauNetworkTest]; }],
    ]];
    UIAction *remove = [UIAction actionWithTitle:@"Retirer ce PC" image:[UIImage systemImageNamed:@"trash"] identifier:nil
                                         handler:^(UIAction *a) { [weakSelf bureauConfirmRemoveHost:host]; }];
    remove.attributes = UIMenuElementAttributesDestructive;
    return [UIMenu menuWithTitle:host.name ?: @"" children:@[
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:main],
        help,
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[remove]],
    ]];
}

- (UISwipeActionsConfiguration *)bureauSwipeActionsAt:(NSIndexPath *)indexPath {
    if (indexPath.section != 0 || indexPath.item >= (NSInteger)_bureauHostRows.count) {
        return nil;
    }
    TemporaryHost *host = _bureauHostRows[indexPath.item];
    __weak typeof(self) weakSelf = self;
    NSMutableArray *actions = [NSMutableArray array];
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"Retirer"
                                                                       handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [weakSelf bureauConfirmRemoveHost:host];
        done(YES);
    }];
    remove.backgroundColor = UIColor.systemRedColor;
    remove.image = [UIImage systemImageNamed:@"trash"];
    [actions addObject:remove];
    if ([self bureauSessionOpen:host] && host.state == StateOnline) {
        UIContextualAction *close = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"Déconnecter"
                                                                          handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
            [weakSelf bureauConfirmCloseSession:host];
            done(YES);
        }];
        close.backgroundColor = UIColor.systemOrangeColor;
        close.image = [UIImage systemImageNamed:@"xmark.circle"];
        [actions addObject:close];
    }
    UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:actions];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

- (void)bureauConfirmCloseSession:(TemporaryHost *)host {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Déconnecter le PC ?"
                                                                   message:@"La session ouverte sur le PC se ferme."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Déconnecter" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        if (host.uuid != nil) {
            [[NSUserDefaults standardUserDefaults] setObject:host.uuid forKey:@"MoonlightBureauLastHost"];
        }
        [MainFrameViewController bureauCloseSessionOnPC];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)bureauConfirmRemoveHost:(TemporaryHost *)host {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Retirer %@ ?", host.name]
                                                                   message:@"Il faudra l'appairer de nouveau pour s'y connecter."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Retirer" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [[self bureauCellForHost:host].bureauHearth putOut];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_discMan removeHostFromDiscovery:host];
            [[[DataManager alloc] init] removeHost:host];
            @synchronized (hostList) {
                [hostList removeObject:host];
            }
            [self bureauReloadList];
            [self updateHostShortcuts];
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

// Moonlight's own test: are the streaming ports blocked by this network?
- (void)bureauNetworkTest {
    UIView *busy = [MainFrameViewController bureauShowBusy:@"Test du réseau…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        unsigned int result = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
        dispatch_async(dispatch_get_main_queue(), ^{
            [MainFrameViewController bureauHideBusy:busy];
            NSString *message;
            if (result == 0) {
                message = @"Ce réseau ne bloque pas la connexion au PC.";
            } else if (result == ML_TEST_RESULT_INCONCLUSIVE) {
                message = @"Test impossible : les serveurs de test ne répondent pas. Vérifie la connexion Internet.";
            } else {
                char blocked[512];
                LiStringifyPortFlags(result, "\n", blocked, sizeof(blocked));
                message = [NSString stringWithFormat:@"Ce réseau bloque certains ports. La connexion directe peut échouer ici ; l'accès à distance (Tailscale) contourne ce blocage.\n\nPorts bloqués :\n%s", blocked];
            }
            BureauHaptic(result == 0 ? BureauHapticSuccess : BureauHapticWarning);
            if (result == 0) {
                [MainFrameViewController bureauShowDone:@"Réseau compatible"];
                return;
            }
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Test du réseau" message:message preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        });
    });
}

#pragma mark Moonlight Bureau: image mode and interface checks

// A new session on the same PC (after its session was closed): used when the resolution changes,
// which a resumed session would not apply to the PC's virtual screen
- (void)bureauRelaunchDesktop {
    if (_selectedHost == nil) {
        return;
    }
    _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:60];
    [self hostClicked:_selectedHost view:nil];
}

// Session menu "Image": close the PC session, then start a new one with the other resolution
+ (void)bureauRestartSessionForNewResolution {
    UIView *busy = [BureauHearthCover current] != nil ? nil : [self bureauShowBusy:@"Changement d'image…"];
    [self bureauSendQuitToLastPC:^(BOOL answered, BOOL closed) {
        [MainFrameViewController bureauHideBusy:busy];
        BureauDiagEvent(@"relaunch", @{@"ok": @(answered)});
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRelaunch" object:nil];
    }];
}

// Automatic check of the list rows: inside the visible width, not under the side safe areas
- (void)bureauCheckTiles {
    if (!BureauDiagEnabled()) {
        return;
    }
    UICollectionView *cv = self.collectionView;
    UIEdgeInsets safe = cv.safeAreaInsets;
    NSMutableArray *frames = [NSMutableArray array];
    for (UICollectionViewCell *cell in cv.visibleCells) {
        CGRect f = cell.frame;
        [frames addObject:@[@(round(f.origin.x)), @(round(f.origin.y)), @(round(f.size.width)), @(round(f.size.height))]];
        if (f.origin.x < safe.left - 1 || CGRectGetMaxX(f) > cv.bounds.size.width - safe.right + 1 || f.size.height < 30) {
            BureauDiagAnomaly(@"ui_list", [NSString stringWithFormat:@"Ligne mal placée : %@ (largeur visible %.0f pt, marges %.0f/%.0f).",
                                           NSStringFromCGRect(f), cv.bounds.size.width, safe.left, safe.right]);
        }
    }
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (!self.navigationController.navigationBarHidden && bar.window != nil && cv.contentOffset.y <= -cv.adjustedContentInset.top + 1) {
        CGFloat barBottom = CGRectGetMaxY([bar convertRect:bar.bounds toView:self.view.window]);
        for (UICollectionViewCell *cell in cv.visibleCells) {
            CGRect f = [cell convertRect:cell.bounds toView:self.view.window];
            if (f.origin.y < barBottom - 1) {
                BureauDiagAnomaly(@"ui_overlap", [NSString stringWithFormat:@"Ligne sous la barre du haut : ligne à y=%.0f, barre jusqu'à y=%.0f.", f.origin.y, barBottom]);
                break;
            }
        }
    }
    BureauDiagEvent(@"list", @{@"n": @(cv.visibleCells.count), @"pcs": @(_bureauHostRows.count), @"w": @(round(cv.bounds.size.width)), @"f": frames});
}

// What the main screen shows, for the diagnostic report
- (NSDictionary *)bureauUISnapshot {
    UICollectionView *cv = self.collectionView;
    NSMutableArray *cells = [NSMutableArray array];
    for (UICollectionViewCell *cell in cv.visibleCells) {
        CGRect f = cell.frame;
        [cells addObject:@[@(round(f.origin.x)), @(round(f.origin.y)), @(round(f.size.width)), @(round(f.size.height))]];
    }
    NSMutableArray *cards = [NSMutableArray array];
    for (UIView *card in hostScrollView.subviews) {
        if ([card isKindOfClass:[UIComputerView class]]) {
            CGRect f = card.frame;
            [cards addObject:@[@(round(f.origin.x)), @(round(f.origin.y)), @(round(f.size.width)), @(round(f.size.height))]];
        }
    }
    UIEdgeInsets in = cv.safeAreaInsets;
    CGRect hs = hostScrollView.frame;
    UIViewController *top = [MainFrameViewController bureauTopViewController];
    return @{@"mode": @"liste",
             @"cv": @[@(round(cv.bounds.origin.x)), @(round(cv.bounds.origin.y)), @(round(cv.bounds.size.width)), @(round(cv.bounds.size.height))],
             @"ins": @[@(in.top), @(in.left), @(in.bottom), @(in.right)],
             @"tiles": cells, @"apps": @(_sortedAppList.count),
             @"hs": @[@(round(hs.origin.x)), @(round(hs.origin.y)), @(round(hs.size.width)), @(round(hs.size.height))],
             @"hs_on": @(hostScrollView.superview != nil), @"cards": cards,
             @"top": NSStringFromClass([top class]) ?: @"", @"loading": @([_loadingFrame isShown]),
             @"full": @([DataManager bureauImageIsFullScreen])};
}

#pragma mark Moonlight Bureau: diagnostic report

// Public addresses are partly hidden (a.b.x.x); local, Tailscale and relay addresses are kept
static NSString *BureauMaskAddress(NSString *address) {
    NSString *ip = [Utils addressPortStringToAddress:address] ?: address;
    if ([ip hasPrefix:@"127."] || [ip hasPrefix:@"100."] || [ip hasPrefix:@"192.168."] || [ip hasPrefix:@"10."] ||
        [ip hasPrefix:@"172."] || [ip containsString:@":"]) {
        return address;
    }
    NSArray *parts = [ip componentsSeparatedByString:@"."];
    if (parts.count != 4) {
        return @"masqué";
    }
    return [NSString stringWithFormat:@"%@.%@.x.x:%u", parts[0], parts[1], [Utils addressPortStringToPort:address]];
}

static void BureauAddIssue(NSMutableArray *issues, NSString *code, NSString *severity, NSString *detail) {
    [issues addObject:@{@"c": code, @"s": severity, @"d": detail}];
}

// Long press on a PC > "Diagnostic complet", or the session menu (extra = live stream figures).
// Runs active tests, adds automatic checks and the diagnostic journal, sends the compact JSON to
// the PC (logs\diagnostic-tel\ through the clipboard helper) and offers to share it.
+ (void)bureauRunDiagnosticForHost:(TemporaryHost *)chosen extra:(NSDictionary *)extra {
    [self bureauRunDiagnosticForHost:chosen extra:extra silent:NO reason:@"manuel"];
}

// Diagnostic mode on: an anomaly sends a report by itself, 8 s later (the events that follow
// are included), at most one every 2 minutes, without any window
+ (void)bureauWatchAnomalies {
    static BOOL pending = NO;
    static NSDate *last = nil;
    [[NSNotificationCenter defaultCenter] addObserverForName:@"MoonlightBureauDiagAnomaly" object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        if (!BureauDiagEnabled() || pending || (last != nil && [last timeIntervalSinceNow] > -120)) {
            return;
        }
        pending = YES;
        NSString *code = note.userInfo[@"c"] ?: @"?";
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            pending = NO;
            last = [NSDate date];
            [self bureauRunDiagnosticForHost:nil extra:[StreamFrameViewController bureauCurrentLiveFigures]
                                      silent:YES reason:[@"auto:" stringByAppendingString:code]];
        });
    }];
}

+ (void)bureauRunDiagnosticForHost:(TemporaryHost *)chosen extra:(NSDictionary *)extra silent:(BOOL)silent reason:(NSString *)reason {
    TemporaryHost *host = chosen;
    if (host == nil) {
        NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"];
        for (TemporaryHost *h in [[[DataManager alloc] init] getHosts]) {
            if ((uuid != nil && [h.uuid isEqualToString:uuid]) || (uuid == nil && h.pairState == PairStatePaired)) {
                host = h;
                break;
            }
        }
    }
    UIView *busy = silent ? nil : [self bureauShowBusy:@"Diagnostic en cours…"];

    // Main-thread facts first (UIKit)
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    NSMutableArray *issues = [NSMutableArray array];
    report[@"v"] = @1;
    report[@"why"] = reason ?: @"";
    NSISO8601DateFormatter *isoMs = [[NSISO8601DateFormatter alloc] init];
    isoMs.formatOptions |= NSISO8601DateFormatWithFractionalSeconds;
    isoMs.timeZone = [NSTimeZone localTimeZone];
    report[@"t0"] = [isoMs stringFromDate:BureauDiagLaunchDate() ?: [NSDate date]];
    NSDictionary *previous = BureauDiagPrevious();
    if (previous != nil) {
        report[@"prev"] = previous;
    }
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    iso.timeZone = [NSTimeZone localTimeZone];
    report[@"t"] = [iso stringFromDate:[NSDate date]];
    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    report[@"app"] = @{@"v": info[@"CFBundleShortVersionString"] ?: @"", @"b": info[@"CFBundleVersion"] ?: @""};

    struct utsname systemInfo;
    uname(&systemInfo);
    UIScreen *screen = [UIScreen mainScreen];
    UIWindow *window = [UIApplication sharedApplication].delegate.window;
    UIEdgeInsets safe = window.safeAreaInsets;
    [UIDevice currentDevice].batteryMonitoringEnabled = YES;
    CGSize full = [DataManager bureauFullScreenSize];
    report[@"dev"] = @{
        @"m": [NSString stringWithUTF8String:systemInfo.machine] ?: @"",
        @"ios": [UIDevice currentDevice].systemVersion ?: @"",
        @"px": @[@((int)full.width), @((int)full.height)],
        @"sc": @(screen.scale),
        @"hz": @(screen.maximumFramesPerSecond),
        @"safe": @[@(safe.top), @(safe.left), @(safe.bottom), @(safe.right)],
        @"win": @[@(window.bounds.size.width), @(window.bounds.size.height)],
        @"lowpow": @([NSProcessInfo processInfo].lowPowerModeEnabled),
        @"heat": @([NSProcessInfo processInfo].thermalState),
        @"batt": @((int)([UIDevice currentDevice].batteryLevel * 100)),
        @"mem_mb": @((long long)(os_proc_available_memory() / (1024 * 1024))),
    };
    report[@"net"] = @{@"mob": @([self bureauOnMobileData]), @"exp": @(BureauPathExpensive), @"con": @(BureauPathConstrained),
                       @"wifi": @(BureauPathWifi), @"cell": @(BureauPathCell)};

    TemporarySettings *settings = [[[DataManager alloc] init] getSettings];
    int fps = [settings.framerate intValue];
    report[@"set"] = @{@"w": settings.width ?: @0, @"h": settings.height ?: @0, @"fps": settings.framerate ?: @0,
                       @"kbps": settings.bitrate ?: @0, @"codec": @(settings.preferredCodec), @"pacing": @(settings.useFramePacing),
                       @"abs_touch": @(settings.absoluteTouchMode), @"data_choice": @([self bureauDataModeChoice]),
                       @"data_wanted": @([self bureauDataModeWanted])};
    CGSize safeSize = [DataManager bureauSafeAreaSize];
    BOOL fullMode = [settings.width intValue] == (int)full.width && [settings.height intValue] == (int)full.height;
    BOOL safeMode = [settings.width intValue] == (int)safeSize.width && [settings.height intValue] == (int)safeSize.height;
    if (!fullMode && !safeMode) {
        BureauAddIssue(issues, @"res", @"i", [NSString stringWithFormat:@"Définition réglée à la main %@×%@ (écran entier %d×%d, bords visibles %d×%d) : bandes ou flou possibles.",
                                              settings.width, settings.height, (int)full.width, (int)full.height, (int)safeSize.width, (int)safeSize.height]);
    }
    if (fps > screen.maximumFramesPerSecond) {
        BureauAddIssue(issues, @"fps", @"i", [NSString stringWithFormat:@"%d i/s demandées, l'écran n'en affiche que %ld.", fps, (long)screen.maximumFramesPerSecond]);
    }
    if ([previous[@"crashed"] boolValue]) {
        BureauAddIssue(issues, @"crash_prev", @"e", @"Fermeture brutale à la dernière utilisation : voir prev (journal de cette utilisation).");
    }
    if ([NSProcessInfo processInfo].lowPowerModeEnabled) {
        BureauAddIssue(issues, @"lowpow", @"w", @"Mode économie d'énergie actif : iOS limite l'écran à 60 i/s et peut ralentir le décodage.");
    }
    if ([NSProcessInfo processInfo].thermalState >= NSProcessInfoThermalStateSerious) {
        BureauAddIssue(issues, @"heat", @"w", @"Téléphone très chaud : performances réduites par iOS.");
    }
    if ([self bureauOnMobileData] && [self bureauDataModeChoice] < 0) {
        BureauAddIssue(issues, @"data_off", @"i", @"Données mobiles avec le mode données coupé : consommation élevée possible.");
    }

    // Tailscale (without the login link or the account address)
    char *raw = MBTailscaleStatus();
    NSMutableDictionary *ts = [NSMutableDictionary dictionary];
    if (raw != NULL) {
        NSDictionary *parsed = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:raw length:strlen(raw)] options:0 error:nil];
        free(raw);
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            [ts addEntriesFromDictionary:parsed];
        }
    }
    [ts removeObjectForKey:@"authURL"];
    [ts removeObjectForKey:@"account"];
    report[@"ts"] = ts;
    NSString *tsState = [ts[@"state"] isKindOfClass:[NSString class]] ? ts[@"state"] : @"";
    if ([tsState isEqualToString:@"NeedsLogin"]) {
        BureauAddIssue(issues, @"ts_login", @"e", @"Accès à distance : connexion au compte Tailscale demandée.");
    } else if ([tsState isEqualToString:@"Running"] && ![ts[@"forwarding"] boolValue]) {
        BureauAddIssue(issues, @"ts_no_pc", @"e", @"Tailscale connecté, mais aucun PC joignable (PC éteint, Tailscale ou Sunshine arrêté sur le PC).");
    }
    if ([ts[@"forwarding"] boolValue] && ts[@"direct"] != nil && ![ts[@"direct"] boolValue] && [ts[@"tx"] longLongValue] > 0) {
        BureauAddIssue(issues, @"ts_relay", @"w", [NSString stringWithFormat:@"Liaison Tailscale par relais (%@), pas en direct : débit limité.", ts[@"relay"] ?: @"?"]);
    }
    if ([ts[@"error"] isKindOfClass:[NSString class]] && [ts[@"error"] length] > 0) {
        BureauAddIssue(issues, @"ts_err", @"w", [NSString stringWithFormat:@"Tailscale : %@", ts[@"error"]]);
    }

    NSMutableArray *addresses = [NSMutableArray array];
    for (NSString *a in @[host.address ?: @"", host.localAddress ?: @"", host.externalAddress ?: @"", host.ipv6Address ?: @""]) {
        if (a.length > 0 && ![addresses containsObject:a]) {
            if ([a hasPrefix:@"127.0.0.1:"]) {
                [addresses insertObject:a atIndex:0];
            } else {
                [addresses addObject:a];
            }
        }
    }
    NSMutableArray *masked = [NSMutableArray array];
    for (NSString *a in addresses) {
        [masked addObject:BureauMaskAddress(a)];
    }
    report[@"host"] = @{@"name": host.name ?: @"", @"paired": @(host.pairState == PairStatePaired), @"state": @(host.state),
                        @"addr": masked, @"apps": @(host.appList.count)};
    if (host == nil) {
        BureauAddIssue(issues, @"no_host", @"e", @"Aucun PC enregistré dans l'appli.");
    } else if (host.pairState != PairStatePaired) {
        BureauAddIssue(issues, @"unpaired", @"e", @"Ce PC n'est pas appairé avec ce téléphone.");
    }
    BOOL hasRelay = [addresses.firstObject hasPrefix:@"127.0.0.1:"];
    if (!hasRelay && [ts[@"forwarding"] boolValue]) {
        BureauAddIssue(issues, @"no_relay", @"w", @"Le PC n'a pas l'adresse du relais Tailscale : il ne sera pas joignable hors de chez toi.");
    }
    report[@"live"] = extra ?: [NSNull null];
    report[@"ui"] = [BureauMainFrame bureauUISnapshot] ?: [NSNull null];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Each address: 3 serverinfo requests (latency and answer)
        NSMutableArray *si = [NSMutableArray array];
        BOOL anyOk = NO;
        double best = 1e9;
        for (NSString *address in addresses) {
            NSMutableArray *times = [NSMutableArray array];
            BOOL ok = NO;
            NSInteger status = 0;
            NSString *game = @"";
            for (int i = 0; i < 3; i++) {
                NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
                HttpManager *hMan = [[HttpManager alloc] initWithAddress:address httpsPort:0 serverCert:host.serverCert];
                ServerInfoResponse *resp = [[ServerInfoResponse alloc] init];
                [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resp withUrlRequest:[hMan newServerInfoRequest:true]
                                                                    fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                double ms = round(([NSProcessInfo processInfo].systemUptime - start) * 1000);
                [times addObject:@(ms)];
                status = resp.statusCode;
                if ([resp isStatusOk]) {
                    ok = YES;
                    best = MIN(best, ms);
                    game = [resp getStringTag:@"currentgame"] ?: @"";
                } else {
                    break; // an unreachable address costs its timeout once, not three times
                }
            }
            anyOk = anyOk || ok;
            [si addObject:@{@"a": BureauMaskAddress(address), @"ok": @(ok), @"st": @(status), @"ms": times, @"game": game}];
        }
        NSMutableDictionary *tests = [NSMutableDictionary dictionaryWithObject:si forKey:@"si"];
        if (host != nil && !anyOk) {
            BureauAddIssue(issues, @"si_fail", @"e", @"Le PC ne répond sur aucune adresse (Sunshine arrêté, PC éteint ou réseau bloqué).");
        } else if (anyOk && best > 1500) {
            BureauAddIssue(issues, @"si_slow", @"w", [NSString stringWithFormat:@"Le PC répond lentement (%.0f ms au mieux).", best]);
        }

        // PC helper (copy-paste, reports)
        NSString *helperAddress = addresses.count > 0 ? [Utils addressPortStringToAddress:addresses.firstObject] : nil;
        unsigned short helperPort = addresses.count > 0 ? (unsigned short)([Utils addressPortStringToPort:addresses.firstObject] - 2) : 0;
        NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
        NSString *seq = BureauHelperRequest(helperAddress, helperPort, [@"MBSEQ1\n" dataUsingEncoding:NSUTF8StringEncoding], 3);
        tests[@"helper"] = @{@"ok": @(seq != nil), @"ms": @(round(([NSProcessInfo processInfo].systemUptime - start) * 1000))};
        if (seq == nil) {
            BureauAddIssue(issues, @"helper", @"w", @"Service copier-coller du PC injoignable : collage d'un coup, copie vers l'iPhone et envoi de ce rapport impossibles.");
        }
        report[@"tests"] = tests;

        // Journal (when the diagnostic mode is on) and its anomalies
        NSDictionary *snapshot = BureauDiagSnapshot();
        report[@"diag"] = @{@"on": @(BureauDiagEnabled()), @"an": snapshot[@"an"], @"st": snapshot[@"st"], @"ev": snapshot[@"ev"]};
        NSDictionary *anomalies = snapshot[@"an"];
        for (NSString *code in anomalies) {
            BureauAddIssue(issues, [@"an_" stringByAppendingString:code], @"w",
                           [NSString stringWithFormat:@"%@ (%@ fois)", anomalies[code][@"d"], anomalies[code][@"n"]]);
        }
        if (!BureauDiagEnabled()) {
            BureauAddIssue(issues, @"diag_off", @"i", @"Mode diagnostic coupé : pas de journal des événements passés.");
        }
        [issues sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSArray *order = @[@"e", @"w", @"i"];
            return [@([order indexOfObject:a[@"s"]]) compare:@([order indexOfObject:b[@"s"]])];
        }];
        report[@"issues"] = issues;

        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil] ?: [NSData data];
        NSMutableData *payload = [[[NSString stringWithFormat:@"MBDIAG1 %lu\n", (unsigned long)json.length] dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
        [payload appendData:json];
        NSString *reply = seq != nil ? BureauHelperRequest(helperAddress, helperPort, payload, 10) : nil;
        BOOL sent = [reply isEqualToString:@"OK"];

        dispatch_async(dispatch_get_main_queue(), ^{
            [MainFrameViewController bureauHideBusy:busy];
            BureauDiagEvent(@"report", @{@"why": reason ?: @"", @"sent": @(sent), @"issues": @(issues.count)});
            if (silent) {
                return;
            }
            NSUInteger errors = 0, warnings = 0;
            NSMutableString *lines = [NSMutableString string];
            for (NSDictionary *issue in issues) {
                if ([issue[@"s"] isEqualToString:@"e"]) {
                    errors++;
                } else if ([issue[@"s"] isEqualToString:@"w"]) {
                    warnings++;
                }
                if (lines.length < 600 && ![issue[@"s"] isEqualToString:@"i"]) {
                    [lines appendFormat:@"\n• %@", issue[@"d"]];
                }
            }
            NSString *summary = (errors + warnings == 0) ? @"Aucun problème détecté." :
                [NSString stringWithFormat:@"%lu erreur(s), %lu alerte(s) :%@", (unsigned long)errors, (unsigned long)warnings, lines];
            NSString *where = sent ? @"\n\nRapport envoyé au PC." : @"\n\nRapport non envoyé au PC : partage-le si besoin.";
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Diagnostic"
                                                                           message:[summary stringByAppendingString:where]
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"Partager le rapport" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                NSDateFormatter *stamp = [[NSDateFormatter alloc] init];
                stamp.dateFormat = @"yyyyMMdd-HHmmss";
                NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
                               [NSString stringWithFormat:@"diagnostic-accio-pc-%@.json", [stamp stringFromDate:[NSDate date]]]];
                [json writeToURL:file atomically:YES];
                UIViewController *top = [self bureauTopViewController];
                UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
                share.popoverPresentationController.sourceView = top.view;
                share.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMidY(top.view.bounds), 1, 1);
                [top presentViewController:share animated:YES completion:nil];
            }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [[self bureauTopViewController] presentViewController:alert animated:YES completion:nil];
        });
    });
}

// Long press on a PC: switch the journal on or off, with what it records
+ (void)bureauToggleDiagnosticMode {
    BOOL on = !BureauDiagEnabled();
    BureauDiagSetEnabled(on);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:(on ? @"Mode diagnostic activé" : @"Mode diagnostic coupé")
        message:nil
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [[self bureauTopViewController] presentViewController:alert animated:YES completion:nil];
}

#pragma mark Moonlight Bureau: direct launch and resume

// App closed from the app switcher with the option on: close the session on the PC
// (synchronous: iOS ends the app right after applicationWillTerminate returns)
- (void)bureauQuitOnTerminate {
    TemporaryHost *host = _selectedHost;
    if (host == nil) {
        NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"];
        @synchronized (hostList) {
            for (TemporaryHost *h in hostList) {
                if ([h.uuid isEqualToString:uuid]) {
                    host = h;
                }
            }
        }
    }
    if (host == nil || host.pairState != PairStatePaired) {
        return;
    }
    Log(LOG_I, @"Moonlight Bureau: app closed, quitting the session on %@", host.name);
    HttpManager *hMan = [[HttpManager alloc] initWithHost:host];
    NSURLRequest *quit = [hMan newQuitAppRequest];
    if (quit != nil) {
        HttpResponse *response = [[HttpResponse alloc] init];
        [hMan executeRequestSynchronously:[HttpRequest requestForResponse:response withUrlRequest:quit]];
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"MoonlightBureauResumeAt"];
}

static NSString *const BUREAU_RESUME_KEY = @"MoonlightBureauResumeAt";

// Set by the stream screen when iOS sends the app to the background mid-session
+ (void)bureauRequestResume {
    [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:BUREAU_RESUME_KEY];
}

// The stream survived the background: nothing to resume
+ (void)bureauCancelResume {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:BUREAU_RESUME_KEY];
}

// Consumes the resume request when the app is in front again. The PC keeps its session
// open, so coming back within 30 minutes reconnects to it without going through the menu.
- (BOOL)bureauTakeResumeRequest {
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
        return NO;
    }
    NSDate *at = [[NSUserDefaults standardUserDefaults] objectForKey:BUREAU_RESUME_KEY];
    if (at == nil) {
        return NO;
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:BUREAU_RESUME_KEY];
    if (-[at timeIntervalSinceNow] > 30 * 60 || _selectedHost == nil || _selectedHost.pairState != PairStatePaired) {
        return NO;
    }
    _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:60];
    return YES;
}

- (void)bureauAutoLaunchIfPending:(TemporaryHost *)host {
    if (_bureauAutoLaunchUntil == nil || [_bureauAutoLaunchUntil timeIntervalSinceNow] < 0 || host != _selectedHost) {
        _bureauAutoLaunchUntil = nil;
        return;
    }
    _bureauAutoLaunchUntil = nil;
    if (self.navigationController.topViewController != self || self.presentedViewController != nil) {
        return;
    }
    TemporaryApp *app = [self findRunningApp:host];
    if (app == nil) {
        for (TemporaryApp *candidate in host.appList) {
            if ([candidate.name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame) {
                app = candidate;
                break;
            }
        }
    }
    if (app == nil) {
        app = _sortedAppList.firstObject;
    }
    if (app == nil) {
        BureauHearthCover *cover = [BureauHearthCover current];
        if (cover.relight) {
            [cover hideAfter:0];
        }
        return;
    }
    Log(LOG_I, @"Moonlight Bureau: direct launch of %@", app.name);
    [self prepareToStreamApp:app];
    [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
}

-(void)handleReturnToForeground
{
    _background = NO;
    [self bureauTakeResumeRequest];
    
    [self beginForegroundRefresh];
    
    // Check for a pending shortcut action when returning to foreground
    [self handlePendingShortcutAction];
}

-(void)handleEnterBackground
{
    _background = YES;
    
    [_discMan stopDiscovery];
}

#if !TARGET_OS_TV
// Moonlight Bureau: the main screen follows the phone (portrait or landscape)
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

// Background and PC row follow the size (rotation, first layout)
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
}

// After a rotation, lay everything out again for the final size
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    BureauDiagEvent(@"list_turn", @{@"to": @[@((int)size.width), @((int)size.height)]});
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self.collectionView.collectionViewLayout invalidateLayout];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self.collectionView layoutIfNeeded];
        [self bureauCheckTiles];
    }];
}
#endif

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if !TARGET_OS_TV
    if (@available(iOS 16.0, *)) {
        [self.navigationController setNeedsUpdateOfSupportedInterfaceOrientations];
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
    }
    // Back from a session: normal system gestures and home indicator again
    {
        [self.navigationController setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
        [self.navigationController setNeedsUpdateOfHomeIndicatorAutoHidden];
        [self.navigationController.parentViewController setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
        [self.navigationController.parentViewController setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif

#if !TARGET_OS_TV
    // Moonlight Bureau: default phone profile on first launch
    [[[DataManager alloc] init] applyBureauProfileIfNeeded];
#endif
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
    
    // Already shown in viewWillAppear, with the transition (shown here after the list
    // appeared, the bar slid in and pushed the list down: the "jump" back from a session)
    [self.navigationController setNavigationBarHidden:NO animated:NO];
    
#if !TARGET_OS_TV
    self.view.window.tintColor = BureauAccent();
    self.navigationController.delegate = self;
    // Moonlight Bureau: plain system bar, same look whether the list is scrolled or not (no title
    // folding away), and without the storyboard's night-blue bar tint (the "blue band")
    UINavigationBar* navBar = self.navigationController.navigationBar;
    navBar.prefersLargeTitles = NO;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    UINavigationBarAppearance* standard = [[UINavigationBarAppearance alloc] init];
    [standard configureWithDefaultBackground];
    navBar.standardAppearance = standard;
    navBar.compactAppearance = standard;
    navBar.scrollEdgeAppearance = standard;
    navBar.compactScrollEdgeAppearance = standard;
    navBar.barTintColor = nil;
    navBar.backgroundColor = nil;
    [navBar setBackgroundImage:nil forBarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
    [navBar setShadowImage:nil];
    self.revealViewController.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.revealViewController.rearViewController.view.hidden = YES;
    navBar.tintColor = nil;
    navBar.barStyle = UIBarStyleDefault;
    navBar.translucent = YES;
    self.navigationController.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    [self bureauReloadList];
#endif

#if TARGET_OS_TV
    // Hide 1px border line
    UIImage* fakeImage = [[UIImage alloc] init];
    [self.navigationController.navigationBar setShadowImage:fakeImage];
    [self.navigationController.navigationBar setBackgroundImage:fakeImage forBarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
#endif
    
    // Check for a pending shortcut action when appearing
    [self handlePendingShortcutAction];

    // Moonlight Bureau: back from the background after the stream was cut by iOS
    if ([self bureauTakeResumeRequest]) {
        [self hostClicked:_selectedHost view:nil];
    }
    
#if !TARGET_OS_TV
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"MoonlightBureauSessionClosed" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(beginForegroundRefresh)
                                                 name:@"MoonlightBureauSessionClosed" object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"MoonlightBureauRelaunch" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauRelaunchDesktop)
                                                 name:@"MoonlightBureauRelaunch" object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"MoonlightBureauWillTerminate" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauQuitOnTerminate)
                                                 name:@"MoonlightBureauWillTerminate" object:nil];
#endif
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleReturnToForeground)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleEnterBackground)
                                                 name: UIApplicationWillResignActiveNotification
                                               object: nil];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
#if !TARGET_OS_TV
    // Back from a session: the bar fades in with the flame instead of sliding down (the list does
    // not move); otherwise as usual
    id<UIViewControllerTransitionCoordinator> coordinator = self.transitionCoordinator;
    UIViewController *leaving = [coordinator viewControllerForKey:UITransitionContextFromViewControllerKey];
    if (animated && [leaving isKindOfClass:[StreamFrameViewController class]] && self.navigationController.navigationBarHidden) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        [self.navigationController setNavigationBarHidden:NO animated:NO];
        bar.alpha = 0;
        [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            bar.alpha = 1;
        } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            bar.alpha = 1;
        }];
    } else {
        [self.navigationController setNavigationBarHidden:NO animated:animated];
    }
#endif
    
    // We can get here on home press while streaming
    // since the stream view segues to us just before
    // entering the background. We can't check the app
    // state here (since it's in transition), so we have
    // to use this function that will use our internal
    // state here to determine whether we're foreground.
    //
    // Note that this is neccessary here as we may enter
    // this view via an error dialog from the stream
    // view, so we won't get a return to active notification
    // for that which would normally fire beginForegroundRefresh.
    [self beginForegroundRefresh];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    
    // when discovery stops, we must create a new instance because
    // you cannot restart an NSOperation when it is finished
    [_discMan stopDiscovery];
    
    // Purge the box art cache
    [_boxArtCache removeAllObjects];
    
    // Remove our lifetime observers to avoid triggering them
    // while streaming
    [[NSNotificationCenter defaultCenter] removeObserver:self];
#if !TARGET_OS_TV
    // ...except closing the app, which matters most while streaming
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauQuitOnTerminate)
                                                 name:@"MoonlightBureauWillTerminate" object:nil];
#endif
}

- (void) retrieveSavedHosts {
    DataManager* dataMan = [[DataManager alloc] init];
    NSArray* hosts = [dataMan getHosts];
    @synchronized(hostList) {
        [hostList addObjectsFromArray:hosts];
        
        // Initialize the non-persistent host state
        for (TemporaryHost* host in hostList) {
            if (host.activeAddress == nil) {
                host.activeAddress = host.localAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.externalAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.address;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.ipv6Address;
            }
        }
    }
}

- (void) updateAllHosts:(NSArray *)hosts {
    // We must copy the array here because it could be modified
    // before our main thread dispatch happens.
    NSArray* hostsCopy = [NSArray arrayWithArray:hosts];
    dispatch_async(dispatch_get_main_queue(), ^{
        Log(LOG_D, @"New host list:");
        for (TemporaryHost* host in hostsCopy) {
            Log(LOG_D, @"Host: \n{\n\t name:%@ \n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", host.name, host.address, host.localAddress, host.externalAddress, host.ipv6Address, host.uuid, host.mac, host.pairState, host.state, host.activeAddress);
        }
        @synchronized(hostList) {
            [hostList removeAllObjects];
            [hostList addObjectsFromArray:hostsCopy];
        }
        [self updateHosts];
    });
}

- (void)updateHostShortcuts {
#if !TARGET_OS_TV
    NSMutableArray* quickActions = [[NSMutableArray alloc] init];
    
    @synchronized (hostList) {
        for (TemporaryHost* host in hostList) {
            // Pair state may be unknown if we haven't polled it yet, but the app list
            // count will persist from paired PCs
            if ([host.appList count] > 0) {
                UIApplicationShortcutItem* shortcut = [[UIApplicationShortcutItem alloc]
                                                       initWithType:@"PC"
                                                       localizedTitle:host.name
                                                       localizedSubtitle:@"Connexion directe"
                                                       icon:[UIApplicationShortcutIcon iconWithType:UIApplicationShortcutIconTypePlay]
                                                       userInfo:[NSDictionary dictionaryWithObject:host.uuid forKey:@"UUID"]];
                [quickActions addObject: shortcut];
            }
        }
    }
    
    if (quickActions.count < 2) {
        [quickActions removeAllObjects];
    }
    BOOL sessionOpen = NO;
    @synchronized (hostList) {
        for (TemporaryHost* host in hostList) {
            if (host.pairState == PairStatePaired && host.state == StateOnline &&
                host.currentGame.length > 0 && ![host.currentGame isEqualToString:@"0"]) {
                sessionOpen = YES;
            }
        }
    }
    if (sessionOpen) {
        [quickActions insertObject:[MainFrameViewController bureauQuitShortcutItem] atIndex:0];
    }
    [UIApplication sharedApplication].shortcutItems = quickActions;
#endif
}

- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
#if !TARGET_OS_TV
    if (YES) {
        [self bureauReloadList];
        [self updateHostShortcuts];
        [self updateTitle];
        return;
    }
#endif
    for (UIView* v in [hostScrollView.subviews copy]) {
        if ([v isKindOfClass:[UIComputerView class]]) {
            [v removeFromSuperview];
        }
    }
    UIComputerView* addComp = [[UIComputerView alloc] initForAddWithCallback:self];
    UIComputerView* compView;
    float prevEdge = -1;
    @synchronized (hostList) {
        // Sort the host list in alphabetical order
        NSArray* sortedHostList = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
        for (TemporaryHost* comp in sortedHostList) {
            compView = [[UIComputerView alloc] initWithComputer:comp andCallback:self];
            compView.center = CGPointMake([self getCompViewX:compView addComp:addComp prevEdge:prevEdge], hostScrollView.frame.size.height / 2);
            prevEdge = compView.frame.origin.x + compView.frame.size.width;
            [hostScrollView addSubview:compView];
            
            // Start jobs to decode the box art in advance
            for (TemporaryApp* app in comp.appList) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    [self updateBoxArtCacheForApp:app];
                });
            }
        }
    }
    
    // Create or delete host shortcuts as needed
    [self updateHostShortcuts];
    
    // Update the title in case we now have a PC
    [self updateTitle];
    
    prevEdge = [self getCompViewX:addComp addComp:addComp prevEdge:prevEdge];
    addComp.center = CGPointMake(prevEdge, hostScrollView.frame.size.height / 2);
    
    [hostScrollView addSubview:addComp];
    [hostScrollView setContentSize:CGSizeMake(prevEdge + addComp.frame.size.width, hostScrollView.frame.size.height)];
#if !TARGET_OS_TV
    [self bureauLayoutHostCards];
#endif
}

#if !TARGET_OS_TV
// Moonlight Bureau: PC cards in a centered grid that fits the width (2 per row on a phone
// in portrait, more in landscape); centered vertically when they fit, scrolls otherwise.
- (void)bureauLayoutHostCards {
    // Only the PC cards: iOS 26+ adds its own full-size views inside every scroll view (scroll
    // edge effect). Taken for a card, one of them made a single 785 pt column: cards 800 pt
    // apart, far below the screen in landscape, low in portrait (builds 30-58, found by the
    // diagnostic report of 2026-11-28 13:50)
    NSMutableArray<UIView*>* cards = [NSMutableArray array];
    for (UIView* v in hostScrollView.subviews) {
        if ([v isKindOfClass:[UIComputerView class]]) {
            [cards addObject:v];
        }
    }
    CGSize area = hostScrollView.bounds.size;
    if (cards.count == 0 || area.width < 1) {
        return;
    }
    const CGFloat spacing = 16, margin = 16;
    CGFloat cardW = cards.firstObject.bounds.size.width, cardH = cards.firstObject.bounds.size.height;
    NSInteger columns = MAX(1, (NSInteger)floor((area.width - 2 * margin + spacing) / (cardW + spacing)));
    columns = MIN(columns, (NSInteger)cards.count);
    NSInteger rows = ((NSInteger)cards.count + columns - 1) / columns;
    CGFloat gridH = rows * cardH + (rows - 1) * spacing;
    CGFloat top = MAX(margin, (area.height - gridH) / 2);
    for (NSInteger k = 0; k < (NSInteger)cards.count; k++) {
        NSInteger row = k / columns, col = k % columns;
        NSInteger inRow = MIN(columns, (NSInteger)cards.count - row * columns);
        CGFloat rowW = inRow * cardW + (inRow - 1) * spacing;
        CGFloat left = (area.width - rowW) / 2;
        cards[k].center = CGPointMake(left + col * (cardW + spacing) + cardW / 2,
                                      top + row * (cardH + spacing) + cardH / 2);
    }
    hostScrollView.contentSize = CGSizeMake(area.width, MAX(area.height, top + gridH + margin));
    hostScrollView.alwaysBounceHorizontal = NO;
    hostScrollView.alwaysBounceVertical = NO;
    hostScrollView.showsVerticalScrollIndicator = NO;
    // Automatic check: every card inside the scrollable area (the rotation bug of build 52)
    CGRect content = CGRectMake(0, 0, hostScrollView.contentSize.width, hostScrollView.contentSize.height);
    for (UIView *card in cards) {
        if (!CGRectContainsRect(CGRectInset(content, -1, -1), card.frame)) {
            BureauDiagAnomaly(@"ui_cards", [NSString stringWithFormat:@"Carte de PC hors de la zone visible (carte %@, zone %@).",
                                            NSStringFromCGRect(card.frame), NSStringFromCGRect(content)]);
            break;
        }
    }
    BureauDiagEvent(@"cards", @{@"n": @(cards.count), @"w": @(area.width), @"h": @(area.height)});
}

// App tiles: as many columns as fit (3 in portrait), poster ratio 3:4, even margins
- (CGSize)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    // Visible width minus the safe area (the safe-area guide of a scroll view follows its content
    // and lagged behind a rotation: tiles sized for the old orientation)
    CGFloat width = collectionView.bounds.size.width - collectionView.safeAreaInsets.left - collectionView.safeAreaInsets.right - 32;
    NSInteger columns = MAX(2, (NSInteger)floor((width + 14) / (118 + 14)));
    CGFloat w = floor((width - (columns - 1) * 14) / columns);
    return CGSizeMake(w, floor(w * 4 / 3));
}

- (UIEdgeInsets)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout insetForSectionAtIndex:(NSInteger)section {
    // A vertical collection view does not add the side safe area by itself: tiles went under the
    // Dynamic Island and the rounded corner in landscape
    UIEdgeInsets safe = collectionView.safeAreaInsets;
    return UIEdgeInsetsMake(16, 16 + safe.left, 16, 16 + safe.right);
}

- (CGFloat)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout minimumInteritemSpacingForSectionAtIndex:(NSInteger)section {
    return 14;
}

- (CGFloat)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout minimumLineSpacingForSectionAtIndex:(NSInteger)section {
    return 18;
}
#endif

- (float) getCompViewX:(UIComputerView*)comp addComp:(UIComputerView*)addComp prevEdge:(float)prevEdge {
    float padding;
    
#if TARGET_OS_TV
    padding = 100;
#else
    padding = addComp.frame.size.width / 2;
#endif
    
    if (prevEdge == -1) {
        return hostScrollView.frame.origin.x + comp.frame.size.width / 2 + padding;
    } else {
        return prevEdge + comp.frame.size.width / 2 + padding;
    }
}

// This function forces immediate decoding of the UIImage, rather
// than the default lazy decoding that results in janky scrolling.
+ (UIImage*) loadBoxArtForCaching:(TemporaryApp*)app {
    UIImage* boxArt;
    
    NSData* imageData = [NSData dataWithContentsOfFile:[AppAssetManager boxArtPathForApp:app]];
    if (imageData == nil) {
        // No box art on disk
        return nil;
    }
    
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)imageData, NULL);
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil);
    
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef imageContext =  CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
                                                       kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);

    CGContextDrawImage(imageContext, CGRectMake(0, 0, width, height), cgImage);
    
    CGImageRef outputImage = CGBitmapContextCreateImage(imageContext);

    boxArt = [UIImage imageWithCGImage:outputImage];
    
    CGImageRelease(outputImage);
    CGContextRelease(imageContext);
    
    CGImageRelease(cgImage);
    CFRelease(source);
    
    return boxArt;
}

- (void) updateBoxArtCacheForApp:(TemporaryApp*)app {
    if ([_boxArtCache objectForKey:app] == nil) {
        UIImage* image = [MainFrameViewController loadBoxArtForCaching:app];
        if (image != nil) {
            // Add the image to our cache if it was present
            [_boxArtCache setObject:image forKey:app];
        }
    }
}

- (void) updateAppsForHost:(TemporaryHost*)host {
    if (host != _selectedHost) {
        Log(LOG_W, @"Mismatched host during app update");
        return;
    }
    
    _sortedAppList = [host.appList allObjects];
    _sortedAppList = [_sortedAppList sortedArrayUsingSelector:@selector(compareName:)];
    
    if (!_showHiddenApps) {
        NSMutableArray* visibleAppList = [NSMutableArray array];
        for (TemporaryApp* app in _sortedAppList) {
            if (!app.hidden) {
                [visibleAppList addObject:app];
            }
        }
        _sortedAppList = visibleAppList;
    }
    
#if !TARGET_OS_TV
    [self bureauReloadList];
#else
    [hostScrollView removeFromSuperview];
    [self.collectionView reloadData];
#endif
}

#if !TARGET_OS_TV
- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    if ([self bureauIsEmptyCard:indexPath]) {
        return [collectionView dequeueReusableCellWithReuseIdentifier:@"BureauEmpty" forIndexPath:indexPath];
    }
    UICollectionViewListCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"BureauRow" forIndexPath:indexPath];
    [self bureauConfigureCell:cell at:indexPath];
    return cell;
}

- (UICollectionReusableView *)collectionView:(UICollectionView *)collectionView viewForSupplementaryElementOfKind:(NSString *)kind atIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewListCell* footer = [collectionView dequeueReusableSupplementaryViewOfKind:kind withReuseIdentifier:@"BureauFooter" forIndexPath:indexPath];
    UIListContentConfiguration* c = [UIListContentConfiguration groupedFooterConfiguration];
    if (indexPath.section == 0) {
        c.text = _bureauHostRows.count == 0 ?
            @"Aucun PC pour l'instant. Il apparaît tout seul quand l'accès à distance est actif ou sur le même Wi-Fi ; sinon, ajoute-le avec son adresse." :
            @"Toucher un PC pour l'utiliser. Le bouton … ou un appui long donnent les autres options ; glisser vers la gauche pour déconnecter ou retirer.";
    } else {
        c.text = @"Tailscale (gratuit) relie l'iPhone à ton PC partout, en Wi-Fi comme en 4G/5G.";
    }
    footer.contentConfiguration = c;
    return footer;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    UICollectionViewCell* cell = [collectionView cellForItemAtIndexPath:indexPath];
    if (indexPath.section == 1) {
        [self bureauShowTailscale];
    } else if (indexPath.item < (NSInteger)_bureauHostRows.count) {
        [self bureauOpenHost:_bureauHostRows[indexPath.item] view:cell];
    } else {
        [self addHostClicked];
    }
}

- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    if (indexPath.section != 0 || indexPath.item >= (NSInteger)_bureauHostRows.count) {
        return nil;
    }
    TemporaryHost* host = _bureauHostRows[indexPath.item];
    __weak typeof(self) weakSelf = self;
    NSString *status = nil;
    BureauFlameState flame = [self bureauFlameForHost:host status:&status];
    NSString *name = host.name ?: @"PC";
    return [UIContextMenuConfiguration configurationWithIdentifier:host.uuid
                                                   previewProvider:^UIViewController *{
        return [[BureauHostPreviewController alloc] initWithName:name status:status flame:flame];
    } actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [weakSelf bureauMenuForHost:host];
    }];
}

// Touching the preview opens the PC
- (void)collectionView:(UICollectionView *)collectionView willPerformPreviewActionForMenuWithConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionCommitAnimating>)animator {
    NSString *uuid = [(id)configuration.identifier isKindOfClass:[NSString class]] ? (NSString *)configuration.identifier : nil;
    TemporaryHost *host = nil;
    for (TemporaryHost *h in _bureauHostRows) {
        if (uuid != nil && [h.uuid isEqualToString:uuid]) {
            host = h;
            break;
        }
    }
    if (host == nil) {
        return;
    }
    animator.preferredCommitStyle = UIContextMenuInteractionCommitStyleDismiss;
    __weak typeof(self) weakSelf = self;
    [animator addCompletion:^{
        [weakSelf bureauOpenHost:host view:nil];
    }];
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    return 2; // PCs (+ add), remote access
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    // No PC: a card with a sleeping hearth comes before "Ajouter un PC"
    return section == 0 ? _bureauHostRows.count + (_bureauHostRows.count == 0 ? 2 : 1) : 1;
}
#else
- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCell" forIndexPath:indexPath];
    
    TemporaryApp* app = _sortedAppList[indexPath.row];
    UIAppView* appView = [[UIAppView alloc] initWithApp:app cache:_boxArtCache andCallback:self];
    
    if (appView.bounds.size.width > 10.0) {
        CGFloat scale = cell.bounds.size.width / appView.bounds.size.width;
        [appView setCenter:CGPointMake(appView.bounds.size.width / 2 * scale, appView.bounds.size.height / 2 * scale)];
        appView.transform = CGAffineTransformMakeScale(scale, scale);
    }
    
    [cell.subviews.firstObject removeFromSuperview]; // Remove a view that was previously added
    [cell addSubview:appView];
    
    // Shadow opacity is controlled inside UIAppView based on whether the app
    // is hidden or not during the update cycle.
    UIBezierPath *shadowPath = [UIBezierPath bezierPathWithRect:cell.bounds];
    cell.layer.masksToBounds = NO;
    cell.layer.shadowColor = [UIColor blackColor].CGColor;
    cell.layer.shadowOffset = CGSizeMake(1.0f, 5.0f);
    cell.layer.shadowPath = shadowPath.CGPath;
    
#if !TARGET_OS_TV
    // Moonlight Bureau: rounded tiles, soft shadow
    appView.layer.cornerRadius = 16 / MAX(appView.transform.a, 0.01);
    appView.layer.cornerCurve = kCACornerCurveContinuous;
    appView.clipsToBounds = YES;
    cell.layer.borderWidth = 0;
    cell.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:cell.bounds cornerRadius:16].CGPath;
    cell.layer.shadowOpacity = 0.35;
    cell.layer.shadowRadius = 10;
    cell.exclusiveTouch = YES;
#endif

    return cell;
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    return 1; // App collection only
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (_selectedHost != nil && _sortedAppList != nil) {
        return _sortedAppList.count;
    }
    else {
        return 0;
    }
}
#endif

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    
    // Purge the box art cache on low memory
    [_boxArtCache removeAllObjects];
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

#if !TARGET_OS_TV
- (BOOL)shouldAutorotate {
    return YES;
}
#endif

- (void) disableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = NO;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = NO;
}

- (void) enableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = YES;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = YES;
}

#if TARGET_OS_TV
- (BOOL)canBecomeFocused {
    return YES;
}
#endif

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    
#if !TARGET_OS_TV
    if (context.nextFocusedView != nil) {
        [context.nextFocusedView setAlpha:0.8];
    }
    [context.previouslyFocusedView setAlpha:1.0];
#endif
}

@end
