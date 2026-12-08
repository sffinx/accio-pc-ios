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
#import "DiscoveryWorker.h"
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
#import <AuthenticationServices/AuthenticationServices.h>
#include <os/proc.h>
#include <sys/utsname.h>
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauPalette.h"
#import "../Utility/BureauMotion.h"
#import "../Utility/BureauFire.h"
#import "../Utility/BureauMessageCard.h"
#import "../Utility/BureauAssociation.h"
#import "../Utility/BureauCanal.h"
#import "accio_code.h"
#import "accio_punktfunk.h"
#import <AVFoundation/AVFoundation.h>
#include <arpa/inet.h>
#import "HttpResponse.h"
#import "HttpRequest.h"

static __weak MainFrameViewController *BureauMainFrame;
static NSString *BureauClosingHostUUID; // PC whose session is being closed: its row says so
static BOOL BureauUsesNativeHost(TemporaryHost *host);
static NSString *BureauQuitNativeHost(TemporaryHost *host, NSString *address);

// When each PC last answered (CACurrentMediaTime), by key. A search that fails just after (the PC
// busy closing its session, the app back from the background, a path that changes) does not show it
// "Hors ligne" at once: only once it has really stopped answering. Read from the discovery thread too.
static NSMutableDictionary<NSString *, NSNumber *> *BureauAliveAt;
static CFTimeInterval BureauFrontSince;          // the app came to the front: the search starts again
static const CFTimeInterval BureauAliveGrace = 15;
static const CFTimeInterval BureauFrontGrace = 10;

static void BureauNoteAlive(NSString *key) {
    if (key.length == 0) {
        return;
    }
    @synchronized ([TemporaryHost class]) {
        if (BureauAliveAt == nil) {
            BureauAliveAt = [NSMutableDictionary dictionary];
        }
        BureauAliveAt[key] = @(CACurrentMediaTime());
    }
}

// When each PC was last opened (Unix seconds), by key: the most recently used one takes the lead of
// "Mes PC" when it answers (0.11.0-alpha)
static void BureauNoteUsed(NSString *key) {
    if (key.length == 0) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *used = [[defaults dictionaryForKey:@"MoonlightBureauUsedAt"] mutableCopy] ?: [NSMutableDictionary dictionary];
    used[key] = @([NSDate date].timeIntervalSince1970);
    [defaults setObject:used forKey:@"MoonlightBureauUsedAt"];
}

static BOOL BureauRecentlyAlive(NSString *key) {
    if (key.length == 0) {
        return NO;
    }
    @synchronized ([TemporaryHost class]) {
        NSNumber *at = BureauAliveAt[key];
        return at != nil && CACurrentMediaTime() - at.doubleValue < BureauAliveGrace;
    }
}

// "Accès partout" being changed: @"on", @"off" or @"logout" until the new state is confirmed
static NSString *BureauRemoteGoal;
static CFTimeInterval BureauRemoteGoalSince;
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

// Top of the list, once it goes under the status bar (0.11.2-alpha): the ground of the page itself,
// the size of the screen, cut at the top and fading into the list over its last 16 pt. The ground is
// lighter around the lead, so a plain colour would show a step; a blur before, grey over the dark.
@interface BureauTopShadeView : UIView
@property (nonatomic, readonly) CAGradientLayer *ground;
@end

@implementation BureauTopShadeView {
    CAGradientLayer *_fade;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        _ground = [CAGradientLayer layer];
        _ground.type = kCAGradientLayerRadial;
        [self.layer addSublayer:_ground];
        _fade = [CAGradientLayer layer];
        _fade.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
        self.layer.mask = _fade;
    }
    return self;
}

// The ground covers the frame of the list, as its background does
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ground.frame = CGRectMake(0, 0, bounds.size.width, MAX(self.superview.bounds.size.height, bounds.size.height));
    _fade.frame = bounds;
    CGFloat solid = bounds.size.height > 16 ? (bounds.size.height - 16) / bounds.size.height : 0;
    _fade.locations = @[@(solid), @1];
    [CATransaction commit];
}
@end
#endif


#if !TARGET_OS_TV
#pragma mark - Moonlight Bureau: native settings sheet

// Blocks kept in dictionaries must live on the heap
static id BureauCopy(id block) {
    return [block copy];
}

// Appearance of the app (0.11.2-alpha): like the iPhone (until then the only way: an iPhone in dark
// mode never showed the light one), light or dark. The session screen keeps its own dark look.
static NSString *const BUREAU_APPEARANCE_KEY = @"MoonlightBureauAppearance";

static void BureauApplyAppearance(void) {
    NSInteger choice = [[NSUserDefaults standardUserDefaults] integerForKey:BUREAU_APPEARANCE_KEY];
    UIUserInterfaceStyle style = choice == 1 ? UIUserInterfaceStyleLight : (choice == 2 ? UIUserInterfaceStyleDark : UIUserInterfaceStyleUnspecified);
    UIWindow *window = [UIApplication sharedApplication].delegate.window;
    window.overrideUserInterfaceStyle = style;
}

// Liquid Glass on iOS 26+, system material before
static UIVisualEffect *BureauGlassEffect(void) {
    if (@available(iOS 26.0, *)) {
        return [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
}

#pragma mark - Accio card (BureauMessageCard.h)

@interface BureauMessageAction : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic) BureauMessageActionStyle style;
@property (nonatomic, copy) void (^handler)(void);
@end

@implementation BureauMessageAction
@end

static const CGFloat BureauMessageSide = 24;   // text and buttons from the edges of the sheet
static const CGFloat BureauMessageTop = 30;    // first line below the grabber
static const CGFloat BureauMessageGap = 24;    // between the text and the buttons

// Glass buttons of iOS 26 (filled and grey before): the useful action in prominent glass, emerald,
// the others in plain glass, a definitive one in red. Used by the cards and the "Accès partout" page.
static UIButton *BureauGlassButton(NSString *title, BureauMessageActionStyle style, UITraitCollection *traits, void (^handler)(void)) {
    BOOL primary = style == BureauMessagePrimary;
    UIButtonConfiguration *config = nil;
    if (@available(iOS 26.0, *)) {
        config = primary ? [UIButtonConfiguration prominentGlassButtonConfiguration] : [UIButtonConfiguration glassButtonConfiguration];
    } else {
        config = primary ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
    }
    UIColor *color = primary ? BureauOnAccent()
        : (style == BureauMessageDestructive ? UIColor.systemRedColor : UIColor.labelColor);
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.buttonSize = UIButtonConfigurationSizeLarge;
    config.baseForegroundColor = color;
    if (primary) {
        config.baseBackgroundColor = BureauAccent();
    }
    config.contentInsets = NSDirectionalEdgeInsetsMake(14, 20, 14, 20);
    config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    // The font through the attributed title: glass configurations ignore titleLabel.font
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline compatibleWithTraitCollection:traits];
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    }];
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
        if (handler != nil) {
            handler();
        }
    }]];
    if (primary) {
        button.tintColor = BureauAccent();
    }
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:50].active = YES;
    return button;
}

@interface BureauMessageCard () <UIAdaptivePresentationControllerDelegate>
@end

@implementation BureauMessageCard {
    NSString *_cardTitle;
    NSString *_message;
    NSMutableArray<BureauMessageAction *> *_actions;
    UIScrollView *_scroll;
    UIStackView *_content;
    UIStackView *_buttons;
    UIView *_iconBox;
    NSLayoutConstraint *_iconWidth;
    NSLayoutConstraint *_iconHeight;
    CAGradientLayer *_glow;
    UILabel *_titleLabel;
    CGFloat _fit;
    BOOL _measuring;
    BOOL _compactHint;
    BOOL _builtCompact;
    BOOL _done;
}

+ (instancetype)cardWithTitle:(NSString *)title message:(NSString *)message {
    BureauMessageCard *card = [[self alloc] initWithNibName:nil bundle:nil];
    card->_cardTitle = [title copy] ?: @"";
    card->_message = [message copy];
    return card;
}

- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
        _actions = [NSMutableArray array];
        _hearth = BureauFlameOffline;
        self.modalPresentationStyle = UIModalPresentationPageSheet;
        self.presentationController.delegate = self;
        UISheetPresentationController *sheet = self.sheetPresentationController;
        sheet.prefersGrabberVisible = YES;
        // Landscape: attached to the bottom edge, as wide as preferredContentSize
        sheet.prefersEdgeAttachedInCompactHeight = YES;
        sheet.widthFollowsPreferredContentSizeWhenEdgeAttached = YES;
        self.preferredContentSize = CGSizeMake(480, 0);
        if (@available(iOS 16.0, *)) {
            __weak BureauMessageCard *weakSelf = self;
            sheet.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"bureau.card" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                BureauMessageCard *card = weakSelf;
                CGFloat fit = card != nil ? [card bureauFitForTraits:context.containerTraitCollection] : 360;
                return MIN(fit, context.maximumDetentValue);
            }]];
        } else {
            sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
        }
    }
    return self;
}

- (void)setAlwaysDark:(BOOL)alwaysDark {
    _alwaysDark = alwaysDark;
    self.overrideUserInterfaceStyle = alwaysDark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleUnspecified;
}

- (void)setModal:(BOOL)modal {
    _modal = modal;
    self.modalInPresentation = modal;
}

- (void)addButton:(NSString *)title style:(BureauMessageActionStyle)style handler:(void (^)(void))handler {
    BureauMessageAction *action = [[BureauMessageAction alloc] init];
    action.title = title;
    action.style = style;
    action.handler = handler;
    [_actions addObject:action];
}

#pragma mark Building

- (void)viewDidLoad {
    [super viewDidLoad];
    BOOL glass = NO;
    if (@available(iOS 26.0, *)) {
        glass = YES;
    }
    // iOS 26: the sheet itself is the glass; before, a plain sheet
    self.view.backgroundColor = glass ? UIColor.clearColor : UIColor.systemBackgroundColor;
    self.view.accessibilityViewIsModal = YES;

    _content = [[UIStackView alloc] init];
    _content.axis = UILayoutConstraintAxisVertical;
    _content.alignment = UIStackViewAlignmentFill;
    _content.spacing = 8;
    _content.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *icon = [self bureauIconView];
    [_content addArrangedSubview:icon];
    [_content setCustomSpacing:12 afterView:icon];
    UIFont *titleFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2] scaledFontForFont:[UIFont systemFontOfSize:22 weight:UIFontWeightSemibold]];
    _titleLabel = [self bureauLabel:_cardTitle font:titleFont color:UIColor.labelColor];
    _titleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    [_content addArrangedSubview:_titleLabel];
    if (_message.length > 0) {
        [_content addArrangedSubview:[self bureauLabel:_message font:[UIFont preferredFontForTextStyle:UIFontTextStyleCallout] color:UIColor.secondaryLabelColor]];
    }
    UIView *last = _content.arrangedSubviews.lastObject;
    if (self.code.length > 0) {
        UIView *well = [self bureauCodeView];
        [_content setCustomSpacing:18 afterView:last];
        [_content addArrangedSubview:well];
        last = well;
    }
    if (self.waiting.length > 0) {
        UIView *wait = [self bureauWaitingView];
        [_content setCustomSpacing:14 afterView:last];
        [_content addArrangedSubview:wait];
        last = wait;
    }
    if (self.rows.count > 0) {
        UIView *box = [self bureauRowsView];
        [_content setCustomSpacing:16 afterView:last];
        [_content addArrangedSubview:box];
        last = box;
    }
    if (self.note.length > 0) {
        [_content setCustomSpacing:10 afterView:last];
        [_content addArrangedSubview:[self bureauLabel:self.note font:[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote] color:UIColor.secondaryLabelColor]];
    }

    // The text scrolls only when it is taller than the screen allows; the buttons stay in view
    _scroll = [[UIScrollView alloc] init];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _scroll.alwaysBounceVertical = NO;
    _scroll.backgroundColor = UIColor.clearColor;
    [_scroll addSubview:_content];
    [self.view addSubview:_scroll];

    _buttons = [[UIStackView alloc] init];
    _buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_buttons];
    [self bureauBuildButtons];

    // Buttons above the home indicator, never closer than the side margin to the bottom edge
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *low = [_buttons.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-BureauMessageSide];
    low.priority = UILayoutPriorityDefaultLow;
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:_buttons.topAnchor constant:-BureauMessageGap],
        [_content.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:BureauMessageTop],
        [_content.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
        [_content.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:BureauMessageSide],
        [_content.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-BureauMessageSide],
        [_content.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-2 * BureauMessageSide],
        [_buttons.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:BureauMessageSide],
        [_buttons.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-BureauMessageSide],
        [_buttons.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-12],
        [_buttons.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.bottomAnchor constant:-BureauMessageSide],
        low,
    ]];
}

- (UILabel *)bureauLabel:(NSString *)text font:(UIFont *)font color:(UIColor *)color {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = font;
    label.textColor = color;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

- (BOOL)bureauCompact {
    if (self.view.window != nil) {
        return self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact;
    }
    return _compactHint;
}

// The hearth of the PC in its state, with the light of its fire when it burns; or a symbol
- (UIView *)bureauIconView {
    UIView *row = [[UIView alloc] init];
    _iconBox = [[UIView alloc] init];
    _iconBox.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:_iconBox];
    UIView *drawing;
    if (self.symbol.length > 0) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightMedium];
        UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:self.symbol withConfiguration:config]];
        image.tintColor = BureauAccent();
        image.contentMode = UIViewContentModeCenter;
        drawing = image;
    } else {
        if (self.hearth == BureauFlameOnline || self.hearth == BureauFlameSession) {
            // The light of the fire: a view pinned around the icon, so it is centred on it from
            // the first image (a layer placed after the layout showed first at the top left)
            BureauGradientView *light = [[BureauGradientView alloc] init];
            light.translatesAutoresizingMaskIntoConstraints = NO;
            light.userInteractionEnabled = NO;
            [_iconBox addSubview:light];
            [NSLayoutConstraint activateConstraints:@[
                [light.leadingAnchor constraintEqualToAnchor:_iconBox.leadingAnchor constant:-40],
                [light.trailingAnchor constraintEqualToAnchor:_iconBox.trailingAnchor constant:40],
                [light.topAnchor constraintEqualToAnchor:_iconBox.topAnchor constant:-40],
                [light.bottomAnchor constraintEqualToAnchor:_iconBox.bottomAnchor constant:40],
            ]];
            _glow = (CAGradientLayer *)light.layer;
            _glow.type = kCAGradientLayerRadial;
            _glow.startPoint = CGPointMake(0.5, 0.5);
            _glow.endPoint = CGPointMake(1, 1);
            [self bureauApplyGlowColors];
        }
        BureauRowHearthView *hearth = [[BureauRowHearthView alloc] initWithFrame:CGRectMake(0, 0, 76, 76)];
        [hearth setState:self.hearth animated:NO];
        drawing = hearth;
    }
    drawing.translatesAutoresizingMaskIntoConstraints = NO;
    drawing.isAccessibilityElement = NO;
    [_iconBox addSubview:drawing];
    _iconWidth = [_iconBox.widthAnchor constraintEqualToConstant:76];
    _iconHeight = [_iconBox.heightAnchor constraintEqualToConstant:76];
    [NSLayoutConstraint activateConstraints:@[
        _iconWidth, _iconHeight,
        [_iconBox.centerXAnchor constraintEqualToAnchor:row.centerXAnchor],
        [_iconBox.topAnchor constraintEqualToAnchor:row.topAnchor],
        [_iconBox.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [drawing.leadingAnchor constraintEqualToAnchor:_iconBox.leadingAnchor],
        [drawing.trailingAnchor constraintEqualToAnchor:_iconBox.trailingAnchor],
        [drawing.topAnchor constraintEqualToAnchor:_iconBox.topAnchor],
        [drawing.bottomAnchor constraintEqualToAnchor:_iconBox.bottomAnchor],
    ]];
    [self bureauApplyIconSize];
    return row;
}

- (void)bureauApplyIconSize {
    // Landscape: the height is short, the hearth smaller; a symbol keeps its box
    CGFloat side = self.symbol.length > 0 ? 56 : ([self bureauCompact] ? 56 : 76);
    _iconWidth.constant = side;
    _iconHeight.constant = side;
}

- (void)bureauApplyGlowColors {
    if (_glow == nil) {
        return;
    }
    UIColor *accent = [BureauAccent() resolvedColorWithTraitCollection:self.traitCollection];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _glow.colors = @[(id)[accent colorWithAlphaComponent:0.34].CGColor, (id)[accent colorWithAlphaComponent:0].CGColor];
    [CATransaction commit];
}

// A code to type elsewhere, big, in a well; read digit by digit by VoiceOver
- (UIView *)bureauCodeView {
    UIView *well = [[UIView alloc] init];
    well.backgroundColor = UIColor.tertiarySystemFillColor;
    well.layer.cornerRadius = 20;
    well.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    UIFont *font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle] scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:46 weight:UIFontWeightSemibold]];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:self.code attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: UIColor.labelColor,
    }];
    // Spaced digits, none after the last one (it stays centred)
    if (self.code.length > 1) {
        [text addAttribute:NSKernAttributeName value:@16 range:NSMakeRange(0, self.code.length - 1)];
    }
    label.attributedText = text;
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.5;
    NSMutableArray<NSString *> *digits = [NSMutableArray array];
    [self.code enumerateSubstringsInRange:NSMakeRange(0, self.code.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *digit, NSRange r, NSRange e, BOOL *stop) {
        [digits addObject:digit];
    }];
    label.accessibilityLabel = [NSString stringWithFormat:@"Code : %@", [digits componentsJoinedByString:@" "]];
    [well addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:well.leadingAnchor constant:12],
        [label.trailingAnchor constraintEqualToAnchor:well.trailingAnchor constant:-12],
        [label.topAnchor constraintEqualToAnchor:well.topAnchor constant:12],
        [label.bottomAnchor constraintEqualToAnchor:well.bottomAnchor constant:-12],
    ]];
    return well;
}

// The waiting flame of the app and what is awaited
- (UIView *)bureauWaitingView {
    UIView *row = [[UIView alloc] init];
    BureauFlameSpinnerView *flame = [[BureauFlameSpinnerView alloc] initWithFrame:CGRectMake(0, 0, 18, 22)];
    flame.translatesAutoresizingMaskIntoConstraints = NO;
    flame.isAccessibilityElement = NO;
    UILabel *label = [self bureauLabel:self.waiting font:[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline] color:UIColor.secondaryLabelColor];
    label.textAlignment = NSTextAlignmentNatural;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[flame, label]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [flame.widthAnchor constraintEqualToConstant:18],
        [flame.heightAnchor constraintEqualToConstant:22],
        [stack.centerXAnchor constraintEqualToAnchor:row.centerXAnchor],
        [stack.topAnchor constraintEqualToAnchor:row.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:row.leadingAnchor],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:row.trailingAnchor],
    ]];
    return row;
}

// Rows in a well, one fact per line (paths to the PC, ports, problems, figures)
- (UIView *)bureauRowsView {
    UIView *box = [[UIView alloc] init];
    box.backgroundColor = UIColor.tertiarySystemFillColor;
    box.layer.cornerRadius = 18;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    UIStackView *list = [[UIStackView alloc] init];
    list.axis = UILayoutConstraintAxisVertical;
    list.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:list];
    BOOL table = self.rowsHeader.count == 2;
    NSMutableArray<NSArray<NSString *> *> *lines = [NSMutableArray array];
    if (table) {
        [lines addObject:@[@"", self.rowsHeader[0], self.rowsHeader[1]]];
    }
    [lines addObjectsFromArray:self.rows];
    for (NSUInteger i = 0; i < lines.count; i++) {
        if (i > 0) {
            UIView *rule = [[UIView alloc] init];
            rule.translatesAutoresizingMaskIntoConstraints = NO;
            UIView *line = [[UIView alloc] init];
            line.translatesAutoresizingMaskIntoConstraints = NO;
            line.backgroundColor = UIColor.separatorColor;
            [rule addSubview:line];
            [NSLayoutConstraint activateConstraints:@[
                [rule.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],
                [line.leadingAnchor constraintEqualToAnchor:rule.leadingAnchor constant:16],
                [line.trailingAnchor constraintEqualToAnchor:rule.trailingAnchor],
                [line.topAnchor constraintEqualToAnchor:rule.topAnchor],
                [line.bottomAnchor constraintEqualToAnchor:rule.bottomAnchor],
            ]];
            [list addArrangedSubview:rule];
        }
        [list addArrangedSubview:[self bureauRowLine:lines[i] head:(table && i == 0) table:table]];
    }
    [NSLayoutConstraint activateConstraints:@[
        [list.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
        [list.topAnchor constraintEqualToAnchor:box.topAnchor],
        [list.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
    ]];
    return box;
}

- (UIView *)bureauRowLine:(NSArray<NSString *> *)row head:(BOOL)head table:(BOOL)table {
    UIFont *font = [UIFont preferredFontForTextStyle:(head ? UIFontTextStyleFootnote : UIFontTextStyleCallout)];
    UIFont *bold = [[UIFontMetrics metricsForTextStyle:(head ? UIFontTextStyleFootnote : UIFontTextStyleCallout)]
                    scaledFontForFont:[UIFont systemFontOfSize:(head ? 13 : 16) weight:UIFontWeightSemibold]];
    NSString *tone = (!table && row.count > 2) ? row[2] : nil;
    UIColor *fail = BureauLightDark(BureauFailEmber(), BureauFailFlame());
    UILabel *label = [self bureauLabel:(row.firstObject ?: @"") font:font color:(head ? UIColor.secondaryLabelColor : UIColor.labelColor)];
    label.textAlignment = NSTextAlignmentNatural;
    [label setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    NSUInteger values = table ? 2 : ((row.count > 1 && row[1].length > 0) ? 1 : 0);
    if (values == 0 && [tone isEqualToString:@"bad"]) {
        // A problem on its own line: a red dot of the fire before it
        UIView *dotBox = [[UIView alloc] init];
        UIView *dot = [[UIView alloc] init];
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        dot.backgroundColor = fail;
        dot.layer.cornerRadius = 4;
        [dotBox addSubview:dot];
        [NSLayoutConstraint activateConstraints:@[
            [dotBox.widthAnchor constraintEqualToConstant:8],
            [dotBox.heightAnchor constraintEqualToConstant:ceil(font.lineHeight)],
            [dot.widthAnchor constraintEqualToConstant:8],
            [dot.heightAnchor constraintEqualToConstant:8],
            [dot.centerXAnchor constraintEqualToAnchor:dotBox.centerXAnchor],
            [dot.topAnchor constraintEqualToAnchor:dotBox.topAnchor constant:ceil((font.lineHeight - 8) / 2)],
        ]];
        [views addObject:dotBox];
    }
    [views addObject:label];
    for (NSUInteger k = 0; k < values; k++) {
        NSString *text = (k + 1 < row.count) ? row[k + 1] : @"";
        UIColor *color = head ? UIColor.secondaryLabelColor : (table ? UIColor.labelColor : UIColor.secondaryLabelColor);
        if ([tone isEqualToString:@"ok"]) {
            color = BureauAccent();
        } else if ([tone isEqualToString:@"bad"]) {
            color = fail;
        }
        UILabel *value = [self bureauLabel:text font:(head ? font : bold) color:color];
        value.textAlignment = NSTextAlignmentRight;
        if (table) {
            // Same column width on every line
            value.adjustsFontSizeToFitWidth = YES;
            value.minimumScaleFactor = 0.7;
            value.numberOfLines = 1;
            [value.widthAnchor constraintEqualToConstant:96].active = YES;
        } else {
            [value setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [value setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        }
        [views addObject:value];
    }
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:views];
    line.axis = UILayoutConstraintAxisHorizontal;
    line.alignment = (values == 0) ? UIStackViewAlignmentTop : UIStackViewAlignmentFirstBaseline;
    line.spacing = (values == 0) ? 10 : 12;
    line.layoutMargins = UIEdgeInsetsMake(head ? 9 : 12, 16, head ? 7 : 12, 16);
    line.layoutMarginsRelativeArrangement = YES;
    [line.heightAnchor constraintGreaterThanOrEqualToConstant:(head ? 34 : 44)].active = YES;
    return line;
}

- (void)bureauBuildButtons {
    for (UIView *view in [_buttons.arrangedSubviews copy]) {
        [_buttons removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    // The useful action first, cancel last; side by side (landscape, two buttons) cancel on the left
    NSArray<BureauMessageAction *> *ordered = [_actions sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(BureauMessageAction *a, BureauMessageAction *b) {
        NSInteger ra = a.style == BureauMessagePrimary ? 0 : (a.style == BureauMessageCancel ? 2 : 1);
        NSInteger rb = b.style == BureauMessagePrimary ? 0 : (b.style == BureauMessageCancel ? 2 : 1);
        return [@(ra) compare:@(rb)];
    }];
    BOOL side = [self bureauCompact] && ordered.count == 2;
    _builtCompact = [self bureauCompact];
    _buttons.axis = side ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    _buttons.distribution = side ? UIStackViewDistributionFillEqually : UIStackViewDistributionFill;
    _buttons.alignment = UIStackViewAlignmentFill;
    _buttons.spacing = side ? 12 : 10;
    for (BureauMessageAction *action in (side ? ordered.reverseObjectEnumerator.allObjects : ordered)) {
        [_buttons addArrangedSubview:[self bureauButtonFor:action]];
    }
}

- (UIButton *)bureauButtonFor:(BureauMessageAction *)action {
    __weak BureauMessageCard *weakSelf = self;
    return BureauGlassButton(action.title, action.style, self.traitCollection, ^{
        [weakSelf bureauRun:action];
    });
}

#pragma mark Height and appearance

- (CGFloat)bureauMeasuredFit {
    // A custom detent does not count the bottom safe area: taken out of the height
    CGFloat safeBottom = self.view.safeAreaInsets.bottom;
    CGFloat bottom = MAX(safeBottom + 12, BureauMessageSide);
    CGFloat height = BureauMessageTop + _content.frame.size.height + BureauMessageGap + _buttons.frame.size.height + bottom;
    return ceil(height - safeBottom);
}

// Before it is on screen: laid out once at the width it will most likely have
- (CGFloat)bureauFitForTraits:(UITraitCollection *)traits {
    BOOL compact = traits.verticalSizeClass == UIUserInterfaceSizeClassCompact;
    if (_fit > 0 && (self.view.window != nil || compact == _compactHint)) {
        return _fit;
    }
    _compactHint = compact;
    _measuring = YES;
    [self loadViewIfNeeded];
    if (_builtCompact != [self bureauCompact]) {
        [self bureauBuildButtons];
        [self bureauApplyIconSize];
    }
    UIWindow *window = UIApplication.sharedApplication.delegate.window;
    CGFloat screen = window != nil ? window.bounds.size.width : 390;
    CGFloat width = screen;
    if (compact) {
        width = MIN(480, screen);
    } else if (@available(iOS 26.0, *)) {
        width = screen - 16;   // the sheet floats, inset from the edges
    }
    // Its frame is only set while it is not shown (the sheet sets it once on screen)
    if (self.view.window == nil || self.view.bounds.size.width < 1) {
        self.view.frame = CGRectMake(0, 0, width, 2000);
    }
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    _measuring = NO;
    return _fit > 0 ? _fit : 360;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat fit = [self bureauMeasuredFit];
    if (fabs(fit - _fit) <= 1) {
        return;
    }
    _fit = fit;
    if (_measuring || self.view.window == nil || self.isBeingDismissed) {
        return;
    }
    if (@available(iOS 16.0, *)) {
        UISheetPresentationController *sheet = self.sheetPresentationController;
        [sheet animateChanges:^{
            [sheet invalidateDetents];
        }];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection == nil || !self.isViewLoaded) {
        return;
    }
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self bureauApplyGlowColors];
    }
    BOOL sizeClass = self.traitCollection.verticalSizeClass != previousTraitCollection.verticalSizeClass;
    BOOL textSize = ![self.traitCollection.preferredContentSizeCategory isEqualToString:previousTraitCollection.preferredContentSizeCategory];
    if (sizeClass || textSize) {
        [self bureauBuildButtons];
        [self bureauApplyIconSize];
        [self.view setNeedsLayout];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _titleLabel);
}

#pragma mark Closing

// A button: the card leaves, then its action runs (it may show something else)
- (void)bureauRun:(BureauMessageAction *)action {
    if (_done) {
        return;
    }
    _done = YES;
    [self dismissViewControllerAnimated:YES completion:action.handler];
}

// What closing without a button means: the cancel button, or the only button
- (BureauMessageAction *)bureauCancelAction {
    BureauMessageAction *cancel = nil;
    for (BureauMessageAction *action in _actions) {
        if (action.style == BureauMessageCancel) {
            cancel = action;
        }
    }
    if (cancel == nil && _actions.count == 1) {
        cancel = _actions.firstObject;
    }
    return cancel;
}

- (BOOL)presentationControllerShouldDismiss:(UIPresentationController *)presentationController {
    return !self.modal;
}

// Swiped down: already gone, its cancel action runs
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (_done) {
        return;
    }
    _done = YES;
    BureauMessageAction *cancel = [self bureauCancelAction];
    if (cancel.handler != nil) {
        cancel.handler();
    }
}

// VoiceOver escape gesture: like the cancel button
- (BOOL)accessibilityPerformEscape {
    BureauMessageAction *cancel = [self bureauCancelAction];
    if (self.modal || cancel == nil || _done) {
        return NO;
    }
    [self bureauRun:cancel];
    return YES;
}

@end

// Réglages as an iOS sheet (inset grouped list, pop-up choices like the Settings app), saved
// at each change. Replaces the side panel of Moonlight, which slid the whole screen sideways.
#pragma mark - Accio PC: "Accès partout" (the page is implemented after the brick wall)

// What "Accès partout" is now, as its page and the settings row say it
typedef NS_ENUM(NSInteger, BureauRemoteState) {
    BureauRemoteStarting = 0,   // Tailscale starts, or looks for the PC (20 s)
    BureauRemoteSetup,          // never signed in on this iPhone
    BureauRemoteSigningIn,      // the page of Tailscale is open
    BureauRemoteActive,         // the relay reaches a PC
    BureauRemoteNoPC,           // signed in, no PC of the account answers
    BureauRemotePaused,         // paused on this iPhone, still signed in
    BureauRemoteRelogin,        // signed out by Tailscale (end of the login, or its console)
};

// Signed in to Tailscale once on this iPhone: a login asked again then is a "Reconnexion"
static NSString *const BUREAU_TS_SIGNED_KEY = @"MoonlightBureauTailscaleSignedIn";

// End of a Tailscale login (Unix seconds) as a day: "26 mai 2027", or "26 mai" in a sentence
static NSString *BureauExpiryDate(long long expiry) {
    static NSDateFormatter *format;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        format = [[NSDateFormatter alloc] init];
        format.locale = [NSLocale localeWithLocaleIdentifier:@"fr_FR"];
        format.dateStyle = NSDateFormatterLongStyle;
        format.timeStyle = NSDateFormatterNoStyle;
    });
    return [format stringFromDate:[NSDate dateWithTimeIntervalSince1970:expiry]];
}

static NSString *BureauExpiryDay(long long expiry) {
    static NSDateFormatter *format;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        format = [[NSDateFormatter alloc] init];
        format.locale = [NSLocale localeWithLocaleIdentifier:@"fr_FR"];
        format.dateFormat = [NSDateFormatter dateFormatFromTemplate:@"dMMMM" options:0 locale:format.locale];
    });
    return [format stringFromDate:[NSDate dateWithTimeIntervalSince1970:expiry]];
}

// Calendar days from today to that end: 0 today, 1 tomorrow (an end tomorrow morning is "Demain",
// even less than 24 h away), negative once past
static NSInteger BureauDaysUntil(long long expiry) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSDate *today = [calendar startOfDayForDate:[NSDate date]];
    NSDate *day = [calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:expiry]];
    return [calendar components:NSCalendarUnitDay fromDate:today toDate:day options:0].day;
}

static BureauRemoteState BureauRemoteStateNow(void) {
    MainFrameViewController *frame = BureauMainFrame;
    NSDictionary *ts = [frame bureauTailscaleStatus] ?: @{};
    NSString *state = [ts[@"state"] isKindOfClass:[NSString class]] ? ts[@"state"] : @"";
    if ([frame bureauSigningIn]) {
        return BureauRemoteSigningIn;
    }
    if ([state isEqualToString:@"NeedsLogin"]) {
        return [[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_TS_SIGNED_KEY] ? BureauRemoteRelogin : BureauRemoteSetup;
    }
    if ([ts[@"paused"] boolValue]) {
        return BureauRemotePaused;
    }
    if ([ts[@"forwarding"] boolValue]) {
        return BureauRemoteActive;
    }
    if ([state isEqualToString:@"Running"] && [frame bureauTailscaleRunningFor] > 20) {
        return BureauRemoteNoPC;
    }
    return BureauRemoteStarting;
}

// A change being applied (pause, reactivation, sign out), in a word; nil when none
static NSString *BureauRemoteGoalWord(void) {
    NSString *goal = BureauRemoteGoal;
    if (goal == nil) {
        return nil;
    }
    return [goal isEqualToString:@"on"] ? @"Réactivation…" : ([goal isEqualToString:@"off"] ? @"Mise en pause…" : @"Déconnexion…");
}

// The state in a word, for the settings row
static NSString *BureauRemoteWord(void) {
    NSString *goal = BureauRemoteGoalWord();
    if (goal != nil) {
        return goal;
    }
    switch (BureauRemoteStateNow()) {
        case BureauRemoteSetup:     return @"À configurer";
        case BureauRemoteSigningIn: return @"Connexion…";
        case BureauRemoteActive:    return @"Actif";
        case BureauRemoteNoPC:      return @"Aucun PC";
        case BureauRemotePaused:    return @"En pause";
        case BureauRemoteRelogin:   return @"Reconnexion";
        default:                    return @"Démarrage…";
    }
}

#pragma mark - Accio PC: "Écran du PC" (0.12.0-alpha)

// What the PC's screen does during a session, chosen per PC on this iPhone among the modes the PC
// says it can do; the PC applies it (companion, design doc 3.4). Until a PC says what it can do,
// only "Éteint" is offered: the virtual screen alone, which is what the phone profile does today.
// The identifiers are those of the messages planned with the PC (ecran.modes, ecran.choix).

static NSString *BureauHostKey(TemporaryHost *host);
static NSString *BureauDisplayName(TemporaryHost *host);

typedef NS_ENUM(NSInteger, BureauScreenMode) {
    BureauScreenModeOff = 0,  // "Éteint": the virtual screen alone, the PC's screen back on at the end
    BureauScreenModeSide,     // "Côte à côte": the iPhone's screen first, the PC's screen beside it
    BureauScreenModeSame,     // "Même image": the iPhone's desktop copied on the PC, black bands there
    BureauScreenModeAsIs,     // "Tel quel": the PC's screen as it is, whole or filling the iPhone
};
static const NSInteger BureauScreenModeCount = 4;
static NSString *const BUREAU_SCREEN_CHOICE_KEY = @"MoonlightBureauScreenChoice"; // PC key → identifier
static NSString *const BUREAU_SCREEN_FILL_KEY = @"MoonlightBureauScreenFill";     // PC key → "Plein écran"
static NSString *const BUREAU_SCREEN_MODES_KEY = @"MoonlightBureauScreenModes";   // PC key → what it can do
#if DEBUG
// Sample PCs of a simulator screenshot run (bureauCaptureIfAsked): Debug builds only
static NSArray<TemporaryHost *> *BureauCaptureHosts;
#endif

static NSString *BureauScreenModeId(BureauScreenMode mode) {
    switch (mode) {
        case BureauScreenModeSide: return @"cote";
        case BureauScreenModeSame: return @"meme";
        case BureauScreenModeAsIs: return @"telquel";
        default:                   return @"eteint";
    }
}

static NSString *BureauScreenModeName(BureauScreenMode mode) {
    switch (mode) {
        case BureauScreenModeSide: return @"Côte à côte";
        case BureauScreenModeSame: return @"Même image";
        case BureauScreenModeAsIs: return @"Tel quel";
        default:                   return @"Éteint";
    }
}

// Under the name of each choice: what it does to the screens
static NSString *BureauScreenModeEffect(BureauScreenMode mode, BOOL fill) {
    switch (mode) {
        case BureauScreenModeSide: return @"Autre partie du bureau";
        case BureauScreenModeSame: return @"Bandes noires sur le PC";
        case BureauScreenModeAsIs: return fill ? @"Recadré sur l'iPhone" : @"Bandes noires sur l'iPhone";
        default:                   return @"Rallumé à la fin";
    }
}

// What the PC said it can do: @{modes: @{identifier: @"ok" or a reason}, largeur, hauteur} (its
// screen); nil when it never said anything (no companion on that PC)
static NSDictionary *BureauScreenAbilities(NSString *key) {
    id abilities = key.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:BUREAU_SCREEN_MODES_KEY][key] : nil;
    return [abilities isKindOfClass:[NSDictionary class]] ? abilities : nil;
}

// nil when the PC can do it; otherwise what its tile says instead of the effect (empty: the PC has
// said nothing, the page says why once under the choices)
static NSString *BureauScreenUnavailable(NSString *key, BureauScreenMode mode) {
    NSDictionary *abilities = BureauScreenAbilities(key);
    if (abilities == nil) {
        return mode == BureauScreenModeOff ? nil : @"";
    }
    id modes = abilities[@"modes"];
    id state = [modes isKindOfClass:[NSDictionary class]] ? modes[BureauScreenModeId(mode)] : nil;
    if ([state isEqual:@"ok"]) {
        return nil;
    }
    if ([state isEqual:@"aucun_ecran"]) {
        return @"Aucun écran branché";
    }
    return @"Impossible sur ce PC";
}

// The choice kept for this PC, even if the PC cannot do it at the moment (a screen unplugged): it
// comes back when the PC can again
static BureauScreenMode BureauScreenStoredChoice(NSString *key) {
    id value = key.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:BUREAU_SCREEN_CHOICE_KEY][key] : nil;
    for (NSInteger mode = 0; mode < BureauScreenModeCount; mode++) {
        if ([value isEqual:BureauScreenModeId((BureauScreenMode)mode)]) {
            return (BureauScreenMode)mode;
        }
    }
    return BureauScreenModeOff;
}

// What this PC will do: the choice if the PC can, else "Éteint", else the first it can
static BureauScreenMode BureauScreenChoice(NSString *key) {
    BureauScreenMode stored = BureauScreenStoredChoice(key);
    if (BureauScreenUnavailable(key, stored) == nil) {
        return stored;
    }
    for (NSInteger mode = 0; mode < BureauScreenModeCount; mode++) {
        if (BureauScreenUnavailable(key, (BureauScreenMode)mode) == nil) {
            return (BureauScreenMode)mode;
        }
    }
    return BureauScreenModeOff;
}

static void BureauScreenSetChoice(NSString *key, BureauScreenMode mode) {
    if (key.length == 0) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *choices = [[defaults dictionaryForKey:BUREAU_SCREEN_CHOICE_KEY] mutableCopy] ?: [NSMutableDictionary dictionary];
    choices[key] = BureauScreenModeId(mode);
    [defaults setObject:choices forKey:BUREAU_SCREEN_CHOICE_KEY];
}

// Only capabilities received on the authenticated channel can enable screen modes.
static BOOL BureauScreenRememberModes(NSString *key, NSDictionary *message) {
    id version = message[@"version"], modes = message[@"modes"];
    if (!key.length || ![version isKindOfClass:NSNumber.class] || [version doubleValue] < 0 ||
        CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID() ||
        ![modes isKindOfClass:NSDictionary.class]) return NO;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *all = [[defaults dictionaryForKey:BUREAU_SCREEN_MODES_KEY] mutableCopy] ?: [NSMutableDictionary dictionary];
    if ([all[key][@"version"] unsignedLongLongValue] > [version unsignedLongLongValue]) return NO;
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    for (NSInteger mode = 0; mode < BureauScreenModeCount; mode++) {
        NSString *identifier = BureauScreenModeId((BureauScreenMode)mode);
        id state = modes[identifier];
        if (state && ![@[@"ok", @"impossible", @"aucun_ecran"] containsObject:state]) return NO;
        if (state) known[identifier] = state;
    }
    NSMutableDictionary *value = [@{@"modes":known, @"version":version} mutableCopy];
    for (NSString *dimension in @[@"largeur", @"hauteur"]) {
        id size = message[dimension];
        if ([size isKindOfClass:NSNumber.class] && [size intValue] > 0 && [size intValue] <= 32768)
            value[dimension] = size;
    }
    all[key] = value;
    [defaults setObject:all forKey:BUREAU_SCREEN_MODES_KEY];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"AccioScreenModesChanged" object:key];
    return YES;
}

static NSNumber *BureauScreenNextVersion(NSString *key) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *versions = [[defaults dictionaryForKey:@"AccioScreenChoiceVersions"] mutableCopy] ?: [NSMutableDictionary dictionary];
    uint64_t previous = [versions[key] unsignedLongLongValue];
    uint64_t now = (uint64_t)(NSDate.date.timeIntervalSince1970 * 1000);
    NSNumber *version = @(MAX(now, previous + 1));
    versions[key] = version;
    [defaults setObject:versions forKey:@"AccioScreenChoiceVersions"];
    return version;
}

// "Tel quel": "Plein écran" (the picture fills the iPhone, cut) rather than "Image entière"
static BOOL BureauScreenFill(NSString *key) {
    id value = key.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:BUREAU_SCREEN_FILL_KEY][key] : nil;
    return [value isKindOfClass:[NSNumber class]] && [value boolValue];
}

static void BureauScreenSetFill(NSString *key, BOOL fill) {
    if (key.length == 0) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *fills = [[defaults dictionaryForKey:BUREAU_SCREEN_FILL_KEY] mutableCopy] ?: [NSMutableDictionary dictionary];
    fills[key] = @(fill);
    [defaults setObject:fills forKey:BUREAU_SCREEN_FILL_KEY];
}

// Share of the PC's picture that "Plein écran" cuts (0 to 1): the shape of the PC's screen (16:9
// until the PC tells) against the part of the iPhone the picture takes ("Bords visibles" or
// "Écran entier", in the settings)
static CGFloat BureauScreenFillCut(NSString *key) {
    NSDictionary *abilities = BureauScreenAbilities(key);
    double width = [abilities[@"largeur"] respondsToSelector:@selector(doubleValue)] ? [abilities[@"largeur"] doubleValue] : 0;
    double height = [abilities[@"hauteur"] respondsToSelector:@selector(doubleValue)] ? [abilities[@"hauteur"] doubleValue] : 0;
    double pc = (width > 0 && height > 0) ? MAX(width, height) / MIN(width, height) : 16.0 / 9.0;
    TemporarySettings *settings = [[[DataManager alloc] init] getSettings];
    double a = [settings.width doubleValue];
    double b = [settings.height doubleValue];
    if (a <= 0 || b <= 0) {
        CGSize screen = [UIScreen mainScreen].nativeBounds.size;
        a = screen.width;
        b = screen.height;
    }
    double phone = MAX(a, b) / MAX(MIN(a, b), 1);
    return pc < phone ? 1 - pc / phone : 1 - phone / pc;
}

// The iPhone (left) and the PC's screen (right), drawn for one mode in a 200 x 94 space, the same
// geometry as the validated mockup. Colours of the palette (BureauPalette.h), light or dark.
@interface BureauScreenSceneView : UIView
@property (nonatomic) BureauScreenMode mode;
@property (nonatomic) BOOL fill;     // "Tel quel": "Plein écran"
@property (nonatomic) BOOL before;   // before a session: the PC's screen on, the iPhone dark
@property (nonatomic) BOOL glow;     // the chosen one: the light of the flame behind the iPhone
@end

@implementation BureauScreenSceneView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.contentMode = UIViewContentModeRedraw;
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
    }
    return self;
}

static void BureauSceneFill(CGContextRef ctx, CGRect rect, CGFloat radius, UIColor *color) {
    CGContextSetFillColorWithColor(ctx, color.CGColor);
    CGContextAddPath(ctx, [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius].CGPath);
    CGContextFillPath(ctx);
}

// The PC's desktop in a rectangle: wallpaper, a window, the taskbar. Proportional: the same picture
// drawn twice at the same shape is the same image.
static void BureauSceneDesk(CGContextRef ctx, CGRect r, BOOL window, CGFloat windowX, CGFloat windowWidth) {
    CGFloat x = r.origin.x, y = r.origin.y, w = r.size.width, h = r.size.height;
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, r);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    NSArray *colors = @[(id)BureauScreenWall1().CGColor, (id)BureauScreenWall2().CGColor];
    CGGradientRef wall = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
    CGContextDrawLinearGradient(ctx, wall, CGPointMake(x, y), CGPointMake(x + w, y + h),
                                kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(wall);
    CGColorSpaceRelease(space);
    CGContextSetFillColorWithColor(ctx, [BureauScreenWall1() colorWithAlphaComponent:0.35].CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(x + w * 0.8 - w * 0.5, y + h * 1.02 - h * 0.42, w, h * 0.84));
    if (window) {
        CGFloat wx = x + w * windowX, wy = y + h * 0.16, ww = w * windowWidth, wh = h * 0.58;
        CGFloat bar = MAX(wh * 0.13, 1.4);
        CGFloat corner = MAX(w * 0.012, 0.7);
        BureauSceneFill(ctx, CGRectMake(wx, wy, ww, wh), corner, BureauScreenWindow());
        BureauSceneFill(ctx, CGRectMake(wx, wy, ww, bar), corner, BureauScreenWindowBar());
        CGFloat lx = wx + ww * 0.1, lw = ww * 0.8, lh = MAX(wh * 0.055, 0.55);
        const CGFloat at[3] = {0.16, 0.32, 0.48};
        const CGFloat length[3] = {1, 0.72, 0.86};
        for (int i = 0; i < 3; i++) {
            BureauSceneFill(ctx, CGRectMake(lx, wy + bar + wh * at[i], lw * length[i], lh), lh / 2, BureauScreenWindowLine());
        }
    }
    CGFloat tb = h * 0.1, icon = tb * 0.5;
    CGContextSetFillColorWithColor(ctx, BureauScreenTaskbar().CGColor);
    CGContextFillRect(ctx, CGRectMake(x, y + h - tb, w, tb));
    const CGFloat slots[4] = {-1.5, -0.5, 0.5, 1.5};
    for (int i = 0; i < 4; i++) {
        BureauSceneFill(ctx, CGRectMake(x + w / 2 + slots[i] * icon * 1.7 - icon / 2, y + h - tb + (tb - icon) / 2, icon, icon),
                        icon * 0.3, BureauScreenTaskIcon());
    }
    CGContextRestoreGState(ctx);
}

// One window across both screens ("Côte à côte"): drawn in each screen's clip, it reads as one
static void BureauSceneBridgeWindow(CGContextRef ctx) {
    CGFloat wx = 58, wy = 30.5, ww = 64, wh = 19, bar = 2.6;
    BureauSceneFill(ctx, CGRectMake(wx, wy, ww, wh), 1, BureauScreenWindow());
    BureauSceneFill(ctx, CGRectMake(wx, wy, ww, bar), 1, BureauScreenWindowBar());
    const CGFloat at[3] = {3.4, 6.6, 9.8};
    const CGFloat length[3] = {1, 0.7, 0.85};
    for (int i = 0; i < 3; i++) {
        BureauSceneFill(ctx, CGRectMake(wx + 4, wy + bar + at[i], (ww - 8) * length[i], 1.1), 0.55, BureauScreenWindowLine());
    }
}

// A screen that is off: dark, with a faint reflection
static void BureauSceneOff(CGContextRef ctx, CGRect r) {
    CGContextSetFillColorWithColor(ctx, BureauScreenOff().CGColor);
    CGContextFillRect(ctx, r);
    CGFloat x = r.origin.x, y = r.origin.y, w = r.size.width, h = r.size.height;
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.065].CGColor);
    CGContextMoveToPoint(ctx, x + w * 0.52, y);
    CGContextAddLineToPoint(ctx, x + w * 0.72, y);
    CGContextAddLineToPoint(ctx, x + w * 0.38, y + h);
    CGContextAddLineToPoint(ctx, x + w * 0.18, y + h);
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGSize size = self.bounds.size;
    CGFloat k = MIN(size.width / 200.0, size.height / 94.0);
    if (k <= 0) {
        return;
    }
    // The colours follow this view's appearance (light or dark)
    [self.traitCollection performAsCurrentTraitCollection:^{
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx, (size.width - 200 * k) / 2, (size.height - 94 * k) / 2);
        CGContextScaleCTM(ctx, k, k);
        const CGRect phoneBody = CGRectMake(6, 20.23, 80.4, 40.54);
        const CGRect phone = CGRectMake(9.2, 23.43, 74, 34.14);
        const CGRect monitorBody = CGRectMake(91, 10, 103, 61);
        const CGRect monitor = CGRectMake(94.5, 13.5, 96, 54);
        const CGFloat iphoneShape = 2796.0 / 1290.0;
        const CGFloat pcShape = 16.0 / 9.0;
        UIColor *device = BureauScreenDevice();
        UIColor *line = BureauScreenDeviceLine();

        if (self.glow) {
            CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
            UIColor *glow = BureauScreenGlow();
            NSArray *colors = @[(id)[glow colorWithAlphaComponent:0.34].CGColor, (id)[glow colorWithAlphaComponent:0.08].CGColor,
                                (id)[glow colorWithAlphaComponent:0].CGColor];
            const CGFloat stops[3] = {0, 0.55, 1};
            CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, stops);
            CGPoint centre = CGPointMake(CGRectGetMidX(phone), CGRectGetMidY(phone));
            CGContextDrawRadialGradient(ctx, gradient, centre, 0, centre, 56, 0);
            CGGradientRelease(gradient);
            CGColorSpaceRelease(space);
        }

        // The PC's screen: stand, body, picture
        CGFloat neck = CGRectGetMidX(monitorBody);
        CGFloat base = CGRectGetMaxY(monitorBody);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);
        CGContextMoveToPoint(ctx, neck - 6.5, base - 1);
        CGContextAddLineToPoint(ctx, neck + 6.5, base - 1);
        CGContextAddLineToPoint(ctx, neck + 8.5, base + 10);
        CGContextAddLineToPoint(ctx, neck - 8.5, base + 10);
        CGContextClosePath(ctx);
        CGContextSetFillColorWithColor(ctx, device.CGColor);
        CGContextSetStrokeColorWithColor(ctx, line.CGColor);
        CGContextSetLineWidth(ctx, 1.3);
        CGContextDrawPath(ctx, kCGPathFillStroke);
        UIBezierPath *foot = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(neck - 20, base + 10, 40, 4) cornerRadius:2];
        CGContextAddPath(ctx, foot.CGPath);
        CGContextDrawPath(ctx, kCGPathFillStroke);
        CGContextAddPath(ctx, [UIBezierPath bezierPathWithRoundedRect:monitorBody cornerRadius:4].CGPath);
        CGContextSetLineWidth(ctx, 1.4);
        CGContextDrawPath(ctx, kCGPathFillStroke);

        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, [UIBezierPath bezierPathWithRoundedRect:monitor cornerRadius:1.4].CGPath);
        CGContextClip(ctx);
        if (self.before) {
            BureauSceneDesk(ctx, monitor, YES, 0.14, 0.46);
        } else {
            switch (self.mode) {
                case BureauScreenModeOff:
                    BureauSceneOff(ctx, monitor);
                    break;
                case BureauScreenModeSide:
                    BureauSceneDesk(ctx, monitor, YES, 0.50, 0.40);
                    BureauSceneBridgeWindow(ctx);
                    break;
                case BureauScreenModeSame: {
                    CGContextSetFillColorWithColor(ctx, UIColor.blackColor.CGColor);
                    CGContextFillRect(ctx, monitor);
                    CGFloat picture = monitor.size.width / iphoneShape;
                    BureauSceneDesk(ctx, CGRectMake(monitor.origin.x, monitor.origin.y + (monitor.size.height - picture) / 2,
                                                    monitor.size.width, picture), YES, 0.14, 0.46);
                    break;
                }
                case BureauScreenModeAsIs:
                    BureauSceneDesk(ctx, monitor, YES, 0.14, 0.46);
                    break;
            }
        }
        CGContextRestoreGState(ctx);

        // The iPhone, on its side
        CGContextAddPath(ctx, [UIBezierPath bezierPathWithRoundedRect:phoneBody cornerRadius:8.6].CGPath);
        CGContextSetFillColorWithColor(ctx, device.CGColor);
        CGContextDrawPath(ctx, kCGPathFillStroke);
        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, [UIBezierPath bezierPathWithRoundedRect:phone cornerRadius:5].CGPath);
        CGContextClip(ctx);
        if (self.before) {
            BureauSceneOff(ctx, phone);
        } else if (self.mode == BureauScreenModeAsIs) {
            if (self.fill) {
                CGFloat picture = phone.size.width / pcShape;
                BureauSceneDesk(ctx, CGRectMake(phone.origin.x, phone.origin.y - (picture - phone.size.height) / 2,
                                                phone.size.width, picture), YES, 0.14, 0.46);
            } else {
                CGContextSetFillColorWithColor(ctx, UIColor.blackColor.CGColor);
                CGContextFillRect(ctx, phone);
                CGFloat picture = phone.size.height * pcShape;
                BureauSceneDesk(ctx, CGRectMake(phone.origin.x + (phone.size.width - picture) / 2, phone.origin.y,
                                                picture, phone.size.height), YES, 0.14, 0.46);
            }
        } else if (self.mode == BureauScreenModeSide) {
            BureauSceneDesk(ctx, phone, NO, 0, 0);
            BureauSceneBridgeWindow(ctx);
        } else {
            BureauSceneDesk(ctx, phone, YES, 0.14, 0.46);
        }
        CGContextRestoreGState(ctx);
        BureauSceneFill(ctx, CGRectMake(phone.origin.x + 2.2, CGRectGetMidY(phone) - 4.6, 2.7, 9.2), 1.35, UIColor.blackColor);
        CGContextRestoreGState(ctx);
    }];
}
@end

// One choice: its scene on a stage, its name, what it does, and its check
@interface BureauScreenTile : UIControl
@property (nonatomic, readonly) BureauScreenMode mode;
@property (nonatomic, readonly) BureauScreenSceneView *scene;
@property (nonatomic, readonly) BOOL chosen;
@property (nonatomic, readonly, copy) NSString *reason;   // nil: possible
- (instancetype)initWithMode:(BureauScreenMode)mode;
- (void)bureauSetEffect:(NSString *)effect reason:(NSString *)reason;
- (void)bureauSetChosen:(BOOL)chosen animated:(BOOL)animated;
- (CGFloat)bureauHeightForWidth:(CGFloat)width;
- (void)bureauPlay;
@end

@implementation BureauScreenTile {
    UIView *_stage;
    UILabel *_name;
    UILabel *_effect;
    UIImageView *_check;
}

static const CGFloat BureauTilePad = 8;          // tile → stage
static const CGFloat BureauTileStageInset = 10;  // stage → scene, top and bottom
static const CGFloat BureauTileTextGap = 11;     // stage → name
static const CGFloat BureauTileBottom = 14;
static const CGFloat BureauTileTextLeft = 8;     // after the pad
static const CGFloat BureauTileCheckRight = 4;   // after the pad

// The corners of the list's cells: larger with Liquid Glass
static CGFloat BureauScreenTileCorner(void) {
    if (@available(iOS 26.0, *)) {
        return 24;
    }
    return 10;
}

- (instancetype)initWithMode:(BureauScreenMode)mode {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _mode = mode;
        self.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
        self.layer.cornerRadius = BureauScreenTileCorner();
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _stage = [[UIView alloc] init];
        _stage.userInteractionEnabled = NO;
        _stage.backgroundColor = BureauScreenStage();
        _stage.layer.cornerRadius = MAX(BureauScreenTileCorner() - BureauTilePad, 6);
        _stage.layer.cornerCurve = kCACornerCurveContinuous;
        _stage.clipsToBounds = YES;
        [self addSubview:_stage];
        _scene = [[BureauScreenSceneView alloc] init];
        _scene.mode = mode;
        [_stage addSubview:_scene];
        _name = [[UILabel alloc] init];
        _name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        _name.adjustsFontForContentSizeCategory = YES;
        _name.numberOfLines = 0;
        _name.text = BureauScreenModeName(mode);
        [self addSubview:_name];
        _effect = [[UILabel alloc] init];
        _effect.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _effect.adjustsFontForContentSizeCategory = YES;
        _effect.numberOfLines = 0;
        _effect.textColor = UIColor.secondaryLabelColor;
        [self addSubview:_effect];
        _check = [[UIImageView alloc] init];
        _check.contentMode = UIViewContentModeCenter;
        [self addSubview:_check];
        self.isAccessibilityElement = YES;
        [self bureauSetEffect:BureauScreenModeEffect(mode, NO) reason:nil];
        [self bureauApplyChosen];
    }
    return self;
}

- (void)bureauSetEffect:(NSString *)effect reason:(NSString *)reason {
    _reason = [reason copy];
    _effect.text = reason.length > 0 ? reason : effect;
    BOOL off = reason != nil;
    self.enabled = !off;
    _scene.alpha = off ? 0.38 : 1;
    _name.textColor = off ? UIColor.tertiaryLabelColor : UIColor.labelColor;
    _check.hidden = off;
    self.accessibilityLabel = _name.text;
    self.accessibilityValue = _effect.text;
    [self bureauApplyTraits];
    [self setNeedsLayout];
}

- (void)bureauApplyTraits {
    UIAccessibilityTraits traits = UIAccessibilityTraitButton;
    if (_chosen) {
        traits |= UIAccessibilityTraitSelected;
    }
    if (!self.enabled) {
        traits |= UIAccessibilityTraitNotEnabled;
    }
    self.accessibilityTraits = traits;
}

- (UIImage *)bureauCheckImage {
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleTitle2];
    if (_chosen) {
        UIImageSymbolConfiguration *colours = [UIImageSymbolConfiguration configurationWithPaletteColors:@[BureauOnAccent(), BureauAccent()]];
        return [UIImage systemImageNamed:@"checkmark.circle.fill" withConfiguration:[size configurationByApplyingConfiguration:colours]];
    }
    UIImageSymbolConfiguration *colours = [UIImageSymbolConfiguration configurationWithPaletteColors:@[UIColor.tertiaryLabelColor]];
    return [UIImage systemImageNamed:@"circle" withConfiguration:[size configurationByApplyingConfiguration:colours]];
}

- (void)bureauApplyChosen {
    _check.image = [self bureauCheckImage];
    self.layer.borderWidth = _chosen ? 2.5 : 0;
    self.layer.borderColor = [BureauAccent() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    _scene.glow = _chosen;
    [_scene setNeedsDisplay];
    [self bureauApplyTraits];
}

- (void)bureauSetChosen:(BOOL)chosen animated:(BOOL)animated {
    if (chosen == _chosen) {
        return;
    }
    CGFloat ring = self.layer.borderWidth;
    _chosen = chosen;
    if (!animated) {
        [self bureauApplyChosen];
        return;
    }
    // In this order: the check's block changes the glow, the scene's transition then starts from
    // what the scene still shows and fades into its redrawing
    [UIView transitionWithView:_check duration:BureauMotionQuick options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{
        [self bureauApplyChosen];
    } completion:nil];
    [UIView transitionWithView:_scene duration:BureauMotionQuick options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{
        [self->_scene setNeedsDisplay];
        [self->_scene.layer displayIfNeeded];
    } completion:nil];
    CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"borderWidth"];
    grow.fromValue = @(ring);
    grow.toValue = @(self.layer.borderWidth);
    grow.duration = BureauMotionQuick;
    grow.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.layer addAnimation:grow forKey:@"ring"];
}

// Just chosen: the scene plays its mode once, from before the session (the PC's screen on, the
// iPhone dark) to what the mode does. "Réduire les animations": nothing more than the check.
- (void)bureauPlay {
    if (UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    BureauScreenSceneView *before = [[BureauScreenSceneView alloc] initWithFrame:_scene.frame];
    before.mode = _mode;
    before.before = YES;
    [_stage addSubview:before];
    BureauFade(BureauMotionStandard, ^{
        before.alpha = 0;
    }, ^(BOOL finished) {
        [before removeFromSuperview];
    });
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    // CGColor and the symbol's colours do not follow the appearance by themselves
    self.layer.borderColor = [BureauAccent() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    _check.image = [self bureauCheckImage];
    [self setNeedsLayout];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    BureauSpring(highlighted ? BureauMotionPress : BureauMotionQuick, ^{
        if (still) {
            self.alpha = highlighted ? 0.7 : 1;
        } else {
            self.transform = highlighted ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity;
        }
    }, nil);
}

static CGFloat BureauTileSceneHeight(CGFloat width) {
    return floor(MIN((width - 2 * BureauTilePad - 12) * 94.0 / 200.0, 190));
}

- (CGFloat)bureauHeightForWidth:(CGFloat)width {
    CGFloat textWidth = [self bureauTextWidth:width];
    CGFloat name = [_name sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height;
    CGFloat effect = [_effect sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height;
    return ceil(BureauTilePad + BureauTileSceneHeight(width) + 2 * BureauTileStageInset + BureauTileTextGap + name + 1 + effect + BureauTileBottom);
}

- (CGFloat)bureauTextWidth:(CGFloat)width {
    CGSize check = _check.image.size;
    return MAX(width - 2 * BureauTilePad - BureauTileTextLeft - BureauTileCheckRight - check.width - 8, 40);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width;
    CGFloat scene = BureauTileSceneHeight(width);
    _stage.frame = CGRectMake(BureauTilePad, BureauTilePad, width - 2 * BureauTilePad, scene + 2 * BureauTileStageInset);
    CGFloat sceneWidth = MIN(_stage.bounds.size.width - 12, ceil(scene * 200.0 / 94.0));
    _scene.frame = CGRectMake(floor((_stage.bounds.size.width - sceneWidth) / 2), BureauTileStageInset, sceneWidth, scene);
    CGFloat textWidth = [self bureauTextWidth:width];
    CGFloat x = BureauTilePad + BureauTileTextLeft;
    CGFloat y = CGRectGetMaxY(_stage.frame) + BureauTileTextGap;
    CGFloat nameHeight = [_name sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height;
    _name.frame = CGRectMake(x, y, textWidth, nameHeight);
    CGFloat effectHeight = [_effect sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height;
    _effect.frame = CGRectMake(x, CGRectGetMaxY(_name.frame) + 1, textWidth, effectHeight);
    // The check sits on the first line of the name
    CGSize check = _check.image.size;
    CGFloat line = _name.font.lineHeight;
    _check.frame = CGRectMake(width - BureauTilePad - BureauTileCheckRight - check.width, y + floor((line - check.height) / 2),
                              check.width, check.height);
    for (UIView *view in _stage.subviews) {
        if (view != _scene) {
            view.frame = _scene.frame;
        }
    }
}
@end

// The four choices: two by row, four on a wide screen; one by row with very large text
@interface BureauScreenGrid : UIView
@property (nonatomic, readonly) NSArray<BureauScreenTile *> *tiles;
- (CGFloat)bureauHeightForWidth:(CGFloat)width;
@end

@implementation BureauScreenGrid

static const CGFloat BureauGridGap = 12;

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        NSMutableArray *tiles = [NSMutableArray array];
        for (NSInteger mode = 0; mode < BureauScreenModeCount; mode++) {
            BureauScreenTile *tile = [[BureauScreenTile alloc] initWithMode:(BureauScreenMode)mode];
            [self addSubview:tile];
            [tiles addObject:tile];
        }
        _tiles = tiles;
    }
    return self;
}

- (NSInteger)bureauColumnsForWidth:(CGFloat)width {
    // Measured before the cell is on screen too: the app's text size then
    UIContentSizeCategory category = self.traitCollection.preferredContentSizeCategory;
    if ([category isEqualToString:UIContentSizeCategoryUnspecified]) {
        category = UIApplication.sharedApplication.preferredContentSizeCategory;
    }
    if (UIContentSizeCategoryIsAccessibilityCategory(category)) {
        return width >= 600 ? 2 : 1;
    }
    return width >= 4 * 170 + 3 * BureauGridGap ? 4 : 2;
}

- (CGFloat)bureauTileWidthFor:(CGFloat)width columns:(NSInteger)columns {
    CGFloat scale = self.traitCollection.displayScale > 0 ? self.traitCollection.displayScale : 3;
    return floor((width - (columns - 1) * BureauGridGap) / columns * scale) / scale;
}

// Rows of tiles, each as tall as its tallest tile
- (CGFloat)bureauLayoutWidth:(CGFloat)width apply:(BOOL)apply {
    NSUInteger columns = (NSUInteger)[self bureauColumnsForWidth:width];
    CGFloat tile = [self bureauTileWidthFor:width columns:(NSInteger)columns];
    CGFloat y = 0;
    for (NSUInteger start = 0; start < _tiles.count; start += columns) {
        NSUInteger end = MIN(start + columns, _tiles.count);
        CGFloat row = 0;
        for (NSUInteger i = start; i < end; i++) {
            row = MAX(row, [_tiles[i] bureauHeightForWidth:tile]);
        }
        if (apply) {
            for (NSUInteger i = start; i < end; i++) {
                CGFloat x = (CGFloat)(i - start) * (tile + BureauGridGap);
                // The last column takes what rounding left, so both edges line up with the list
                CGFloat w = (i - start == columns - 1) ? width - x : tile;
                _tiles[i].bounds = CGRectMake(0, 0, w, row);
                _tiles[i].center = CGPointMake(x + w / 2, y + row / 2);
            }
        }
        y += row + BureauGridGap;
    }
    return MAX(y - BureauGridGap, 0);
}

- (CGFloat)bureauHeightForWidth:(CGFloat)width {
    return [self bureauLayoutWidth:width apply:NO];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self bureauLayoutWidth:self.bounds.size.width apply:YES];
}
@end

// A table cell that holds the grid, as tall as the grid at the cell's width
@interface BureauScreenGridCell : UITableViewCell
@property (nonatomic, readonly) BureauScreenGrid *grid;
@end

@implementation BureauScreenGridCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _grid = [[BureauScreenGrid alloc] init];
        [self.contentView addSubview:_grid];
        self.isAccessibilityElement = NO;
    }
    return self;
}

- (CGSize)systemLayoutSizeFittingSize:(CGSize)targetSize withHorizontalFittingPriority:(UILayoutPriority)horizontalFittingPriority
                verticalFittingPriority:(UILayoutPriority)verticalFittingPriority {
    return CGSizeMake(targetSize.width, [_grid bureauHeightForWidth:targetSize.width]);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _grid.frame = self.contentView.bounds;
}

- (NSArray *)accessibilityElements {
    return _grid.tiles;
}
@end

@interface BureauScreenViewController : UITableViewController
- (instancetype)initWithHost:(TemporaryHost *)host showName:(BOOL)showName;
@end

@implementation BureauScreenViewController {
    TemporaryHost *_host;
    NSString *_key;
    BOOL _showName;
    BureauScreenGridCell *_gridCell;   // kept: the tiles keep their state and their animations
    UITableViewCell *_fillCell;
    UISegmentedControl *_fill;
    CGFloat _laidWidth;
}

- (instancetype)initWithHost:(TemporaryHost *)host showName:(BOOL)showName {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _host = host;
        _key = BureauHostKey(host);
        _showName = showName;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Écran du PC";
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 420;
    _gridCell = [[BureauScreenGridCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    for (BureauScreenTile *tile in _gridCell.grid.tiles) {
        [tile addTarget:self action:@selector(bureauTileTapped:) forControlEvents:UIControlEventTouchUpInside];
    }
    _fillCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    _fillCell.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
    _fillCell.selectionStyle = UITableViewCellSelectionStyleNone;
    _fill = [[UISegmentedControl alloc] initWithItems:@[@"Image entière", @"Plein écran"]];
    _fill.translatesAutoresizingMaskIntoConstraints = NO;
    [_fill addTarget:self action:@selector(bureauFillChanged) forControlEvents:UIControlEventValueChanged];
    [_fillCell.contentView addSubview:_fill];
    [NSLayoutConstraint activateConstraints:@[
        [_fill.leadingAnchor constraintEqualToAnchor:_fillCell.contentView.leadingAnchor],
        [_fill.trailingAnchor constraintEqualToAnchor:_fillCell.contentView.trailingAnchor],
        [_fill.topAnchor constraintEqualToAnchor:_fillCell.contentView.topAnchor],
        [_fill.bottomAnchor constraintEqualToAnchor:_fillCell.contentView.bottomAnchor],
    ]];
    [self bureauRefresh:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauModesChanged:)
                                                 name:@"AccioScreenModesChanged" object:nil];
    [self bureauRefresh:NO];
    [self.tableView reloadData];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"AccioScreenModesChanged" object:nil];
}

- (void)bureauModesChanged:(NSNotification *)notification {
    if (![notification.object isEqual:_key]) return;
    [self bureauRefresh:NO];
    [self.tableView reloadData];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    BureauDiagEvent(@"screen_page", @{@"mode": BureauScreenModeId(BureauScreenChoice(_key)),
                                      @"pc": @(BureauScreenAbilities(_key) != nil)});
}

// A new width (rotation, sheet) or a new text size: the grid takes its new height
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (fabs(width - _laidWidth) > 0.5) {
        _laidWidth = width;
        [self bureauResize];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (![previousTraitCollection.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [_gridCell.grid setNeedsLayout];
        [self bureauResize];
    }
}

- (void)bureauResize {
    [UIView performWithoutAnimation:^{
        [self.tableView beginUpdates];
        [self.tableView endUpdates];
    }];
}

- (BOOL)bureauShowsFill {
    return BureauScreenChoice(_key) == BureauScreenModeAsIs && lround(BureauScreenFillCut(_key) * 100) >= 1;
}

- (void)bureauRefresh:(BOOL)animated {
    BureauScreenMode chosen = BureauScreenChoice(_key);
    BOOL fill = BureauScreenFill(_key);
    for (BureauScreenTile *tile in _gridCell.grid.tiles) {
        [tile bureauSetEffect:BureauScreenModeEffect(tile.mode, fill) reason:BureauScreenUnavailable(_key, tile.mode)];
        tile.scene.fill = fill;
        [tile.scene setNeedsDisplay];
        [tile bureauSetChosen:tile.mode == chosen animated:animated];
    }
    _fill.selectedSegmentIndex = fill ? 1 : 0;
    [_gridCell.grid setNeedsLayout];
}

- (void)bureauTileTapped:(BureauScreenTile *)tile {
    if (tile.reason != nil || tile.mode == BureauScreenChoice(_key)) {
        return;
    }
    BOOL fillBefore = [self bureauShowsFill];
    BureauScreenSetChoice(_key, tile.mode);
    BureauHaptic(BureauHapticSelection);
    BureauDiagEvent(@"screen_choice", @{@"mode": BureauScreenModeId(tile.mode)});
    [self bureauRefresh:YES];
    [tile bureauPlay];
    BOOL fillNow = [self bureauShowsFill];
    if (fillNow != fillBefore) {
        [self.tableView performBatchUpdates:^{
            NSIndexSet *section = [NSIndexSet indexSetWithIndex:1];
            if (fillNow) {
                [self.tableView insertSections:section withRowAnimation:UITableViewRowAnimationFade];
            } else {
                [self.tableView deleteSections:section withRowAnimation:UITableViewRowAnimationFade];
            }
        } completion:nil];
    }
    [self bureauTellIfSessionOpen];
}

- (void)bureauFillChanged {
    BOOL fill = _fill.selectedSegmentIndex == 1;
    BureauScreenSetFill(_key, fill);
    BureauDiagEvent(@"screen_fill", @{@"fill": @(fill)});
    [UIView transitionWithView:_gridCell.grid duration:BureauMotionQuick options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{
        [self bureauRefresh:NO];
        [self->_gridCell.grid layoutIfNeeded];
    } completion:nil];
    // The effect of "Tel quel" may take one line more or less
    [self.tableView beginUpdates];
    [self.tableView endUpdates];
    [self bureauTellIfSessionOpen];
}

// The PC sets its screen when a session starts: a session open on it keeps what it has
- (void)bureauTellIfSessionOpen {
    if (_host.currentGame.length > 0 && ![_host.currentGame isEqualToString:@"0"]) {
        [MainFrameViewController bureauShowDone:@"À la prochaine session"];
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return [self bureauShowsFill] ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) {
        return @"Sur l'iPhone";
    }
    return _showName ? BureauDisplayName(_host) : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) {
        long cut = lround(BureauScreenFillCut(_key) * 100);
        return [NSString stringWithFormat:@"Plein écran coupe %ld %% de l'image ; la vue suit la souris.", cut];
    }
    return BureauScreenAbilities(_key) == nil ? @"Les autres choix demandent Accio PC sur ce PC." : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 0 ? _gridCell : _fillCell;
}
@end

@interface BureauRemoteViewController : UIViewController
@property (nonatomic) BOOL bureauAlone;        // a sheet of its own (not pushed from the settings)
@property (nonatomic) BOOL bureauFirstLaunch;  // first launch: "Plus tard" under the button
@end

@interface BureauSettingsViewController : UITableViewController
@end

@implementation BureauSettingsViewController {
    TemporarySettings *_s;
    NSArray<NSDictionary *> *_sections;
    id _remoteObserver;
}

- (void)dealloc {
    if (_remoteObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:_remoteObserver];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Réglages";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"OK" style:UIBarButtonItemStyleDone
                                                                             target:self action:@selector(bureauClose)];
    _s = [[[DataManager alloc] init] getSettings];
    [self bureauBuild];
    __weak typeof(self) weakSelf = self;
    _remoteObserver = [[NSNotificationCenter defaultCenter] addObserverForName:@"MoonlightBureauRemoteChanged" object:nil
                                                                          queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        [weakSelf bureauBuild];
        [weakSelf.tableView reloadData];
    }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bureauBuild];
    [self.tableView reloadData];
}

- (void)bureauClose {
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

- (void)bureauOpenRemotePage {
    BureauRemoteViewController *page = [[BureauRemoteViewController alloc] init];
    [self.navigationController pushViewController:page animated:YES];
}

- (void)bureauOpenScreenPageFor:(TemporaryHost *)host showName:(BOOL)showName {
    BureauScreenViewController *page = [[BureauScreenViewController alloc] initWithHost:host showName:showName];
    [self.navigationController pushViewController:page animated:YES];
}

// Closed (OK or swiped down): a change of "Accès partout" made here shows on the list now
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauSettingsClosed" object:nil];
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
    // Accès partout: one row with its state in a word; the switch, the account and signing out
    // are on its page (0.8.0-alpha)
    NSArray *remoteRows = @[@{@"t": @"Accès partout", @"k": @"value", @"val": BureauRemoteWord(),
                              @"run": BureauCopy(^{ [weakSelf bureauOpenRemotePage]; })}];

    _sections = @[
        @{@"r": @[
              @{@"t": @"Apparence", @"k": @"menu",
                @"o": @[@[@"Comme l'iPhone", @0], @[@"Claire", @1], @[@"Sombre", @2]],
                @"v": @([[NSUserDefaults standardUserDefaults] integerForKey:BUREAU_APPEARANCE_KEY]),
                @"set": BureauCopy(^(NSNumber *v) {
                    [[NSUserDefaults standardUserDefaults] setInteger:[v integerValue] forKey:BUREAU_APPEARANCE_KEY];
                    BureauApplyAppearance();
                })},
          ]},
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
        @{@"h": @"Accès partout",
          @"f": @"Par Tailscale.",
          @"r": remoteRows},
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
    // Écran du PC (0.12.0-alpha), after "Image": one row per paired PC, its name and its mode in a word
    NSArray<TemporaryHost *> *pcs = [MainFrameViewController bureauPairedHosts];
    if (pcs.count > 0) {
        NSMutableArray *screenRows = [NSMutableArray array];
        BOOL several = pcs.count > 1;
        for (TemporaryHost *host in pcs) {
            [screenRows addObject:@{@"t": BureauDisplayName(host), @"k": @"value",
                                    @"val": BureauScreenModeName(BureauScreenChoice(BureauHostKey(host))),
                                    @"run": BureauCopy(^{ [weakSelf bureauOpenScreenPageFor:host showName:several]; })}];
        }
        NSMutableArray *sections = [_sections mutableCopy];
        [sections insertObject:@{@"h": @"Écran du PC", @"r": screenRows} atIndex:2];
        _sections = sections;
    }
    // Mode Jeu (iOS 18 and later). iOS turns it on by itself at each launch (Accio PC declares
    // itself a game: LSSupportsGameMode, GCSupportsGameMode, games category) and no app can switch
    // it or read it. The row says who manages it, when to keep it, and where to switch it.
    if (@available(iOS 18.0, *)) {
        NSMutableArray *sections = [_sections mutableCopy];
        NSUInteger remote = [sections indexOfObjectPassingTest:^BOOL(NSDictionary *section, NSUInteger index, BOOL *stop) {
            return [section[@"h"] isEqualToString:@"Accès partout"];
        }];
        [sections insertObject:@{@"h": @"Mode Jeu",
                                 @"f": @"Fréquence Bluetooth doublée : manettes et AirPods plus réactifs.",
                                 @"r": @[@{@"t": @"Mode Jeu", @"k": @"value", @"val": @"Géré par iOS",
                                           @"run": BureauCopy(^{ [weakSelf bureauExplainGameMode]; })}]}
                       atIndex:(remote == NSNotFound ? sections.count : remote)];
        _sections = sections;
    }
}

- (void)bureauExplainGameMode {
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Mode Jeu"
        message:@"iOS l'allume à chaque ouverture. Pour jouer, garde-le : manettes et AirPods répondent plus vite. Pour le bureau seul, éteins-le : centre de contrôle, « Incrustation dans les jeux », puis Commandes › Mode Jeu. iOS retient ce choix."];
    card.symbol = @"gamecontroller";
    [card addButton:@"OK" style:BureauMessageCancel handler:nil];
    BureauPresentMessage(self, card, 0, BureauHapticNone);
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
        // Very large text: the value beside the title left it a letter wide (captures of 0.12.0-alpha).
        // The value goes under the title, in the accent, and the whole row opens the menu.
        if (UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) {
            NSString *current = nil;
            for (NSArray *option in row[@"o"]) {
                if ([option[1] isEqual:row[@"v"]]) {
                    current = option[0];
                }
            }
            content = [UIListContentConfiguration subtitleCellConfiguration];
            content.text = row[@"t"];
            content.secondaryText = current;
            content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            content.secondaryTextProperties.color = BureauAccent();
            UIButton *whole = [UIButton buttonWithType:UIButtonTypeSystem];
            whole.translatesAutoresizingMaskIntoConstraints = NO;
            whole.menu = [UIMenu menuWithChildren:actions];
            whole.showsMenuAsPrimaryAction = YES;
            whole.accessibilityLabel = row[@"t"];
            whole.accessibilityValue = current;
            whole.accessibilityHint = @"Choisir une valeur";
            cell.contentConfiguration = content;
            [cell.contentView addSubview:whole];
            [NSLayoutConstraint activateConstraints:@[
                [whole.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
                [whole.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
                [whole.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
                [whole.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            ]];
            return cell;
        }
        UIButtonConfiguration *conf = [UIButtonConfiguration plainButtonConfiguration];
        // The pop-up arrows of iOS 16 and later; drawn by hand on iOS 15 (the property does not exist
        // there: the settings sheet would crash)
        if (@available(iOS 16.0, *)) {
            conf.indicator = UIButtonConfigurationIndicatorPopup;
        } else {
            conf.image = [UIImage systemImageNamed:@"chevron.up.chevron.down"
                                 withConfiguration:[UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleSmall]];
            conf.imagePlacement = NSDirectionalRectEdgeTrailing;
            conf.imagePadding = 4;
        }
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
        toggle.onTintColor = BureauAccent();
        toggle.on = [row[@"v"] boolValue];
        toggle.enabled = ![row[@"off"] boolValue];
        void (^set)(NSNumber *) = row[@"set"];
        __weak typeof(self) weakSelf = self;
        __weak UISwitch *weakToggle = toggle;
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *a) {
            set(@(weakToggle.on));
            [weakSelf bureauChanged];
        }] forControlEvents:UIControlEventValueChanged];
        if ([row[@"busy"] boolValue]) {
            // The chosen position stays visible, the spinner says it is being applied
            UIView *spinner = [self bureauSpinner];
            UIStackView *pair = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, toggle]];
            pair.axis = UILayoutConstraintAxisHorizontal;
            pair.alignment = UIStackViewAlignmentCenter;
            pair.spacing = 10;
            CGSize toggleSize = [toggle sizeThatFits:CGSizeZero];
            CGSize spinnerSize = spinner.intrinsicContentSize;
            pair.frame = CGRectMake(0, 0, spinnerSize.width + 10 + toggleSize.width, MAX(spinnerSize.height, toggleSize.height));
            cell.accessoryView = pair;
            cell.accessibilityValue = toggle.on ? @"Activation en cours" : @"Mise en pause en cours";
        } else {
            cell.accessoryView = toggle;
        }
    } else if ([kind isEqualToString:@"action"]) {
        BOOL off = [row[@"off"] boolValue];
        content.textProperties.color = off ? UIColor.tertiaryLabelColor
            : ([row[@"red"] boolValue] ? UIColor.systemRedColor : self.view.tintColor);
        cell.selectionStyle = off ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
        if ([row[@"busy"] boolValue]) {
            cell.accessoryView = [self bureauSpinner];
            cell.accessibilityValue = @"En cours";
        }
    } else if ([kind isEqualToString:@"value"]) {
        content.secondaryText = row[@"val"];
        BOOL acts = row[@"run"] != nil;
        cell.accessoryType = acts ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        cell.selectionStyle = acts ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = _sections[indexPath.section][@"r"][indexPath.row];
    void (^run)(void) = row[@"run"];
    if (run != nil && ![row[@"off"] boolValue]) {
        run();
    }
}

- (UIView *)bureauSpinner {
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    return spinner;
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
        [UIView animateWithDuration:(duration > 0 ? BureauMotionMedium : 0) animations:^{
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
        [UIView animateWithDuration:(duration > 0 ? BureauMotionMedium : 0) animations:^{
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

// Pull to refresh (0.5.0-alpha; its fire 0.5.1-alpha). The ring fills with the pull while the fire
// of the icon builds inside it, each frame a function of the pull alone, so it builds and comes
// undone with the finger, at any speed: an ember glows, the flame rises out of it and warms from
// ember green to flame green, its light core opens last, a halo comes up behind. Held still, what is
// built lives: it flickers and sways from its base, the halo breathes. Full: it flares, with a light
// haptic. While the PCs are looked for, an arc turns around it. Then it goes out in the reverse
// order, a wisp of smoke rising, and the list closes.
@interface BureauRefreshRing : UIView
- (void)bureauSetProgress:(CGFloat)progress;
- (void)bureauSetArmed:(BOOL)armed;
- (void)bureauStartSpinning;
- (void)bureauExtinguishThen:(void (^)(void))done;
- (void)bureauResetToRest;
@end

// 0 before a, 1 after b, smooth in between
static CGFloat BureauSmoothStep(CGFloat a, CGFloat b, CGFloat x) {
    CGFloat t = MAX(0, MIN(1, (x - a) / (b - a)));
    return t * t * (3 - 2 * t);
}

static const CGFloat BureauRingFlameBaseY = 23.6;   // base of the 14 pt flame in the 32 pt ring
static const CFTimeInterval BureauRingOutDuration = 0.55;

@implementation BureauRefreshRing {
    CAShapeLayer *_track;
    CAShapeLayer *_arc;
    CALayer *_hearth;           // the whole fire, flares when the ring is full
    CALayer *_glowHolder;       // breathes
    CAGradientLayer *_glow;     // halo behind the flame
    CAShapeLayer *_ember;       // where the flame rises from
    CALayer *_life;             // flickers and sways around the base of the flame
    CAShapeLayer *_flame;
    CAShapeLayer *_core;
    CGFloat _emberRGBA[4];
    CGFloat _flameRGBA[4];
    CGFloat _phase;
    BOOL _armed;
    CADisplayLink *_outLink;
    CFTimeInterval _outStart;
    BOOL _smoked;
    void (^_outDone)(void);
}

// A layer of the ring's size whose transforms happen around the base of the flame
static void BureauRingPinToBase(CALayer *layer) {
    layer.bounds = CGRectMake(0, 0, 32, 32);
    layer.anchorPoint = CGPointMake(0.5, BureauRingFlameBaseY / 32);
    layer.position = CGPointMake(16, BureauRingFlameBaseY);
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:CGRectMake(0, 0, 32, 32)];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(16, 16) radius:13.5
                                                          startAngle:-M_PI_2 endAngle:-M_PI_2 + 2 * M_PI clockwise:YES];
        _track = [CAShapeLayer layer];
        _arc = [CAShapeLayer layer];
        for (CAShapeLayer *ring in @[_track, _arc]) {
            ring.frame = CGRectMake(0, 0, 32, 32);
            ring.path = circle.CGPath;
            ring.fillColor = UIColor.clearColor.CGColor;
            ring.lineWidth = 3;
            ring.lineCap = kCALineCapRound;
            [self.layer addSublayer:ring];
        }
        _arc.strokeEnd = 0;

        CGPoint base = CGPointMake(16, BureauRingFlameBaseY);
        CGFloat scale = 14.0 / 410.0;   // the icon's flame is 410 units high: 14 pt here
        _hearth = [CALayer layer];
        BureauRingPinToBase(_hearth);
        _glowHolder = [CALayer layer];
        _glowHolder.frame = CGRectMake(0, 0, 32, 32);
        _glow = [CAGradientLayer layer];
        _glow.type = kCAGradientLayerRadial;
        _glow.frame = CGRectMake(4, 5, 24, 24);   // centred on the middle of the flame
        _glow.startPoint = CGPointMake(0.5, 0.5);
        _glow.endPoint = CGPointMake(1, 1);
        [_glowHolder addSublayer:_glow];
        _ember = [CAShapeLayer layer];
        BureauRingPinToBase(_ember);
        _ember.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(11, base.y - 1.4, 10, 3.2)].CGPath;
        _life = [CALayer layer];
        BureauRingPinToBase(_life);
        _flame = [CAShapeLayer layer];
        _core = [CAShapeLayer layer];
        BureauRingPinToBase(_flame);
        BureauRingPinToBase(_core);
        _flame.path = BureauFlameAt(base, scale, NO).CGPath;
        _core.path = BureauFlameAt(base, scale, YES).CGPath;
        [_life addSublayer:_flame];
        [_life addSublayer:_core];
        [_hearth addSublayer:_glowHolder];
        [_hearth addSublayer:_ember];
        [_hearth addSublayer:_life];
        [self.layer addSublayer:_hearth];
        [self bureauApplyColors];
        [self bureauApplyPhase:0];
    }
    return self;
}

- (void)bureauApplyColors {
    UITraitCollection *traits = self.traitCollection;
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *ember = dark ? BureauListSearchDark() : BureauListSearchLight();
    UIColor *flame = dark ? BureauListFlameDark() : BureauListFlameLight();
    [ember getRed:&_emberRGBA[0] green:&_emberRGBA[1] blue:&_emberRGBA[2] alpha:&_emberRGBA[3]];
    [flame getRed:&_flameRGBA[0] green:&_flameRGBA[1] blue:&_flameRGBA[2] alpha:&_flameRGBA[3]];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _track.strokeColor = [UIColor.quaternaryLabelColor resolvedColorWithTraitCollection:traits].CGColor;
    _arc.strokeColor = [BureauAccent() resolvedColorWithTraitCollection:traits].CGColor;
    _ember.fillColor = ember.CGColor;
    _core.fillColor = (dark ? BureauListCoreDark() : BureauListCoreLight()).CGColor;
    _glow.colors = @[(id)[flame colorWithAlphaComponent:(dark ? 0.42 : 0.26)].CGColor,
                     (id)[flame colorWithAlphaComponent:0].CGColor];
    [CATransaction commit];
    [self bureauApplyPhase:_phase];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self bureauApplyColors];
}

// The fire at a point of its growth (0: nothing, 1: full), the same way up and down
- (void)bureauApplyPhase:(CGFloat)p {
    _phase = p;
    // Spread over the whole pull: ember first, the flame grows steadily to its size near the
    // end, the core opens over the last 40 %
    CGFloat ember = BureauSmoothStep(0.06, 0.30, p);
    CGFloat grow = BureauSmoothStep(0.22, 0.92, p);
    CGFloat core = BureauSmoothStep(0.60, 1.0, p);
    CGFloat halo = BureauSmoothStep(0.35, 1.0, p);
    CGFloat warm = BureauSmoothStep(0.30, 0.95, p);
    // A young flame reaches up, thin, then settles into its shape
    CGFloat reach = sin(M_PI * grow);
    CGFloat sy = MAX(0.001, grow * (1 + 0.10 * reach));
    CGFloat sx = MAX(0.001, pow(grow, 0.85) * (1 - 0.06 * reach));
    CGFloat emberScale = 0.55 + 0.45 * ember;
    CGFloat coreScale = MAX(0.001, core);
    CGFloat haloScale = 0.7 + 0.3 * halo;
    UIColor *fill = [UIColor colorWithRed:_emberRGBA[0] + (_flameRGBA[0] - _emberRGBA[0]) * warm
                                    green:_emberRGBA[1] + (_flameRGBA[1] - _emberRGBA[1]) * warm
                                     blue:_emberRGBA[2] + (_flameRGBA[2] - _emberRGBA[2]) * warm
                                    alpha:1];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ember.opacity = ember * (1 - 0.65 * BureauSmoothStep(0.55, 0.95, p));
    _ember.transform = CATransform3DMakeScale(emberScale, emberScale, 1);
    _flame.transform = CATransform3DMakeScale(sx, sy, 1);
    _flame.opacity = BureauSmoothStep(0.22, 0.34, p);
    _flame.fillColor = fill.CGColor;
    _core.transform = CATransform3DMakeScale(coreScale, coreScale, 1);
    _core.opacity = core;
    _glow.opacity = halo;
    _glow.transform = CATransform3DMakeScale(haloScale, haloScale, 1);
    [CATransaction commit];
}

// What is built lives while it waits: flicker and sway from the base, breathing halo (as the fire of
// a PC's card: 1.6 s). Nothing of it with Reduce Motion.
- (void)bureauStartLife {
    if (UIAccessibilityIsReduceMotionEnabled() || [_life animationForKey:@"vacillement"] != nil) {
        return;
    }
    CAKeyframeAnimation *flicker = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
    flicker.values = @[@1, @1.05, @0.97, @1.03, @1];
    flicker.duration = 1.6;
    flicker.repeatCount = HUGE_VALF;
    flicker.calculationMode = kCAAnimationCubic;
    flicker.removedOnCompletion = NO;
    [_life addAnimation:flicker forKey:@"vacillement"];
    CAKeyframeAnimation *sway = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
    sway.values = @[@0, @0.035, @(-0.025), @0.02, @0];
    sway.duration = 2.3;
    sway.repeatCount = HUGE_VALF;
    sway.calculationMode = kCAAnimationCubic;
    sway.removedOnCompletion = NO;
    [_life addAnimation:sway forKey:@"balancement"];
    CABasicAnimation *breath = [CABasicAnimation animationWithKeyPath:@"opacity"];
    breath.fromValue = @1;
    breath.toValue = @0.72;
    breath.duration = 1.1;
    breath.autoreverses = YES;
    breath.repeatCount = HUGE_VALF;
    breath.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    breath.removedOnCompletion = NO;
    [_glowHolder addAnimation:breath forKey:@"respiration"];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window != nil) {
        [self bureauStartLife];
    }
}

// Follows the finger: no animation of its own
- (void)bureauSetProgress:(CGFloat)progress {
    CGFloat p = MAX(0, MIN(1, progress));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _arc.strokeEnd = p;
    [CATransaction commit];
    [self bureauApplyPhase:p];
    if (p > 0.2) {
        [self bureauStartLife];   // put back after the background, if iOS removed it
    }
}

// Full: the fire flares, the ring swells a little, the halo flashes. Back under: the pull alone
// takes it down again.
- (void)bureauSetArmed:(BOOL)armed {
    if (armed == _armed) {
        return;
    }
    _armed = armed;
    if (!armed || UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    CAKeyframeAnimation *flare = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    flare.values = @[@1, @1.18, @0.96, @1];
    flare.keyTimes = @[@0, @0.35, @0.7, @1];
    flare.duration = 0.45;
    flare.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
                              [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut],
                              [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    [_hearth addAnimation:flare forKey:@"embrasement"];
    CAKeyframeAnimation *swell = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    swell.values = @[@1, @1.06, @1];
    swell.keyTimes = @[@0, @0.4, @1];
    swell.duration = 0.32;
    swell.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.layer addAnimation:swell forKey:@"gonflement"];
    CAKeyframeAnimation *flash = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    flash.values = @[@0, @0.4, @0];
    flash.keyTimes = @[@0, @0.3, @1];
    flash.duration = 0.5;
    flash.additive = YES;
    [_glow addAnimation:flash forKey:@"eclat"];
}

// The search runs: the fire stays full and an arc turns around it (also with Reduce Motion, like
// the system spinner)
- (void)bureauStartSpinning {
    [_outLink invalidate];
    _outLink = nil;
    _outDone = nil;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _arc.transform = CATransform3DIdentity;
    _arc.strokeStart = 0;
    _arc.strokeEnd = 0.28;
    _hearth.opacity = 1;
    [CATransaction commit];
    [self bureauApplyPhase:1];
    [self bureauStartLife];
    _armed = YES;
    CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    turn.fromValue = @0;
    turn.toValue = @(2 * M_PI);
    turn.duration = 0.9;
    turn.repeatCount = HUGE_VALF;
    turn.removedOnCompletion = NO;
    [_arc addAnimation:turn forKey:@"turn"];
}

// Found: the arc stops where it is and draws back into its tail, the fire goes out in the reverse
// order of its growth (core, flame lowering into the ember, ember) with a wisp of smoke, then `done`
- (void)bureauExtinguishThen:(void (^)(void))done {
    CALayer *shown = _arc.presentationLayer;
    CATransform3D at = shown != nil ? shown.transform : _arc.transform;
    [_arc removeAnimationForKey:@"turn"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _arc.transform = at;
    [CATransaction commit];
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.32];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn]];
    _arc.strokeEnd = 0;
    [CATransaction commit];
    _outDone = [done copy];
    _smoked = NO;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        [CATransaction begin];
        [CATransaction setAnimationDuration:0.25];
        [CATransaction setCompletionBlock:^{
            void (^finish)(void) = self->_outDone;
            self->_outDone = nil;
            if (finish != nil) {
                finish();
            }
        }];
        _hearth.opacity = 0;
        [CATransaction commit];
        return;
    }
    [_outLink invalidate];
    _outStart = CACurrentMediaTime();
    _outLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(bureauOutTick:)];
    if (@available(iOS 15.0, *)) {
        _outLink.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    }
    [_outLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)bureauOutTick:(CADisplayLink *)link {
    CGFloat t = MIN(1, (CACurrentMediaTime() - _outStart) / BureauRingOutDuration);
    CGFloat eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2;
    CGFloat p = 1 - eased;
    [self bureauApplyPhase:p];
    if (!_smoked && p < 0.3) {
        // As the flame sinks into the ember, its smoke rises from where it was
        _smoked = YES;
        BureauSmokeWisp(self.layer, CGPointMake(16, BureauRingFlameBaseY - 3), 13, BureauSmoke());
    }
    if (t >= 1) {
        [_outLink invalidate];
        _outLink = nil;
        _armed = NO;
        void (^finish)(void) = _outDone;
        _outDone = nil;
        if (finish != nil) {
            finish();
        }
    }
}

// Back to nothing, ready for the next pull (the ring is hidden by then)
- (void)bureauResetToRest {
    [_outLink invalidate];
    _outLink = nil;
    _outDone = nil;
    [_arc removeAnimationForKey:@"turn"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _arc.transform = CATransform3DIdentity;
    _arc.strokeStart = 0;
    _arc.strokeEnd = 0;
    _hearth.opacity = 1;
    [CATransaction commit];
    [self bureauApplyPhase:0];
    _armed = NO;
}
@end

@interface MainFrameViewController () <UINavigationControllerDelegate, UIGestureRecognizerDelegate, ASWebAuthenticationPresentationContextProviding>
@end

#pragma mark - Accio PC: "Mes PC", one card per PC

static NSString *const BureauSectionTitle = @"titre";
static NSString *const BureauSectionAvailable = @"dispo";
static NSString *const BureauSectionOffline = @"horsligne";
static NSString *const BureauSectionUnpaired = @"apairer";
static NSString *const BureauSectionEmpty = @"vide";
static NSString *const BureauSectionHero = @"tete";
static NSString *const BureauHeroPrefix = @"tete:";   // item of the PC in the lead: a cell of its own
static NSString *const BureauItemTitle = @"titre";
static NSString *const BureauItemEmpty = @"vide";
// Tag of the hearth of a card: touching it opens its bubble (not the tap that closes bubbles)
static const NSInteger BureauHearthBoxTag = 7071;

// Where a PC can be reached from. Only paired PCs have one.
typedef NS_ENUM(NSInteger, BureauReach) {
    BureauReachUnknown = 0,  // nothing to show: not paired, off, not known yet
    BureauReachEverywhere,   // through the in-app Tailscale relay too
    BureauReachOff,          // Tailscale off on this iPhone: same network only
    BureauReachNotLinked,    // Tailscale on, but this PC is not on it
    BureauReachOtherPC,      // the relay reaches another PC (one at a time)
};

static inline BOOL BureauReachIsWalled(BureauReach reach) {
    return reach == BureauReachOff || reach == BureauReachNotLinked || reach == BureauReachOtherPC;
}

typedef NS_ENUM(NSInteger, BureauCardButton) {
    BureauCardButtonNone = 0,
    BureauCardButtonConnect,   // "Se connecter"
    BureauCardButtonResume,    // "Reprendre"
    BureauCardButtonWait,      // "Connexion…" and ✕: the PC has not answered yet
    BureauCardButtonWake,      // "Réveiller"
    BureauCardButtonPair,      // "Appairer"
    BureauCardButtonBusy,      // "Se connecter" greyed while the session closes
};

// Identity of a PC in the list (its row survives a rename or a new address)
static NSString *BureauHostKey(TemporaryHost *host) {
    if (host.uuid.length > 0) {
        return host.uuid;
    }
    return [@"adresse:" stringByAppendingString:host.address ?: host.activeAddress ?: @"?"];
}

// Name given on this iPhone ("Renommer…"), else the PC's own name
static NSString *BureauDisplayName(TemporaryHost *host) {
    NSDictionary *names = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"MoonlightBureauNames"];
    id custom = host.uuid.length > 0 ? names[host.uuid] : nil;
    if ([custom isKindOfClass:[NSString class]] && [custom length] > 0) {
        return custom;
    }
    return host.name.length > 0 ? host.name : @"PC";
}

static void BureauSetDisplayName(TemporaryHost *host, NSString *name) {
    if (host.uuid.length == 0) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *names = [[defaults dictionaryForKey:@"MoonlightBureauNames"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *clean = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length == 0 || [clean isEqualToString:host.name]) {
        [names removeObjectForKey:host.uuid];
    } else {
        names[host.uuid] = clean;
    }
    [defaults setObject:names forKey:@"MoonlightBureauNames"];
}

// What a PC card shows; compared as a signature so only what changed is redrawn
@interface BureauCardModel : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) TemporaryHost *host;
@property (nonatomic, copy) NSString *section;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *status;
@property (nonatomic) BOOL statusOn;
@property (nonatomic) BureauFlameState flame;
@property (nonatomic) BOOL closing;
@property (nonatomic) BOOL waking;
@property (nonatomic) BureauCardButton button;
@property (nonatomic) BureauReach reach;
- (NSString *)signature;
@end

@implementation BureauCardModel
- (NSString *)signature {
    return [NSString stringWithFormat:@"%@|%@|%@|%@|%d|%ld|%d|%d|%ld|%ld", self.key, self.section, self.name, self.status,
            self.statusOn, (long)self.flame, self.closing, self.waking, (long)self.button, (long)self.reach];
}
@end

// The wall around a hearth whose PC is reachable on the same network only: 11 voussoirs with a
// keystone on top and 3 bricks on each side, resting on a wider floor; joints of constant width.
// Same space as the hearth (1024, lifted 20); design/mur_briques.py draws the same bricks. Order:
// left side from the floor up, the arch from left to right, right side down to the floor.
static NSArray<UIBezierPath *> *BureauWallBricks(void) {
    static NSArray *bricks;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const CGFloat cx = 512, cy = 500, ri = 280, ro = 336, joint = 30, soft = 8, floorTop = 762;
        const NSInteger arcCount = 11, legCount = 3;
        const CGFloat d = joint / 2;
        CGPoint (^corner)(CGFloat, CGFloat, CGFloat) = ^CGPoint(CGFloat phi, CGFloat rho, CGFloat side) {
            CGFloat s = sqrt(rho * rho - d * d);
            return CGPointMake(cx + s * cos(phi) + side * d * sin(phi), cy - s * sin(phi) + side * d * cos(phi));
        };
        CGFloat top = cy + d;
        CGFloat height = (floorTop - soft / 2 - top - (legCount - 1) * joint) / legCount;
        NSMutableArray *left = [NSMutableArray array];
        NSMutableArray *right = [NSMutableArray array];
        for (NSInteger k = 0; k < legCount; k++) {
            CGFloat y0 = top + k * (height + joint);
            // The bottom brick runs under the floor line, drawn over it
            CGFloat y1 = (k == legCount - 1) ? floorTop + 10 : y0 + height;
            [left addObject:[UIBezierPath bezierPathWithRect:CGRectMake(cx - ro, y0, ro - ri, y1 - y0)]];
            [right addObject:[UIBezierPath bezierPathWithRect:CGRectMake(cx + ri, y0, ro - ri, y1 - y0)]];
        }
        NSMutableArray *list = [NSMutableArray array];
        for (NSInteger k = legCount - 1; k >= 0; k--) {
            [list addObject:left[k]];
        }
        CGFloat step = M_PI / arcCount;
        CGPoint center = CGPointMake(cx, cy);
        for (NSInteger i = 0; i < arcCount; i++) {
            CGFloat pa = M_PI - i * step;
            CGFloat pb = M_PI - (i + 1) * step;
            CGPoint aIn = corner(pa, ri, 1), aOut = corner(pa, ro, 1);
            CGPoint bIn = corner(pb, ri, -1), bOut = corner(pb, ro, -1);
            UIBezierPath *p = [UIBezierPath bezierPath];
            [p moveToPoint:aIn];
            [p addLineToPoint:aOut];
            [p addArcWithCenter:center radius:ro startAngle:atan2(aOut.y - cy, aOut.x - cx) endAngle:atan2(bOut.y - cy, bOut.x - cx) clockwise:YES];
            [p addLineToPoint:bIn];
            [p addArcWithCenter:center radius:ri startAngle:atan2(bIn.y - cy, bIn.x - cx) endAngle:atan2(aIn.y - cy, aIn.x - cx) clockwise:NO];
            [p closePath];
            [list addObject:p];
        }
        for (NSInteger k = 0; k < legCount; k++) {
            [list addObject:right[k]];
        }
        for (UIBezierPath *p in list) {
            [p applyTransform:CGAffineTransformMakeTranslation(0, BureauHearthShift)];
        }
        bricks = [list copy];
    });
    return bricks;
}

@interface BureauBrickWallView : UIView
@property (nonatomic, readonly) BOOL shown;
- (void)setShown:(BOOL)shown animated:(BOOL)animated;
@end

@implementation BureauBrickWallView {
    NSMutableArray<CAShapeLayer *> *_bricks;
    CAShapeLayer *_floor;
    NSUInteger _generation;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        self.hidden = YES;
        _floor = [CAShapeLayer layer];
        _floor.fillColor = nil;
        _floor.lineCap = kCALineCapRound;
        [self.layer addSublayer:_floor];
        _bricks = [NSMutableArray array];
        for (NSUInteger i = 0; i < BureauWallBricks().count; i++) {
            CAShapeLayer *brick = [CAShapeLayer layer];
            brick.lineJoin = kCALineJoinRound;
            [self.layer addSublayer:brick];
            [_bricks addObject:brick];
        }
        [self bureauApplyColors];
    }
    return self;
}

- (void)bureauApplyColors {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    CGColorRef stone = (dark ? BureauListStoneDark() : BureauListStoneLight()).CGColor;
    _floor.strokeColor = stone;
    for (CAShapeLayer *brick in _bricks) {
        brick.fillColor = stone;
        brick.strokeColor = stone;
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self bureauApplyColors];
    [CATransaction commit];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    if (side < 1) {
        return;
    }
    CGFloat k = side / 1024.0;
    CGFloat ox = (self.bounds.size.width - side) / 2;
    CGFloat oy = (self.bounds.size.height - side) / 2;
    CGAffineTransform place = CGAffineTransformConcat(CGAffineTransformMakeScale(k, k), CGAffineTransformMakeTranslation(ox, oy));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // The floor widens under the wall (same line as the hearth's: thicker when small)
    UIBezierPath *floor = [UIBezierPath bezierPath];
    [floor moveToPoint:CGPointMake(176, 790 + BureauHearthShift)];
    [floor addLineToPoint:CGPointMake(848, 790 + BureauHearthShift)];
    [floor applyTransform:place];
    _floor.frame = self.bounds;
    _floor.path = floor.CGPath;
    _floor.lineWidth = (side < 60 ? 56 : 40) * k;
    NSArray<UIBezierPath *> *paths = BureauWallBricks();
    for (NSUInteger i = 0; i < _bricks.count; i++) {
        UIBezierPath *p = [paths[i] copy];
        [p applyTransform:place];
        CGRect box = CGPathGetBoundingBox(p.CGPath);
        [p applyTransform:CGAffineTransformMakeTranslation(-box.origin.x, -box.origin.y)];
        CAShapeLayer *brick = _bricks[i];
        brick.bounds = CGRectMake(0, 0, box.size.width, box.size.height);
        brick.position = CGPointMake(CGRectGetMidX(box), CGRectGetMidY(box));
        brick.path = p.CGPath;
        // Softens the corners as much as the round ends of the stone line
        brick.lineWidth = 8 * k;
    }
    [CATransaction commit];
}

// The bricks are laid one by one around the hearth (0.4 s), or taken away in the reverse order
- (void)setShown:(BOOL)shown animated:(BOOL)animated {
    if (shown == _shown && self.hidden == !shown) {
        return;
    }
    _shown = shown;
    NSUInteger generation = ++_generation;
    for (CAShapeLayer *brick in _bricks) {
        [brick removeAnimationForKey:@"pose"];
    }
    [_floor removeAnimationForKey:@"pose"];
    self.alpha = 1;
    if (!animated || self.window == nil) {
        self.hidden = !shown;
        return;
    }
    if (UIAccessibilityIsReduceMotionEnabled()) {
        if (shown) {
            self.alpha = 0;
            self.hidden = NO;
        }
        BureauFade(BureauMotionQuick, ^{
            self.alpha = shown ? 1 : 0;
        }, ^(BOOL finished) {
            if (self->_generation == generation) {
                self.hidden = !self->_shown;
                self.alpha = 1;
            }
        });
        return;
    }
    self.hidden = NO;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval each = 0.16, total = 0.4;
    NSUInteger count = _bricks.count;
    CFTimeInterval gap = (total - each) / MAX(1, (NSInteger)count - 1);
    CAMediaTimingFunction *curve = [CAMediaTimingFunction functionWithControlPoints:0.4 :0 :0.2 :1];
    for (NSUInteger i = 0; i < count; i++) {
        NSUInteger order = shown ? i : count - 1 - i;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @(shown ? 0 : 1);
        fade.toValue = @(shown ? 1 : 0);
        CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        grow.fromValue = @(shown ? 0.4 : 1);
        grow.toValue = @(shown ? 1 : 0.6);
        CAAnimationGroup *group = [CAAnimationGroup animation];
        group.animations = @[fade, grow];
        group.duration = each;
        group.beginTime = now + order * gap;
        group.timingFunction = curve;
        group.fillMode = kCAFillModeBoth;
        group.removedOnCompletion = NO;
        [_bricks[i] addAnimation:group forKey:@"pose"];
    }
    CABasicAnimation *floorFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    floorFade.fromValue = @(shown ? 0 : 1);
    floorFade.toValue = @(shown ? 1 : 0);
    floorFade.duration = total / 2;
    floorFade.beginTime = shown ? now : now + total / 2;
    floorFade.fillMode = kCAFillModeBoth;
    floorFade.removedOnCompletion = NO;
    [_floor addAnimation:floorFade forKey:@"pose"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((total + 0.05) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_generation != generation) {
            return;
        }
        self.hidden = !self->_shown;
        for (CAShapeLayer *brick in self->_bricks) {
            [brick removeAnimationForKey:@"pose"];
        }
        [self->_floor removeAnimationForKey:@"pose"];
    });
}
@end

#pragma mark - Accio PC: "Accès partout" page

// "Accès partout", one page (0.8.0-alpha): the hearth says the state, as on the cards of the PCs
// (behind its wall: the same network only; lit, without wall: everywhere), then what can be done.
// Tailscale is named where one acts on it, never "tailnet" or "relais DERP". Pushed from the
// settings, or alone as a sheet (first launch, the bubble of a hearth, "Comment faire ?").
@interface BureauRemoteViewController () <UITableViewDataSource, UITableViewDelegate>
@end

@implementation BureauRemoteViewController {
    UITableView *_table;
    UIView *_hero;
    UIView *_heroBox;               // the hearth, its wall and its light
    NSLayoutConstraint *_heroWidth;
    NSLayoutConstraint *_heroHeight;
    BureauRowHearthView *_heroHearth;
    BureauBrickWallView *_heroWall;
    CAGradientLayer *_heroGlow;
    UILabel *_heroTitle;
    UILabel *_heroText;
    UIView *_heroBy;                // "Par Tailscale"
    UIView *_side;                  // landscape: the hero beside the list
    UIStackView *_actions;
    NSLayoutConstraint *_tableLeading;
    NSArray<NSDictionary *> *_sections;
    NSArray<NSArray *> *_buttons;   // @[title, @(style), block]
    NSString *_signature;           // what is shown: redrawn only when it changes
    BureauRemoteState _shown;
    BOOL _hasShown;
    BOOL _landscape;
    CFTimeInterval _startingSince;
    CFTimeInterval _searchingUntil; // "Chercher à nouveau" pressed: the button waits meanwhile
    id _observer;
    NSTimer *_tick;
}

- (void)dealloc {
    if (_observer != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:_observer];
    }
    [_tick invalidate];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Accès partout";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    if (self.bureauAlone) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                               target:self action:@selector(bureauClose)];
    }
    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    _table.dataSource = self;
    _table.delegate = self;
    _table.backgroundColor = UIColor.clearColor;
    _table.rowHeight = UITableViewAutomaticDimension;
    _table.estimatedRowHeight = 52;
    [self.view addSubview:_table];

    _side = [[UIView alloc] init];
    _side.translatesAutoresizingMaskIntoConstraints = NO;
    _side.hidden = YES;
    [self.view addSubview:_side];

    _actions = [[UIStackView alloc] init];
    _actions.translatesAutoresizingMaskIntoConstraints = NO;
    _actions.axis = UILayoutConstraintAxisVertical;
    _actions.spacing = 10;
    [self.view addSubview:_actions];

    [self bureauBuildHero];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    _tableLeading = [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor];
    NSLayoutConstraint *low = [_actions.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-24];
    low.priority = UILayoutPriorityDefaultLow;
    [NSLayoutConstraint activateConstraints:@[
        [_side.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_side.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_side.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_side.widthAnchor constraintEqualToConstant:300],
        _tableLeading,
        [_table.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_actions.leadingAnchor constraintEqualToAnchor:_table.layoutMarginsGuide.leadingAnchor],
        [_actions.trailingAnchor constraintEqualToAnchor:_table.layoutMarginsGuide.trailingAnchor],
        [_actions.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-12],
        [_actions.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.bottomAnchor constant:-24],
        low,
    ]];

    __weak typeof(self) weakSelf = self;
    _observer = [[NSNotificationCenter defaultCenter] addObserverForName:@"MoonlightBureauRemoteChanged" object:nil
                                                                   queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        [weakSelf bureauRefresh:YES];
    }];
    [self bureauRefresh:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bureauRefresh:NO];
    // Some states depend on time: no PC 20 s after the start, a start longer than 15 s
    __weak typeof(self) weakSelf = self;
    [_tick invalidate];
    _tick = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        [weakSelf bureauRefresh:YES];
    }];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    BureauDiagEvent(@"ts_page", @{@"state": BureauRemoteWord(), @"alone": @(self.bureauAlone)});
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_tick invalidate];
    _tick = nil;
}

// Alone and closed: a change made here now shows on the list (walls, bubble)
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.bureauAlone && self.presentedViewController == nil) {
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauSettingsClosed" object:nil];
    }
}

- (void)bureauClose {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark Hero

- (void)bureauBuildHero {
    _hero = [[UIView alloc] init];
    _heroBox = [[UIView alloc] init];
    _heroBox.translatesAutoresizingMaskIntoConstraints = NO;
    _heroBox.isAccessibilityElement = NO;
    // The light of the fire: a view pinned around the hearth, centred on it from the first image
    // (a layer placed after the layout flashed at the top left first, seen in 0.8.2-alpha)
    BureauGradientView *light = [[BureauGradientView alloc] init];
    light.translatesAutoresizingMaskIntoConstraints = NO;
    light.userInteractionEnabled = NO;
    [_heroBox addSubview:light];
    [NSLayoutConstraint activateConstraints:@[
        [light.leadingAnchor constraintEqualToAnchor:_heroBox.leadingAnchor constant:-46],
        [light.trailingAnchor constraintEqualToAnchor:_heroBox.trailingAnchor constant:46],
        [light.topAnchor constraintEqualToAnchor:_heroBox.topAnchor constant:-46],
        [light.bottomAnchor constraintEqualToAnchor:_heroBox.bottomAnchor constant:46],
    ]];
    _heroGlow = (CAGradientLayer *)light.layer;
    _heroGlow.type = kCAGradientLayerRadial;
    _heroGlow.startPoint = CGPointMake(0.5, 0.5);
    _heroGlow.endPoint = CGPointMake(1, 1);
    _heroGlow.opacity = 0;
    // Pinned to the box by constraints: the box is sized by Auto Layout from zero, and an
    // autoresizing mask added its growth to their 112 pt (a hearth twice as big, off centre;
    // seen on the iPhone in 0.8.0-alpha)
    _heroWall = [[BureauBrickWallView alloc] initWithFrame:CGRectZero];
    _heroHearth = [[BureauRowHearthView alloc] initWithFrame:CGRectZero];
    for (UIView *layer in @[_heroWall, _heroHearth]) {
        layer.translatesAutoresizingMaskIntoConstraints = NO;
        [_heroBox addSubview:layer];
        [NSLayoutConstraint activateConstraints:@[
            [layer.leadingAnchor constraintEqualToAnchor:_heroBox.leadingAnchor],
            [layer.trailingAnchor constraintEqualToAnchor:_heroBox.trailingAnchor],
            [layer.topAnchor constraintEqualToAnchor:_heroBox.topAnchor],
            [layer.bottomAnchor constraintEqualToAnchor:_heroBox.bottomAnchor],
        ]];
    }

    _heroTitle = [[UILabel alloc] init];
    _heroTitle.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle1] scaledFontForFont:[UIFont systemFontOfSize:28 weight:UIFontWeightBold]];
    _heroTitle.adjustsFontForContentSizeCategory = YES;
    _heroTitle.textAlignment = NSTextAlignmentCenter;
    _heroTitle.numberOfLines = 0;
    _heroTitle.accessibilityTraits = UIAccessibilityTraitHeader;
    _heroText = [[UILabel alloc] init];
    _heroText.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCallout];
    _heroText.adjustsFontForContentSizeCategory = YES;
    _heroText.textColor = UIColor.secondaryLabelColor;
    _heroText.textAlignment = NSTextAlignmentCenter;
    _heroText.numberOfLines = 0;

    // "Par Tailscale": the technology it rests on, said once, at the start
    _heroBy = [[UIView alloc] init];
    _heroBy.backgroundColor = UIColor.tertiarySystemFillColor;
    _heroBy.layer.cornerRadius = 13;
    _heroBy.layer.cornerCurve = kCACornerCurveContinuous;
    UIView *dot = [[UIView alloc] init];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.backgroundColor = BureauAccent();
    dot.layer.cornerRadius = 3.5;
    UILabel *by = [[UILabel alloc] init];
    by.translatesAutoresizingMaskIntoConstraints = NO;
    by.text = @"Par Tailscale";
    by.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]];
    by.adjustsFontForContentSizeCategory = YES;
    by.textColor = UIColor.secondaryLabelColor;
    [_heroBy addSubview:dot];
    [_heroBy addSubview:by];
    [NSLayoutConstraint activateConstraints:@[
        [dot.widthAnchor constraintEqualToConstant:7],
        [dot.heightAnchor constraintEqualToConstant:7],
        [dot.leadingAnchor constraintEqualToAnchor:_heroBy.leadingAnchor constant:10],
        [dot.centerYAnchor constraintEqualToAnchor:by.centerYAnchor],
        [by.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:6],
        [by.trailingAnchor constraintEqualToAnchor:_heroBy.trailingAnchor constant:-11],
        [by.topAnchor constraintEqualToAnchor:_heroBy.topAnchor constant:5],
        [by.bottomAnchor constraintEqualToAnchor:_heroBy.bottomAnchor constant:-5],
    ]];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_heroBox, _heroTitle, _heroText, _heroBy]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [stack setCustomSpacing:10 afterView:_heroBox];
    [stack setCustomSpacing:6 afterView:_heroTitle];
    [stack setCustomSpacing:12 afterView:_heroText];
    [_hero addSubview:stack];
    _heroWidth = [_heroBox.widthAnchor constraintEqualToConstant:112];
    _heroHeight = [_heroBox.heightAnchor constraintEqualToConstant:112];
    [NSLayoutConstraint activateConstraints:@[
        _heroWidth, _heroHeight,
        [_heroTitle.widthAnchor constraintLessThanOrEqualToAnchor:stack.widthAnchor],
        [_heroText.widthAnchor constraintLessThanOrEqualToConstant:360],
        [_heroText.widthAnchor constraintLessThanOrEqualToAnchor:stack.widthAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:_hero.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:_hero.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:_hero.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:_hero.bottomAnchor constant:-14],
    ]];
    [self bureauApplyGlowColors];
}

- (void)bureauApplyGlowColors {
    UIColor *accent = [BureauAccent() resolvedColorWithTraitCollection:self.traitCollection];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _heroGlow.colors = @[(id)[accent colorWithAlphaComponent:0.32].CGColor, (id)[accent colorWithAlphaComponent:0].CGColor];
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self bureauApplyGlowColors];
    }
    [self.view setNeedsLayout];
}

// Portrait: the hero heads the list. Landscape (short and wide): beside it, the list keeps its width.
- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    BOOL land = self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact && self.view.bounds.size.width >= 640;
    if (land != _landscape || (_hero.superview == nil)) {
        _landscape = land;
        [_hero removeFromSuperview];
        if (land) {
            _table.tableHeaderView = nil;
            _hero.translatesAutoresizingMaskIntoConstraints = NO;
            [_side addSubview:_hero];
            [NSLayoutConstraint activateConstraints:@[
                [_hero.leadingAnchor constraintEqualToAnchor:_side.leadingAnchor],
                [_hero.trailingAnchor constraintEqualToAnchor:_side.trailingAnchor],
                [_hero.centerYAnchor constraintEqualToAnchor:_side.centerYAnchor],
            ]];
            _tableLeading.active = NO;
            _tableLeading = [_table.leadingAnchor constraintEqualToAnchor:_side.trailingAnchor];
            _tableLeading.active = YES;
        } else {
            _hero.translatesAutoresizingMaskIntoConstraints = YES;
            _tableLeading.active = NO;
            _tableLeading = [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor];
            _tableLeading.active = YES;
        }
        _side.hidden = !land;
        _heroWidth.constant = land ? 92 : 112;
        _heroHeight.constant = land ? 92 : 112;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!_landscape) {
        CGFloat width = _table.bounds.size.width;
        CGSize size = [_hero systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        CGFloat height = ceil(size.height);
        if (_table.tableHeaderView != _hero || fabs(_hero.frame.size.height - height) > 0.5 || fabs(_hero.frame.size.width - width) > 0.5) {
            _hero.frame = CGRectMake(0, 0, width, height);
            _table.tableHeaderView = _hero;
        }
    }
    // The list scrolls under the buttons, never hidden behind them
    CGFloat bottom = _buttons.count > 0 ? self.view.bounds.size.height - CGRectGetMinY(_actions.frame) + 12 - self.view.safeAreaInsets.bottom : 0;
    UIEdgeInsets inset = _table.contentInset;
    if (fabs(inset.bottom - MAX(bottom, 0)) > 0.5) {
        inset.bottom = MAX(bottom, 0);
        _table.contentInset = inset;
        UIEdgeInsets indicators = _table.verticalScrollIndicatorInsets;
        indicators.bottom = inset.bottom;
        _table.verticalScrollIndicatorInsets = indicators;
    }
}

#pragma mark State

- (NSString *)bureauRelayName {
    MainFrameViewController *frame = BureauMainFrame;
    NSString *name = [frame bureauRelayPCName];
    return (name.length == 0 || [name isEqualToString:@"un autre PC"]) ? @"Ton PC" : name;
}

// End of this iPhone's login: a date, or how soon when it is close (red then); nil when it does not end
- (NSArray *)bureauExpiryText:(NSDictionary *)ts {
    long long expiry = [ts[@"expiry"] longLongValue];
    if (expiry <= 0) {
        return nil;
    }
    if (expiry <= [NSDate date].timeIntervalSince1970) {
        return @[@"Expirée", @YES];
    }
    NSInteger days = BureauDaysUntil(expiry);
    if (days <= 14) {
        NSString *soon = days <= 0 ? @"Aujourd'hui" : (days == 1 ? @"Demain" : [NSString stringWithFormat:@"Dans %ld jours", (long)days]);
        return @[soon, @YES];
    }
    return @[BureauExpiryDate(expiry), @NO];
}

// A device's end of login in the card of the row: red when 14 days or less are left
- (NSArray *)bureauExpiryRow:(NSString *)label at:(long long)expiry {
    BOOL past = expiry <= [NSDate date].timeIntervalSince1970;
    NSString *value = past ? @"Expirée" : BureauExpiryDate(expiry);
    return past || BureauDaysUntil(expiry) <= 14 ? @[label, value, @"bad"] : @[label, value];
}

- (void)bureauRefresh:(BOOL)animated {
    if (!self.isViewLoaded) {
        return;
    }
    MainFrameViewController *frame = BureauMainFrame;
    NSDictionary *ts = [frame bureauTailscaleStatus] ?: @{};
    BureauRemoteState state = BureauRemoteStateNow();
    NSString *goalWord = BureauRemoteGoalWord();
    NSString *goal = BureauRemoteGoal;
    CFTimeInterval now = CACurrentMediaTime();
    if (state == BureauRemoteStarting) {
        if (_startingSince == 0) {
            _startingSince = now;
        }
    } else {
        _startingSince = 0;
    }
    BOOL slow = state == BureauRemoteStarting && now - _startingSince > 15;
    BOOL searching = now < _searchingUntil && state == BureauRemoteNoPC;
    NSString *account = [ts[@"account"] isKindOfClass:[NSString class]] ? ts[@"account"] : @"";
    NSArray *expiry = [self bureauExpiryText:ts];
    NSString *relay = [self bureauRelayName];
    BOOL direct = [ts[@"direct"] boolValue];
    NSUInteger paired = [frame bureauPairedCount];

    NSString *signature = [NSString stringWithFormat:@"%ld|%@|%@|%@|%@|%d|%d|%d|%lu|%d", (long)state, goalWord ?: @"", account,
                           expiry.firstObject ?: @"", relay, direct, slow, searching, (unsigned long)paired, self.bureauFirstLaunch];
    if ([signature isEqualToString:_signature]) {
        return;
    }
    _signature = signature;
    BOOL animate = animated && _hasShown;

    // Hero: the hearth, its wall, its light, the words
    BureauFlameState flame = BureauFlameOffline;
    BOOL wall = YES;
    NSString *title = @"";
    NSString *text = @"";
    BOOL showBy = NO;
    switch (state) {
        case BureauRemoteSetup:
        case BureauRemoteSigningIn:
            flame = BureauFlameUnpaired;
            title = @"Tes PC, de partout";
            text = @"En 4G, au travail ou en voyage. Un réseau privé et chiffré, gratuit pour un usage perso.";
            showBy = YES;
            break;
        case BureauRemoteActive:
            flame = BureauFlameSession;
            wall = NO;
            title = @"Actif";
            text = [NSString stringWithFormat:@"%@ est accessible partout.%@", relay, paired > 1 ? @" Hors du réseau, un seul PC à la fois." : @""];
            break;
        case BureauRemoteNoPC:
            flame = BureauFlameUnpaired;
            title = @"Aucun PC trouvé";
            text = @"Cet iPhone est connecté, mais aucun PC du compte ne répond.";
            break;
        case BureauRemotePaused:
            title = @"En pause";
            text = @"Tes PC ne sont accessibles que sur le même réseau.";
            break;
        case BureauRemoteRelogin:
            title = @"Reconnexion nécessaire";
            text = @"Tailscale a mis fin à la connexion de cet iPhone : au bout de 6 mois, ou depuis sa console.";
            break;
        default:
            wall = NO;
            title = @"Démarrage…";
            text = slow ? @"Tailscale ne répond pas encore. Vérifie la connexion Internet." : @"";
            break;
    }
    if (goalWord != nil) {
        title = goalWord;
        text = @"";
        showBy = NO;
    }
    BOOL lit = state == BureauRemoteActive && goal == nil;
    BOOL bloom = animate && lit && _shown != BureauRemoteActive;
    _heroHearth.dormant = state == BureauRemoteStarting;
    [_heroHearth setState:flame animated:animate];
    [_heroWall setShown:wall animated:animate];
    // The words cross-fade; the hearth and its wall move by themselves
    _heroText.hidden = text.length == 0;
    _heroBy.hidden = !showBy;
    if (animate) {
        [UIView transitionWithView:_heroTitle duration:BureauMotionMedium options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ self->_heroTitle.text = title; } completion:nil];
        [UIView transitionWithView:_heroText duration:BureauMotionMedium options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ self->_heroText.text = text; } completion:nil];
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @(_heroGlow.presentationLayer.opacity);
        fade.toValue = @(lit ? 1 : 0);
        fade.duration = BureauMotionStandard;
        [_heroGlow addAnimation:fade forKey:@"lueur"];
    } else {
        _heroTitle.text = title;
        _heroText.text = text;
    }
    _heroGlow.opacity = lit ? 1 : 0;
    if (bloom) {
        [_heroHearth bloom];
    }

    // Rows
    __weak typeof(self) weakSelf = self;
    BOOL applying = goal != nil;
    BOOL switchOn = [goal isEqualToString:@"on"] ? YES : ([goal isEqualToString:@"off"] ? NO : state != BureauRemotePaused);
    NSDictionary *switchRow = @{@"k": @"switch", @"t": @"Accès partout", @"v": @(switchOn),
                                @"busy": @([goal isEqualToString:@"on"] || [goal isEqualToString:@"off"]), @"off": @(applying),
                                @"set": BureauCopy(^(NSNumber *v) { [BureauMainFrame bureauSetRemoteOn:[v boolValue]]; })};
    NSMutableArray *accountRows = [NSMutableArray array];
    if (account.length > 0) {
        [accountRows addObject:@{@"k": @"value", @"t": @"Compte", @"val": account}];
    }
    if (expiry != nil) {
        [accountRows addObject:@{@"k": @"value", @"t": @"Valable jusqu'au", @"val": expiry[0], @"warn": expiry[1],
                                  @"run": BureauCopy(^{ [weakSelf bureauExplainExpiry]; })}];
    }
    NSDictionary *logout = @{@"k": @"action", @"t": @"Se déconnecter de Tailscale", @"red": @YES, @"off": @(applying),
                             @"busy": @([goal isEqualToString:@"logout"]),
                             @"run": BureauCopy(^{ [BureauMainFrame bureauConfirmTailscaleLogout]; })};
    NSMutableArray<NSDictionary *> *sections = [NSMutableArray array];
    NSMutableArray<NSArray *> *buttons = [NSMutableArray array];
    switch (state) {
        case BureauRemoteSetup:
        case BureauRemoteSigningIn: {
            BOOL waiting = state == BureauRemoteSigningIn;
            [sections addObject:@{@"r": @[
                @{@"k": @"step", @"n": @1, @"t": @"Connecte cet iPhone à Tailscale",
                  @"s": waiting ? @"En attente de Tailscale…" : @"Avec Google, Apple, Microsoft ou GitHub.", @"wait": @(waiting)},
                @{@"k": @"step", @"n": @2, @"t": @"Connecte le PC au même compte", @"s": @"Installe Tailscale sur le PC.", @"link": @YES},
                @{@"k": @"step", @"n": @3, @"t": @"C'est prêt", @"s": @"Accio PC trouve le PC tout seul."},
            ]}];
            [buttons addObject:@[@"Se connecter à Tailscale", @(BureauMessagePrimary), BureauCopy(^{ [BureauMainFrame bureauOpenFreshTailscaleLogin]; }), @(waiting)]];
            if (self.bureauFirstLaunch) {
                [buttons addObject:@[@"Plus tard", @(BureauMessagePlain), BureauCopy(^{ [weakSelf bureauClose]; }), @NO]];
            }
            break;
        }
        // Blocks inside a switch need a scope of their own for each case
        case BureauRemoteRelogin: {
            if (accountRows.count > 0) {
                [sections addObject:@{@"h": @"Tailscale", @"r": accountRows}];
            }
            [buttons addObject:@[@"Se reconnecter", @(BureauMessagePrimary), BureauCopy(^{ [BureauMainFrame bureauOpenFreshTailscaleLogin]; }), @NO]];
            break;
        }
        case BureauRemoteActive: {
            [sections addObject:@{@"r": @[
                switchRow,
                @{@"k": @"value", @"t": @"PC relié", @"val": relay},
                @{@"k": @"value", @"t": @"Liaison", @"val": direct ? @"Directe" : @"Par relais, plus lente", @"dot": @(direct ? 1 : 2)},
            ]}];
            if (accountRows.count > 0) {
                [sections addObject:@{@"h": @"Tailscale", @"r": accountRows}];
            }
            [sections addObject:@{@"r": @[logout]}];
            break;
        }
        case BureauRemoteNoPC: {
            [sections addObject:@{@"r": @[switchRow]}];
            [sections addObject:@{@"h": @"Sur le PC", @"r": @[
                @{@"k": @"step", @"n": @1, @"t": @"Installe Tailscale", @"s": @"tailscale.com/download", @"link": @YES},
                @{@"k": @"step", @"n": @2, @"t": @"Connecte-le au même compte", @"s": account.length > 0 ? account : @"Celui de cet iPhone."},
                @{@"k": @"step", @"n": @3, @"t": @"Laisse-le allumé", @"s": @"Avec Sunshine ouvert."},
            ]}];
            if (accountRows.count > 0) {
                [sections addObject:@{@"h": @"Tailscale", @"r": accountRows}];
            }
            [sections addObject:@{@"r": @[logout]}];
            [buttons addObject:@[searching ? @"Recherche…" : @"Chercher à nouveau", @(BureauMessagePrimary),
                                 BureauCopy(^{ [weakSelf bureauSearchAgain]; }), @(searching)]];
            break;
        }
        case BureauRemotePaused: {
            [sections addObject:@{@"r": @[switchRow]}];
            if (accountRows.count > 0) {
                [sections addObject:@{@"h": @"Tailscale", @"r": accountRows}];
            }
            [sections addObject:@{@"r": @[logout]}];
            break;
        }
        default: {
            [sections addObject:@{@"r": @[switchRow]}];
            if (accountRows.count > 0) {
                [sections addObject:@{@"h": @"Tailscale", @"r": accountRows}];
                [sections addObject:@{@"r": @[logout]}];
            }
            break;
        }
    }
    _sections = sections;
    if (animate) {
        [UIView transitionWithView:_table duration:BureauMotionMedium options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:^{ [self->_table reloadData]; } completion:nil];
    } else {
        [_table reloadData];
    }
    [self bureauSetButtons:buttons animated:animate];
    _shown = state;
    _hasShown = YES;
    [self.view setNeedsLayout];
}

- (void)bureauSetButtons:(NSArray<NSArray *> *)buttons animated:(BOOL)animated {
    _buttons = buttons;
    for (UIView *view in [_actions.arrangedSubviews copy]) {
        [_actions removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    for (NSArray *b in buttons) {
        void (^run)(void) = b[2];
        UIButton *button = BureauGlassButton(b[0], (BureauMessageActionStyle)[b[1] integerValue], self.traitCollection, run);
        button.enabled = ![b[3] boolValue];
        [_actions addArrangedSubview:button];
    }
    _actions.hidden = buttons.count == 0;
    if (animated && buttons.count > 0) {
        _actions.alpha = 0;
        BureauFadeIn(BureauMotionMedium, ^{
            self->_actions.alpha = 1;
        }, nil);
    }
}

#pragma mark Actions

- (void)bureauSearchAgain {
    [BureauMainFrame bureauSearchPCAgain];
    _searchingUntil = CACurrentMediaTime() + 6;
    [self bureauRefresh:YES];
}

- (void)bureauShareLink:(UIView *)source {
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL URLWithString:@"https://tailscale.com/download"]]
                                                                        applicationActivities:nil];
    share.popoverPresentationController.sourceView = source;
    share.popoverPresentationController.sourceRect = source.bounds;
    [self presentViewController:share animated:YES completion:nil];
}

// The end of the logins, and "Prolonger" at any time. Until 0.9.0 this sent to Tailscale's console
// ("Disable key expiry" on a device name): not something to ask of everyone. The PC is only shown:
// the PC companion will extend it (AGENTS.md of the phone, "Prolonger").
- (void)bureauExplainExpiry {
    NSDictionary *ts = [BureauMainFrame bureauTailscaleStatus] ?: @{};
    long long mine = [ts[@"expiry"] longLongValue];
    long long pc = [ts[@"pcExpiry"] longLongValue];
    if (mine <= 0) {
        return;
    }
    BureauMessageCard *card;
    if (pc > 0) {
        card = [BureauMessageCard cardWithTitle:@"Connexion à Tailscale" message:nil];
        card.rows = @[[self bureauExpiryRow:@"Cet iPhone" at:mine], [self bureauExpiryRow:[self bureauRelayName] at:pc]];
    } else {
        card = [BureauMessageCard cardWithTitle:[NSString stringWithFormat:@"Valable jusqu'au %@", BureauExpiryDate(mine)] message:nil];
    }
    card.hearth = BureauFlameOnline;
    [card addButton:(pc > 0 ? @"Prolonger cet iPhone" : @"Prolonger") style:BureauMessagePrimary handler:^{
        [BureauMainFrame bureauRenewTailscale];
    }];
    [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
    BureauPresentMessage(self, card, 0, BureauHapticNone);
}

#pragma mark List

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [_sections[section][@"r"] count];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _sections[section][@"h"];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = _sections[indexPath.section][@"r"][indexPath.row];
    NSString *kind = row[@"k"];
    if ([kind isEqualToString:@"step"]) {
        return [self bureauStepCell:row];
    }
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = [kind isEqualToString:@"value"] ? [UIListContentConfiguration valueCellConfiguration] : [cell defaultContentConfiguration];
    content.text = row[@"t"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if ([kind isEqualToString:@"switch"]) {
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.onTintColor = BureauAccent();
        toggle.on = [row[@"v"] boolValue];
        toggle.enabled = ![row[@"off"] boolValue];
        void (^set)(NSNumber *) = row[@"set"];
        __weak UISwitch *weakToggle = toggle;
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *a) {
            set(@(weakToggle.on));
        }] forControlEvents:UIControlEventValueChanged];
        // While it applies, the switch keeps the chosen position, greyed; the title of the page
        // says it ("Mise en pause…"): no waiting sign beside it (0.8.2-alpha, "de trop")
        cell.accessoryView = toggle;
        if ([row[@"busy"] boolValue]) {
            cell.accessibilityValue = toggle.on ? @"Réactivation en cours" : @"Mise en pause en cours";
        }
    } else if ([kind isEqualToString:@"action"]) {
        BOOL off = [row[@"off"] boolValue];
        content.textProperties.color = off ? UIColor.tertiaryLabelColor : ([row[@"red"] boolValue] ? UIColor.systemRedColor : BureauAccent());
        content.textProperties.alignment = UIListContentTextAlignmentCenter;
        cell.selectionStyle = off ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
        cell.accessibilityTraits = UIAccessibilityTraitButton;
        if ([row[@"busy"] boolValue]) {
            cell.accessibilityValue = @"En cours";
        }
    } else if ([kind isEqualToString:@"value"]) {
        NSInteger dot = [row[@"dot"] integerValue];
        UIColor *valueColor = [row[@"warn"] boolValue] ? BureauLightDark(BureauFailEmber(), BureauFailFlame()) : UIColor.secondaryLabelColor;
        if (dot > 0) {
            // Direct: an emerald dot; through a relay: a grey one
            NSMutableAttributedString *value = [[NSMutableAttributedString alloc] initWithString:@"● " attributes:@{
                NSForegroundColorAttributeName: dot == 1 ? BureauAccent() : UIColor.tertiaryLabelColor,
                NSFontAttributeName: [UIFont systemFontOfSize:9],
                NSBaselineOffsetAttributeName: @2,
            }];
            [value appendAttributedString:[[NSAttributedString alloc] initWithString:row[@"val"] attributes:@{
                NSForegroundColorAttributeName: valueColor,
                NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleBody],
            }]];
            content.secondaryAttributedText = value;
        } else {
            content.secondaryText = row[@"val"];
            content.secondaryTextProperties.color = valueColor;
        }
        BOOL acts = row[@"run"] != nil;
        cell.accessoryType = acts ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        cell.selectionStyle = acts ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    }
    cell.contentConfiguration = content;
    return cell;
}

// A step: its number in a round (the waiting flame while it is done), what to do, and the link to
// send to the PC when there is one
- (UITableViewCell *)bureauStepCell:(NSDictionary *)row {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIView *content = cell.contentView;
    UIView *badge = [[UIView alloc] init];
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    badge.layer.cornerRadius = 15;
    BOOL waiting = [row[@"wait"] boolValue];
    if (waiting) {
        BureauFlameSpinnerView *flame = [[BureauFlameSpinnerView alloc] initWithFrame:CGRectMake(0, 0, 18, 22)];
        flame.translatesAutoresizingMaskIntoConstraints = NO;
        flame.isAccessibilityElement = NO;
        [badge addSubview:flame];
        [NSLayoutConstraint activateConstraints:@[
            [flame.widthAnchor constraintEqualToConstant:18],
            [flame.heightAnchor constraintEqualToConstant:22],
            [flame.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
            [flame.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
        ]];
    } else {
        badge.backgroundColor = UIColor.tertiarySystemFillColor;
        UILabel *number = [[UILabel alloc] init];
        number.translatesAutoresizingMaskIntoConstraints = NO;
        number.text = [row[@"n"] stringValue];
        number.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
        number.textColor = UIColor.labelColor;
        [badge addSubview:number];
        [NSLayoutConstraint activateConstraints:@[
            [number.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
            [number.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
        ]];
    }
    UILabel *title = [[UILabel alloc] init];
    title.text = row[@"t"];
    title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    UILabel *sub = [[UILabel alloc] init];
    sub.text = row[@"s"];
    sub.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    sub.adjustsFontForContentSizeCategory = YES;
    sub.textColor = UIColor.secondaryLabelColor;
    sub.numberOfLines = 0;
    UIStackView *words = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
    words.axis = UILayoutConstraintAxisVertical;
    words.spacing = 2;
    words.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:badge];
    [content addSubview:words];
    if ([row[@"link"] boolValue]) {
        UIButtonConfiguration *config = [UIButtonConfiguration grayButtonConfiguration];
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.baseForegroundColor = BureauAccent();
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 12, 6, 12);
        config.attributedTitle = [[NSAttributedString alloc] initWithString:@"Lien" attributes:@{
            NSFontAttributeName: [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]],
        }];
        __weak typeof(self) weakSelf = self;
        __block __weak UIButton *weakLink = nil;
        UIButton *link = [UIButton buttonWithConfiguration:config primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
            [weakSelf bureauShareLink:weakLink];
        }]];
        weakLink = link;
        link.translatesAutoresizingMaskIntoConstraints = NO;
        link.accessibilityLabel = @"Envoyer le lien de Tailscale au PC";
        [link setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [link setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [content addSubview:link];
        [NSLayoutConstraint activateConstraints:@[
            [link.leadingAnchor constraintGreaterThanOrEqualToAnchor:words.trailingAnchor constant:10],
            [link.trailingAnchor constraintEqualToAnchor:content.layoutMarginsGuide.trailingAnchor],
            [link.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        ]];
    } else {
        [words.trailingAnchor constraintEqualToAnchor:content.layoutMarginsGuide.trailingAnchor].active = YES;
    }
    [NSLayoutConstraint activateConstraints:@[
        [badge.widthAnchor constraintEqualToConstant:30],
        [badge.heightAnchor constraintEqualToConstant:30],
        [badge.leadingAnchor constraintEqualToAnchor:content.layoutMarginsGuide.leadingAnchor],
        [badge.topAnchor constraintEqualToAnchor:words.topAnchor constant:-4],
        [words.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:14],
        [words.topAnchor constraintEqualToAnchor:content.topAnchor constant:13],
        [words.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-13],
    ]];
    cell.separatorInset = UIEdgeInsetsMake(0, 60, 0, 0);
    // VoiceOver reads the step at once; the link stays a button of its own
    words.isAccessibilityElement = YES;
    words.accessibilityLabel = [NSString stringWithFormat:@"Étape %@ : %@. %@", row[@"n"], row[@"t"], row[@"s"]];
    badge.isAccessibilityElement = NO;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = _sections[indexPath.section][@"r"][indexPath.row];
    void (^run)(void) = row[@"run"];
    if (run != nil && ![row[@"off"] boolValue]) {
        run();
    }
}

@end

// Bubble that tells what a hearth means, with an arrow to it; closes on the next touch, after a
// few seconds, or when the list moves
@interface BureauTipView : UIView
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic) BOOL bureauAbove;   // centred above its hearth when there is room (the lead)
- (instancetype)initWithTitle:(NSString *)title detail:(NSString *)detail action:(NSString *)action handler:(void (^)(void))handler;
- (void)showPointingAt:(UIView *)anchor inView:(UIView *)host visible:(CGRect)visible;
- (void)close;
@end

@implementation BureauTipView {
    UIView *_bubble;
    CAShapeLayer *_arrow;
    UIStackView *_stack;
    void (^_handler)(void);
    BOOL _closing;
}

static UIColor *BureauTipColor(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return [UIColor.systemGray4Color resolvedColorWithTraitCollection:traits];
        }
        return UIColor.whiteColor;
    }];
}

- (instancetype)initWithTitle:(NSString *)title detail:(NSString *)detail action:(NSString *)action handler:(void (^)(void))handler {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _handler = [handler copy];
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOpacity = 0.22;
        self.layer.shadowRadius = 16;
        self.layer.shadowOffset = CGSizeMake(0, 8);
        _arrow = [CAShapeLayer layer];
        [self.layer addSublayer:_arrow];
        _bubble = [[UIView alloc] init];
        _bubble.backgroundColor = BureauTipColor();
        _bubble.layer.cornerRadius = 16;
        _bubble.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_bubble];
        _stack = [[UIStackView alloc] init];
        _stack.axis = UILayoutConstraintAxisVertical;
        _stack.alignment = UIStackViewAlignmentLeading;
        _stack.spacing = 2;
        [_bubble addSubview:_stack];
        UILabel *titleLabel = [[UILabel alloc] init];
        titleLabel.text = title;
        titleLabel.numberOfLines = 0;
        titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]];
        titleLabel.adjustsFontForContentSizeCategory = YES;
        titleLabel.textColor = UIColor.labelColor;
        [_stack addArrangedSubview:titleLabel];
        if (detail.length > 0) {
            UILabel *detailLabel = [[UILabel alloc] init];
            detailLabel.text = detail;
            detailLabel.numberOfLines = 0;
            detailLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
            detailLabel.adjustsFontForContentSizeCategory = YES;
            detailLabel.textColor = UIColor.secondaryLabelColor;
            [_stack addArrangedSubview:detailLabel];
        }
        if (action.length > 0) {
            UIButtonConfiguration *c = [UIButtonConfiguration plainButtonConfiguration];
            c.title = action;
            c.baseForegroundColor = BureauAccent();
            c.contentInsets = NSDirectionalEdgeInsetsMake(10, 0, 10, 0);
            c.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
                NSMutableDictionary *attributes = [incoming mutableCopy];
                attributes[NSFontAttributeName] = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]];
                return attributes;
            };
            UIButton *button = [UIButton buttonWithConfiguration:c primaryAction:nil];
            [button addTarget:self action:@selector(bureauAction) forControlEvents:UIControlEventTouchUpInside];
            [_stack setCustomSpacing:0 afterView:_stack.arrangedSubviews.lastObject];
            [_stack addArrangedSubview:button];
            [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        }
        self.accessibilityViewIsModal = NO;
    }
    return self;
}

- (void)bureauAction {
    void (^handler)(void) = _handler;
    [self close];
    if (handler != nil) {
        handler();
    }
}

- (void)showPointingAt:(UIView *)anchor inView:(UIView *)host visible:(CGRect)visible {
    const CGFloat arrowWidth = 16, arrowHeight = 8, padH = 14, padV = 12, margin = 16;
    CGFloat maxWidth = MIN(300, visible.size.width - 2 * margin);
    for (UIView *view in _stack.arrangedSubviews) {
        if ([view isKindOfClass:[UILabel class]]) {
            ((UILabel *)view).preferredMaxLayoutWidth = maxWidth - 2 * padH;
        }
    }
    CGSize content = [_stack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    CGFloat width = MIN(maxWidth, ceil(content.width) + 2 * padH);
    CGFloat height = ceil(content.height) + 2 * padV;
    CGRect spot = [anchor convertRect:anchor.bounds toView:host];
    BOOL fitsBelow = CGRectGetMaxY(spot) + arrowHeight + height + 4 <= CGRectGetMaxY(visible);
    BOOL fitsAbove = CGRectGetMinY(spot) - arrowHeight - height - 4 >= CGRectGetMinY(visible);
    // The lead: centred above its hearth (below, it would hide the name and the buttons)
    BOOL below = self.bureauAbove ? !fitsAbove : fitsBelow;
    CGFloat x = self.bureauAbove ? CGRectGetMidX(spot) - width / 2 : CGRectGetMidX(spot) - 34;
    x = MAX(CGRectGetMinX(visible) + margin, MIN(x, CGRectGetMaxX(visible) - margin - width));
    CGFloat y = below ? CGRectGetMaxY(spot) + 2 : CGRectGetMinY(spot) - 2 - arrowHeight - height;
    self.frame = CGRectMake(x, y, width, height + arrowHeight);
    _bubble.frame = CGRectMake(0, below ? arrowHeight : 0, width, height);
    _stack.frame = CGRectMake(padH, padV, width - 2 * padH, height - 2 * padV);
    CGFloat ax = MAX(18, MIN(CGRectGetMidX(spot) - x, width - 18));
    UIBezierPath *arrow = [UIBezierPath bezierPath];
    if (below) {
        [arrow moveToPoint:CGPointMake(ax - arrowWidth / 2, arrowHeight + 0.5)];
        [arrow addLineToPoint:CGPointMake(ax, 0)];
        [arrow addLineToPoint:CGPointMake(ax + arrowWidth / 2, arrowHeight + 0.5)];
    } else {
        [arrow moveToPoint:CGPointMake(ax - arrowWidth / 2, height - 0.5)];
        [arrow addLineToPoint:CGPointMake(ax, height + arrowHeight)];
        [arrow addLineToPoint:CGPointMake(ax + arrowWidth / 2, height - 0.5)];
    }
    [arrow closePath];
    _arrow.path = arrow.CGPath;
    _arrow.fillColor = [BureauTipColor() resolvedColorWithTraitCollection:host.traitCollection].CGColor;
    // Grows from its arrow
    self.layer.anchorPoint = CGPointMake(ax / width, below ? 0 : 1);
    self.layer.position = CGPointMake(x + ax, below ? y : y + height + arrowHeight);
    self.layer.zPosition = 60;
    [host addSubview:self];
    self.alpha = 0;
    self.transform = CGAffineTransformMakeScale(0.9, 0.9);
    BureauSpring(BureauMotionMedium, ^{
        self.alpha = 1;
        self.transform = CGAffineTransformIdentity;
    }, nil);
    NSMutableArray *spoken = [NSMutableArray array];
    for (UIView *view in _stack.arrangedSubviews) {
        if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length > 0) {
            [spoken addObject:((UILabel *)view).text];
        }
    }
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, [spoken componentsJoinedByString:@". "]);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    _arrow.fillColor = [BureauTipColor() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)close {
    if (_closing) {
        return;
    }
    _closing = YES;
    void (^onClose)(void) = self.onClose;
    self.onClose = nil;
    BureauFadeOut(BureauMotionQuick, ^{
        self.alpha = 0;
        self.transform = CGAffineTransformMakeScale(0.95, 0.95);
    }, ^(BOOL finished) {
        [self removeFromSuperview];
    });
    if (onClose != nil) {
        onClose();
    }
}
@end

// Card of a PC: its live hearth (and the wall when it is reachable on the same network only),
// its name and state, the ⋯ button, and one big button for what can be done now
// Look of a PC's card. Since 0.11.0-alpha ("Le foyer"), the PC in the lead takes the page: its hearth
// large in the middle, its light around it, its name, its state, then its buttons. The other PCs are
// rows on one line, grouped in one rounded block per section. With the largest text sizes the rows
// are cards again (button under the name), so nothing is cut. Each look is its own cell class, laid
// out once: moving views between stacks would drop their constraints with the outside.
typedef NS_ENUM(NSInteger, BureauCardStyle) {
    BureauCardStyleCard = 0,
    BureauCardStyleRow,
    BureauCardStyleHero,
};

// Place of a row in its section: the rows of a section form one rounded block with separators
typedef NS_ENUM(NSInteger, BureauRowPlace) {
    BureauRowAlone = 0,
    BureauRowFirst,
    BureauRowMiddle,
    BureauRowLast,
};

// Ground of "Mes PC": the dark of the hearth (the connection screen's) in dark mode, the grey of iOS
// lists in light mode
static UIColor *BureauPageGround(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return BureauHearth();
        }
        return [UIColor.systemGroupedBackgroundColor resolvedColorWithTraitCollection:traits];
    }];
}

// Card and row: white in light mode; in dark mode a faint white over the dark of the hearth, so the
// light of the lead's fire shows through
static UIColor *BureauListCardColor(void) {
    return BureauLightDark(UIColor.whiteColor, [UIColor colorWithWhite:1 alpha:0.065]);
}

// Name of the PC in the lead: Title 1, bold, following the text size
static UIFont *BureauHeroNameFont(UITraitCollection *traits) {
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle1] scaledFontForFont:[UIFont systemFontOfSize:28 weight:UIFontWeightBold]
                                                    compatibleWithTraitCollection:traits];
}

static BOOL BureauBigText(UITraitCollection *traits) {
    return UIContentSizeCategoryIsAccessibilityCategory(traits.preferredContentSizeCategory);
}

@interface BureauPCCardCell : UICollectionViewCell
@property (nonatomic, copy) NSString *bureauKey;
@property (nonatomic, copy) NSString *bureauSignature;
@property (nonatomic, readonly) BureauRowHearthView *bureauHearth;
@property (nonatomic, readonly) BureauBrickWallView *bureauWall;
@property (nonatomic, readonly) UIView *bureauHearthBox;
@property (nonatomic, readonly) UILabel *bureauName;
@property (nonatomic, readonly) UILabel *bureauStatus;
@property (nonatomic, readonly) UIButton *bureauMore;
@property (nonatomic, readonly) UIButton *bureauMain;
@property (nonatomic, readonly) UIButton *bureauCancel;
@property (nonatomic, readonly) UIStackView *bureauButtons;
@property (nonatomic, readonly) BureauCardStyle bureauStyle;
@property (nonatomic, readonly) CAGradientLayer *bureauGlow;   // the light of the lead's fire, nil otherwise
@property (nonatomic, copy) void (^onMain)(void);
@property (nonatomic, copy) void (^onCancel)(void);
@property (nonatomic, copy) void (^onMore)(void);
@property (nonatomic, copy) void (^onHearth)(void);
@property (nonatomic, copy) void (^onLongPress)(void);
- (void)bureauArrange;                          // lays the views out for its look, once
- (void)bureauSetHearthSide:(CGFloat)side;      // the lead: its hearth follows the screen
- (void)bureauSetPlace:(BureauRowPlace)place;   // a row: its corners and its separator
- (void)bureauLayoutButtons;                    // the lead: its button on the axis, once shown or hidden
@end

@implementation BureauPCCardCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _bureauHearthBox = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
        _bureauHearthBox.translatesAutoresizingMaskIntoConstraints = NO;
        _bureauWall = [[BureauBrickWallView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
        _bureauWall.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _bureauHearth = [[BureauRowHearthView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
        _bureauHearth.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _bureauHearth.userInteractionEnabled = NO;
        [_bureauHearthBox addSubview:_bureauWall];
        [_bureauHearthBox addSubview:_bureauHearth];
        _bureauHearthBox.tag = BureauHearthBoxTag;
        _bureauHearthBox.isAccessibilityElement = YES;
        _bureauHearthBox.accessibilityTraits = UIAccessibilityTraitButton;
        [_bureauHearthBox addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bureauHearthTapped)]];

        _bureauName = [[UILabel alloc] init];
        _bureauName.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        _bureauName.adjustsFontForContentSizeCategory = YES;
        _bureauName.numberOfLines = 2;
        _bureauName.textColor = UIColor.labelColor;
        _bureauName.isAccessibilityElement = NO;
        _bureauStatus = [[UILabel alloc] init];
        _bureauStatus.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _bureauStatus.adjustsFontForContentSizeCategory = YES;
        _bureauStatus.numberOfLines = 2;
        _bureauStatus.isAccessibilityElement = NO;

        _bureauMore = [UIButton buttonWithType:UIButtonTypeSystem];
        [_bureauMore setImage:[UIImage systemImageNamed:@"ellipsis" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
        _bureauMore.tintColor = UIColor.secondaryLabelColor;
        [_bureauMore addTarget:self action:@selector(bureauMoreTapped) forControlEvents:UIControlEventTouchUpInside];

        _bureauMain = [UIButton buttonWithType:UIButtonTypeSystem];
        [_bureauMain addTarget:self action:@selector(bureauMainTapped) forControlEvents:UIControlEventTouchUpInside];
        _bureauCancel = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *cancel = [UIButtonConfiguration grayButtonConfiguration];
        cancel.image = [UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightBold]];
        cancel.baseForegroundColor = UIColor.labelColor;
        cancel.cornerStyle = UIButtonConfigurationCornerStyleFixed;
        cancel.background.cornerRadius = 12;
        _bureauCancel.configuration = cancel;
        _bureauCancel.accessibilityLabel = @"Annuler la connexion";
        [_bureauCancel addTarget:self action:@selector(bureauCancelTapped) forControlEvents:UIControlEventTouchUpInside];
        _bureauButtons = [[UIStackView alloc] initWithArrangedSubviews:@[_bureauMain, _bureauCancel]];
        _bureauButtons.axis = UILayoutConstraintAxisHorizontal;
        _bureauButtons.spacing = 8;

        [self bureauArrange];

        UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(bureauPressed:)];
        press.minimumPressDuration = 0.45;
        [self.contentView addGestureRecognizer:press];
    }
    return self;
}

- (BureauCardStyle)bureauStyle {
    return BureauCardStyleCard;
}

- (CAGradientLayer *)bureauGlow {
    return nil;
}

// A card (largest text sizes): hearth, name and ⋯ on top, the big button under them
- (void)bureauArrange {
    UIView *content = self.contentView;
    content.backgroundColor = BureauListCardColor();
    content.layer.cornerRadius = 26;
    content.layer.cornerCurve = kCACornerCurveContinuous;
    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[self.bureauName, self.bureauStatus]];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.spacing = 1;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[self.bureauHearthBox, labels, self.bureauMore]];
    top.axis = UILayoutConstraintAxisHorizontal;
    top.alignment = UIStackViewAlignmentCenter;
    top.spacing = 12;
    UIStackView *outer = [[UIStackView alloc] initWithArrangedSubviews:@[top, self.bureauButtons]];
    outer.axis = UILayoutConstraintAxisVertical;
    outer.spacing = 14;
    outer.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:outer];
    NSLayoutConstraint *bottom = [outer.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-14];
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [outer.topAnchor constraintEqualToAnchor:content.topAnchor constant:14],
        [outer.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [outer.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
        bottom,
        [self.bureauHearthBox.widthAnchor constraintEqualToConstant:44],
        [self.bureauHearthBox.heightAnchor constraintEqualToConstant:44],
        [self.bureauMore.widthAnchor constraintEqualToConstant:44],
        [self.bureauMore.heightAnchor constraintEqualToConstant:44],
        [self.bureauMain.heightAnchor constraintGreaterThanOrEqualToConstant:50],
        [self.bureauCancel.widthAnchor constraintEqualToConstant:50],
        [self.bureauCancel.heightAnchor constraintEqualToAnchor:self.bureauMain.heightAnchor],
    ]];
    [labels setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [self.bureauMore setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
}

- (void)bureauSetHearthSide:(CGFloat)side {
}

- (void)bureauSetPlace:(BureauRowPlace)place {
}

- (void)bureauLayoutButtons {
}

- (void)bureauHearthTapped {
    if (self.onHearth != nil) {
        self.onHearth();
    }
}

- (void)bureauMoreTapped {
    if (self.onMore != nil) {
        self.onMore();
    }
}

- (void)bureauMainTapped {
    if (self.onMain != nil) {
        self.onMain();
    }
}

- (void)bureauCancelTapped {
    if (self.onCancel != nil) {
        self.onCancel();
    }
}

- (void)bureauPressed:(UILongPressGestureRecognizer *)press {
    if (press.state == UIGestureRecognizerStateBegan && self.onLongPress != nil) {
        self.onLongPress();
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.bureauHearth.alpha = 1;
    self.bureauHearth.hidden = NO;
    [self.bureauHearth setPressed:NO];
    [self.bureauWall setShown:NO animated:NO];
    self.bureauSignature = nil;
}
@end

// Another PC: one line (hearth, name and state, a small button, ⋯) in its section's rounded block
@interface BureauPCRowCell : BureauPCCardCell
@end

@implementation BureauPCRowCell {
    UIView *_separator;
}

- (BureauCardStyle)bureauStyle {
    return BureauCardStyleRow;
}

- (void)bureauArrange {
    UIView *content = self.contentView;
    content.backgroundColor = BureauListCardColor();
    content.layer.cornerRadius = 26;
    content.layer.cornerCurve = kCACornerCurveContinuous;
    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[self.bureauName, self.bureauStatus]];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.spacing = 1;
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[self.bureauHearthBox, labels, self.bureauButtons, self.bureauMore]];
    line.axis = UILayoutConstraintAxisHorizontal;
    line.alignment = UIStackViewAlignmentCenter;
    line.spacing = 12;
    [line setCustomSpacing:6 afterView:self.bureauButtons];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:line];
    _separator = [[UIView alloc] init];
    _separator.translatesAutoresizingMaskIntoConstraints = NO;
    _separator.userInteractionEnabled = NO;
    _separator.hidden = YES;
    _separator.backgroundColor = BureauLightDark([UIColor colorWithWhite:0 alpha:0.08], [UIColor colorWithWhite:1 alpha:0.08]);
    [content addSubview:_separator];
    NSLayoutConstraint *bottom = [line.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-10];
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [line.topAnchor constraintEqualToAnchor:content.topAnchor constant:10],
        [line.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
        [line.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        bottom,
        [self.bureauHearthBox.widthAnchor constraintEqualToConstant:40],
        [self.bureauHearthBox.heightAnchor constraintEqualToConstant:40],
        [self.bureauMore.widthAnchor constraintEqualToConstant:40],
        [self.bureauMore.heightAnchor constraintEqualToConstant:44],
        [self.bureauMain.heightAnchor constraintGreaterThanOrEqualToConstant:30],
        [self.bureauCancel.widthAnchor constraintEqualToConstant:30],
        [self.bureauCancel.heightAnchor constraintEqualToAnchor:self.bureauMain.heightAnchor],
        [_separator.topAnchor constraintEqualToAnchor:content.topAnchor],
        [_separator.leadingAnchor constraintEqualToAnchor:labels.leadingAnchor],
        [_separator.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [_separator.heightAnchor constraintEqualToConstant:1.0 / MAX(UIScreen.mainScreen.scale, 1)],
    ]];
    // The name takes the room; the button keeps the size of its word (0.11.2-alpha: the priorities
    // were set on the stack of buttons, which has no size of its own, so the button took the room)
    [labels setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [labels setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    for (UIView *button in @[self.bureauMain, self.bureauCancel]) {
        [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    [self.bureauMore setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
}

- (void)bureauSetPlace:(BureauRowPlace)place {
    CACornerMask top = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    CACornerMask bottom = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    CACornerMask mask = top | bottom;
    if (place == BureauRowFirst) {
        mask = top;
    } else if (place == BureauRowMiddle) {
        mask = 0;
    } else if (place == BureauRowLast) {
        mask = bottom;
    }
    self.contentView.layer.maskedCorners = mask;
    _separator.hidden = place == BureauRowAlone || place == BureauRowFirst;
}
@end

// The PC in the lead: its hearth large in the middle, its light around it (4 times the hearth, a
// little under it, where the fire burns; pinned to it, in place from the first image), its name, its
// state, then its buttons across, 520 pt at most, with ⋯ at the end. All of it centred in the height
// the list gives it (all the free height: no empty half of the screen).
@interface BureauPCHeroCell : BureauPCCardCell
@end

@implementation BureauPCHeroCell {
    BureauGradientView *_light;
    UIView *_balance;           // blank on the left of the button, as wide as ⋯ on its right
    NSLayoutConstraint *_side;
    NSLayoutConstraint *_sideHeight;
    NSLayoutConstraint *_lightLift;
}

- (BureauCardStyle)bureauStyle {
    return BureauCardStyleHero;
}

- (CAGradientLayer *)bureauGlow {
    return (CAGradientLayer *)_light.layer;
}

- (void)bureauArrange {
    UIView *content = self.contentView;
    content.backgroundColor = UIColor.clearColor;
    _light = [[BureauGradientView alloc] init];
    _light.translatesAutoresizingMaskIntoConstraints = NO;
    _light.userInteractionEnabled = NO;
    CAGradientLayer *glow = (CAGradientLayer *)_light.layer;
    glow.type = kCAGradientLayerRadial;
    glow.startPoint = CGPointMake(0.5, 0.5);
    glow.endPoint = CGPointMake(1, 1);
    glow.locations = @[@0, @0.34, @0.66];
    glow.opacity = 0;
    [content addSubview:_light];
    self.bureauName.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle1] scaledFontForFont:[UIFont systemFontOfSize:28 weight:UIFontWeightBold]];
    self.bureauName.textAlignment = NSTextAlignmentCenter;
    self.bureauStatus.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.bureauStatus.textAlignment = NSTextAlignmentCenter;
    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[self.bureauName, self.bureauStatus]];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.alignment = UIStackViewAlignmentCenter;
    labels.spacing = 2;
    // The button on the axis of the hearth and the name (0.11.1-alpha: it sat left of it, pushed by
    // ⋯; « le bouton pas centré fait bizarre »): a blank as wide as ⋯ balances it on the left
    _balance = [[UIView alloc] init];
    _balance.userInteractionEnabled = NO;
    _balance.isAccessibilityElement = NO;
    [self.bureauButtons insertArrangedSubview:_balance atIndex:0];
    [self.bureauButtons addArrangedSubview:self.bureauMore];
    self.bureauButtons.spacing = 10;
    UIStackView *outer = [[UIStackView alloc] initWithArrangedSubviews:@[self.bureauHearthBox, labels, self.bureauButtons]];
    outer.axis = UILayoutConstraintAxisVertical;
    outer.alignment = UIStackViewAlignmentCenter;
    [outer setCustomSpacing:10 afterView:self.bureauHearthBox];
    [outer setCustomSpacing:20 afterView:labels];
    outer.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:outer];
    NSLayoutConstraint *middle = [outer.centerYAnchor constraintEqualToAnchor:content.centerYAnchor];
    middle.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *across = [self.bureauButtons.widthAnchor constraintEqualToAnchor:outer.widthAnchor];
    across.priority = UILayoutPriorityDefaultHigh;
    _side = [self.bureauHearthBox.widthAnchor constraintEqualToConstant:148];
    _sideHeight = [self.bureauHearthBox.heightAnchor constraintEqualToConstant:148];
    _lightLift = [_light.centerYAnchor constraintEqualToAnchor:self.bureauHearthBox.centerYAnchor constant:12];
    [NSLayoutConstraint activateConstraints:@[
        middle,
        [outer.topAnchor constraintGreaterThanOrEqualToAnchor:content.topAnchor constant:16],
        [outer.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-18],
        [outer.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [outer.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        across,
        [self.bureauButtons.widthAnchor constraintLessThanOrEqualToConstant:520],
        [labels.widthAnchor constraintLessThanOrEqualToAnchor:outer.widthAnchor],
        _side,
        _sideHeight,
        [self.bureauMore.widthAnchor constraintEqualToConstant:52],
        [self.bureauMore.heightAnchor constraintEqualToAnchor:self.bureauMain.heightAnchor],
        [_balance.widthAnchor constraintEqualToConstant:52],
        [self.bureauMain.heightAnchor constraintGreaterThanOrEqualToConstant:52],
        [self.bureauCancel.widthAnchor constraintEqualToConstant:52],
        [self.bureauCancel.heightAnchor constraintEqualToAnchor:self.bureauMain.heightAnchor],
        [_light.centerXAnchor constraintEqualToAnchor:self.bureauHearthBox.centerXAnchor],
        _lightLift,
        [_light.widthAnchor constraintEqualToAnchor:self.bureauHearthBox.widthAnchor multiplier:4],
        [_light.heightAnchor constraintEqualToAnchor:_light.widthAnchor],
    ]];
    [self.bureauMain setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [self.bureauMore setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.bureauCancel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self bureauApplyLight];
}

// The blank shows when something sits on the right of the button (⋯, or ✕ while waiting). Without a
// main button, ⋯ alone is centred; with the largest text sizes the button takes the room (its words
// would be cut)
- (void)bureauLayoutButtons {
    BOOL beside = !self.bureauMore.hidden || !self.bureauCancel.hidden;
    _balance.hidden = self.bureauMain.hidden || !beside || BureauBigText(self.traitCollection);
}

- (void)bureauSetHearthSide:(CGFloat)side {
    if (fabs(_side.constant - side) < 0.5) {
        return;
    }
    _side.constant = side;
    _sideHeight.constant = side;
    _lightLift.constant = round(side * 0.08);
}

// The emerald of the fire, faint (stronger in the dark)
- (void)bureauApplyLight {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *flame = dark ? BureauFlame() : BureauListFlameLight();
    CGFloat alpha = dark ? 0.20 : 0.13;
    CAGradientLayer *glow = (CAGradientLayer *)_light.layer;
    glow.colors = @[(id)[flame colorWithAlphaComponent:alpha].CGColor,
                    (id)[flame colorWithAlphaComponent:alpha * 0.3].CGColor,
                    (id)[flame colorWithAlphaComponent:0].CGColor];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self bureauApplyLight];
    }
}
@end

// No PC at all: a large hearth whose ember glows very slowly
@interface BureauEmptyCell : UICollectionViewCell
+ (CGFloat)bureauNeededHeightForWidth:(CGFloat)width;
@end

@implementation BureauEmptyCell

static NSString *const BureauEmptyDetail = @"Les PC du même réseau qui ont Sunshine apparaissent ici.";

// Height the message needs at this width (hearth, title, text, and its 20 pt lift above the middle)
+ (CGFloat)bureauNeededHeightForWidth:(CGFloat)width {
    UIFont *titleFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2] scaledFontForFont:[UIFont systemFontOfSize:22 weight:UIFontWeightSemibold]];
    UIFont *detailFont = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    CGFloat textWidth = MAX(100, MIN(320, width - 40));
    CGRect detail = [BureauEmptyDetail boundingRectWithSize:CGSizeMake(textWidth, CGFLOAT_MAX)
                                                    options:NSStringDrawingUsesLineFragmentOrigin
                                                 attributes:@{NSFontAttributeName: detailFont} context:nil];
    CGFloat stack = 108 + 16 + ceil(titleFont.lineHeight) + 10 + ceil(detail.size.height);
    return ceil(stack + 2 * 20 + 24);
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        BureauRowHearthView *hearth = [[BureauRowHearthView alloc] initWithFrame:CGRectMake(0, 0, 108, 108)];
        hearth.translatesAutoresizingMaskIntoConstraints = NO;
        hearth.dormant = YES;
        UILabel *title = [[UILabel alloc] init];
        title.text = @"Aucun PC";
        title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2] scaledFontForFont:[UIFont systemFontOfSize:22 weight:UIFontWeightSemibold]];
        title.adjustsFontForContentSizeCategory = YES;
        title.textAlignment = NSTextAlignmentCenter;
        UILabel *detail = [[UILabel alloc] init];
        detail.text = BureauEmptyDetail;
        detail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        detail.adjustsFontForContentSizeCategory = YES;
        detail.textColor = UIColor.secondaryLabelColor;
        detail.textAlignment = NSTextAlignmentCenter;
        detail.numberOfLines = 0;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[hearth, title, detail]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 10;
        [stack setCustomSpacing:16 afterView:hearth];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [hearth.widthAnchor constraintEqualToConstant:108],
            [hearth.heightAnchor constraintEqualToConstant:108],
            [stack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor constant:-20],
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [stack.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [detail.widthAnchor constraintLessThanOrEqualToConstant:320],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = @"Aucun PC. Les PC du même réseau qui ont Sunshine apparaissent ici.";
        self.accessibilityTraits = UIAccessibilityTraitStaticText;
    }
    return self;
}
@end

// Top of the screen: the large title and the gear, on one line
@interface BureauTitleCell : UICollectionViewCell
@property (nonatomic, readonly) UIButton *bureauGear;
+ (CGFloat)bureauHeight;
@end

@implementation BureauTitleCell

// Its height: the title on one line, 6 pt above and 2 pt below
+ (CGFloat)bureauHeight {
    UIFont *font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle] scaledFontForFont:[UIFont systemFontOfSize:34 weight:UIFontWeightBold]];
    return 6 + ceil(font.lineHeight) + 2;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        UILabel *title = [[UILabel alloc] init];
        title.text = @"Mes PC";
        title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle] scaledFontForFont:[UIFont systemFontOfSize:34 weight:UIFontWeightBold]];
        title.adjustsFontForContentSizeCategory = YES;
        title.accessibilityTraits = UIAccessibilityTraitHeader;
        title.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *c = nil;
        if (@available(iOS 26.0, *)) {
            c = [UIButtonConfiguration glassButtonConfiguration];
        }
        if (c == nil) {
            c = [UIButtonConfiguration grayButtonConfiguration];
        }
        c.image = [UIImage systemImageNamed:@"gearshape" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium]];
        c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        c.baseForegroundColor = UIColor.labelColor;
        c.contentInsets = NSDirectionalEdgeInsetsZero;
        _bureauGear = [UIButton buttonWithConfiguration:c primaryAction:nil];
        _bureauGear.accessibilityLabel = @"Réglages";
        _bureauGear.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:title];
        [self.contentView addSubview:_bureauGear];
        NSLayoutConstraint *bottom = [title.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-2];
        bottom.priority = UILayoutPriorityRequired - 1;
        [NSLayoutConstraint activateConstraints:@[
            [title.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
            [title.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [title.trailingAnchor constraintLessThanOrEqualToAnchor:_bureauGear.leadingAnchor constant:-12],
            bottom,
            [_bureauGear.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_bureauGear.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
            [_bureauGear.widthAnchor constraintEqualToConstant:44],
            [_bureauGear.heightAnchor constraintEqualToConstant:44],
        ]];
    }
    return self;
}
@end

// Title of a section ("Disponible", "Hors ligne", "À appairer"), small capitals like iOS lists
@interface BureauSectionHeaderView : UICollectionReusableView
@property (nonatomic, readonly) UILabel *bureauLabel;
- (void)bureauSetTitle:(NSString *)title;
@end

@implementation BureauSectionHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _bureauLabel = [[UILabel alloc] init];
        _bureauLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]];
        _bureauLabel.adjustsFontForContentSizeCategory = YES;
        _bureauLabel.textColor = UIColor.secondaryLabelColor;
        _bureauLabel.accessibilityTraits = UIAccessibilityTraitHeader;
        _bureauLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_bureauLabel];
        NSLayoutConstraint *bottom = [_bureauLabel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-7];
        bottom.priority = UILayoutPriorityRequired - 1;
        [NSLayoutConstraint activateConstraints:@[
            [_bureauLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:22],
            [_bureauLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
            [_bureauLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-16],
            bottom,
        ]];
    }
    return self;
}

- (void)bureauSetTitle:(NSString *)title {
    NSString *upper = [title uppercaseStringWithLocale:[NSLocale localeWithLocaleIdentifier:@"fr_FR"]];
    self.bureauLabel.attributedText = [[NSAttributedString alloc] initWithString:upper attributes:@{NSKernAttributeName: @0.4}];
    self.bureauLabel.accessibilityLabel = title;
}
@end

// Sheet of the ⋯ button (and of a long press on a card): a page of grouped rows. The first page
// starts with the PC (hearth, name, state); the others ("Dépannage", "Ouvrir une appli") have a bar.
@interface BureauPanelPage : UITableViewController
@property (nonatomic, strong) UIView *bureauHeader;
@property (nonatomic, copy) NSArray<NSArray<NSDictionary *> *> *bureauRows;
@property (nonatomic, readonly) CGFloat bureauFitHeight;
@end

@implementation BureauPanelPage {
    CGFloat _fitHeight;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (CGFloat)bureauFitHeight {
    return _fitHeight;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.sectionHeaderHeight = 6;
    self.tableView.sectionFooterHeight = 6;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 0;
    }
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    [self.tableView registerClass:[UITableViewCell class] forCellReuseIdentifier:@"Row"];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:(self.bureauHeader != nil) animated:animated];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.bureauHeader == nil) {
        return;
    }
    // The PC above the rows, as wide as the table (its text follows the text size)
    CGFloat width = self.tableView.bounds.size.width;
    if (width > 1 && (self.tableView.tableHeaderView != self.bureauHeader || fabs(self.bureauHeader.frame.size.width - width) > 0.5)) {
        CGSize size = [self.bureauHeader systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                                       withHorizontalFittingPriority:UILayoutPriorityRequired
                                             verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        self.bureauHeader.frame = CGRectMake(0, 0, width, MAX(76, ceil(size.height)));
        self.tableView.tableHeaderView = self.bureauHeader;
    }
    // The sheet takes the height of the first page
    CGFloat height = ceil(self.tableView.contentSize.height + 12);
    if (fabs(height - _fitHeight) > 1) {
        _fitHeight = height;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationController *sheet = self.navigationController.sheetPresentationController;
            [sheet animateChanges:^{
                [sheet invalidateDetents];
            }];
        }
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.bureauRows.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.bureauRows[section].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = self.bureauRows[indexPath.section][indexPath.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Row" forIndexPath:indexPath];
    UIListContentConfiguration *c = [cell defaultContentConfiguration];
    c.text = row[@"t"];
    BOOL red = [row[@"red"] boolValue];
    if (row[@"i"] != nil) {
        c.image = [UIImage systemImageNamed:row[@"i"]];
        c.imageProperties.tintColor = red ? UIColor.systemRedColor : UIColor.labelColor;
    }
    if (red) {
        c.textProperties.color = UIColor.systemRedColor;
    }
    if ([row[@"center"] boolValue]) {
        c.textProperties.alignment = UIListContentTextAlignmentCenter;
        c.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    }
    c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(14, c.directionalLayoutMargins.leading, 14, c.directionalLayoutMargins.trailing);
    cell.contentConfiguration = c;
    cell.accessoryType = [row[@"chevron"] boolValue] ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    BOOL (^isOn)(void) = row[@"on"];
    if (isOn != nil) {
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = isOn();
        toggle.onTintColor = BureauAccent();
        toggle.tag = indexPath.section * 1000 + indexPath.row;
        [toggle addTarget:self action:@selector(bureauToggled:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return cell;
}

- (void)bureauToggled:(UISwitch *)toggle {
    NSDictionary *row = self.bureauRows[toggle.tag / 1000][toggle.tag % 1000];
    void (^set)(BOOL) = row[@"set"];
    if (set != nil) {
        set(toggle.on);
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = self.bureauRows[indexPath.section][indexPath.row];
    void (^run)(BureauPanelPage *) = row[@"run"];
    if (run != nil) {
        run(self);
    }
}
@end
#endif

#if !TARGET_OS_TV
#pragma mark - Accio PC: association by QR code or manual code (BureauAssociation.h)

static NSString *const BureauBase32Alphabet = @"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

// RFC 4648 base 32 without padding, as the PC writes it; nil if a character is not of the alphabet
// or the unused bits of the last character are not zero
static NSData *BureauBase32Decode(NSString *text) {
    NSMutableData *bytes = [NSMutableData data];
    uint32_t buffer = 0;
    int bits = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        NSUInteger value = [BureauBase32Alphabet rangeOfString:[text substringWithRange:NSMakeRange(i, 1)]].location;
        if (value == NSNotFound) {
            return nil;
        }
        buffer = (buffer << 5) | (uint32_t)value;
        bits += 5;
        if (bits >= 8) {
            uint8_t byte = (uint8_t)(buffer >> (bits - 8));
            [bytes appendBytes:&byte length:1];
            bits -= 8;
        }
        buffer &= (1u << bits) - 1;
    }
    return buffer == 0 ? bytes : nil;
}

static BOOL BureauAllCharacters(NSString *text, NSString *allowed) {
    NSCharacterSet *outside = [[NSCharacterSet characterSetWithCharactersInString:allowed] invertedSet];
    return text.length > 0 && [text rangeOfCharacterFromSet:outside].location == NSNotFound;
}

@implementation BureauAssociation

- (NSString *)addressPort {
    return [Utils addressAndPortToAddressPortString:self.address port:self.port];
}

// ACCIO:<version>:<token>:<fingerprint>:<code>:<address>[:<port>] (v1 legacy, v2 native):
// fingerprint = the first 128 bits of the SHA-256 of the engine certificate in base 32, address =
// the IPv4 in 8 hexadecimal digits, port only when it is not 48989
+ (instancetype)associationFromQRCode:(NSString *)text newer:(BOOL *)newer {
    if (newer != NULL) {
        *newer = NO;
    }
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@":"];
    if (parts.count < 2 || ![parts[0] isEqualToString:@"ACCIO"]) {
        return nil;
    }
    if (![parts[1] isEqualToString:@"1"] && ![parts[1] isEqualToString:@"2"]) {
        if (newer != NULL && BureauAllCharacters(parts[1], @"0123456789") && parts[1].integerValue > 2) {
            *newer = YES;
        }
        return nil;
    }
    if (parts.count != 6 && parts.count != 7) {
        return nil;
    }
    NSString *token = parts[2];
    NSData *fingerprint = parts[3].length == 26 ? BureauBase32Decode(parts[3]) : nil;
    NSString *pin = parts[4];
    NSString *hex = parts[5];
    if (token.length != 16 || !BureauAllCharacters(token, BureauBase32Alphabet) || fingerprint.length != 16 ||
        pin.length != 4 || !BureauAllCharacters(pin, @"0123456789") ||
        hex.length != 8 || !BureauAllCharacters(hex, @"0123456789ABCDEF")) {
        return nil;
    }
    unsigned int port = 48989;
    if (parts.count == 7) {
        if (parts[6].length > 5 || !BureauAllCharacters(parts[6], @"0123456789")) {
            return nil;
        }
        port = (unsigned int)parts[6].integerValue;
        if (port == 0 || port > 65535) {
            return nil;
        }
    }
    unsigned int ip = 0;
    [[NSScanner scannerWithString:hex] scanHexInt:&ip];
    BureauAssociation *association = [[BureauAssociation alloc] init];
    association.token = token;
    association.fingerprint = fingerprint;
    association.pin = pin;
    association.address = [NSString stringWithFormat:@"%u.%u.%u.%u", (ip >> 24) & 0xFF, (ip >> 16) & 0xFF, (ip >> 8) & 0xFF, ip & 0xFF];
    association.port = (unsigned short)port;
    association.native = [parts[1] isEqualToString:@"2"];
    if (association.native && (port < 4 || port > 65526)) return nil;
    return association;
}

// What the PC's box holds after the manual code: {"jeton", "empreinte" (64 hexadecimal digits),
// "code", "port", "nom"} (companion, docs/collage.md)
+ (instancetype)associationFromBox:(NSData *)box address:(NSString *)address {
    NSDictionary *content = [NSJSONSerialization JSONObjectWithData:box options:0 error:NULL];
    if (![content isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *token = content[@"jeton"], *hex = content[@"empreinte"], *pin = content[@"code"], *name = content[@"nom"];
    NSNumber *port = content[@"port"];
    id engine = content[@"moteur"];
    if (engine && ![engine isEqual:@"natif"] && ![engine isEqual:@"historique"]) return nil;
    if (![token isKindOfClass:[NSString class]] || token.length != 16 || !BureauAllCharacters(token, BureauBase32Alphabet) ||
        ![hex isKindOfClass:[NSString class]] || hex.length != 64 || !BureauAllCharacters(hex.lowercaseString, @"0123456789abcdef") ||
        ![pin isKindOfClass:[NSString class]] || pin.length != 4 || !BureauAllCharacters(pin, @"0123456789") ||
        ![port isKindOfClass:[NSNumber class]] || port.integerValue <= 0 || port.integerValue > 65535) {
        return nil;
    }
    BureauAssociation *association = [[BureauAssociation alloc] init];
    association.token = token;
    association.fingerprint = [Utils hexToBytes:hex];
    association.pin = pin;
    association.address = address;
    association.port = (unsigned short)port.integerValue;
    association.name = [name isKindOfClass:[NSString class]] ? name : nil;
    association.manual = YES;
    association.native = [engine isEqual:@"natif"];
    if (association.native && (port.integerValue < 4 || port.integerValue > 65526)) return nil;
    return association.fingerprint.length == 32 ? association : nil;
}
@end

#pragma mark Scanner

@interface BureauScannerViewController () <AVCaptureMetadataOutputObjectsDelegate>
@end

@implementation BureauScannerViewController {
    UIView *_finder;                       // the camera, in a rounded square
    CAShapeLayer *_corners;                // emerald corners over it
    UIView *_unavailable;                  // instead of the picture: no camera, or refused
    UILabel *_unavailableLabel;
    UIButton *_allow;
    UIVisualEffectView *_hint;             // capsule at the bottom of the camera: what was seen
    UILabel *_hintLabel;
    UIButton *_code;
    UIButton *_address;
    AVCaptureSession *_session;
    AVCaptureVideoPreviewLayer *_preview;
    id _rotation;                          // AVCaptureDeviceRotationCoordinator (iOS 17+)
    dispatch_queue_t _sessionQueue;
    NSString *_lastSeen;
    NSUInteger _hintGeneration;
    BOOL _done;
#if DEBUG
    BOOL _sample;                          // simulator screenshots: a PC's QR code instead of the camera
#endif
}

static void *BureauScannerRotationContext = &BureauScannerRotationContext;

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Ajouter un PC";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                           target:self action:@selector(bureauClose)];
    _sessionQueue = dispatch_queue_create("accio.scanner", DISPATCH_QUEUE_SERIAL);

    _finder = [[UIView alloc] init];
    _finder.backgroundColor = BureauHearth();
    _finder.layer.cornerRadius = 28;
    _finder.layer.cornerCurve = kCACornerCurveContinuous;
    _finder.clipsToBounds = YES;
    // The camera is dark whatever the phone: its texts and buttons too
    _finder.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _finder.accessibilityLabel = @"Appareil photo";
    [self.view addSubview:_finder];

    _corners = [CAShapeLayer layer];
    _corners.fillColor = nil;
    _corners.strokeColor = BureauFlame().CGColor;
    _corners.lineWidth = 5;
    _corners.lineCap = kCALineCapRound;
    _corners.lineJoin = kCALineJoinRound;
    _corners.hidden = YES;
    [_finder.layer addSublayer:_corners];

    _unavailable = [[UIView alloc] init];
    _unavailable.hidden = YES;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:34 weight:UIImageSymbolWeightMedium];
    UIImageView *symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"camera" withConfiguration:config]];
    symbol.tintColor = BureauFlame();
    symbol.tag = 1;
    [_unavailable addSubview:symbol];
    _unavailableLabel = [[UILabel alloc] init];
    _unavailableLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _unavailableLabel.adjustsFontForContentSizeCategory = YES;
    _unavailableLabel.textColor = UIColor.labelColor;
    _unavailableLabel.textAlignment = NSTextAlignmentCenter;
    _unavailableLabel.numberOfLines = 0;
    [_unavailable addSubview:_unavailableLabel];
    __weak typeof(self) weakSelf = self;
    _allow = BureauGlassButton(@"Autoriser", BureauMessagePrimary, self.traitCollection, ^{
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
    });
    _allow.hidden = YES;
    [_unavailable addSubview:_allow];
    [_finder addSubview:_unavailable];

    _hint = [[UIVisualEffectView alloc] initWithEffect:BureauGlassEffect()];
    _hint.layer.cornerRadius = 18;
    _hint.layer.cornerCurve = kCACornerCurveContinuous;
    _hint.clipsToBounds = YES;
    _hint.alpha = 0;
    _hintLabel = [[UILabel alloc] init];
    _hintLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _hintLabel.adjustsFontForContentSizeCategory = YES;
    _hintLabel.textColor = UIColor.labelColor;
    _hintLabel.textAlignment = NSTextAlignmentCenter;
    _hintLabel.numberOfLines = 0;
    [_hint.contentView addSubview:_hintLabel];
    [_finder addSubview:_hint];

    _code = BureauGlassButton(@"Saisir le code", BureauMessagePlain, self.traitCollection, ^{
        [weakSelf bureauLeave:^(BureauScannerViewController *s) {
            if (s.onManualCode != nil) {
                s.onManualCode();
            }
        }];
    });
    _address = BureauGlassButton(@"Saisir une adresse", BureauMessagePlain, self.traitCollection, ^{
        [weakSelf bureauLeave:^(BureauScannerViewController *s) {
            if (s.onAddress != nil) {
                s.onAddress();
            }
        }];
    });
    for (UIButton *button in @[_code, _address]) {
        button.translatesAutoresizingMaskIntoConstraints = YES;
        [self.view addSubview:button];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauStartCamera)
                                                 name:UIApplicationDidBecomeActiveNotification object:nil];
#if DEBUG
    _sample = [[NSProcessInfo processInfo].arguments containsObject:@"-AccioCaptureScanner"];
#endif
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_rotation != nil) {
        [_rotation removeObserver:self forKeyPath:@"videoRotationAngleForHorizonLevelPreview" context:BureauScannerRotationContext];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bureauStartCamera];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    AVCaptureSession *session = _session;
    dispatch_async(_sessionQueue, ^{
        [session stopRunning];
    });
}

- (void)bureauClose {
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

// Closes the scanner, then does what was asked
- (void)bureauLeave:(void (^)(BureauScannerViewController *))then {
    if (_done) {
        return;
    }
    _done = YES;
    [self.navigationController dismissViewControllerAnimated:YES completion:^{
        then(self);
    }];
}

#pragma mark Camera

- (void)bureauStartCamera {
#if DEBUG
    if (_sample) {
        [self bureauShowSample];
        return;
    }
#endif
    if (_done || _session != nil) {
        if (_session != nil && !_done) {
            AVCaptureSession *session = _session;
            dispatch_async(_sessionQueue, ^{
                if (!session.isRunning) {
                    [session startRunning];
                }
            });
        }
        return;
    }
    AVCaptureDevice *camera = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    if (camera == nil) {
        [self bureauShowUnavailable:@"Aucun appareil photo" allow:NO];
        return;
    }
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]) {
        case AVAuthorizationStatusAuthorized:
            [self bureauConfigure:camera];
            break;
        case AVAuthorizationStatusNotDetermined: {
            __weak typeof(self) weakSelf = self;
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (granted) {
                        [weakSelf bureauConfigure:camera];
                    } else {
                        [weakSelf bureauShowUnavailable:@"Appareil photo refusé" allow:YES];
                    }
                });
            }];
            break;
        }
        default:
            [self bureauShowUnavailable:@"Appareil photo refusé" allow:YES];
            break;
    }
}

- (void)bureauConfigure:(AVCaptureDevice *)camera {
    if (_session != nil || _done) {
        return;
    }
    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:camera error:&error];
    AVCaptureSession *session = [[AVCaptureSession alloc] init];
    AVCaptureMetadataOutput *output = [[AVCaptureMetadataOutput alloc] init];
    if (input == nil || ![session canAddInput:input] || ![session canAddOutput:output]) {
        [self bureauShowUnavailable:@"Appareil photo indisponible" allow:NO];
        return;
    }
    [session beginConfiguration];
    session.sessionPreset = AVCaptureSessionPresetHigh;
    [session addInput:input];
    [session addOutput:output];
    [session commitConfiguration];
    if (![output.availableMetadataObjectTypes containsObject:AVMetadataObjectTypeQRCode]) {
        [self bureauShowUnavailable:@"Appareil photo indisponible" allow:NO];
        return;
    }
    output.metadataObjectTypes = @[AVMetadataObjectTypeQRCode];
    [output setMetadataObjectsDelegate:self queue:dispatch_get_main_queue()];
    _session = session;
    _preview = [AVCaptureVideoPreviewLayer layerWithSession:session];
    _preview.videoGravity = AVLayerVideoGravityResizeAspectFill;
    [_finder.layer insertSublayer:_preview atIndex:0];
    if (@available(iOS 17.0, *)) {
        AVCaptureDeviceRotationCoordinator *rotation = [[AVCaptureDeviceRotationCoordinator alloc] initWithDevice:camera previewLayer:_preview];
        [rotation addObserver:self forKeyPath:@"videoRotationAngleForHorizonLevelPreview"
                      options:NSKeyValueObservingOptionInitial context:BureauScannerRotationContext];
        _rotation = rotation;
    }
    _unavailable.hidden = YES;
    _corners.hidden = NO;
    [self.view setNeedsLayout];
    dispatch_async(_sessionQueue, ^{
        [session startRunning];
    });
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != BureauScannerRotationContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self bureauRotatePreview];
    });
}

// The picture stays level whatever the orientation of the screen
- (void)bureauRotatePreview {
    AVCaptureConnection *connection = _preview.connection;
    if (connection == nil) {
        return;
    }
    if (@available(iOS 17.0, *)) {
        AVCaptureDeviceRotationCoordinator *rotation = _rotation;
        CGFloat angle = rotation.videoRotationAngleForHorizonLevelPreview;
        if ([connection isVideoRotationAngleSupported:angle]) {
            connection.videoRotationAngle = angle;
        }
    } else if (connection.isVideoOrientationSupported) {
        switch (self.view.window.windowScene.interfaceOrientation) {
            case UIInterfaceOrientationLandscapeLeft:  connection.videoOrientation = AVCaptureVideoOrientationLandscapeLeft; break;
            case UIInterfaceOrientationLandscapeRight: connection.videoOrientation = AVCaptureVideoOrientationLandscapeRight; break;
            default:                                   connection.videoOrientation = AVCaptureVideoOrientationPortrait; break;
        }
    }
}

- (void)bureauShowUnavailable:(NSString *)text allow:(BOOL)allow {
    _unavailableLabel.text = text;
    _allow.hidden = !allow;
    _unavailable.hidden = NO;
    _corners.hidden = YES;
    [self.view setNeedsLayout];
}

- (void)captureOutput:(AVCaptureOutput *)output didOutputMetadataObjects:(NSArray<__kindof AVMetadataObject *> *)metadataObjects
       fromConnection:(AVCaptureConnection *)connection {
    if (_done) {
        return;
    }
    for (AVMetadataObject *object in metadataObjects) {
        if (![object isKindOfClass:[AVMetadataMachineReadableCodeObject class]]) {
            continue;
        }
        NSString *text = ((AVMetadataMachineReadableCodeObject *)object).stringValue;
        if (text.length == 0) {
            continue;
        }
        BOOL newer = NO;
        BureauAssociation *association = [BureauAssociation associationFromQRCode:text newer:&newer];
        if (association != nil) {
            BureauHaptic(BureauHapticSuccess);
            AVCaptureSession *session = _session;
            dispatch_async(_sessionQueue, ^{
                [session stopRunning];
            });
            [self bureauLeave:^(BureauScannerViewController *s) {
                if (s.onAssociation != nil) {
                    s.onAssociation(association);
                }
            }];
            return;
        }
        // Another code: said once while it stays in view
        if (![text isEqualToString:_lastSeen]) {
            _lastSeen = text;
            BureauHaptic(BureauHapticWarning);
            [self bureauHint:newer ? @"Mets à jour Accio PC sur l'iPhone" : @"Ce n'est pas le code d'un PC"];
        }
        return;
    }
}

- (void)bureauHint:(NSString *)text {
    _hintLabel.text = text;
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    NSUInteger generation = ++_hintGeneration;
    [UIView animateWithDuration:BureauMotionQuick animations:^{
        self->_hint.alpha = 1;
    }];
    __weak typeof(self) weakSelf = self;
    BureauAfter(3, ^{
        BureauScannerViewController *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf->_hintGeneration != generation) {
            return;
        }
        strongSelf->_lastSeen = nil;
        [UIView animateWithDuration:BureauMotionQuick animations:^{
            strongSelf->_hint.alpha = 0;
        }];
    });
}

#if DEBUG
// Simulator screenshots: the QR code of a PC as the camera would show it
- (void)bureauShowSample {
    if (_finder.subviews.firstObject.tag == 77) {
        return;
    }
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:[@"ACCIO:1:K7F2QXM4TRDA3VW8:Q4ZT7M2KX9FWD3RB6NYC8PHV5G:4821:C0A8010A" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    [filter setValue:@"H" forKey:@"inputCorrectionLevel"];
    CIImage *code = [filter.outputImage imageByApplyingTransform:CGAffineTransformMakeScale(12, 12)];
    CGImageRef cg = [[CIContext context] createCGImage:code fromRect:code.extent];
    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage imageWithCGImage:cg]];
    CGImageRelease(cg);
    image.layer.magnificationFilter = kCAFilterNearest;
    image.contentMode = UIViewContentModeScaleAspectFit;
    UIView *paper = [[UIView alloc] init];
    paper.tag = 77;
    paper.backgroundColor = BureauCore();
    paper.layer.cornerRadius = 14;
    [paper addSubview:image];
    image.tag = 78;
    [_finder insertSubview:paper atIndex:0];
    _corners.hidden = NO;
    [self.view setNeedsLayout];
}
#endif

#pragma mark Layout

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGRect safe = UIEdgeInsetsInsetRect(self.view.bounds, insets);
    CGFloat margin = 24;
    CGFloat gap = 12;
    BOOL wide = safe.size.width > safe.size.height;
    CGFloat buttonsWidth = wide ? MIN(360, (safe.size.width - 3 * margin) / 2) : MIN(420, safe.size.width - 2 * margin);
    CGFloat codeHeight = MAX(50, [_code sizeThatFits:CGSizeMake(buttonsWidth, CGFLOAT_MAX)].height);
    CGFloat addressHeight = MAX(50, [_address sizeThatFits:CGSizeMake(buttonsWidth, CGFLOAT_MAX)].height);
    CGFloat buttonsHeight = codeHeight + gap + addressHeight;
    CGFloat side;
    CGRect finder;
    CGFloat buttonsX, buttonsY;
    if (wide) {
        side = MAX(120, MIN(safe.size.height - 2 * margin, safe.size.width - buttonsWidth - 3 * margin));
        CGFloat total = side + margin + buttonsWidth;
        CGFloat x = safe.origin.x + (safe.size.width - total) / 2;
        finder = CGRectMake(x, safe.origin.y + (safe.size.height - side) / 2, side, side);
        buttonsX = x + side + margin;
        buttonsY = safe.origin.y + (safe.size.height - buttonsHeight) / 2;
    } else {
        CGFloat room = safe.size.height - 2 * margin - 2 * margin - buttonsHeight;
        side = MAX(120, MIN(buttonsWidth, room));
        CGFloat total = side + 2 * margin + buttonsHeight;
        CGFloat top = safe.origin.y + MAX(margin, (safe.size.height - total) / 2 - margin);
        finder = CGRectMake(safe.origin.x + (safe.size.width - side) / 2, top, side, side);
        buttonsX = safe.origin.x + (safe.size.width - buttonsWidth) / 2;
        buttonsY = CGRectGetMaxY(finder) + 2 * margin;
    }
    _finder.frame = CGRectIntegral(finder);
    _code.frame = CGRectMake(buttonsX, buttonsY, buttonsWidth, codeHeight);
    _address.frame = CGRectMake(buttonsX, buttonsY + codeHeight + gap, buttonsWidth, addressHeight);

    CGRect inside = _finder.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _preview.frame = inside;
    _corners.frame = inside;
    _corners.path = [self bureauCornersIn:CGRectInset(inside, 22, 22)].CGPath;
    [CATransaction commit];
    [self bureauRotatePreview];

    // No camera: the symbol, the text and the button, centred
    _unavailable.frame = inside;
    UIView *symbol = [_unavailable viewWithTag:1];
    CGFloat width = inside.size.width - 2 * 20;
    CGSize labelSize = [_unavailableLabel sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    CGSize allowSize = _allow.hidden ? CGSizeZero : [_allow sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    CGFloat block = 44 + 12 + labelSize.height + (_allow.hidden ? 0 : 18 + MAX(50, allowSize.height));
    CGFloat y = (inside.size.height - block) / 2;
    symbol.frame = CGRectMake((inside.size.width - 44) / 2, y, 44, 44);
    _unavailableLabel.frame = CGRectMake(20, y + 56, width, labelSize.height);
    _allow.frame = CGRectMake((inside.size.width - MIN(width, allowSize.width)) / 2, CGRectGetMaxY(_unavailableLabel.frame) + 18,
                              MIN(width, allowSize.width), MAX(50, allowSize.height));

    // What was seen, at the bottom of the camera
    CGFloat hintWidth = MIN(inside.size.width - 32, [_hintLabel sizeThatFits:CGSizeMake(inside.size.width - 64, CGFLOAT_MAX)].width + 32);
    CGSize hintText = [_hintLabel sizeThatFits:CGSizeMake(hintWidth - 32, CGFLOAT_MAX)];
    CGFloat hintHeight = MAX(36, hintText.height + 16);
    _hint.frame = CGRectMake((inside.size.width - hintWidth) / 2, inside.size.height - 16 - hintHeight, hintWidth, hintHeight);
    _hint.layer.cornerRadius = MIN(18, hintHeight / 2);
    _hintLabel.frame = CGRectMake(16, (hintHeight - hintText.height) / 2, hintWidth - 32, hintText.height);

#if DEBUG
    UIView *paper = [_finder viewWithTag:77];
    if (paper != nil) {
        CGFloat size = inside.size.width * 0.56;
        paper.transform = CGAffineTransformIdentity;
        paper.frame = CGRectMake((inside.size.width - size) / 2, (inside.size.height - size) / 2, size, size);
        [paper viewWithTag:78].frame = CGRectInset(paper.bounds, size * 0.07, size * 0.07);
        paper.transform = CGAffineTransformMakeRotation(-0.06);
    }
#endif
}

// Four rounded corners of the target
- (UIBezierPath *)bureauCornersIn:(CGRect)r {
    CGFloat length = MIN(36, r.size.width / 5);
    CGFloat radius = 12;
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGFloat minX = CGRectGetMinX(r), maxX = CGRectGetMaxX(r), minY = CGRectGetMinY(r), maxY = CGRectGetMaxY(r);
    [path moveToPoint:CGPointMake(minX, minY + length)];
    [path addLineToPoint:CGPointMake(minX, minY + radius)];
    [path addArcWithCenter:CGPointMake(minX + radius, minY + radius) radius:radius startAngle:M_PI endAngle:1.5 * M_PI clockwise:YES];
    [path addLineToPoint:CGPointMake(minX + length, minY)];
    [path moveToPoint:CGPointMake(maxX - length, minY)];
    [path addLineToPoint:CGPointMake(maxX - radius, minY)];
    [path addArcWithCenter:CGPointMake(maxX - radius, minY + radius) radius:radius startAngle:1.5 * M_PI endAngle:0 clockwise:YES];
    [path addLineToPoint:CGPointMake(maxX, minY + length)];
    [path moveToPoint:CGPointMake(maxX, maxY - length)];
    [path addLineToPoint:CGPointMake(maxX, maxY - radius)];
    [path addArcWithCenter:CGPointMake(maxX - radius, maxY - radius) radius:radius startAngle:0 endAngle:0.5 * M_PI clockwise:YES];
    [path addLineToPoint:CGPointMake(maxX - length, maxY)];
    [path moveToPoint:CGPointMake(minX + length, maxY)];
    [path addLineToPoint:CGPointMake(minX + radius, maxY)];
    [path addArcWithCenter:CGPointMake(minX + radius, maxY - radius) radius:radius startAngle:0.5 * M_PI endAngle:M_PI clockwise:YES];
    [path addLineToPoint:CGPointMake(minX, maxY - length)];
    return path;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    _corners.strokeColor = BureauFlame().CGColor;
    [self.view setNeedsLayout];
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
    UIViewController* _pairAlert;
    LoadingFrameViewController* _loadingFrame;
    UIScrollView* hostScrollView;
    FrontViewPosition currentPosition;
    NSArray* _sortedAppList;
    NSCache* _boxArtCache;
    bool _background;
    NSUInteger _catalogueGeneration;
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
    NSDictionary<NSString *, BureauCardModel *> *_bureauHeldRows; // other PCs' cards, held while a session closes
    NSMutableSet<NSString *> *_bureauQuietRows;            // rows let go: their change shows quietly
    NSUInteger _bureauHoldGeneration;
    NSMutableDictionary<NSString*, NSDate*>* _bureauWakeUntil; // PCs being woken up, until when
    UICollectionViewDiffableDataSource<NSString *, NSString *> *_bureauDataSource; // "Mes PC": sections and cards
    NSDictionary<NSString *, BureauCardModel *> *_bureauModels; // what each card shows, by PC
    NSArray<NSString *> *_bureauSectionIds;   // sections shown, in order
    NSUInteger _bureauAvailableCount;          // "Disponible" or "Disponibles"
    BOOL _bureauPendingFetch;                  // the wait for a PC has started its search
    CFTimeInterval _bureauTsRunningSince;      // Tailscale up since (the PC may not be found yet)
    ASWebAuthenticationSession *_bureauAuthSession; // the page of Tailscale, open inside the app
    BOOL _bureauLoginStarting;                 // its link is being asked for
    BOOL _bureauRenewing;                      // "Prolonger": the page of Tailscale extends the login
    BOOL _bureauRenewProbe;                    // Tailscale runs during a pause for it
    long long _bureauRenewFrom;                // end of the login before (the new one replaces it)
    CFTimeInterval _bureauRenewAt;             // "Prolonger" touched at
    CFTimeInterval _bureauListShownAt;         // "Mes PC" on screen since (the reminder waits a bit)
    UIView *_bureauAddBar;
    UIButton *_bureauAddButton;
    BureauGradientView *_bureauAddFade;
    UIView *_bureauRemoteBusy;                 // working box while "Accès partout" changes from the list
    NSString *_bureauModeTipGoal;              // confirmed change whose bubble opens after the walls move
    BOOL _bureauModeRevealPending;             // that change waits for the settings sheet to close
    BureauRefreshRing *_bureauRefreshRing;     // pull to refresh
    BOOL _bureauRefreshArmed;
    BOOL _bureauRefreshing;
    BOOL _bureauRefreshClosing;                // the list closes back: the ring only fades
    NSTimeInterval _bureauRefreshStart;
    NSTimer *_bureauRefreshTimer;
    NSTimer *_bureauRemoteFastPoll;            // quicker checks until the change is confirmed
    NSLayoutConstraint *_bureauAddBottom;
    BureauTopShadeView *_bureauTopShade;
    NSLayoutConstraint *_bureauTopShadeHeight;
    BureauTipView *_bureauTip;                 // bubble of a hearth, if open
    NSString *_bureauTipKey;
    UITapGestureRecognizer *_bureauTipTap;
    BOOL _bureauTipScheduled;
    NSString *_bureauHeroKey;                  // PC in the lead of "Mes PC" (0.11.0-alpha)
    NSString *_bureauSessionHeroKey;           // explicit session choice, retained when it closes
    CGFloat _bureauHeroHeight;                 // its cell: all the free height, at least its natural one
    CGFloat _bureauHeroNatural;
    BOOL _bureauFittingHero;
    BOOL _bureauSplit;                         // landscape on a phone: the lead on the left of the list
    BOOL _bureauReloadAll;                     // the text size crossed the large sizes: cells built again
    BureauPCCardCell *_bureauHeroSide;         // the lead in landscape, beside the list
    NSLayoutConstraint *_bureauSideLeading;
    NSLayoutConstraint *_bureauSideTop;
    NSLayoutConstraint *_bureauSideBottom;
    NSLayoutConstraint *_bureauSideWidth;
    NSLayoutConstraint *_bureauAddBarLeading;
    NSDictionary<NSString *, NSNumber *> *_bureauSectionCounts; // rows per section, for their corners
    BureauGradientView *_bureauGround;         // the dark of the hearth, lighter in the middle
    CFTimeInterval _bureauTouchedAt;           // last touch on the list: the lead never changes under it
    BureauAssociation *_bureauAssociation;     // association under way (QR code or manual code)
    NSUInteger _bureauAssociationGeneration;   // a cancelled association drops its late answers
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
#if !TARGET_OS_TV
        // Association: the PC types the code itself, its card already says « Association… »
        if (self->_bureauAssociation != nil) {
            return;
        }
        NSString *pairTitle = self->_selectedHost != nil ? [NSString stringWithFormat:@"Appairer %@", BureauDisplayName(self->_selectedHost)] : @"Appairer";
#else
        NSString *pairTitle = @"Appairer";
#endif
        // The code in big and the waiting flame; the card leaves by itself when the PC answers
        BureauMessageCard *card = [BureauMessageCard cardWithTitle:pairTitle message:@"Sur le PC, saisis ce code dans Sunshine."];
        card.hearth = BureauFlameUnpaired;
        card.code = PIN;
        card.waiting = @"En attente du PC…";
        [card addButton:@"Annuler" style:BureauMessageCancel handler:^{
            self->_pairAlert = nil;
            [self->_discMan startDiscovery];
            [self hideLoadingFrame: ^{
                [self showHostSelectionView];
            }];
        }];
        self->_pairAlert = card;
        [[self activeViewController] presentViewController:self->_pairAlert animated:YES completion:nil];
    });
}

- (void)displayPairingFailureDialog:(NSString *)message {
    BureauMessageCard* failedDialog = [BureauMessageCard cardWithTitle:@"Appairage échoué" message:message];
    failedDialog.hearth = BureauFlameUnpaired;
    TemporaryHost *pairedHost = _selectedHost;
    if (pairedHost != nil) {
        [failedDialog addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
            [self bureauOpenHost:pairedHost view:nil];
        }];
    }
    [failedDialog addButton:(pairedHost != nil ? @"Fermer" : @"OK") style:BureauMessageCancel handler:nil];
    
    [_discMan startDiscovery];
    
    [self hideLoadingFrame: ^{
        [self showHostSelectionView];
        BureauPresentMessage([self activeViewController], failedDialog, 0, BureauHapticError);
    }];
}

- (void)pairFailed:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        if (self->_bureauAssociation != nil) {
            BOOL manual = self->_bureauAssociation.manual;
            [self bureauAssociationFailed:@"Association échouée" message:message manual:manual code:nil];
            return;
        }
#endif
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
        if (self->_bureauAssociation != nil) {
            BureauDiagEvent(@"assoc_ok", @{@"manual": @(self->_bureauAssociation.manual)});
            self->_bureauAssociation = nil;
            self->_bureauAssociationGeneration++;
        }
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
    if ((YES)) {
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
    if ((YES)) {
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
    // Lifecycle and selection are owned by the main thread. A response started before
    // backgrounding must not display an error over the next foreground connection.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self alreadyPaired]; });
        return;
    }
    if (_background) return;
    NSUInteger generation = ++_catalogueGeneration;
    BOOL usingCachedAppList = false;
#if !TARGET_OS_TV
    // Already paired with the PC of the QR code: nothing more to wait for
    dispatch_async(dispatch_get_main_queue(), ^{
        [self bureauEndAssociation];
    });
#endif
    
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
            if (self->_background || generation != self->_catalogueGeneration) return;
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
                if (self->_background || generation != self->_catalogueGeneration) return;
                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                BureauMessageCard* applistAlert = [BureauMessageCard cardWithTitle:@"Applis du PC indisponibles"
                                                             message:@"Le PC n'a pas envoyé ses applis. Si ça recommence, redémarre Sunshine sur le PC."];
                [applistAlert addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
                    [self bureauOpenHost:host view:nil];
                }];
                [applistAlert addButton:@"Fermer" style:BureauMessageCancel handler:nil];
                [self hideLoadingFrame: ^{
                    [self showHostSelectionView];
                    BureauPresentMessage([self activeViewController], applistAlert, 0, BureauHapticError);
                }];
                host.state = StateOffline;
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_background || generation != self->_catalogueGeneration) return;
                [self updateApplist:[appListResp getAppList] forHost:host];

                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                [self updateAppsForHost:host];
                [self->_appManager stopRetrieving];
                if (![host usesNativeTransport]) [self->_appManager retrieveAssetsFromHost:host];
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
    BureauMessageCard* alert = [BureauMessageCard cardWithTitle:@"Adresse introuvable"
                                          message:@"Aucun appareil ne répond à ce nom. Vérifie l'adresse du PC."];
    [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
    BureauPresentMessage([self activeViewController], alert, 0, BureauHapticError);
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
            
            // Don't bother polling if the server is already offline (unless it answered moments
            // ago: a search that failed while the PC closed its session, the app in the background)
#if !TARGET_OS_TV
            BOOL giveUp = host.state == StateOffline && !BureauRecentlyAlive(BureauHostKey(host));
#else
            BOOL giveUp = host.state == StateOffline;
#endif
            if (giveUp) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }
            
            // Native session state already comes from the pinned companion channel.
            // This also covers a cold catalogue and returning from a background session.
            if ([host usesNativeTransport] && host.pairState == PairStatePaired) {
                [self alreadyPaired];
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
                    
                    BureauMessageCard* applistAlert = [BureauMessageCard cardWithTitle:@"PC injoignable"
                                                                 message:@"Le PC ne répond pas. Vérifie qu'il est allumé et que Sunshine tourne."];
                    [applistAlert addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
                        [self bureauOpenHost:host view:nil];
                    }];
                    [applistAlert addButton:@"Fermer" style:BureauMessageCancel handler:nil];
                    
                    // Only display an alert if this was the result of a real
                    // user action, not just passively entering the foreground again
                    [self hideLoadingFrame: ^{
                        [self showHostSelectionView];
                        if (view != nil) {
                            BureauPresentMessage([self activeViewController], applistAlert, 0, BureauHapticError);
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
#if !TARGET_OS_TV
                // A PC with Accio PC pairs by its QR code (it accepts no code typed on it)
                else if (view != nil && [[serverInfoResp getStringTag:@"state"] hasPrefix:@"ACCIO_"]) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [self showHostSelectionView];
                            [self bureauShowScanner];
                        }];
                    });
                }
#endif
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
    UIViewController *topController = [UIApplication sharedApplication].delegate.window.rootViewController;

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
            if (host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"]) {
                BureauMessageCard* wolAlert = [BureauMessageCard cardWithTitle:@"Réveil impossible"
                                                         message:@"Cet iPhone ne sait pas encore réveiller ce PC. Allume-le une fois à la main, appli ouverte : elle s'en souviendra."];
                [wolAlert addButton:@"OK" style:BureauMessageCancel handler:nil];
                BureauPresentMessage([self activeViewController], wolAlert, 0, BureauHapticError);
            } else {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [WakeOnLanManager wakeHost:host];
                });
                BureauHaptic(BureauHapticSuccess);
                [MainFrameViewController bureauShowDone:@"Réveil envoyé"];
            }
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
                        NSString* title;

                        if (portTestResult == 0) {
                            title = @"Réseau compatible";
                            message = @"Ce réseau ne bloque pas la connexion au PC.";
                        }
                        else if (portTestResult == ML_TEST_RESULT_INCONCLUSIVE) {
                            title = @"Test impossible";
                            message = @"Les serveurs de test ne répondent pas. Vérifie la connexion Internet.";
                        }
                        else {
                            char blockedPorts[512];
                            LiStringifyPortFlags(portTestResult, "\n", blockedPorts, sizeof(blockedPorts));
                            title = @"Ports bloqués sur ce réseau";
                            message = [NSString stringWithFormat:@"La connexion directe peut échouer ici ; l'accès partout passe quand même.\n\nPorts bloqués :\n%s", blockedPorts];
                        }

                        BureauMessageCard* netTestAlert = [BureauMessageCard cardWithTitle:title message:message];
                        netTestAlert.symbol = @"antenna.radiowaves.left.and.right";
                        [netTestAlert addButton:@"OK" style:BureauMessageCancel handler:nil];
                        BureauPresentMessage([self activeViewController], netTestAlert, 0, BureauHapticNone);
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

#if !TARGET_OS_TV
#pragma mark Accio PC: association (BureauAssociation.h)

// "Ajouter un PC": the camera reads the QR code of the PC; « Saisir le code » and « Saisir une
// adresse » (a PC without Accio PC) under it
- (void)bureauShowScanner {
    BureauScannerViewController *scanner = [[BureauScannerViewController alloc] init];
    __weak typeof(self) weakSelf = self;
    scanner.onAssociation = ^(BureauAssociation *association) {
        [weakSelf bureauAssociate:association card:nil];
    };
    scanner.onManualCode = ^{
        [weakSelf bureauAskManualCode:nil];
    };
    scanner.onAddress = ^{
        [weakSelf bureauAddHostWithAddress:nil];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:scanner];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
    [[self activeViewController] presentViewController:nav animated:YES completion:nil];
}

// The code as the PC shows it: capitals of its alphabet only, in groups of 4 (ABCD-EFGH-JKLM)
static NSString *BureauFormatManualCode(NSString *text, NSUInteger *count) {
    NSString *alphabet = @"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    NSMutableString *code = [NSMutableString string];
    NSString *upper = text.uppercaseString ?: @"";
    for (NSUInteger i = 0; i < upper.length && code.length < 12; i++) {
        NSString *c = [upper substringWithRange:NSMakeRange(i, 1)];
        if ([alphabet containsString:c]) {
            [code appendString:c];
        }
    }
    if (count != NULL) {
        *count = code.length;
    }
    NSMutableString *shown = [NSMutableString string];
    for (NSUInteger i = 0; i < code.length; i++) {
        if (i > 0 && i % 4 == 0) {
            [shown appendString:@"-"];
        }
        [shown appendString:[code substringWithRange:NSMakeRange(i, 1)]];
    }
    return shown;
}

// « Saisir le code »: the 12 characters shown beside the QR code on the PC
- (void)bureauAskManualCode:(NSString *)prefill {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Code du PC" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *associate = [UIAlertAction actionWithTitle:@"Associer" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self bureauAssociateWithCode:weakAlert.textFields.firstObject.text ?: @""];
    }];
    NSUInteger filled = 0;
    NSString *start = BureauFormatManualCode(prefill, &filled);
    associate.enabled = filled == 12;
    [alert addAction:associate];
    alert.preferredAction = associate;
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = start;
        field.placeholder = @"ABCD-EFGH-JKLM";
        field.font = [UIFont monospacedSystemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize weight:UIFontWeightMedium];
        field.textAlignment = NSTextAlignmentCenter;
        field.keyboardType = UIKeyboardTypeASCIICapable;
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.smartDashesType = UITextSmartDashesTypeNo;
        field.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
        field.returnKeyType = UIReturnKeyDone;
        __weak UITextField *weakField = field;
        [field addAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
            UITextField *f = weakField;
            NSUInteger count = 0;
            NSString *shown = BureauFormatManualCode(f.text, &count);
            if (![shown isEqualToString:f.text]) {
                f.text = shown;
            }
            associate.enabled = count == 12;
        }] forControlEvents:UIControlEventEditingChanged];
    }];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

// The card shown while the app and the PC associate; « Annuler » or a swipe down drops the rest
- (BureauMessageCard *)bureauAssociationCard {
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Ajouter un PC" message:nil];
    card.hearth = BureauFlameUnpaired;
    card.waiting = @"Association…";
    NSUInteger generation = ++_bureauAssociationGeneration;
    [card addButton:@"Annuler" style:BureauMessageCancel handler:^{
        if (self->_bureauAssociationGeneration == generation) {
            self->_bureauAssociationGeneration++;
            self->_bureauAssociation = nil;
            self->_pairAlert = nil;
            [self->_discMan startDiscovery];
        }
    }];
    return card;
}

// A failure of the association: what happened, and « Recommencer » the same way
- (void)bureauAssociationFailed:(NSString *)title message:(NSString *)message manual:(BOOL)manual code:(NSString *)code {
    _bureauAssociation = nil;
    void (^show)(void) = ^{
        BureauMessageCard *card = [BureauMessageCard cardWithTitle:title message:message];
        card.hearth = BureauFlameUnpaired;
        [card addButton:(manual ? @"Corriger le code" : @"Recommencer") style:BureauMessagePrimary handler:^{
            if (manual) {
                [self bureauAskManualCode:code];
            } else {
                [self bureauShowScanner];
            }
        }];
        [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
        BureauPresentMessage([self activeViewController], card, 0, BureauHapticError);
    };
    [_discMan startDiscovery];
    UIViewController *waiting = _pairAlert;
    _pairAlert = nil;
    if (waiting.presentingViewController != nil) {
        [waiting dismissViewControllerAnimated:YES completion:show];
    } else {
        show();
    }
}

// Manual code: the PCs of this network are asked in turn (the one that shows the code answers);
// a PC with no association under way says so at once
- (void)bureauAssociateWithCode:(NSString *)typed {
    char normalized[13] = {0};
    if (!accio_code_normaliser(typed.UTF8String, normalized)) {
        [self bureauAskManualCode:typed];
        return;
    }
    NSString *code = [NSString stringWithUTF8String:normalized];
    // Unpaired PCs first: the PC that shows a code is not paired yet
    NSMutableArray<NSArray *> *first = [NSMutableArray array];
    NSMutableArray<NSArray *> *then = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSArray *candidate in [_discMan bureauNativeCodeCandidates]) {
        NSString *ip = candidate[0];
        if (![DiscoveryWorker bureauIsOnPhoneNetwork:ip]) continue;
        NSString *key = [NSString stringWithFormat:@"%@:%@", ip, candidate[1]];
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        [first addObject:candidate];
    }
    @synchronized (hostList) {
        for (TemporaryHost *host in hostList) {
            NSMutableArray *addresses = [[DiscoveryWorker bureauAddressesForHost:host] mutableCopy];
            if (host.activeAddress != nil) {
                [addresses insertObject:host.activeAddress atIndex:0];
            }
            for (NSString *hostPort in addresses) {
                NSString *ip = [Utils addressPortStringToAddress:hostPort];
                unsigned short port = [Utils addressPortStringToPort:hostPort];
                struct in_addr v4;
                if (ip.length == 0 || port <= 3 || inet_pton(AF_INET, ip.UTF8String, &v4) != 1 || [ip hasPrefix:@"127."] ||
                    ![DiscoveryWorker bureauIsOnPhoneNetwork:ip]) {
                    continue;
                }
                NSString *key = [NSString stringWithFormat:@"%@:%u", ip, port];
                if ([seen containsObject:key]) {
                    continue;
                }
                [seen addObject:key];
                [(host.pairState == PairStatePaired ? then : first) addObject:@[ip, @(port)]];
            }
        }
    }
    NSArray<NSArray *> *candidates = [first arrayByAddingObjectsFromArray:then];
    BureauMessageCard *card = [self bureauAssociationCard];
    NSUInteger generation = _bureauAssociationGeneration;
    _pairAlert = card;
    [[self activeViewController] presentViewController:card animated:YES completion:nil];
    BureauDiagEvent(@"assoc_code", @{@"pcs": @(candidates.count)});
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BureauAssociation *found = nil;
        int32_t worst = ACCIO_CODE_AUCUN_CODE;
        uint32_t left = 0;
        for (NSArray *candidate in candidates) {
            if (self->_bureauAssociationGeneration != generation) {
                return;
            }
            NSString *ip = candidate[0];
            uint8_t box[4096];
            size_t length = 0;
            uint32_t remaining = 0;
            int32_t result = accio_code_demander(ip.UTF8String, (uint16_t)([candidate[1] unsignedShortValue] - 3), code.UTF8String, 30000,
                                                 box, sizeof(box), &length, &remaining);
            if (result == ACCIO_CODE_RECU) {
                found = [BureauAssociation associationFromBox:[NSData dataWithBytes:box length:length] address:ip];
                if (found != nil) {
                    break;
                }
                result = ACCIO_CODE_ILLISIBLE;
            }
            // What to say if no PC accepts: the most telling answer
            if (result == ACCIO_CODE_ANNULE || (result == ACCIO_CODE_FAUX && worst != ACCIO_CODE_ANNULE) ||
                (result == ACCIO_CODE_PAS_LE_BON_PC && worst == ACCIO_CODE_AUCUN_CODE)) {
                worst = result;
                left = remaining;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_bureauAssociationGeneration != generation) {
                return;
            }
            if (found != nil) {
                BureauDiagEvent(@"assoc_code_ok", nil);
                [self bureauAssociate:found card:card];
                return;
            }
            BureauDiagEvent(@"assoc_code_fail", @{@"r": @(worst)});
            switch (worst) {
                case ACCIO_CODE_FAUX:
                    [self bureauAssociationFailed:@"Code incorrect"
                                          message:(left == 1 ? @"Encore 1 essai avec ce code." : [NSString stringWithFormat:@"Encore %u essais avec ce code.", left])
                                           manual:YES code:typed];
                    break;
                case ACCIO_CODE_ANNULE:
                    [self bureauAssociationFailed:@"Code annulé" message:@"Trop d'essais. Affiche un nouveau code sur le PC."
                                           manual:YES code:nil];
                    break;
                case ACCIO_CODE_PAS_LE_BON_PC:
                    [self bureauAssociationFailed:@"Association refusée" message:@"Un autre appareil a répondu à la place du PC. Rien n'a été gardé."
                                           manual:YES code:typed];
                    break;
                default:
                    [self bureauAssociationFailed:@"Aucun PC trouvé" message:@"Aucun PC de ce réseau n'attend ce code."
                                           manual:YES code:typed];
                    break;
            }
        });
    });
}

// QR code or manual code: the PC is added if needed, then paired with the token as device name;
// the PC types the code itself, and its certificate must have the fingerprint
// Finish only after the companion has authenticated this phone and announced the native transport.
- (void)bureauFinishNativeAssociation:(TemporaryHost *)host generation:(NSUInteger)generation attempts:(NSUInteger)attempts {
    if (_bureauAssociationGeneration != generation) return;
    if ([[BureauCanal shared] activeAddress:host.uuid].length && host.nativeServerPin.length == 32 && host.nativePort) {
        [[[DataManager alloc] init] updateHost:host];
        [self pairSuccessful:host.serverCert];
        return;
    }
    if (attempts == 0) {
        [self bureauAssociationFailed:@"PC injoignable" message:@"Le compagnon ne répond pas." manual:_bureauAssociation.manual code:nil];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [self bureauFinishNativeAssociation:host generation:generation attempts:attempts - 1];
    });
}

- (void)bureauAssociateNative:(BureauAssociation *)association generation:(NSUInteger)generation {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        uint8_t observed[32], approved[32];
        unsigned short port = association.port + 9;
        PunktfunkStatus status = punktfunk_probe(association.address.UTF8String, port, 3000, observed);
        BOOL pinned = status == PUNKTFUNK_STATUS_OK &&
            (association.fingerprint.length == 16 || association.fingerprint.length == 32) &&
            memcmp(observed, association.fingerprint.bytes, association.fingerprint.length) == 0;
        __block BOOL current = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{ current = self->_bureauAssociationGeneration == generation; });
        if (!current) return;
        NSData *certificate = nil;
        if (pinned) {
            NSString *cert = [[NSString alloc] initWithData:[CryptoManager readCertFromFile] encoding:NSUTF8StringEncoding];
            NSString *key = [[NSString alloc] initWithData:[CryptoManager readKeyFromFile] encoding:NSUTF8StringEncoding];
            if (cert.length && key.length) {
                status = punktfunk_request_access(association.address.UTF8String, port, cert.UTF8String, key.UTF8String,
                    observed, association.token.UTF8String, approved, 15000);
                if (status == PUNKTFUNK_STATUS_OK && memcmp(observed, approved, 32) == 0) {
                    certificate = BureauNativeCertificate(association.address, association.port - 3,
                        [NSData dataWithBytes:approved length:32]);
                }
            }
        }
        NSData *approvedPin = certificate.length ? [NSData dataWithBytes:approved length:32] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_bureauAssociationGeneration != generation) return;
            if (!certificate.length) {
                [self bureauAssociationFailed:(pinned ? @"Association impossible" : @"PC non reconnu")
                    message:(pinned ? @"Relance l’association depuis le compagnon." : @"Le PC ne correspond pas au code scanné ou ne répond pas.")
                    manual:association.manual code:nil];
                return;
            }
            NSData *pin = approvedPin;
            NSString *uuid = [@"accio-natif-" stringByAppendingString:[Utils bytesToHex:pin].lowercaseString];
            TemporaryHost *host = nil;
            @synchronized (hostList) {
                for (TemporaryHost *candidate in hostList) {
                    if ([candidate.uuid isEqual:uuid] || [candidate.nativeServerPin isEqual:pin] || [candidate.serverCert isEqual:certificate]) {
                        host = candidate;
                        break;
                    }
                }
                if (!host) {
                    host = [[TemporaryHost alloc] init];
                    host.uuid = uuid;
                    host.name = association.name.length ? association.name : @"PC";
                    host.appList = [NSSet set];
                    host.serverCert = certificate;
                    [hostList addObject:host];
                }
                host.address = association.addressPort;
                host.localAddress = association.addressPort;
                host.pairState = PairStatePaired;
                host.state = StateOffline;
                [[NSUserDefaults standardUserDefaults] setObject:host.serverCert
                    forKey:[@"AccioNativeIdentity." stringByAppendingString:host.uuid]];
            }
            self->_selectedHost = host;
            [[[DataManager alloc] init] updateHost:host];
            [self updateHosts];
            [self bureauWatchCompanions];
            [self bureauFinishNativeAssociation:host generation:generation attempts:24];
        });
    });
}

- (void)bureauAssociate:(BureauAssociation *)association card:(BureauMessageCard *)shown {
    BureauMessageCard *card = shown ?: [self bureauAssociationCard];
    NSUInteger generation = _bureauAssociationGeneration;
    _bureauAssociation = association;
    _pairAlert = card;
    if (shown == nil) {
        [[self activeViewController] presentViewController:card animated:YES completion:nil];
    }
    BureauDiagEvent(@"assoc", @{@"manual": @(association.manual)});
    if (association.native) {
        [self bureauAssociateNative:association generation:generation];
        return;
    }
    NSString *addressPort = association.addressPort;
    BOOL manual = association.manual;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        HttpManager *probe = [[HttpManager alloc] initWithAddress:addressPort httpsPort:0 serverCert:nil];
        ServerInfoResponse *info = [[ServerInfoResponse alloc] init];
        [probe executeRequestSynchronously:[HttpRequest requestForResponse:info withUrlRequest:[probe newServerInfoRequest:false]
                                                             fallbackError:401 fallbackRequest:[probe newHttpServerInfoRequest]]];
        TemporaryHost *found = nil;
        if ([info isStatusOk]) {
            TemporaryHost *answer = [[TemporaryHost alloc] init];
            [info populateHost:answer];
            @synchronized (hostList) {
                for (TemporaryHost *host in hostList) {
                    if (answer.uuid.length > 0 && [host.uuid isEqualToString:answer.uuid]) {
                        found = host;
                        break;
                    }
                }
            }
        }
        void (^pair)(TemporaryHost *) = ^(TemporaryHost *host) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_bureauAssociationGeneration != generation) {
                    return;
                }
                self->_selectedHost = host;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    HttpManager *hMan = [[HttpManager alloc] initWithAddress:addressPort httpsPort:host.httpsPort serverCert:nil];
                    PairManager *pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
                    pMan.givenPIN = association.pin;
                    pMan.deviceName = association.token;
                    pMan.expectedFingerprint = association.fingerprint;
                    [self->_opQueue addOperation:pMan];
                });
            });
        };
        if (found != nil) {
            pair(found);
            return;
        }
        if (![info isStatusOk]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_bureauAssociationGeneration == generation) {
                    [self bureauAssociationFailed:@"PC injoignable"
                                          message:[NSString stringWithFormat:@"Le PC ne répond pas à %@. L'iPhone doit être sur le même réseau que lui.", association.address]
                                           manual:manual code:nil];
                }
            });
            return;
        }
        [self->_discMan discoverHost:addressPort withCallback:^(TemporaryHost *host, NSString *error) {
            if (host == nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_bureauAssociationGeneration == generation) {
                        [self bureauAssociationFailed:@"PC injoignable" message:error manual:manual code:nil];
                    }
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                @synchronized (hostList) {
                    [hostList addObject:host];
                }
                [self updateHosts];
            });
            pair(host);
        }];
    });
}

// Pairing over (done, or already paired): the waiting card of the association leaves
- (void)bureauEndAssociation {
    if (_bureauAssociation == nil) {
        return;
    }
    _bureauAssociation = nil;
    _bureauAssociationGeneration++;
    if (_pairAlert != nil) {
        [_pairAlert dismissViewControllerAnimated:YES completion:nil];
        _pairAlert = nil;
    }
}
#endif

- (void) addHostClicked {
#if !TARGET_OS_TV
    [self bureauShowScanner];
#else
    [self bureauAddHostWithAddress:nil];
#endif
}

// "Ajouter un PC". After "PC introuvable", "Modifier l'adresse" comes back here with the address typed.
- (void)bureauAddHostWithAddress:(NSString *)prefill {
    Log(LOG_D, @"Clicked add host");
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:@"Ajouter un PC" message:@"Adresse IP du PC (Tailscale : 100.x.x.x)" preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    UIAlertAction *add = [UIAlertAction actionWithTitle:@"Ajouter" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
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
                        // Already in the list: said at once with the mark, not as a failure
                        if ([error isEqualToString:@"PC déjà dans la liste"]) {
                            dispatch_async(dispatch_get_main_queue(), ^{
                                [self hideLoadingFrame:^{
#if !TARGET_OS_TV
                                    BureauHaptic(BureauHapticSuccess);
                                    [MainFrameViewController bureauShowDone:error];
#endif
                                }];
                            });
                            return;
                        }
                        BOOL refused = [error hasPrefix:@"Sur iOS"];
                        // The PC stays silent: the test servers say whether this network blocks it
                        if (!refused) {
                            unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443,
                                                                                    ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
                            if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
                                error = [error stringByAppendingString:@"\n\nCe réseau bloque la connexion au PC."];
                            }
                        }

                        // The address typed rather than "cette adresse"
                        if (hostAddress.length > 0) {
                            error = [error stringByReplacingOccurrencesOfString:@"à cette adresse" withString:[NSString stringWithFormat:@"à %@", hostAddress]];
                        }
                        NSString *notFoundText = error;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            // The card is made on the main thread, like all UIKit
                            BureauMessageCard* hostNotFoundAlert = [BureauMessageCard cardWithTitle:(refused ? @"Adresse refusée" : @"PC introuvable") message:notFoundText];
                            [hostNotFoundAlert addButton:@"Modifier l'adresse" style:BureauMessagePrimary handler:^{
                                [self bureauAddHostWithAddress:hostAddress];
                            }];
                            [hostNotFoundAlert addButton:@"Fermer" style:BureauMessageCancel handler:nil];
                            [self hideLoadingFrame:^{
                                BureauPresentMessage([self activeViewController], hostNotFoundAlert, 0, BureauHapticError);
                            }];
                        });
                    }
                }];
            });
        }];
    }];
    [alertController addAction:add];
    alertController.preferredAction = add;
    // An address: no capital, no correction (iOS would change a PC name)
    [alertController addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = prefill;
        field.placeholder = @"100.x.x.x";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeyDone;
    }];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) prepareToStreamApp:(TemporaryApp *)app {
#if !TARGET_OS_TV
    _bureauSessionHeroKey = BureauHostKey(app.host);
#endif
    if (app.host.uuid != nil) {
        [[NSUserDefaults standardUserDefaults] setObject:app.host.uuid forKey:@"MoonlightBureauLastHost"];
#if !TARGET_OS_TV
        BureauNoteUsed(app.host.uuid);
#endif
    }
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.host = app.host.activeAddress;
    _streamConfig.httpsPort = app.host.httpsPort;
    _streamConfig.appID = app.id;
    _streamConfig.appName = app.name;
    _streamConfig.serverCert = app.host.serverCert;
    _streamConfig.bureauAddresses = [DiscoveryWorker bureauAddressesForHost:app.host];
#if !TARGET_OS_TV
    if (app.host.nativePort) {
        _streamConfig.nativePort = app.host.nativePort;
        _streamConfig.nativeRelayKey = app.host.uuid;
        _streamConfig.nativeServerPin = app.host.nativeServerPin;
        _streamConfig.nativeClientCertificate = [[NSString alloc] initWithData:[CryptoManager readCertFromFile] encoding:NSUTF8StringEncoding];
        _streamConfig.nativeClientKey = [[NSString alloc] initWithData:[CryptoManager readKeyFromFile] encoding:NSUTF8StringEncoding];
        NSString *screenKey = BureauHostKey(app.host);
        _streamConfig.bureauScreenMode = BureauScreenModeId(BureauScreenChoice(screenKey));
        _streamConfig.bureauScreenVersion = BureauScreenNextVersion(screenKey);
    }
#endif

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
                                                BOOL nativeQuit = NO;
#if !TARGET_OS_TV
                                                if (BureauUsesNativeHost(app.host)) {
                                                    NSString *reply = BureauQuitNativeHost(app.host, app.host.activeAddress);
                                                    nativeQuit = ![reply isEqual:@"HISTORIQUE"];
                                                    quitResponse.statusCode = [reply isEqual:@"OK"] ? 200 : 503;
                                                    if (quitResponse.statusCode == 200) app.host.currentGame = @"0";
                                                }
#endif
                                                if (!nativeQuit) [hMan executeRequestSynchronously:quitRequest];
                                                if (!nativeQuit && quitResponse.statusCode == 200) {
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
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        // The card is made on the main thread, like all UIKit
                                                        BureauMessageCard* alert = [BureauMessageCard cardWithTitle:@"Impossible de quitter l'appli"
                                                                                              message:@"Si l'appli a été lancée depuis un autre appareil, il faut la quitter depuis celui-ci."];
                                                        alert.hearth = BureauFlameSession;
                                                        [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
                                                        [self updateAppsForHost:app.host];
                                                        [self hideLoadingFrame: ^{
                                                            BureauPresentMessage([self activeViewController], alert, 0, BureauHapticError);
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
    if ((YES)) {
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
    BureauFrontSince = CACurrentMediaTime();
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
        ![ts[@"target"] isEqual:_bureauTailscale[@"target"]] || ![ts[@"paused"] isEqual:_bureauTailscale[@"paused"]] ||
        ![ts[@"account"] isEqual:_bureauTailscale[@"account"]]) {
        BureauDiagEvent(@"ts", @{@"s": ts[@"state"] ?: @"", @"f": ts[@"forwarding"] ?: @NO, @"pc": ts[@"targetName"] ?: @"",
                                 @"pause": ts[@"paused"] ?: @NO});
        // The settings sheet, if open, shows it
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
        });
    }
    if ([ts[@"state"] isEqual:@"Running"] && ![_bureauTailscale[@"state"] isEqual:@"Running"]) {
        _bureauTsRunningSince = CACurrentMediaTime();
    }
    _bureauTailscale = ts;
    // Signed in once on this iPhone: a login asked again later is a "Reconnexion"
    NSString *tsAccount = [ts[@"account"] isKindOfClass:[NSString class]] ? ts[@"account"] : @"";
    if (tsAccount.length > 0 && ![[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_TS_SIGNED_KEY]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:BUREAU_TS_SIGNED_KEY];
    }
    // Extended on the page of Tailscale: the new end is there, the page closes by itself. Also said
    // when the page was closed by hand just after confirming (within 3 minutes of "Prolonger").
    long long expiry = [ts[@"expiry"] longLongValue];
    if (_bureauRenewFrom > 0 && expiry > _bureauRenewFrom + 3600 && CACurrentMediaTime() - _bureauRenewAt < 180) {
        _bureauRenewFrom = 0;
        if (_bureauAuthSession != nil && _bureauRenewing) {
            ASWebAuthenticationSession *session = _bureauAuthSession;
            _bureauAuthSession = nil;
            [session cancel];
        }
        if (_bureauRenewing) {
            [self bureauRenewEnded];
        }
        BureauDiagEvent(@"ts_renew_ok", nil);
        BureauHaptic(BureauHapticSuccess);
        [MainFrameViewController bureauShowDone:[NSString stringWithFormat:@"Prolongé jusqu'au %@", BureauExpiryDate(expiry)]];
    }
    // Signed in on the page of Tailscale: it closes by itself, the fire of the page catches
    if (_bureauAuthSession != nil && !_bureauRenewing && [ts[@"state"] isEqual:@"Running"]) {
        ASWebAuthenticationSession *session = _bureauAuthSession;
        _bureauAuthSession = nil;
        [session cancel];
        BureauHaptic(BureauHapticSuccess);
        BureauDiagEvent(@"ts_login_ok", nil);
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
    }
    [self bureauCheckRemoteGoal];
    [self bureauMaybeRemindRenewal];
    [DiscoveryWorker bureauSetRelayUp:[ts[@"forwarding"] boolValue]];
    [self bureauLearnLanAddresses];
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

// "a.b.c.d" as four numbers, or NO
static BOOL BureauIPv4(NSString *ip, int parts[4]) {
    NSArray *pieces = [ip componentsSeparatedByString:@"."];
    if (pieces.count != 4) {
        return NO;
    }
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    for (int i = 0; i < 4; i++) {
        NSString *piece = pieces[i];
        if (piece.length == 0 || piece.length > 3 || [piece rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) {
            return NO;
        }
        parts[i] = piece.intValue;
        if (parts[i] > 255) {
            return NO;
        }
    }
    return YES;
}

// 10/8, 172.16/12, 192.168/16
static BOOL BureauIsPrivateIPv4(NSString *ip) {
    int p[4];
    return BureauIPv4(ip, p) && (p[0] == 10 || (p[0] == 172 && p[1] >= 16 && p[1] <= 31) || (p[0] == 192 && p[1] == 168));
}

// 100.64/10, the addresses Tailscale gives
static BOOL BureauIsTailnetIPv4(NSString *ip) {
    int p[4];
    return BureauIPv4(ip, p) && p[0] == 100 && p[1] >= 64 && p[1] <= 127;
}

// Each paired PC's addresses on its home network: its own answer there (Sunshine's local
// address), or its endpoints seen by Tailscale while the relay reaches it. With Tailscale paused,
// off or starting, the search finds it there when the iPhone is on that network (DiscoveryWorker).
// Its Tailscale address is kept too: the list knows which PC the relay reaches.
- (void)bureauLearnLanAddresses {
    NSDictionary *ts = _bureauTailscale ?: @{};
    NSString *target = [ts[@"target"] isKindOfClass:[NSString class]] ? ts[@"target"] : @"";
    NSArray *endpoints = [ts[@"lan"] isKindOfClass:[NSArray class]] ? ts[@"lan"] : @[];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *lan = [[defaults dictionaryForKey:@"MoonlightBureauLanIPs"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *tailnet = [[defaults dictionaryForKey:@"MoonlightBureauTailnetIP"] mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL changed = NO;
    NSArray *hosts;
    @synchronized (hostList) {
        hosts = [hostList allObjects];
    }
    for (TemporaryHost *h in hosts) {
        if (h.uuid.length == 0 || !(h.pairState == PairStatePaired || h.serverCert != nil)) {
            continue;
        }
        NSArray *old = [lan[h.uuid] isKindOfClass:[NSArray class]] ? lan[h.uuid] : @[];
        NSMutableArray *ips = [old mutableCopy];
        for (NSString *a in @[h.localAddress ?: @"", h.activeAddress ?: @"", h.address ?: @""]) {
            if (a.length == 0) {
                continue;
            }
            NSString *ip = [Utils addressPortStringToAddress:a];
            if (BureauIsTailnetIPv4(ip)) {
                if (![tailnet[h.uuid] isEqual:ip]) {
                    tailnet[h.uuid] = ip;
                    changed = YES;
                }
            } else if (BureauIsPrivateIPv4(ip)) {
                // The PC's own answer on its network: first
                [ips removeObject:ip];
                [ips insertObject:ip atIndex:0];
            }
        }
        NSString *tailnetIP = [h usesNativeTransport] ? [DiscoveryWorker bureauNativeTailnetAddressForHost:h] : tailnet[h.uuid];
        if (target.length > 0 && [tailnetIP isEqual:target]) {
            for (NSString *ip in endpoints) {
                if ([ip isKindOfClass:[NSString class]] && BureauIsPrivateIPv4(ip) && ![ips containsObject:ip]) {
                    [ips addObject:ip];
                }
            }
        }
        while (ips.count > 4) {
            [ips removeLastObject];
        }
        if (![ips isEqualToArray:old]) {
            lan[h.uuid] = ips;
            changed = YES;
        }
    }
    if (changed) {
        [defaults setObject:lan forKey:@"MoonlightBureauLanIPs"];
        [defaults setObject:tailnet forKey:@"MoonlightBureauTailnetIP"];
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
            if ([host usesNativeTransport]) {
                // Native routes are per-PC and ephemeral, never persisted as host.address.
                continue;
            }
            for (NSString *a in @[host.activeAddress ?: @"", host.address ?: @"", host.localAddress ?: @"", host.externalAddress ?: @""]) {
                if (port != nil) break;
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

// Always a fresh link: an old one stays stuck on the error of a failed attempt (wrong account).
// The page of Tailscale opens inside the app (ASWebAuthenticationSession: the accounts of Safari,
// Google among them, are known; Google refuses a page shown in the app's own web view). It closes
// by itself once signed in (bureauPollTailscale). The link holds a temporary key: never logged.
- (void)bureauOpenFreshTailscaleLogin {
    if (_bureauAuthSession != nil || _bureauLoginStarting) {
        return;
    }
    if ([_bureauTailscale[@"paused"] boolValue]) {
        MBTailscaleResume();
    }
    _bureauLoginStarting = YES;
    BureauDiagEvent(@"ts_login", nil);
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
    // A few seconds while Tailscale prepares the link: the page says it; elsewhere, the waiting box
    UIView *busy = [self bureauRemotePageShown] ? nil : [MainFrameViewController bureauShowBusy:@"Ouverture de la connexion…"];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char *raw = MBTailscaleLogin();
        NSString *url = raw != NULL ? [NSString stringWithUTF8String:raw] : @"";
        free(raw);
        dispatch_async(dispatch_get_main_queue(), ^{
            [MainFrameViewController bureauHideBusy:busy then:^{
                self->_bureauLoginStarting = NO;
                NSURL *link = url.length > 0 ? [NSURL URLWithString:url] : nil;
                if (link == nil) {
                    // Already connected, or no link: the page shows the state
                    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
                    [self bureauShowTailscale];
                    return;
                }
                [self bureauStartAuthSession:link];
            }];
        });
    });
}

- (void)bureauStartAuthSession:(NSURL *)link {
    __weak typeof(self) weakSelf = self;
    ASWebAuthenticationSession *session = [[ASWebAuthenticationSession alloc] initWithURL:link callbackURLScheme:@"acciopc"
                                                                         completionHandler:^(NSURL *callback, NSError *error) {
        // Closed: signed in (closed by the app), or given up (nothing changes, nothing to say)
        dispatch_async(dispatch_get_main_queue(), ^{
            MainFrameViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            strongSelf->_bureauAuthSession = nil;
            if (strongSelf->_bureauRenewing) {
                // Given up while extending: the reminder comes back at its time
                BureauDiagEvent(@"ts_renew_cancel", nil);
                [strongSelf bureauRenewEnded];
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
        });
    }];
    session.presentationContextProvider = self;
    session.prefersEphemeralWebBrowserSession = NO;
    _bureauAuthSession = session;
    if (![session start]) {
        // Never seen: then Safari, the way of the builds before 0.8.0 (said in the journal)
        _bureauAuthSession = nil;
        Log(LOG_W, @"Moonlight Bureau: in-app Tailscale sign-in did not start, opening Safari");
        BureauDiagEvent(@"ts_login_safari", nil);
        if (_bureauRenewing) {
            [self bureauRenewEnded];
        }
        [[UIApplication sharedApplication] openURL:link options:@{} completionHandler:nil];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
}

- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return self.view.window ?: [UIApplication sharedApplication].delegate.window;
}

// "Prolonger": Tailscale asks every device to sign in again every 6 months (by default). Its console
// can lift that per device, but that is not for everyone. Signing in again before the end works
// from the app instead: Tailscale gives a link to confirm with the account (MBTailscaleRenew), in
// the same page as the first sign-in, where Safari's accounts are known (often one button). The
// node keeps running meanwhile (seamless key renewal, Tailscale 1.90 and later), so a session goes
// on. The page closes by itself once the new end is there (bureauPollTailscale). During a pause,
// Tailscale runs just for it, then stops again. The link holds a temporary key: never logged.
- (void)bureauRenewTailscale {
    if (_bureauAuthSession != nil || _bureauLoginStarting || _bureauRenewing) {
        return;
    }
    _bureauRenewing = YES;
    _bureauRenewFrom = [_bureauTailscale[@"expiry"] longLongValue];
    _bureauRenewAt = CACurrentMediaTime();
    BOOL paused = [_bureauTailscale[@"paused"] boolValue];
    BureauDiagEvent(@"ts_renew", @{@"pause": @(paused)});
    UIView *busy = [MainFrameViewController bureauShowBusy:@"Ouverture de Tailscale…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL probed = paused && MBTailscaleProbe(1) == 1;
        char *raw = MBTailscaleRenew();
        NSString *url = raw != NULL ? [NSString stringWithUTF8String:raw] : @"";
        free(raw);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_bureauRenewProbe = probed;
            [MainFrameViewController bureauHideBusy:busy then:^{
                NSURL *link = url.length > 0 ? [NSURL URLWithString:url] : nil;
                if (link == nil) {
                    self->_bureauRenewFrom = 0;
                    [self bureauRenewEnded];
                    BureauDiagEvent(@"ts_renew_fail", nil);
                    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Prolongation impossible"
                                                                       message:@"Tailscale ne répond pas. Réessaie avec du réseau."];
                    card.symbol = @"wifi.exclamationmark";
                    [card addButton:@"Réessayer" style:BureauMessagePrimary handler:^{ [self bureauRenewTailscale]; }];
                    [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
                    // Over the page of "Accès partout" when it is open
                    BureauPresentMessage(self, card, 0, BureauHapticError);
                    return;
                }
                [self bureauStartAuthSession:link];
            }];
        });
    });
}

- (void)bureauRenewEnded {
    _bureauRenewing = NO;
    if (_bureauRenewProbe) {
        _bureauRenewProbe = NO;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            MBTailscaleProbe(0);
        });
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
}

// The last 14 days of this iPhone's login: said when "Mes PC" shows (never in a session, never over
// another window), every 3 days, then every day for the last 3. The PC's own end is not reminded
// here: the PC companion will extend it (AGENTS.md of the phone, "Prolonger").
static NSString *const BUREAU_RENEW_REMINDED_KEY = @"MoonlightBureauRenewRemindedAt";

- (void)bureauMaybeRemindRenewal {
    NSDictionary *ts = _bureauTailscale;
    long long expiry = [ts[@"expiry"] longLongValue];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSInteger days = expiry > 0 ? BureauDaysUntil(expiry) : NSIntegerMax;
    if (expiry <= now || days > 14 || [ts[@"state"] isEqual:@"NeedsLogin"]) {
        return;
    }
    if (_background || _bureauRenewing || [self bureauSigningIn] || self.view.window == nil ||
        self.navigationController.topViewController != self || self.navigationController.presentedViewController != nil ||
        self.presentedViewController != nil || CACurrentMediaTime() - _bureauListShownAt < 1.5) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSTimeInterval gap = days <= 3 ? 20 * 3600 : 3 * 86400 - 3600;
    if (now - [defaults doubleForKey:BUREAU_RENEW_REMINDED_KEY] < gap) {
        return;
    }
    [defaults setDouble:now forKey:BUREAU_RENEW_REMINDED_KEY];
    NSString *when = days <= 0 ? @"aujourd'hui" : (days == 1 ? @"demain" : [NSString stringWithFormat:@"le %@", BureauExpiryDay(expiry)]);
    BureauDiagEvent(@"ts_renew_remind", @{@"days": @(days)});
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:[NSString stringWithFormat:@"Accès partout s'arrête %@", when]
                                                       message:@"Ensuite, tes PC ne seront accessibles que sur le même réseau."];
    card.hearth = BureauFlameOnline;
    __weak typeof(self) weakSelf = self;
    [card addButton:@"Prolonger" style:BureauMessagePrimary handler:^{ [weakSelf bureauRenewTailscale]; }];
    [card addButton:@"Plus tard" style:BureauMessageCancel handler:nil];
    BureauPresentMessage(self, card, 0, BureauHapticNone);
}

- (NSDictionary *)bureauTailscaleStatus {
    return _bureauTailscale ?: @{};
}

// Signing in (not extending: the page of "Accès partout" stays as it is meanwhile)
- (BOOL)bureauSigningIn {
    return !_bureauRenewing && (_bureauAuthSession != nil || _bureauLoginStarting);
}

// Tailscale up for that long (0 when it is not): the PC may take a few seconds to be found
- (NSTimeInterval)bureauTailscaleRunningFor {
    BOOL running = [_bureauTailscale[@"state"] isEqual:@"Running"];
    return running && _bureauTsRunningSince > 0 ? CACurrentMediaTime() - _bureauTsRunningSince : 0;
}

// "Chercher à nouveau": the relay looks for the PC at once instead of within 15 s
- (void)bureauSearchPCAgain {
    BureauDiagEvent(@"ts_search", nil);
    MBTailscaleSearch();
    [self bureauPollTailscale];
}

// The "Accès partout" page is on screen (pushed in the settings, or alone)
- (BOOL)bureauRemotePageShown {
    UIViewController *shown = self.presentedViewController;
    while (shown != nil) {
        if ([shown isKindOfClass:[UINavigationController class]]) {
            for (UIViewController *page in ((UINavigationController *)shown).viewControllers) {
                if ([page isKindOfClass:[BureauRemoteViewController class]]) {
                    return YES;
                }
            }
        }
        shown = shown.presentedViewController;
    }
    return NO;
}

// The "Accès partout" page alone, as a sheet: first launch, the bubble of a hearth ("Comment
// faire ?"), a login that gave no link. From the settings, the same page is pushed.
- (void)bureauShowTailscale {
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauRemoteAsked"];
    if ([self bureauRemotePageShown]) {
        return;
    }
    BureauRemoteViewController *page = [[BureauRemoteViewController alloc] init];
    page.bureauAlone = YES;
    page.bureauFirstLaunch = BureauRemoteStateNow() == BureauRemoteSetup;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    BureauPresentMessage([self activeViewController], nav, 0, BureauHapticNone);
}

// "Accès partout" switched on or off: a pause keeps the Tailscale login, so it comes back at once.
// Signed out, switching it on opens the login.
- (void)bureauSetRemoteOn:(BOOL)on {
    NSString *state = [_bureauTailscale[@"state"] isKindOfClass:[NSString class]] ? _bureauTailscale[@"state"] : @"";
    BureauDiagEvent(@"remote", @{@"on": @(on), @"s": state});
    if (on && [state isEqualToString:@"NeedsLogin"]) {
        [self bureauOpenFreshTailscaleLogin];
        return;
    }
    if (BureauRemoteGoal != nil) {
        return;   // a change is being applied: its controls are off meanwhile
    }
    [self bureauBeginRemoteGoal:(on ? @"on" : @"off")];
    if (on) {
        MBTailscaleResume();
    } else {
        MBTailscaleSuspend();
    }
    [self bureauPollTailscale];
}

// A change of "Accès partout" is shown as being applied until the new state is confirmed: the cards
// keep what they show, the settings row turns a spinner, and from the list a working box shows.
- (void)bureauBeginRemoteGoal:(NSString *)goal {
    BureauRemoteGoal = goal;
    BureauRemoteGoalSince = CACurrentMediaTime();
    [self bureauHoldOtherRowsExcept:nil];
    if (![self bureauSettingsShown] && _bureauRemoteBusy == nil) {
        NSString *text = [goal isEqualToString:@"on"] ? @"Réactivation…" : ([goal isEqualToString:@"off"] ? @"Mise en pause…" : @"Déconnexion du compte…");
        _bureauRemoteBusy = [MainFrameViewController bureauShowBusy:text];
    }
    [_bureauRemoteFastPoll invalidate];
    if (![goal isEqualToString:@"logout"]) {
        _bureauRemoteFastPoll = [NSTimer scheduledTimerWithTimeInterval:0.3 target:self selector:@selector(bureauPollTailscale) userInfo:nil repeats:YES];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
}

- (BOOL)bureauSettingsShown {
    UIViewController *shown = self.presentedViewController;
    if ([shown isKindOfClass:[UINavigationController class]]) {
        shown = ((UINavigationController *)shown).viewControllers.firstObject;
    }
    return [shown isKindOfClass:[BureauSettingsViewController class]] || [shown isKindOfClass:[BureauRemoteViewController class]];
}

// Confirmed: paused (Tailscale stopped), on (the relay reaches a PC, or a login is needed), or
// signed out. 15 s at most: the state reached then is shown (for example no PC linked).
- (void)bureauCheckRemoteGoal {
    NSString *goal = BureauRemoteGoal;
    if (goal == nil || [goal isEqualToString:@"logout"]) {
        return;
    }
    NSString *state = [_bureauTailscale[@"state"] isKindOfClass:[NSString class]] ? _bureauTailscale[@"state"] : @"";
    BOOL paused = [_bureauTailscale[@"paused"] boolValue];
    BOOL done = [goal isEqualToString:@"on"]
        ? (!paused && ([_bureauTailscale[@"forwarding"] boolValue] || [state isEqualToString:@"NeedsLogin"]))
        : (paused && ![state isEqualToString:@"Running"]);
    if (done || CACurrentMediaTime() - BureauRemoteGoalSince > 15) {
        [self bureauEndRemoteGoal:done];
    }
}

- (void)bureauEndRemoteGoal:(BOOL)confirmed {
    NSString *goal = BureauRemoteGoal;
    BureauDiagEvent(@"remote_done", @{@"goal": BureauRemoteGoal ?: @"", @"ok": @(confirmed),
                                      @"ms": @(round((CACurrentMediaTime() - BureauRemoteGoalSince) * 1000))});
    BureauRemoteGoal = nil;
    [_bureauRemoteFastPoll invalidate];
    _bureauRemoteFastPoll = nil;
    [MainFrameViewController bureauHideBusy:_bureauRemoteBusy];
    _bureauRemoteBusy = nil;
    // The paths to the PCs change: none of them is shown off for a search that fails meanwhile
    for (TemporaryHost *h in _bureauHostRows) {
        if (h.state == StateOnline) {
            BureauNoteAlive(BureauHostKey(h));
        }
    }
    // The list shows the new state in front of the person: the walls fall or rise (not quietly),
    // then the bubble of a hearth opens by itself and says what they mean. Changed from the
    // settings sheet: the cards wait for it to close.
    _bureauModeTipGoal = confirmed ? goal : nil;
    if ([self bureauSettingsShown]) {
        _bureauHoldGeneration++;   // the timed release of the hold waits as well
        _bureauModeRevealPending = YES;
    } else {
        [self bureauRevealModeChange];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauRemoteChanged" object:nil];
}

- (void)bureauSettingsClosed {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_bureauModeRevealPending && ![self bureauSettingsShown]) {
            [self bureauRevealModeChange];
        }
    });
}

- (void)bureauRevealModeChange {
    _bureauModeRevealPending = NO;
    _bureauHoldGeneration++;
    _bureauHeldRows = nil;
    [self bureauReloadList];
    if (_bureauModeTipGoal == nil) {
        return;
    }
    _bureauModeTipGoal = nil;
    // After the bricks (0.4 s)
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf bureauShowModeTip];
    });
}

// The bubble of the first paired PC on screen (the walls changed on all of them)
- (void)bureauShowModeTip {
    if (self.view.window == nil || self.navigationController.topViewController != self ||
        self.presentedViewController != nil || _bureauTip != nil) {
        return;
    }
    NSMutableArray<TemporaryHost *> *hosts = [NSMutableArray array];
    BureauCardModel *lead = _bureauHeroKey != nil ? _bureauModels[_bureauHeroKey] : nil;
    if (lead.host != nil) {
        [hosts addObject:lead.host];
    }
    [hosts addObjectsFromArray:_bureauHostRows];
    for (TemporaryHost *h in hosts) {
        NSString *key = BureauHostKey(h);
        BureauCardModel *m = _bureauModels[key];
        if (!BureauHostIsPaired(h) || m == nil || m.reach == BureauReachUnknown || [self bureauCardForKey:key] == nil) {
            continue;
        }
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauWallTipShown"];
        [self bureauShowTipForKey:key automatic:YES];
        return;
    }
}

- (void)bureauConfirmTailscaleLogout {
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"Se déconnecter de Tailscale ?"
                                                                    message:@"Pour rendre tes PC accessibles partout, il faudra te reconnecter au compte."
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Se déconnecter" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        if (BureauRemoteGoal != nil) {
            return;
        }
        [self bureauBeginRemoteGoal:@"logout"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            MBTailscaleLogout();
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSUserDefaults standardUserDefaults] setBool:NO forKey:BUREAU_TS_SIGNED_KEY];
                [self bureauPollTailscale];
                [self bureauEndRemoteGoal:YES];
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
    // Shown only if the work lasts more than 0.25 s
    [box.layer setValue:@(CACurrentMediaTime() + 0.25) forKey:@"bureauVisibleAt"];
    [UIView animateWithDuration:BureauMotionMedium delay:0.25 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
        box.alpha = 1;
        box.transform = CGAffineTransformIdentity;
    } completion:nil];
    return box;
}

+ (void)bureauHideBusy:(UIView *)box {
    [self bureauHideBusy:box then:nil];
}

// Never seen: gone at once. Seen: it stays BureauMotionBusyMinimum at least, then leaves.
// `then` runs once it has left, after a breath (a message never covers a box still leaving).
+ (void)bureauHideBusy:(UIView *)box then:(void (^)(void))then {
    if (box == nil || box.superview == nil) {
        if (then != nil) {
            then();
        }
        return;
    }
    NSNumber *visibleAt = [box.layer valueForKey:@"bureauVisibleAt"];
    CFTimeInterval now = CACurrentMediaTime();
    if (visibleAt != nil && now < visibleAt.doubleValue) {
        [box.layer removeAllAnimations];
        [box removeFromSuperview];
        if (then != nil) {
            then();
        }
        return;
    }
    NSTimeInterval wait = visibleAt != nil ? MAX(0, BureauMotionBusyMinimum - (now - visibleAt.doubleValue)) : 0;
    BureauAfter(wait, ^{
        [UIView animateWithDuration:BureauMotionQuick delay:0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^{
            box.alpha = 0;
            box.transform = CGAffineTransformMakeScale(0.96, 0.96);
        } completion:^(BOOL finished) {
            [box removeFromSuperview];
            if (then != nil) {
                BureauAfter(BureauMotionBreath, then);
            }
        }];
    });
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
    [UIView animateWithDuration:BureauMotionMedium delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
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

static BOOL BureauUsesNativeHost(TemporaryHost *host) {
    return [host usesNativeTransport];
}

// Only an authenticated historical reply permits the old transport after a rollback.
static NSString *BureauQuitNativeHost(TemporaryHost *host, NSString *address) {
    if (!address.length) return nil;
    unsigned short base = [Utils addressPortStringToPort:address];
    if (base <= 3) return nil;
    NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
    NSString *reply = BureauHelperRequest([Utils addressPortStringToAddress:address],
        base - 3, host.serverCert, [@"MBQUIT1\n" dataUsingEncoding:NSUTF8StringEncoding], 8);
    BureauDiagEvent(@"quit_native", @{@"ms": @(round(([NSProcessInfo processInfo].systemUptime - started) * 1000)),
        @"port": @(base), @"answered": @(reply != nil), @"closed": @([reply isEqual:@"OK"])});
    if ([reply isEqual:@"HISTORIQUE"]) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:
            [@"AccioNativeIdentity." stringByAppendingString:host.uuid ?: @""]];
    }
    return reply;
}

// Asks the last PC to close its session. The in-app Tailscale relay when the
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
        // Same order as the search: the relay while it reaches the PC, its home-network address
        // when the iPhone is on that network (first with Tailscale paused or off), then the others
        NSArray *addresses = [DiscoveryWorker bureauControlAddressesForHost:host];
        BOOL native = BureauUsesNativeHost(host);
        BOOL answered = NO, closed = NO;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:25];
        while (host != nil && !answered && [deadline timeIntervalSinceNow] > 0) {
            for (NSString *address in addresses) {
                host.activeAddress = address;
                if (native) {
                    NSString *reply = BureauQuitNativeHost(host, address);
                    if ([reply isEqual:@"OK"] || [reply isEqual:@"ERREUR"]) {
                        answered = YES;
                        closed = [reply isEqual:@"OK"];
                        break;
                    }
                    // A rollback is accepted only when the authenticated companion identifies it.
                    if (![reply isEqual:@"HISTORIQUE"]) continue;
                    native = NO;
                }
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
// The stream reached the PC (connected, or left on purpose): it answers
+ (void)bureauNoteLastHostAlive {
    NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"];
    BureauNoteAlive(uuid);
}

+ (void)bureauCloseSessionOnPC {
    NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"];
    MainFrameViewController *list = BureauMainFrame;
    BureauClosingHostUUID = (list != nil) ? uuid : nil;
    [list bureauHoldOtherRowsExcept:uuid];
    [list bureauReloadList];
    UIView *busy = (list == nil || uuid == nil) ? [self bureauShowBusy:@"Déconnexion…"] : nil;
    [self bureauSendQuitToLastPC:^(BOOL answered, BOOL closed) {
        BureauDiagEvent(@"quit_answer", @{@"ok": @(answered), @"closed": @(closed)});
        if (answered) {
            BureauNoteAlive(uuid);
        }
        BureauAfterLanding(^{
            BureauClosingHostUUID = nil;
            [BureauMainFrame bureauReleaseRowsAfter:2.5];
            if (answered) {
                [self bureauHideBusy:busy];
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
            BureauMessageCard *alert = [BureauMessageCard cardWithTitle:@"PC injoignable"
                message:@"L'image est coupée, mais le PC n'a pas répondu : sa session est peut-être encore ouverte. Elle se fermera à la prochaine connexion, ou avec « Déconnecter le PC » (appui long sur l'icône)."];
            [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
            [self bureauHideBusy:busy then:^{
                BureauPresentMessage([self bureauTopViewController], alert, 0, BureauHapticError);
            }];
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
        [cover hideAfter:BureauMotionAfterFireOut];
        BureauMessageCard *alert = [BureauMessageCard cardWithTitle:@"PC non déconnecté"
            message:(answered ? @"Le PC a refusé la demande : sa session est peut-être déjà fermée."
                              : @"Le PC ne répond pas. Vérifie qu'il est allumé et que l'accès partout est actif.")];
        [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
        // The fire said it (haptic with it); the words come once it is out
        BureauPresentMessage([self bureauTopViewController], alert, BureauMotionAfterFireOut, BureauHapticNone);
    }];
}

#pragma mark Moonlight Bureau: native PC list

// "Mes PC": the title with the gear, then one card per PC in sections ("Disponible(s)",
// "Hors ligne", "À appairer", each hidden when empty) and "Ajouter un PC" at the bottom, within
// reach of the thumb. Each card has one big button for what can be done now; the rest is behind
// ⋯ (or a long press). A diffable data source moves the cards between sections; a card whose
// content changes is redrawn in place, so its live hearth shows the change.
- (void)bureauSetupList {
    UICollectionView *cv = self.collectionView;
    __weak typeof(self) weakSelf = self;
    cv.collectionViewLayout = [[UICollectionViewCompositionalLayout alloc] initWithSectionProvider:^NSCollectionLayoutSection *(NSInteger index, id<NSCollectionLayoutEnvironment> environment) {
        return [weakSelf bureauLayoutSection:index environment:environment];
    }];
    [cv registerClass:[BureauPCCardCell class] forCellWithReuseIdentifier:@"BureauCard"];
    [cv registerClass:[BureauPCRowCell class] forCellWithReuseIdentifier:@"BureauRow"];
    [cv registerClass:[BureauPCHeroCell class] forCellWithReuseIdentifier:@"BureauHero"];
    [cv registerClass:[BureauEmptyCell class] forCellWithReuseIdentifier:@"BureauEmpty"];
    [cv registerClass:[BureauTitleCell class] forCellWithReuseIdentifier:@"BureauTitle"];
    [cv registerClass:[BureauSectionHeaderView class] forSupplementaryViewOfKind:UICollectionElementKindSectionHeader withReuseIdentifier:@"BureauSection"];
    // The dark of the hearth, a little lighter around the lead (0.11.0-alpha): the same dark as the
    // connection screen, so the hearth that flies there leaves from its own room
    _bureauGround = [[BureauGradientView alloc] init];
    CAGradientLayer *ground = (CAGradientLayer *)_bureauGround.layer;
    ground.type = kCAGradientLayerRadial;
    ground.startPoint = CGPointMake(0.5, 0.3);
    ground.endPoint = CGPointMake(1.15, 1.0);
    cv.backgroundView = _bureauGround;
    cv.backgroundColor = BureauPageGround();
    BureauApplyAppearance();
    _bureauHeroKey = [[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauHero"];
    // Pulled down even when short: that refreshes the PCs (0.5.0-alpha; before, a still screen)
    cv.alwaysBounceVertical = YES;
    cv.alwaysBounceHorizontal = NO;
    cv.allowsSelection = NO;
    cv.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
    // Room for "Ajouter un PC" at the bottom
    cv.contentInset = UIEdgeInsetsMake(0, 0, 64, 0);
    cv.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, 64, 0);
    _bureauDataSource = [[UICollectionViewDiffableDataSource<NSString *, NSString *> alloc] initWithCollectionView:cv cellProvider:^UICollectionViewCell *(UICollectionView *collectionView, NSIndexPath *indexPath, NSString *key) {
        return [weakSelf bureauCellIn:collectionView at:indexPath key:key];
    }];
    _bureauDataSource.supplementaryViewProvider = ^UICollectionReusableView *(UICollectionView *collectionView, NSString *kind, NSIndexPath *indexPath) {
        BureauSectionHeaderView *header = [collectionView dequeueReusableSupplementaryViewOfKind:kind withReuseIdentifier:@"BureauSection" forIndexPath:indexPath];
        [header bureauSetTitle:[weakSelf bureauTitleForSection:indexPath.section]];
        return header;
    };
    // The title and the gear are in the page itself: no bar at the top
    _settingsButton.target = self;
    _settingsButton.action = @selector(bureauShowSettings);
    self.navigationItem.leftBarButtonItems = @[];
    self.navigationItem.rightBarButtonItems = @[_settingsButton];
    [self.navigationController setNavigationBarHidden:YES animated:NO];
    [hostScrollView removeFromSuperview];
    [self bureauSetupBars];
    [self bureauReloadList];
}

// One column, 600 pt wide at most (large phones, iPad), centered: the lead, then the rows of the
// other PCs. Landscape on a phone: the lead on the left (outside the list), the rows on the right.
- (NSCollectionLayoutSection *)bureauLayoutSection:(NSInteger)index environment:(id<NSCollectionLayoutEnvironment>)environment {
    NSString *sid = index < (NSInteger)_bureauSectionIds.count ? _bureauSectionIds[index] : BureauSectionAvailable;
    CGSize area = environment.container.effectiveContentSize;
    CGFloat side = MAX(20, floor((area.width - 600) / 2));
    BOOL empty = [sid isEqualToString:BureauSectionEmpty];
    BOOL title = [sid isEqualToString:BureauSectionTitle];
    BOOL hero = [sid isEqualToString:BureauSectionHero];
    BOOL rows = !empty && !title && !hero && !BureauBigText(self.traitCollection);
    CGFloat leading = side, trailing = side;
    if (_bureauSplit && !title) {
        leading = [self bureauHeroColumn:area.width] + 8;
        trailing = 20;
    }
    CGFloat emptyHeight = 0;
    if (empty) {
        // The visible height under the title, at least what the message needs: in landscape it no
        // longer runs under "Ajouter un PC" (300 pt at least before)
        UICollectionView *cv = self.collectionView;
        CGFloat visible = cv.bounds.size.height - cv.adjustedContentInset.top - cv.adjustedContentInset.bottom;
        emptyHeight = MAX([BureauEmptyCell bureauNeededHeightForWidth:area.width - 2 * side], floor(visible - [BureauTitleCell bureauHeight] - 8));
    }
    NSCollectionLayoutDimension *height = empty
        ? [NSCollectionLayoutDimension absoluteDimension:emptyHeight]
        : (hero ? [NSCollectionLayoutDimension absoluteDimension:MAX(_bureauHeroHeight, 120)]
                : [NSCollectionLayoutDimension estimatedDimension:(title ? 52 : (rows ? 64 : 142))]);
    NSCollectionLayoutSize *size = [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1] heightDimension:height];
    NSCollectionLayoutItem *item = [NSCollectionLayoutItem itemWithLayoutSize:size];
    NSCollectionLayoutGroup *group = [NSCollectionLayoutGroup verticalGroupWithLayoutSize:size subitems:@[item]];
    NSCollectionLayoutSection *section = [NSCollectionLayoutSection sectionWithGroup:group];
    // The rows of a section touch (one rounded block, separators); cards are apart
    section.interGroupSpacing = rows ? 0 : 12;
    section.contentInsets = NSDirectionalEdgeInsetsMake(0, leading, 0, trailing);
    if (!empty && !title && !hero) {
        NSCollectionLayoutSize *headerSize = [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
                                                                            heightDimension:[NSCollectionLayoutDimension estimatedDimension:48]];
        section.boundarySupplementaryItems = @[[NSCollectionLayoutBoundarySupplementaryItem boundarySupplementaryItemWithLayoutSize:headerSize
                                                                                                                       elementKind:UICollectionElementKindSectionHeader
                                                                                                                         alignment:NSRectAlignmentTop]];
    }
    return section;
}

- (NSString *)bureauTitleForSection:(NSInteger)index {
    NSString *sid = index < (NSInteger)_bureauSectionIds.count ? _bureauSectionIds[index] : @"";
    if ([sid isEqualToString:BureauSectionAvailable]) {
        return _bureauAvailableCount > 1 ? @"Disponibles" : @"Disponible";
    }
    if ([sid isEqualToString:BureauSectionOffline]) {
        return @"Hors ligne";
    }
    if ([sid isEqualToString:BureauSectionUnpaired]) {
        return @"À appairer";
    }
    return @"";
}

- (UICollectionViewCell *)bureauCellIn:(UICollectionView *)cv at:(NSIndexPath *)indexPath key:(NSString *)key {
    if ([key hasPrefix:BureauHeroPrefix]) {
        BureauPCCardCell *hero = [cv dequeueReusableCellWithReuseIdentifier:@"BureauHero" forIndexPath:indexPath];
        [hero bureauSetHearthSide:[self bureauHeroSide]];
        BureauCardModel *model = _bureauModels[[key substringFromIndex:BureauHeroPrefix.length]];
        if (model != nil) {
            [self bureauConfigureCard:hero model:model animated:NO];
        }
        return hero;
    }
    if ([key isEqualToString:BureauItemTitle]) {
        BureauTitleCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"BureauTitle" forIndexPath:indexPath];
        [cell.bureauGear removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
        [cell.bureauGear addTarget:self action:@selector(bureauGearTapped:) forControlEvents:UIControlEventTouchUpInside];
        return cell;
    }
    if ([key isEqualToString:BureauItemEmpty]) {
        return [cv dequeueReusableCellWithReuseIdentifier:@"BureauEmpty" forIndexPath:indexPath];
    }
    BureauPCCardCell *cell = [cv dequeueReusableCellWithReuseIdentifier:(BureauBigText(self.traitCollection) ? @"BureauCard" : @"BureauRow")
                                                          forIndexPath:indexPath];
    [cell bureauSetPlace:[self bureauPlaceAt:indexPath]];
    BureauCardModel *model = _bureauModels[key];
    if (model != nil) {
        [self bureauConfigureCard:cell model:model animated:NO];
    }
    return cell;
}

// Place of a row in its section (corners, separator)
- (BureauRowPlace)bureauPlaceAt:(NSIndexPath *)path {
    NSString *sid = path.section < (NSInteger)_bureauSectionIds.count ? _bureauSectionIds[path.section] : nil;
    NSInteger count = sid != nil ? [_bureauSectionCounts[sid] integerValue] : 1;
    if (count <= 1) {
        return BureauRowAlone;
    }
    if (path.item == 0) {
        return BureauRowFirst;
    }
    return path.item >= count - 1 ? BureauRowLast : BureauRowMiddle;
}

- (void)bureauUpdateRowPlaces {
    UICollectionView *cv = self.collectionView;
    for (UICollectionViewCell *cell in cv.visibleCells) {
        if (![cell isKindOfClass:[BureauPCRowCell class]]) {
            continue;
        }
        NSIndexPath *path = [cv indexPathForCell:cell];
        if (path != nil) {
            [(BureauPCCardCell *)cell bureauSetPlace:[self bureauPlaceAt:path]];
        }
    }
}

#pragma mark Moonlight Bureau: the PC in the lead (0.11.0-alpha, "Le foyer")

// Hearth of the lead: 16 % of the screen's height between 96 and 148 pt (SE 107, mini 130, Pro Max
// 148); in landscape on the left, 26 % between 80 and 112 pt; with the largest text sizes, 120 at
// most so its button stays in sight
- (CGFloat)bureauHeroSide {
    CGSize size = self.collectionView.bounds.size;
    if (_bureauSplit) {
        return MIN(112, MAX(80, round(size.height * 0.26)));
    }
    CGFloat side = MIN(148, MAX(96, round(size.height * 0.16)));
    return BureauBigText(self.traitCollection) ? MIN(side, 120) : side;
}

// Width of the lead's column in landscape (the rows take the rest)
- (CGFloat)bureauHeroColumn:(CGFloat)width {
    return round(width * (width > 800 ? 0.44 : 0.40));
}

// Landscape on a phone; not with the largest text sizes (the lead would not fit in its column: it
// stays at the top of the list, which scrolls)
- (BOOL)bureauWantsSplit {
    CGSize size = self.collectionView.bounds.size;
    return size.width > size.height && self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact &&
        !BureauBigText(self.traitCollection);
}

// Height the lead needs: hearth, name (two lines at most), state, buttons, and its margins
- (CGFloat)bureauHeroNaturalFor:(BureauCardModel *)m {
    UICollectionView *cv = self.collectionView;
    UITraitCollection *traits = self.traitCollection;
    CGFloat width = MIN(cv.bounds.size.width - cv.safeAreaInsets.left - cv.safeAreaInsets.right, 600) - 40;
    width = MAX(width, 100);
    UIFont *nameFont = BureauHeroNameFont(traits);
    UIFont *stateFont = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:traits];
    UIFont *buttonFont = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline compatibleWithTraitCollection:traits];
    CGRect name = [(m.name ?: @"") boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                          attributes:@{NSFontAttributeName: nameFont} context:nil];
    CGRect state = [(m.status ?: @"") boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                              attributes:@{NSFontAttributeName: stateFont} context:nil];
    CGFloat nameHeight = MIN(ceil(name.size.height), ceil(nameFont.lineHeight * 2));
    CGFloat stateHeight = MIN(ceil(state.size.height), ceil(stateFont.lineHeight * 2));
    CGFloat button = MAX(52, ceil(buttonFont.lineHeight) + 28);
    return ceil(16 + [self bureauHeroSide] + 10 + nameHeight + 2 + stateHeight + 20 + button + 18);
}

// The lead takes all the free height (the rows of the other PCs at the bottom, above "Ajouter un PC"):
// no empty half of the screen; with many PCs, its natural height, and the page scrolls
- (void)bureauFitHero {
    if (_bureauFittingHero || _bureauSplit || _bureauHeroKey == nil || _bureauHeroNatural <= 0 || _bureauDataSource == nil) {
        return;
    }
    if ([_bureauDataSource indexPathForItemIdentifier:[BureauHeroPrefix stringByAppendingString:_bureauHeroKey]] == nil) {
        return;
    }
    _bureauFittingHero = YES;
    UICollectionView *cv = self.collectionView;
    CGFloat content = cv.collectionViewLayout.collectionViewContentSize.height;
    CGFloat visible = cv.bounds.size.height - cv.adjustedContentInset.top - cv.adjustedContentInset.bottom;
    CGFloat others = content - MAX(_bureauHeroHeight, 120);
    CGFloat want = MAX(_bureauHeroNatural, floor(visible - others));
    if (fabs(want - _bureauHeroHeight) > 1) {
        _bureauHeroHeight = want;
        [cv.collectionViewLayout invalidateLayout];
    }
    _bureauFittingHero = NO;
}

// Keep the explicitly opened PC in front through closing and rediscovery. A different session
// choice or a manual pin change replaces this choice; a deleted/unpaired PC cannot retain it.
// Otherwise: an open session (the most recent if two); the PC kept in the
// lead (⋯ › Garder en tête); the last used PC if it answers, else another paired PC that answers
// (whether reached locally or through "Accès partout"); the last used, even off; with no paired PC,
// the first one found, to pair it
- (NSString *)bureauChooseHero:(NSDictionary<NSString *, BureauCardModel *> *)models hosts:(NSArray<TemporaryHost *> *)hosts {
    BureauCardModel *selected = _bureauSessionHeroKey ? models[_bureauSessionHeroKey] : nil;
    if (selected && BureauHostIsPaired(selected.host)) {
        return _bureauSessionHeroKey;
    }
    _bureauSessionHeroKey = nil;
    if (models.count == 0) {
        return nil;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *usedAt = [defaults dictionaryForKey:@"MoonlightBureauUsedAt"] ?: @{};
    NSString *last = [defaults stringForKey:@"MoonlightBureauLastHost"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (TemporaryHost *h in hosts) {
        NSString *key = BureauHostKey(h);
        if (key != nil && models[key] != nil && ![keys containsObject:key]) {
            [keys addObject:key];
        }
    }
    double (^used)(NSString *) = ^double(NSString *key) {
        NSNumber *at = [usedAt[key] isKindOfClass:[NSNumber class]] ? usedAt[key] : nil;
        return at != nil ? at.doubleValue : ([key isEqualToString:last] ? 1 : 0);
    };
    NSArray<NSString *> *byUse = [keys sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        double ua = used(a), ub = used(b);
        return ua > ub ? NSOrderedAscending : (ua < ub ? NSOrderedDescending : NSOrderedSame);
    }];
    for (NSString *key in byUse) {
        BureauCardModel *m = models[key];
        if (BureauHostIsPaired(m.host) && m.flame == BureauFlameSession) {
            return key;
        }
    }
    NSString *pinned = [defaults stringForKey:@"MoonlightBureauPinned"];
    if (pinned != nil && models[pinned] != nil && BureauHostIsPaired(models[pinned].host)) {
        return pinned;
    }
    for (NSString *key in byUse) {
        BureauCardModel *m = models[key];
        // The relay serving another PC does not make this reachable LAN host unavailable.
        // In particular, closing its session must not demote the last-used native profile.
        if (BureauHostIsPaired(m.host) && m.statusOn) {
            return key;
        }
    }
    for (NSString *key in byUse) {
        if (BureauHostIsPaired(models[key].host)) {
            return key;
        }
    }
    for (NSString *key in keys) {
        if (models[key].button == BureauCardButtonPair) {
            return key;
        }
    }
    return keys.firstObject;
}

// The lead never changes under the finger: not while its PC is busy (waiting, waking up, closing),
// in the 1.5 s after a touch, during a flight, under a sheet or a bubble, nor while the PC of the
// last time is still looked for at launch. It is checked again a moment later.
- (NSString *)bureauSteadyHero:(NSString *)wanted models:(NSDictionary<NSString *, BureauCardModel *> *)models {
    NSString *current = _bureauHeroKey;
    if (current == nil || wanted == nil || [current isEqualToString:wanted] || models[current] == nil) {
        return wanted;
    }
    BureauCardModel *now = models[current];
    BOOL busy = now.closing || now.waking || now.button == BureauCardButtonWait;
    BOOL touched = CACurrentMediaTime() - _bureauTouchedAt < 1.5;
    BOOL moving = self.navigationController.transitionCoordinator != nil;
    BOOL covered = self.navigationController.topViewController == self && (self.presentedViewController != nil || _bureauTip != nil);
    BOOL looking = [now.status isEqualToString:@"Recherche…"] && now.flame == BureauFlameSearching;
    if (!(busy || touched || moving || covered || looking)) {
        return wanted;
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(bureauReloadList) object:nil];
    [self performSelector:@selector(bureauReloadList) withObject:nil afterDelay:1.6];
    return current;
}

// The lead changed under the eyes (PC removed, "Garder en tête"): its hearth glides from its row to
// the top, on the curve of the flight (0.45 s); the rest fades. Not with "Réduire les animations".
- (void)bureauGlideHeroFrom:(CGRect)from {
    BureauPCCardCell *hero = [self bureauCardForKey:_bureauHeroKey];
    if (hero == nil || hero.bureauStyle != BureauCardStyleHero || from.size.width < 1) {
        return;
    }
    UICollectionView *cv = self.collectionView;
    [cv layoutIfNeeded];
    BureauRowHearthView *target = hero.bureauHearth;
    UIView *flier = [target snapshotViewAfterScreenUpdates:YES];
    if (flier == nil || target.bounds.size.width < 1) {
        return;
    }
    CGRect to = [target convertRect:target.bounds toView:cv];
    flier.frame = to;
    flier.center = CGPointMake(CGRectGetMidX(from), CGRectGetMidY(from));
    CGFloat scale = from.size.width / to.size.width;
    flier.transform = CGAffineTransformMakeScale(scale, scale);
    flier.userInteractionEnabled = NO;
    flier.layer.zPosition = 40;
    [cv addSubview:flier];
    target.hidden = YES;
    BureauSpring(BureauMotionStandard, ^{
        flier.transform = CGAffineTransformIdentity;
        flier.center = CGPointMake(CGRectGetMidX(to), CGRectGetMidY(to));
    }, ^(BOOL finished) {
        target.hidden = NO;
        [flier removeFromSuperview];
    });
}

// Landscape on a phone: the lead lives beside the list (pinned to its frame, it does not scroll)
- (void)bureauUpdateSideHero:(BureauCardModel *)m animated:(BOOL)animated {
    UICollectionView *cv = self.collectionView;
    if (m == nil) {
        if (_bureauHeroSide != nil) {
            _bureauHeroSide.hidden = YES;
            _bureauHeroSide.bureauKey = nil;
            _bureauHeroSide.bureauSignature = nil;
        }
        [self bureauLayoutBars];
        return;
    }
    if (_bureauHeroSide == nil) {
        BureauPCCardCell *side = [[BureauPCHeroCell alloc] initWithFrame:CGRectMake(0, 0, 320, 320)];
        side.translatesAutoresizingMaskIntoConstraints = NO;
        [cv addSubview:side];
        _bureauSideLeading = [side.leadingAnchor constraintEqualToAnchor:cv.frameLayoutGuide.leadingAnchor];
        _bureauSideTop = [side.topAnchor constraintEqualToAnchor:cv.frameLayoutGuide.topAnchor];
        _bureauSideBottom = [side.bottomAnchor constraintEqualToAnchor:cv.frameLayoutGuide.bottomAnchor];
        _bureauSideWidth = [side.widthAnchor constraintEqualToConstant:300];
        [NSLayoutConstraint activateConstraints:@[_bureauSideLeading, _bureauSideTop, _bureauSideBottom, _bureauSideWidth]];
        _bureauHeroSide = side;
    }
    _bureauHeroSide.hidden = NO;
    [_bureauHeroSide bureauSetHearthSide:[self bureauHeroSide]];
    BOOL same = [_bureauHeroSide.bureauKey isEqualToString:m.key];
    if (!same || ![_bureauHeroSide.bureauSignature isEqualToString:m.signature]) {
        [self bureauConfigureCard:_bureauHeroSide model:m animated:(animated && same)];
    }
    [self bureauLayoutBars];
}

- (void)bureauLayoutSplit {
    UICollectionView *cv = self.collectionView;
    UIEdgeInsets safe = cv.safeAreaInsets;
    CGFloat column = _bureauSplit ? [self bureauHeroColumn:cv.bounds.size.width - safe.left - safe.right] : 0;
    _bureauAddBarLeading.constant = _bureauSplit ? safe.left + column : 0;
    if (_bureauHeroSide == nil || _bureauHeroSide.hidden) {
        return;
    }
    _bureauSideLeading.constant = safe.left;
    _bureauSideTop.constant = safe.top + [BureauTitleCell bureauHeight] + 4;
    _bureauSideBottom.constant = -(safe.bottom + 6);
    _bureauSideWidth.constant = column;
}

// "Ajouter un PC" stays at the bottom (the list fades under it). At the top, when the list goes
// under the status bar, it fades the same way into the ground of the page (0.11.2-alpha: a grey blur
// before, which also turned into a grey veil while it faded in, over the dark of the hearth). Both
// are pinned to the frame of the list, not its content.
- (void)bureauSetupBars {
    UICollectionView *cv = self.collectionView;
    __weak typeof(self) weakSelfForBars = self;
    BureauTopShadeView *shade = [[BureauTopShadeView alloc] init];
    shade.translatesAutoresizingMaskIntoConstraints = NO;
    shade.userInteractionEnabled = NO;
    shade.alpha = 0;
    shade.layer.zPosition = 50;
    CAGradientLayer *pageGround = (CAGradientLayer *)_bureauGround.layer;
    shade.ground.startPoint = pageGround.startPoint;
    shade.ground.endPoint = pageGround.endPoint;
    [cv addSubview:shade];
    _bureauTopShade = shade;
    _bureauTopShadeHeight = [shade.heightAnchor constraintEqualToConstant:16];

    UIView *bar = [[UIView alloc] init];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    bar.layer.zPosition = 50;
    BureauGradientView *fade = [[BureauGradientView alloc] init];
    fade.translatesAutoresizingMaskIntoConstraints = NO;
    fade.userInteractionEnabled = NO;
    UIView *solid = [[UIView alloc] init];
    solid.translatesAutoresizingMaskIntoConstraints = NO;
    solid.userInteractionEnabled = NO;
    solid.backgroundColor = BureauPageGround();
    UIButtonConfiguration *c = [UIButtonConfiguration plainButtonConfiguration];
    c.title = @"Ajouter un PC";
    c.image = [UIImage systemImageNamed:@"plus"];
    c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleHeadline scale:UIImageSymbolScaleMedium];
    c.imagePadding = 8;
    c.baseForegroundColor = BureauAccent();
    c.contentInsets = NSDirectionalEdgeInsetsMake(14, 20, 14, 20);
    c.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        return attributes;
    };
    UIButton *add = [UIButton buttonWithConfiguration:c primaryAction:nil];
    add.translatesAutoresizingMaskIntoConstraints = NO;
    [add addTarget:self action:@selector(addHostClicked) forControlEvents:UIControlEventTouchUpInside];
    [bar addSubview:fade];
    [bar addSubview:solid];
    [bar addSubview:add];
    [cv addSubview:bar];
    _bureauAddBar = bar;
    _bureauAddButton = add;
    _bureauRefreshRing = [[BureauRefreshRing alloc] initWithFrame:CGRectZero];
    _bureauRefreshRing.alpha = 0;
    _bureauRefreshRing.layer.zPosition = 45;
    [cv addSubview:_bureauRefreshRing];
    cv.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc] initWithName:@"Actualiser" actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
        [weakSelfForBars bureauRefreshFromAction];
        return YES;
    }]];
    _bureauAddFade = fade;
    _bureauAddBottom = [add.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor constant:-4];
    // Landscape on a phone: only under the rows (the lead is on the left)
    _bureauAddBarLeading = [bar.leadingAnchor constraintEqualToAnchor:cv.frameLayoutGuide.leadingAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [shade.topAnchor constraintEqualToAnchor:cv.frameLayoutGuide.topAnchor],
        [shade.leadingAnchor constraintEqualToAnchor:cv.frameLayoutGuide.leadingAnchor],
        [shade.trailingAnchor constraintEqualToAnchor:cv.frameLayoutGuide.trailingAnchor],
        _bureauTopShadeHeight,
        _bureauAddBarLeading,
        [bar.trailingAnchor constraintEqualToAnchor:cv.frameLayoutGuide.trailingAnchor],
        [bar.bottomAnchor constraintEqualToAnchor:cv.frameLayoutGuide.bottomAnchor],
        [fade.topAnchor constraintEqualToAnchor:bar.topAnchor],
        [fade.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [fade.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
        [fade.heightAnchor constraintEqualToConstant:20],
        [solid.topAnchor constraintEqualToAnchor:fade.bottomAnchor],
        [solid.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [solid.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
        [solid.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [add.topAnchor constraintEqualToAnchor:solid.topAnchor],
        [add.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
        [add.heightAnchor constraintGreaterThanOrEqualToConstant:52],
        [add.widthAnchor constraintLessThanOrEqualToAnchor:bar.widthAnchor constant:-40],
        _bureauAddBottom,
    ]];
    [self bureauApplyBarColors];
}

- (void)bureauApplyBarColors {
    UIColor *ground = [BureauPageGround() resolvedColorWithTraitCollection:self.traitCollection];
    CAGradientLayer *gradient = (CAGradientLayer *)_bureauAddFade.layer;
    gradient.colors = @[(id)[ground colorWithAlphaComponent:0].CGColor, (id)ground.CGColor];
    if (_bureauGround != nil) {
        BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
        // oklch(0.23 0.012 158) #18201C in the dark, a breath lighter than the list grey in the light
        UIColor *middle = dark ? BureauSRGB(0.0941, 0.1255, 0.1098) : BureauSRGB(0.9686, 0.9725, 0.9686);
        ((CAGradientLayer *)_bureauGround.layer).colors = @[(id)middle.CGColor, (id)ground.CGColor];
        _bureauTopShade.ground.colors = @[(id)middle.CGColor, (id)ground.CGColor];
    }
}

- (void)bureauLayoutBars {
    UICollectionView *cv = self.collectionView;
    if (_bureauAddBar == nil) {
        return;
    }
    _bureauAddBottom.constant = -(cv.safeAreaInsets.bottom + 4);
    _bureauTopShadeHeight.constant = cv.safeAreaInsets.top + 16;
    [self bureauLayoutSplit];
    // Room under the last card for the whole bar above the safe area (fade, button, which grows with
    // the text size) and the gap between two cards: in landscape the list is longer than the screen,
    // and with 64 pt its last card stopped partly under the bar (0.4.3-alpha and before)
    CGFloat button = MAX(52, ceil(_bureauAddButton.intrinsicContentSize.height));
    CGFloat room = 20 + button + 4 + 12;
    if (fabs(cv.contentInset.bottom - room) > 0.5) {
        cv.contentInset = UIEdgeInsetsMake(cv.contentInset.top, 0, room, 0);
        cv.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, room - 12, 0);
        [cv.collectionViewLayout invalidateLayout];
    }
    // Touches follow the order of the subviews (not zPosition): above any card the list adds
    [cv bringSubviewToFront:_bureauTopShade];
    [cv bringSubviewToFront:_bureauAddBar];
    if (_bureauTip.superview == cv) {
        [cv bringSubviewToFront:_bureauTip];
    }
    [self bureauRefreshTrack];
    [self bureauFitHero];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self bureauApplyBarColors];
    BOOL textSize = ![self.traitCollection.preferredContentSizeCategory isEqualToString:previousTraitCollection.preferredContentSizeCategory];
    if (textSize || self.traitCollection.verticalSizeClass != previousTraitCollection.verticalSizeClass) {
        // Rows become cards (or back) across the largest text sizes: their cells are built again
        if (textSize && BureauBigText(self.traitCollection) != BureauBigText(previousTraitCollection)) {
            _bureauReloadAll = YES;
        }
        [self bureauReloadList];
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != self.collectionView || _bureauTopShade == nil) {
        return;
    }
    CGFloat alpha = scrollView.contentOffset.y + scrollView.adjustedContentInset.top > 2 ? 1 : 0;
    if (_bureauTopShade.alpha != alpha) {
        UIView *shade = _bureauTopShade;
        BureauFade(BureauMotionQuick, ^{
            shade.alpha = alpha;
        }, nil);
    }
    [self bureauRefreshTrack];
}

#pragma mark Moonlight Bureau: pull to refresh

static const CGFloat BureauRefreshPull = 96;   // pull that fills the ring
static const CGFloat BureauRefreshHold = 60;   // room kept open while the PCs are looked for

// The ring sits in the middle of the gap the pull opens above the title, and fills with it
- (void)bureauRefreshTrack {
    UICollectionView *cv = self.collectionView;
    BureauRefreshRing *ring = _bureauRefreshRing;
    if (ring == nil) {
        return;
    }
    CGFloat gap = -(cv.contentOffset.y + cv.safeAreaInsets.top);
    // Only in the gap the pull opens above the title: pushed back up during a search, the list hides
    // it (before 0.11.2-alpha it came down over the list)
    ring.center = CGPointMake(cv.bounds.size.width / 2, -MAX(gap, 0) / 2);
    if (_bureauRefreshing) {
        if (!_bureauRefreshClosing) {
            ring.alpha = gap > 8 ? MIN(1, (gap - 8) / 24) : 0;
        }
        return;
    }
    CGFloat progress = MAX(0, MIN(1, gap / BureauRefreshPull));
    ring.alpha = gap > 8 ? MIN(1, (gap - 8) / 24) : 0;
    [ring bureauSetProgress:progress];
    if (!cv.isDragging) {
        return;
    }
    if (progress >= 1 && !_bureauRefreshArmed) {
        _bureauRefreshArmed = YES;
        [ring bureauSetArmed:YES];
        BureauHaptic(BureauHapticTap);
    } else if (progress < 1 && _bureauRefreshArmed) {
        _bureauRefreshArmed = NO;
        [ring bureauSetArmed:NO];
    }
}

// Let go with a full ring: the list stays a little open (it bounces back to the held room) and the
// search starts. Let go earlier: nothing.
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (scrollView != self.collectionView || !_bureauRefreshArmed || _bureauRefreshing) {
        return;
    }
    _bureauRefreshArmed = NO;
    UIEdgeInsets insets = scrollView.contentInset;
    insets.top = BureauRefreshHold;
    scrollView.contentInset = insets;
    [self bureauStartRefresh];
}

// VoiceOver: the same refresh from the rotor's actions
- (void)bureauRefreshFromAction {
    if (_bureauRefreshing) {
        return;
    }
    UICollectionView *cv = self.collectionView;
    BureauSpring(BureauMotionQuick, ^{
        UIEdgeInsets insets = cv.contentInset;
        insets.top = BureauRefreshHold;
        cv.contentInset = insets;
        cv.contentOffset = CGPointMake(0, -(cv.safeAreaInsets.top + BureauRefreshHold));
    }, nil);
    [self bureauStartRefresh];
}

// The PCs are looked for again; done when each one has been checked since (an answer or not),
// 0.8 s at least so the ring is seen, 6 s at most
- (void)bureauStartRefresh {
    _bureauRefreshing = YES;
    _bureauRefreshStart = [NSProcessInfo processInfo].systemUptime;
    _bureauRefreshRing.alpha = 1;
    [_bureauRefreshRing bureauStartSpinning];
    [self bureauRefreshTrack];
    BureauDiagEvent(@"refresh", @{@"pcs": @(_bureauHostRows.count)});
    [_discMan stopDiscovery];
    [_discMan resetDiscoveryState];
    [_discMan startDiscovery];
    [_bureauRefreshTimer invalidate];
    _bureauRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(bureauRefreshTick) userInfo:nil repeats:YES];
}

- (void)bureauRefreshTick {
    NSTimeInterval elapsed = [NSProcessInfo processInfo].systemUptime - _bureauRefreshStart;
    BOOL all = YES;
    for (TemporaryHost *h in _bureauHostRows) {
        if (h.bureauCheckedAt < _bureauRefreshStart) {
            all = NO;
            break;
        }
    }
    if ((all && elapsed >= 0.8) || elapsed >= 6) {
        [self bureauEndRefresh:all];
    }
}

- (void)bureauEndRefresh:(BOOL)everyPCChecked {
    [_bureauRefreshTimer invalidate];
    _bureauRefreshTimer = nil;
    BureauDiagEvent(@"refresh_done", @{@"all": @(everyPCChecked),
                                       @"ms": @(round(([NSProcessInfo processInfo].systemUptime - _bureauRefreshStart) * 1000))});
    [self bureauReloadList];
    // The fire goes out while the list stays open, then the list closes
    _bureauRefreshClosing = YES;
    __weak typeof(self) weakSelf = self;
    [_bureauRefreshRing bureauExtinguishThen:^{
        [weakSelf bureauCloseRefresh];
    }];
}

- (void)bureauCloseRefresh {
    UICollectionView *cv = self.collectionView;
    BureauRefreshRing *ring = _bureauRefreshRing;
    BOOL atTop = cv.contentOffset.y <= -(cv.safeAreaInsets.top + 1);
    BureauSpring(BureauMotionMedium, ^{
        ring.alpha = 0;
        UIEdgeInsets insets = cv.contentInset;
        insets.top = 0;
        cv.contentInset = insets;
        if (atTop && !cv.isDragging) {
            cv.contentOffset = CGPointMake(0, -cv.safeAreaInsets.top);
        }
    }, ^(BOOL finished) {
        [ring bureauResetToRest];
        self->_bureauRefreshClosing = NO;
        self->_bureauRefreshing = NO;
        [self bureauRefreshTrack];
    });
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    _bureauTouchedAt = CACurrentMediaTime();
    [self bureauCloseTip];
}

- (void)bureauGearTapped:(UIButton *)gear {
    // The gear turns as the settings open (symbol effect of iOS 18, looked up at run time)
    if (@available(iOS 18.0, *)) {
        Class rotate = NSClassFromString(@"NSSymbolRotateEffect");
        SEL make = NSSelectorFromString(@"effect");
        SEL add = NSSelectorFromString(@"addSymbolEffect:");
        UIImageView *icon = gear.imageView;
        if (rotate != nil && [rotate respondsToSelector:make] && [icon respondsToSelector:add]) {
            id effect = ((id (*)(id, SEL))[rotate methodForSelector:make])(rotate, make);
            if (effect != nil) {
                ((void (*)(id, SEL, id))[icon methodForSelector:add])(icon, add, effect);
            }
        }
    }
    [self bureauShowSettings];
}

- (void)bureauShowSettings {
    [self bureauCloseTip];
    BureauSettingsViewController *settings = [[BureauSettingsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

#if DEBUG && !TARGET_OS_TV
// Simulator screenshots (.github/workflows/captures.yml): launched with "-AccioCapture <page>", the
// app opens that page of the settings with sample PCs, "-AccioCaptureLandscape" in landscape.
// Pages: reglages, reglages-1 (one PC), ecran-1 (one PC, no companion), ecran-bureau, ecran-salon,
// ecran-portable, ecran-grenier. Debug builds only: never in the IPA (Release).
- (void)bureauCaptureIfAsked {
    static BOOL done;
    NSArray<NSString *> *args = [NSProcessInfo processInfo].arguments;
    NSUInteger at = [args indexOfObject:@"-AccioCapture"];
    if (done || at == NSNotFound || at + 1 >= args.count) {
        return;
    }
    done = YES;
    NSString *what = args[at + 1];
    NSArray<NSString *> *names = @[@"PC Bureau", @"PC Salon", @"Portable de Sofiane", @"Mini PC du grenier"];
    NSMutableArray<TemporaryHost *> *hosts = [NSMutableArray array];
    for (NSUInteger i = 0; i < names.count; i++) {
        TemporaryHost *host = [[TemporaryHost alloc] init];
        host.name = names[i];
        host.uuid = [NSString stringWithFormat:@"capture-%lu", (unsigned long)i + 1];
        host.pairState = PairStatePaired;
        host.state = StateOnline;
        [hosts addObject:host];
    }
    NSDictionary *all = @{@"eteint": @"ok", @"cote": @"ok", @"meme": @"ok", @"telquel": @"ok"};
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:@{
        @"capture-2": @{@"modes": all, @"largeur": @2560, @"hauteur": @1440},
        @"capture-3": @{@"modes": @{@"eteint": @"ok", @"cote": @"ok", @"meme": @"impossible", @"telquel": @"ok"},
                        @"largeur": @1920, @"hauteur": @1200},
        @"capture-4": @{@"modes": @{@"eteint": @"ok", @"cote": @"aucun_ecran", @"meme": @"aucun_ecran", @"telquel": @"aucun_ecran"}},
    } forKey:BUREAU_SCREEN_MODES_KEY];
    [defaults setObject:@{@"capture-1": @"eteint", @"capture-2": @"cote", @"capture-3": @"telquel", @"capture-4": @"eteint"}
                 forKey:BUREAU_SCREEN_CHOICE_KEY];
    [defaults setObject:@{@"capture-3": @YES} forKey:BUREAU_SCREEN_FILL_KEY];
    BOOL one = [what hasSuffix:@"-1"];
    BureauCaptureHosts = one ? @[hosts[0]] : hosts;
    NSDictionary *pages = @{@"ecran-1": @0, @"ecran-bureau": @0, @"ecran-salon": @1, @"ecran-portable": @2, @"ecran-grenier": @3};
    NSNumber *page = pages[what];
    if ([args containsObject:@"-AccioCaptureLandscape"]) {
        if (@available(iOS 16.0, *)) {
            UIWindowSceneGeometryPreferencesIOS *landscape =
                [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscapeRight];
            [self.view.window.windowScene requestGeometryUpdateWithPreferences:landscape errorHandler:nil];
        }
    }
    __weak typeof(self) weakSelf = self;
    BureauAfter(1.0, ^{
        [weakSelf bureauShowSettings];
        if (page == nil) {
            return;
        }
        BureauAfter(1.0, ^{
            UINavigationController *nav = (UINavigationController *)weakSelf.presentedViewController;
            if (![nav isKindOfClass:[UINavigationController class]]) {
                return;
            }
            BureauScreenViewController *screen = [[BureauScreenViewController alloc] initWithHost:hosts[page.unsignedIntegerValue]
                                                                                           showName:!one];
            [nav pushViewController:screen animated:NO];
        });
    });
}
#endif

// A session closes: the cards of the other PCs keep what they show until the PC has answered, and a
// little after. The search for PCs that starts again then can make them go out and light up again
// (build 74), which looked as if they were part of it: only the PC's own card reacts.
- (void)bureauHoldOtherRowsExcept:(NSString *)uuid {
    NSMutableDictionary<NSString *, BureauCardModel *> *held = [NSMutableDictionary dictionary];
    for (TemporaryHost *h in _bureauHostRows) {
        NSString *key = BureauHostKey(h);
        if (uuid != nil && [key isEqualToString:uuid]) {
            continue;
        }
        BureauCardModel *model = _bureauModels[key] ?: [self bureauModelForHost:h];
        if (model != nil) {
            held[key] = model;
        }
    }
    _bureauHeldRows = held;
    // Never held for long, whatever happens to the answer
    [self bureauReleaseRowsAfter:12];
}

// Lets the held cards go after `delay` (the latest call wins); what changed meanwhile shows quietly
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

- (BOOL)bureauHostIsWaking:(TemporaryHost *)h {
    NSDate *until = h.uuid != nil ? _bureauWakeUntil[h.uuid] : nil;
    return until != nil && [until timeIntervalSinceNow] > 0;
}

// "Réveiller": the card says "Réveil…" and its ember is blown on until the PC answers (90 s at most)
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

- (void)bureauWakeHost:(TemporaryHost *)host {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [WakeOnLanManager wakeHost:host];
    });
    BureauHaptic(BureauHapticTap);
    BureauDiagEvent(@"wake", @{@"pc": host.name ?: @""});
    [self bureauStartWaking:host];
}

- (BOOL)bureauSessionOpen:(TemporaryHost *)host {
    return host.currentGame.length > 0 && ![host.currentGame isEqualToString:@"0"];
}

static BOOL BureauHostIsPaired(TemporaryHost *host) {
    return host.pairState == PairStatePaired || host.serverCert != nil;
}

static BOOL BureauHostCanWake(TemporaryHost *host) {
    return host.mac != nil && ![host.mac isEqualToString:@"00:00:00:00:00:00"];
}

// Waiting to connect to this PC (it has not answered yet, or its apps are being fetched)
- (BOOL)bureauHostIsPending:(TemporaryHost *)host {
    return host != nil && _selectedHost != nil && [BureauHostKey(host) isEqualToString:BureauHostKey(_selectedHost)]
        && _bureauAutoLaunchUntil != nil && [_bureauAutoLaunchUntil timeIntervalSinceNow] > 0;
}

#pragma mark Moonlight Bureau: reachable everywhere or on the same network only

// Native PCs each own a relay; only historical profiles use the global destination.
- (BOOL)bureauHostIsRelayTarget:(TemporaryHost *)host strict:(BOOL)strict {
    if ([host usesNativeTransport]) return MBTailscaleNativeReady(host.uuid.UTF8String) == 1;
    NSString *target = [_bureauTailscale[@"target"] isKindOfClass:[NSString class]] ? _bureauTailscale[@"target"] : @"";
    NSString *knownTailnet = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"MoonlightBureauTailnetIP"][host.uuid] : nil;
    if (target.length > 0 && [knownTailnet isEqual:target]) {
        return YES;
    }
    if (target.length > 0) {
        NSString *withPort = [target stringByAppendingString:@":"];
        for (NSString *a in @[host.activeAddress ?: @"", host.address ?: @"", host.localAddress ?: @"", host.externalAddress ?: @"", host.ipv6Address ?: @""]) {
            if ([a isEqualToString:target] || [a hasPrefix:withPort]) {
                return YES;
            }
        }
    }
    // Answering through the relay right now
    if ([host.activeAddress hasPrefix:@"127.0.0.1:"] && host.state == StateOnline) {
        return YES;
    }
    if (strict) {
        return NO;
    }
    // A single paired PC: the relay can only be reaching it
    NSUInteger paired = 0;
    for (TemporaryHost *h in _bureauHostRows) {
        if (BureauHostIsPaired(h)) {
            paired++;
        }
    }
    return paired == 1;
}

- (NSString *)bureauRelayPCName {
    for (TemporaryHost *h in _bureauHostRows) {
        if (BureauHostIsPaired(h) && [self bureauHostIsRelayTarget:h strict:YES]) {
            return BureauDisplayName(h);
        }
    }
    NSString *name = [_bureauTailscale[@"targetName"] isKindOfClass:[NSString class]] ? _bureauTailscale[@"targetName"] : @"";
    return name.length > 0 ? name : @"un autre PC";
}

+ (NSArray<TemporaryHost *> *)bureauPairedHosts {
#if DEBUG
    if (BureauCaptureHosts != nil) {
        return BureauCaptureHosts;
    }
#endif
    NSArray *all;
    @synchronized (hostList) {
        all = [hostList allObjects] ?: @[];
    }
    NSPredicate *paired = [NSPredicate predicateWithBlock:^BOOL(TemporaryHost *host, NSDictionary *bindings) {
        return BureauHostIsPaired(host);
    }];
    return [[all filteredArrayUsingPredicate:paired] sortedArrayUsingComparator:^NSComparisonResult(TemporaryHost *a, TemporaryHost *b) {
        return [BureauDisplayName(a) localizedStandardCompare:BureauDisplayName(b)];
    }];
}

- (NSUInteger)bureauPairedCount {
    NSUInteger count = 0;
    for (TemporaryHost *h in _bureauHostRows) {
        if (BureauHostIsPaired(h)) {
            count++;
        }
    }
    return count;
}

- (BureauReach)bureauStoredReach:(NSString *)key {
    id value = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"MoonlightBureauReach"][key];
    return [value isKindOfClass:[NSNumber class]] ? (BureauReach)[value integerValue] : BureauReachUnknown;
}

- (BureauReach)bureauReachForHost:(TemporaryHost *)host {
    if (!BureauHostIsPaired(host)) {
        return BureauReachUnknown;   // pairing is always done on the same network
    }
    NSString *key = BureauHostKey(host);
    NSString *state = [_bureauTailscale[@"state"] isKindOfClass:[NSString class]] ? _bureauTailscale[@"state"] : @"";
    if ([state isEqualToString:@"NeedsLogin"] || [_bureauTailscale[@"paused"] boolValue]) {
        return BureauReachOff;       // shown even on a PC off: it may be why it cannot be found
    }
    if (![state isEqualToString:@"Running"] || host.state == StateUnknown) {
        return [self bureauStoredReach:key];   // not known yet: what it showed last time
    }
    if (![self bureauHostShownOnline:host]) {
        return BureauReachUnknown;   // off: nothing can be said
    }
    if (host.state != StateOnline) {
        return [self bureauStoredReach:key];   // answered moments ago: what it showed
    }
    if ([host usesNativeTransport] && MBTailscaleNativeReady(host.uuid.UTF8String) == 1) {
        return BureauReachEverywhere;
    }
    if ([_bureauTailscale[@"forwarding"] boolValue]) {
        return [self bureauHostIsRelayTarget:host strict:NO] ? BureauReachEverywhere : BureauReachOtherPC;
    }
    // Tailscale just started: the PC may not be found yet
    if (CACurrentMediaTime() - _bureauTsRunningSince < 20) {
        return [self bureauStoredReach:key];
    }
    return BureauReachNotLinked;
}

- (NSString *)bureauReachText:(BureauReach)reach {
    if (reach == BureauReachEverywhere) {
        return @"accessible partout";
    }
    return BureauReachIsWalled(reach) ? @"seulement sur le même réseau" : nil;
}

#pragma mark Moonlight Bureau: cards

// Shown online: it answers, or it answered moments ago and one search failed since
- (BOOL)bureauHostShownOnline:(TemporaryHost *)host {
    return host.state == StateOnline || (host.state == StateOffline && BureauRecentlyAlive(BureauHostKey(host)));
}

// Shown off only once it has really stopped answering, and not while the search starts again
- (BOOL)bureauHostShownOffline:(TemporaryHost *)host {
    return host.state == StateOffline && !BureauRecentlyAlive(BureauHostKey(host)) &&
        CACurrentMediaTime() - BureauFrontSince >= BureauFrontGrace;
}

// What the card of a PC shows (state, fire, button, wall)
- (BureauCardModel *)bureauModelForHost:(TemporaryHost *)host {
    NSString *key = BureauHostKey(host);
    // Another PC's card while a session closes: what it showed
    BureauCardModel *held = _bureauHeldRows[key];
    if ([held isKindOfClass:[BureauCardModel class]]) {
        return held;
    }
    BureauCardModel *m = [[BureauCardModel alloc] init];
    m.key = key;
    m.host = host;
    m.name = BureauDisplayName(host);
    BOOL paired = BureauHostIsPaired(host);
    BOOL closing = [self bureauHostIsClosing:host];
    BOOL online = [self bureauHostShownOnline:host];
    BOOL waking = !closing && !online && [self bureauHostIsWaking:host];
    BOOL pending = [self bureauHostIsPending:host];
    m.closing = closing;
    m.waking = waking;
    if (closing) {
        // The session burns until the PC has closed it: then the fire calms down, with smoke
        m.status = @"Déconnexion…";
        m.flame = BureauFlameSession;
        m.section = BureauSectionAvailable;
        m.button = BureauCardButtonBusy;
    } else if (online && host.pairState != PairStatePaired) {
        m.status = @"Non appairé";
        m.flame = BureauFlameUnpaired;
        m.section = BureauSectionUnpaired;
        m.button = BureauCardButtonPair;
    } else if (online) {
        BOOL session = [self bureauSessionOpen:host];
        m.status = session ? @"Session ouverte" : @"En ligne";
        m.statusOn = YES;
        m.flame = session ? BureauFlameSession : BureauFlameOnline;
        m.section = BureauSectionAvailable;
        m.button = pending ? BureauCardButtonWait : (session ? BureauCardButtonResume : BureauCardButtonConnect);
    } else if (waking) {
        m.status = @"Réveil…";
        m.flame = host.state == StateOffline ? BureauFlameOffline : BureauFlameSearching;
        m.section = BureauSectionOffline;
        m.button = pending ? BureauCardButtonWait : BureauCardButtonConnect;
    } else if ([self bureauHostShownOffline:host]) {
        m.status = @"Hors ligne";
        m.flame = BureauFlameOffline;
        m.section = BureauSectionOffline;
        m.button = (paired && BureauHostCanWake(host)) ? BureauCardButtonWake : BureauCardButtonNone;
    } else {
        // Being looked for (also while the search starts again after the background): it stays
        // where it was the last time, so nothing jumps at launch
        m.status = @"Recherche…";
        m.flame = BureauFlameSearching;
        NSString *last = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"MoonlightBureauSections"][key];
        BOOL known = [last isKindOfClass:[NSString class]] && ([last isEqualToString:BureauSectionAvailable] ||
                     [last isEqualToString:BureauSectionOffline] || [last isEqualToString:BureauSectionUnpaired]);
        m.section = known ? last : (paired ? BureauSectionAvailable : BureauSectionUnpaired);
        m.button = paired ? (pending ? BureauCardButtonWait : BureauCardButtonConnect) : BureauCardButtonNone;
    }
    m.reach = [self bureauReachForHost:host];
    return m;
}

// Waiting for a PC that turned out to be off: stop waiting (unless it is being woken up)
- (void)bureauTidyPending {
    if (_bureauAutoLaunchUntil != nil && [_bureauAutoLaunchUntil timeIntervalSinceNow] <= 0) {
        _bureauAutoLaunchUntil = nil;
        _bureauPendingFetch = NO;
    }
    TemporaryHost *host = _selectedHost;
    if (![self bureauHostIsPending:host] || ![self bureauHostShownOffline:host]) {
        return;
    }
    if ([self bureauHostIsWaking:host]) {
        _bureauPendingFetch = NO;
        return;
    }
    _bureauAutoLaunchUntil = nil;
    _bureauPendingFetch = NO;
    BureauHaptic(BureauHapticWarning);
}

- (void)bureauReloadList {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self bureauReloadList];
        });
        return;
    }
    if (_bureauDataSource == nil) {
        return;
    }
    NSArray *all;
    @synchronized (hostList) {
        all = [hostList allObjects];
    }
    NSArray *hosts = [all sortedArrayUsingComparator:^NSComparisonResult(TemporaryHost *a, TemporaryHost *b) {
        return [BureauDisplayName(a) localizedStandardCompare:BureauDisplayName(b)];
    }];
    _bureauHostRows = hosts;
    [self bureauTidyPending];

    NSMutableDictionary<NSString *, BureauCardModel *> *models = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray *> *bySection = [NSMutableDictionary dictionary];
    NSArray *order = @[BureauSectionAvailable, BureauSectionOffline, BureauSectionUnpaired];
    for (NSString *sid in order) {
        bySection[sid] = [NSMutableArray array];
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *sections = [[defaults dictionaryForKey:@"MoonlightBureauSections"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *reaches = [[defaults dictionaryForKey:@"MoonlightBureauReach"] mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL sectionsChanged = NO, reachesChanged = NO;
    for (TemporaryHost *host in hosts) {
        if (host.state == StateOnline) {
            BureauNoteAlive(BureauHostKey(host));
        }
        BureauCardModel *m = [self bureauModelForHost:host];
        if (models[m.key] != nil) {
            continue;
        }
        models[m.key] = m;
        [bySection[m.section] addObject:m.key];
        // Remembered for the next launch, while the PCs are looked for again
        if (host.state != StateUnknown && ![sections[m.key] isEqual:m.section]) {
            sections[m.key] = m.section;
            sectionsChanged = YES;
        }
        if (m.reach != BureauReachUnknown && ![reaches[m.key] isEqual:@(m.reach)]) {
            reaches[m.key] = @(m.reach);
            reachesChanged = YES;
        }
    }
    if (sectionsChanged) {
        [defaults setObject:sections forKey:@"MoonlightBureauSections"];
    }
    if (reachesChanged) {
        [defaults setObject:reaches forKey:@"MoonlightBureauReach"];
    }

    // The PC in the lead (0.11.0-alpha) leaves its section: at the top of the page, or on the left of
    // the list in landscape on a phone
    BOOL firstTime = _bureauModels == nil;
    UICollectionView *list = self.collectionView;
    NSString *hero = [self bureauSteadyHero:[self bureauChooseHero:models hosts:hosts] models:models];
    BOOL split = hero != nil && [self bureauWantsSplit];
    CGRect glideFrom = CGRectNull;
    if (hero != nil && ![hero isEqualToString:_bureauHeroKey ?: @""]) {
        BureauPCCardCell *row = [self bureauCardForKey:hero];
        if (!firstTime && row != nil && row.bureauStyle != BureauCardStyleHero && list.window != nil &&
            self.navigationController.topViewController == self && !UIAccessibilityIsReduceMotionEnabled()) {
            glideFrom = [row.bureauHearth convertRect:row.bureauHearth.bounds toView:list];
        }
        BureauDiagEvent(@"hero", @{@"pc": models[hero].host.name ?: @"", @"glide": @(!CGRectIsNull(glideFrom)),
            @"session_choice": @([hero isEqualToString:_bureauSessionHeroKey]),
            @"pinned": @([hero isEqualToString:[defaults stringForKey:@"MoonlightBureauPinned"]]),
            @"session": @(models[hero].flame == BureauFlameSession)});
        [defaults setObject:hero forKey:@"MoonlightBureauHero"];
    }
    _bureauHeroKey = hero;
    _bureauSplit = split;
    if (hero != nil) {
        for (NSString *sid in order) {
            [bySection[sid] removeObject:hero];
        }
    }

    NSDiffableDataSourceSnapshot<NSString *, NSString *> *snapshot = [[NSDiffableDataSourceSnapshot alloc] init];
    NSMutableArray *sectionIds = [NSMutableArray arrayWithObject:BureauSectionTitle];
    [snapshot appendSectionsWithIdentifiers:@[BureauSectionTitle]];
    [snapshot appendItemsWithIdentifiers:@[BureauItemTitle] intoSectionWithIdentifier:BureauSectionTitle];
    if (models.count == 0) {
        [sectionIds addObject:BureauSectionEmpty];
        [snapshot appendSectionsWithIdentifiers:@[BureauSectionEmpty]];
        [snapshot appendItemsWithIdentifiers:@[BureauItemEmpty] intoSectionWithIdentifier:BureauSectionEmpty];
    }
    if (hero != nil && !split) {
        [sectionIds addObject:BureauSectionHero];
        [snapshot appendSectionsWithIdentifiers:@[BureauSectionHero]];
        [snapshot appendItemsWithIdentifiers:@[[BureauHeroPrefix stringByAppendingString:hero]] intoSectionWithIdentifier:BureauSectionHero];
    }
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    for (NSString *sid in order) {
        if (bySection[sid].count == 0) {
            continue;
        }
        [sectionIds addObject:sid];
        [snapshot appendSectionsWithIdentifiers:@[sid]];
        [snapshot appendItemsWithIdentifiers:bySection[sid] intoSectionWithIdentifier:sid];
        counts[sid] = @(bySection[sid].count);
    }
    if (_bureauReloadAll) {
        _bureauReloadAll = NO;
        [snapshot reloadItemsWithIdentifiers:snapshot.itemIdentifiers];
    }
    _bureauModels = models;
    _bureauSectionIds = sectionIds;
    _bureauSectionCounts = counts;
    _bureauAvailableCount = bySection[BureauSectionAvailable].count;
    if (hero != nil && !split) {
        _bureauHeroNatural = [self bureauHeroNaturalFor:models[hero]];
        _bureauHeroHeight = MAX(_bureauHeroHeight, _bureauHeroNatural);
    }
    BOOL animate = !firstTime && list.window != nil && !UIAccessibilityIsReduceMotionEnabled();
    __weak typeof(self) weakSelf = self;
    [_bureauDataSource applySnapshot:snapshot animatingDifferences:animate completion:^{
        MainFrameViewController *strongSelf = weakSelf;
        [strongSelf bureauRefreshHeaders];
        [strongSelf bureauUpdateRowPlaces];
        [strongSelf bureauFitHero];
    }];
    [self bureauUpdateRowPlaces];
    [self bureauUpdateSideHero:(split ? models[hero] : nil) animated:!firstTime];
    if (!CGRectIsNull(glideFrom)) {
        [self bureauGlideHeroFrom:glideFrom];
    }

    // Cards already on screen whose content changed: redrawn in place, their hearth shows it
    BOOL resized = NO;
    for (UICollectionViewCell *cell in self.collectionView.visibleCells) {
        if (![cell isKindOfClass:[BureauPCCardCell class]]) {
            continue;
        }
        BureauPCCardCell *card = (BureauPCCardCell *)cell;
        BureauCardModel *m = card.bureauKey != nil ? models[card.bureauKey] : nil;
        if (m == nil || [card.bureauSignature isEqualToString:m.signature]) {
            continue;
        }
        BOOL hadButtons = !card.bureauButtons.hidden;
        [self bureauConfigureCard:card model:m animated:YES];
        if (hadButtons != !card.bureauButtons.hidden || ![card.bureauStatus.text isEqualToString:m.status]) {
            resized = YES;
        }
    }
    if (resized && !firstTime) {
        UICollectionView *cv = self.collectionView;
        BureauSpring(BureauMotionMedium, ^{
            [cv.collectionViewLayout invalidateLayout];
            [cv layoutIfNeeded];
        }, nil);
    }
    [self bureauRefreshHeaders];
    [self bureauMaybeShowFirstTip];
    [self bureauLaunchPendingIfReady];
}

- (void)bureauRefreshHeaders {
    UICollectionView *cv = self.collectionView;
    for (NSIndexPath *path in [cv indexPathsForVisibleSupplementaryElementsOfKind:UICollectionElementKindSectionHeader]) {
        UICollectionReusableView *view = [cv supplementaryViewForElementKind:UICollectionElementKindSectionHeader atIndexPath:path];
        if ([view isKindOfClass:[BureauSectionHeaderView class]]) {
            [(BureauSectionHeaderView *)view bureauSetTitle:[self bureauTitleForSection:path.section]];
        }
    }
}

- (void)bureauStyleButton:(UIButton *)button kind:(BureauCardButton)kind {
    NSString *title = nil, *symbol = nil;
    UIButtonConfiguration *c;
    switch (kind) {
        case BureauCardButtonConnect:
        case BureauCardButtonBusy:
            title = @"Se connecter";
            symbol = @"play.fill";
            break;
        case BureauCardButtonResume:
            title = @"Reprendre";
            symbol = @"play.fill";
            break;
        case BureauCardButtonWait:
            title = @"Connexion…";
            break;
        case BureauCardButtonWake:
            title = @"Réveiller";
            symbol = @"power";
            break;
        case BureauCardButtonPair:
            title = @"Appairer";
            break;
        case BureauCardButtonNone:
            break;
    }
    if (symbol != nil && [symbol isEqualToString:@"play.fill"]) {
        // The main action: filled with the accent (dark text on the light green of the dark mode)
        c = [UIButtonConfiguration filledButtonConfiguration];
        c.baseBackgroundColor = BureauAccent();
        c.baseForegroundColor = BureauLightDark(UIColor.whiteColor, BureauHearth());
    } else if (kind == BureauCardButtonWait) {
        c = [UIButtonConfiguration tintedButtonConfiguration];
        c.baseBackgroundColor = BureauAccent();
        c.baseForegroundColor = BureauAccent();
    } else {
        c = [UIButtonConfiguration grayButtonConfiguration];
        c.baseForegroundColor = BureauAccent();
    }
    c.title = title;
    if (symbol != nil) {
        c.image = [UIImage systemImageNamed:symbol];
        c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleSubheadline scale:UIImageSymbolScaleSmall];
        c.imagePadding = 8;
    }
    c.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    c.background.cornerRadius = 12;
    c.contentInsets = NSDirectionalEdgeInsetsMake(14, 16, 14, 16);
    c.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        return attributes;
    };
    button.configuration = c;
    button.enabled = kind != BureauCardButtonBusy;
    // "Connexion…" is a state: only the ✕ next to it acts
    button.userInteractionEnabled = kind != BureauCardButtonWait;
}

// Buttons of a row (small capsules) and of the lead (glass on iOS 26, filled and grey before, like
// the cards of messages; the main action in emerald, the others with emerald text)
- (void)bureauStyleButton:(UIButton *)button kind:(BureauCardButton)kind style:(BureauCardStyle)style {
    if (style == BureauCardStyleCard) {
        [self bureauStyleButton:button kind:kind];
        return;
    }
    NSString *title = nil, *symbol = nil;
    switch (kind) {
        case BureauCardButtonConnect:
        case BureauCardButtonBusy:
            title = @"Se connecter";
            symbol = @"play.fill";
            break;
        case BureauCardButtonResume:
            title = @"Reprendre";
            symbol = @"play.fill";
            break;
        case BureauCardButtonWait:
            title = @"Connexion…";
            break;
        case BureauCardButtonWake:
            title = @"Réveiller";
            symbol = @"power";
            break;
        case BureauCardButtonPair:
            title = @"Appairer";
            break;
        case BureauCardButtonNone:
            break;
    }
    BOOL hero = style == BureauCardStyleHero;
    BOOL primary = [symbol isEqualToString:@"play.fill"];
    BOOL tinted = primary || kind == BureauCardButtonWait;
    UIButtonConfiguration *c = nil;
    if (hero) {
        if (@available(iOS 26.0, *)) {
            c = primary ? [UIButtonConfiguration prominentGlassButtonConfiguration] : [UIButtonConfiguration glassButtonConfiguration];
        }
    }
    if (c == nil) {
        c = primary ? [UIButtonConfiguration filledButtonConfiguration]
            : (kind == BureauCardButtonWait ? [UIButtonConfiguration tintedButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration]);
    }
    UIColor *color = primary ? BureauOnAccent() : BureauAccent();
    if (tinted) {
        c.baseBackgroundColor = BureauAccent();
    }
    c.baseForegroundColor = color;
    c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIFont *font = hero ? [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline]
        : [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]];
    // The font through the attributed title: glass configurations ignore titleLabel.font
    c.attributedTitle = title != nil ? [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    }] : nil;
    c.image = nil;
    if (hero && symbol != nil) {
        c.image = [UIImage systemImageNamed:symbol];
        c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleSubheadline scale:UIImageSymbolScaleSmall];
        c.imagePadding = 8;
    }
    c.contentInsets = hero ? NSDirectionalEdgeInsetsMake(14, 20, 14, 20) : NSDirectionalEdgeInsetsMake(6, 12, 6, 12);
    c.titleLineBreakMode = NSLineBreakByTruncatingTail;
    button.configuration = c;
    button.tintColor = tinted ? BureauAccent() : nil;
    button.enabled = kind != BureauCardButtonBusy;
    // "Connexion…" is a state: only the ✕ next to it acts
    button.userInteractionEnabled = kind != BureauCardButtonWait;
}

// ⋯ and ✕: round glass buttons beside the lead's button; in a row, a plain ⋯ and a small capsule
- (void)bureauStyleSmallButtons:(BureauPCCardCell *)cell {
    BureauCardStyle style = cell.bureauStyle;
    if (style == BureauCardStyleCard) {
        return;
    }
    UIButtonConfiguration *more = nil, *cancel = nil;
    if (style == BureauCardStyleHero) {
        if (@available(iOS 26.0, *)) {
            more = [UIButtonConfiguration glassButtonConfiguration];
            cancel = [UIButtonConfiguration glassButtonConfiguration];
        }
        if (more == nil) {
            more = [UIButtonConfiguration grayButtonConfiguration];
            cancel = [UIButtonConfiguration grayButtonConfiguration];
        }
        more.image = [UIImage systemImageNamed:@"ellipsis" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]];
        more.baseForegroundColor = UIColor.labelColor;
        cancel.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    } else {
        more = [UIButtonConfiguration plainButtonConfiguration];
        more.image = [UIImage systemImageNamed:@"ellipsis" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold]];
        more.baseForegroundColor = UIColor.secondaryLabelColor;
        cancel = [UIButtonConfiguration grayButtonConfiguration];
    }
    more.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    more.contentInsets = NSDirectionalEdgeInsetsZero;
    cancel.image = [UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:(style == BureauCardStyleHero ? 15 : 13) weight:UIImageSymbolWeightBold]];
    cancel.baseForegroundColor = UIColor.labelColor;
    cancel.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cancel.contentInsets = NSDirectionalEdgeInsetsZero;
    cell.bureauMore.configuration = more;
    cell.bureauCancel.configuration = cancel;
}

// The lead's light follows its fire: open when it burns (partout), low behind a wall or while the PC
// is looked for, out with an ember. It opens with the halo (0.45 s), lowers in 0.3 s, goes out in
// 0.45 s. "Réduire les animations": it simply changes.
- (void)bureauSetGlowOf:(BureauPCCardCell *)cell model:(BureauCardModel *)m animated:(BOOL)animated {
    CAGradientLayer *glow = cell.bureauGlow;
    if (glow == nil) {
        return;
    }
    float target = 0;
    if (m.flame == BureauFlameOnline || m.flame == BureauFlameSession) {
        target = BureauReachIsWalled(m.reach) ? 0.45f : 1;
    } else if (m.flame == BureauFlameSearching) {
        target = 0.35f;
    }
    if (fabsf(target - glow.opacity) < 0.01f) {
        return;
    }
    float from = glow.presentationLayer != nil ? glow.presentationLayer.opacity : glow.opacity;
    glow.opacity = target;
    if (animated && cell.window != nil && !UIAccessibilityIsReduceMotionEnabled()) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @(from);
        fade.toValue = @(target);
        fade.duration = (target > 0 && target < from) ? BureauMotionMedium : BureauMotionStandard;
        fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [glow addAnimation:fade forKey:@"lueur"];
    }
}

- (void)bureauConfigureCard:(BureauPCCardCell *)cell model:(BureauCardModel *)m animated:(BOOL)animated {
    BOOL sameRow = [cell.bureauKey isEqualToString:m.key];
    cell.bureauKey = m.key;
    cell.bureauSignature = m.signature;
    cell.bureauName.text = m.name;
    cell.bureauStatus.text = m.status;
    cell.bureauStatus.textColor = m.statusOn ? BureauAccent() : UIColor.secondaryLabelColor;
    // Accio PC: the live hearth tells the state (BureauRowHearthView): ember (offline), breathing
    // ember (searching), ember blown on (waking), grey pilot light (not paired), green pilot light
    // (online), flickering fire (session open), breathing fire (closing). A wall of bricks around it:
    // reachable on the same network only.
    BureauRowHearthView *hearth = cell.bureauHearth;
    hearth.alpha = 1;
    hearth.closing = m.closing;
    hearth.waking = m.waking;
    BOOL quiet = [_bureauQuietRows containsObject:m.key];
    if (quiet) {
        [_bureauQuietRows removeObject:m.key];
    }
    // Found again after a search (opening the app, coming back to it, pulling to refresh): the hearth
    // takes its state in a cross-fade, without the light and the leap of a fire catching. Before
    // 0.11.2-alpha every PC caught fire at once when the app opened.
    if (sameRow && hearth.state == BureauFlameSearching && m.flame != BureauFlameSearching && !m.waking) {
        quiet = YES;
    }
    if (sameRow && hearth.state != m.flame) {
        BureauDiagEvent(@"row", @{@"pc": m.host.name ?: @"", @"from": @(hearth.state), @"to": @(m.flame), @"quiet": @(quiet)});
    }
    if (quiet && sameRow && hearth.state != m.flame && hearth.window != nil) {
        // Let go after a disconnection: the change shows without the light or the smoke of
        // something happening to this PC
        [UIView transitionWithView:hearth duration:BureauMotionMedium options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:^{
            [hearth setState:m.flame animated:NO];
        } completion:nil];
    } else {
        [hearth setState:m.flame animated:(sameRow && animated && !quiet)];
    }
    [cell.bureauWall setShown:BureauReachIsWalled(m.reach) animated:(sameRow && animated && !quiet)];
    BureauCardStyle style = cell.bureauStyle;
    [self bureauStyleButton:cell.bureauMain kind:m.button style:style];
    [self bureauStyleSmallButtons:cell];
    if (style == BureauCardStyleHero) {
        // The lead keeps its ⋯ even without a button (off, nothing to wake it); while waiting, the
        // ✕ takes its place
        cell.bureauButtons.hidden = NO;
        cell.bureauMain.hidden = m.button == BureauCardButtonNone;
        cell.bureauMore.hidden = m.button == BureauCardButtonWait;
        // The light of the lead opens softly, even when its hearth changes quietly
        [self bureauSetGlowOf:cell model:m animated:(sameRow && animated)];
    } else {
        cell.bureauButtons.hidden = m.button == BureauCardButtonNone;
    }
    cell.bureauCancel.hidden = m.button != BureauCardButtonWait;
    [cell bureauLayoutButtons];
    cell.bureauMore.accessibilityLabel = [NSString stringWithFormat:@"Options de %@", m.name];
    NSString *reach = [self bureauReachText:m.reach];
    cell.bureauHearthBox.accessibilityLabel = reach != nil ? [NSString stringWithFormat:@"%@, %@, %@", m.name, m.status, reach]
                                                           : [NSString stringWithFormat:@"%@, %@", m.name, m.status];
    cell.bureauHearthBox.accessibilityTraits = reach != nil ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
    __weak typeof(self) weakSelf = self;
    NSString *key = m.key;
    cell.onMain = ^{
        [weakSelf bureauCardMain:key];
    };
    cell.onCancel = ^{
        [weakSelf bureauCancelPending];
    };
    cell.onMore = ^{
        [weakSelf bureauShowPanelForKey:key];
    };
    cell.onLongPress = ^{
        BureauHaptic(BureauHapticSelection);
        [weakSelf bureauShowPanelForKey:key];
    };
    cell.onHearth = ^{
        [weakSelf bureauShowTipForKey:key automatic:NO];
    };
}

// Visible card of a PC, if any: the lead (at the top, or beside the list in landscape) or its row
- (BureauPCCardCell *)bureauCardForKey:(NSString *)key {
    if (key == nil || _bureauDataSource == nil) {
        return nil;
    }
    if (_bureauHeroSide != nil && !_bureauHeroSide.hidden && [_bureauHeroSide.bureauKey isEqualToString:key]) {
        return _bureauHeroSide;
    }
    NSIndexPath *path = [_bureauDataSource indexPathForItemIdentifier:[BureauHeroPrefix stringByAppendingString:key]] ?: [_bureauDataSource indexPathForItemIdentifier:key];
    if (path == nil) {
        return nil;
    }
    UICollectionViewCell *cell = [self.collectionView cellForItemAtIndexPath:path];
    return [cell isKindOfClass:[BureauPCCardCell class]] ? (BureauPCCardCell *)cell : nil;
}

- (BureauPCCardCell *)bureauCellForHost:(TemporaryHost *)host {
    return [self bureauCardForKey:BureauHostKey(host)];
}

- (BureauPCCardCell *)bureauCellForHostUUID:(NSString *)uuid {
    return [self bureauCardForKey:uuid];
}

// Session screen: opens from the hearth of its PC's card, flies back into it when it ends
- (id<UIViewControllerAnimatedTransitioning>)navigationController:(UINavigationController *)navigationController
                                  animationControllerForOperation:(UINavigationControllerOperation)operation
                                               fromViewController:(UIViewController *)fromVC
                                                 toViewController:(UIViewController *)toVC {
    BOOL opening = operation == UINavigationControllerOperationPush && fromVC == self && [toVC isKindOfClass:[StreamFrameViewController class]];
    BOOL closing = operation == UINavigationControllerOperationPop && toVC == self && [fromVC isKindOfClass:[StreamFrameViewController class]];
    if (!opening && !closing) {
        return nil;
    }
    [self bureauCloseTip];
    BureauHearthAnimator *animator = [[BureauHearthAnimator alloc] init];
    animator.opening = opening;
    NSString *uuid = _bureauSessionHostUUID;
    __weak typeof(self) weakSelf = self;
    animator.rowHearth = ^BureauRowHearthView *{
        return [weakSelf bureauCellForHostUUID:uuid].bureauHearth;
    };
    return animator;
}

#pragma mark Moonlight Bureau: what the buttons of a card do

- (void)bureauCardMain:(NSString *)key {
    _bureauTouchedAt = CACurrentMediaTime();
    BureauCardModel *m = _bureauModels[key];
    TemporaryHost *host = m.host;
    if (host == nil) {
        return;
    }
    [self bureauCloseTip];
    switch (m.button) {
        case BureauCardButtonConnect:
        case BureauCardButtonResume:
        case BureauCardButtonPair:
            [self bureauOpenHost:host view:[self bureauCardForKey:key]];
            break;
        case BureauCardButtonWake:
            [self bureauWakeHost:host];
            break;
        default:
            break;
    }
}

// One tap: straight into the PC (its open session, else "Desktop"). A PC not found yet, being
// woken up, or whose apps are not known yet: the card says "Connexion…" until it answers, then
// it connects by itself (✕ stops waiting).
- (void)bureauOpenHost:(TemporaryHost *)host view:(UIView *)view {
    if (host.state == StateOnline && host.pairState != PairStatePaired) {
        // Pairing (only from a touch), then it connects by itself; the pairing fetches the apps
        BureauHaptic(BureauHapticTap);
        _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:180];
        _bureauPendingFetch = YES;
        [self hostClicked:host view:view ?: self.view];
        return;
    }
    if (host.state != StateOnline) {
        [self bureauWaitAndConnect:host];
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
        _bureauAutoLaunchUntil = nil;
        _bureauPendingFetch = NO;
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
        return;
    }
    // App list not known yet: fetched quietly (the card says "Connexion…"), then it connects
    [self bureauWaitAndConnect:host];
}

- (void)bureauWaitAndConnect:(TemporaryHost *)host {
    BureauHaptic(BureauHapticTap);
    _selectedHost = host;
    _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:180];
    _bureauPendingFetch = NO;
    BureauDiagEvent(@"wait_pc", @{@"pc": host.name ?: @"", @"state": @(host.state)});
    [self bureauReloadList];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(181 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf bureauReloadList];
    });
}

// Starts what the waiting card needs, once: the PC's answer (search), then its apps, then the session
- (void)bureauLaunchPendingIfReady {
    TemporaryHost *host = _selectedHost;
    if (![self bureauHostIsPending:host] || _bureauPendingFetch) {
        return;
    }
    if (self.navigationController.topViewController != self || self.presentedViewController != nil) {
        return;
    }
    if (host.state == StateOnline && host.pairState == PairStatePaired) {
        _bureauPendingFetch = YES;
        if (host.appList.count > 0) {
            [self bureauAutoLaunchIfPending:host];
        } else {
            [self hostClicked:host view:nil];
        }
    } else if (host.state == StateUnknown) {
        // hostClicked waits for the answer of the search in the background, quietly
        _bureauPendingFetch = YES;
        [self hostClicked:host view:nil];
    }
}

- (void)bureauCancelPending {
    BureauHaptic(BureauHapticSelection);
    BureauDiagEvent(@"wait_cancel", nil);
    _bureauAutoLaunchUntil = nil;
    _bureauPendingFetch = NO;
    [self bureauReloadList];
}

- (void)bureauPanelOpenApp:(TemporaryApp *)app {
    [self appClicked:app view:nil];
}

#pragma mark Moonlight Bureau: the ⋯ panel of a PC

- (void)bureauShowPanelForKey:(NSString *)key {
    _bureauTouchedAt = CACurrentMediaTime();
    BureauCardModel *m = _bureauModels[key];
    TemporaryHost *host = m.host;
    if (host == nil || self.presentedViewController != nil) {
        return;
    }
    [self bureauCloseTip];
    __weak typeof(self) weakSelf = self;
    void (^dismissThen)(BureauPanelPage *, void (^)(void)) = ^(BureauPanelPage *page, void (^then)(void)) {
        [page.navigationController dismissViewControllerAnimated:YES completion:then];
    };
    BOOL online = [self bureauHostShownOnline:host];
    BOOL paired = host.pairState == PairStatePaired;
    NSMutableArray *visibleApps = [NSMutableArray array];
    for (TemporaryApp *app in [[host.appList allObjects] sortedArrayUsingSelector:@selector(compareName:)]) {
        if (!app.hidden) {
            [visibleApps addObject:app];
        }
    }
    NSMutableArray *sections = [NSMutableArray array];
    NSMutableArray *session = [NSMutableArray array];
    if (online && paired && visibleApps.count > 1) {
        [session addObject:@{@"t": @"Ouvrir une appli", @"i": @"square.grid.2x2", @"chevron": @YES, @"run": BureauCopy(^(BureauPanelPage *page) {
            NSMutableArray *rows = [NSMutableArray array];
            for (TemporaryApp *app in visibleApps) {
                [rows addObject:@{@"t": app.name ?: @"", @"run": BureauCopy(^(BureauPanelPage *p) {
                    dismissThen(p, ^{
                        [weakSelf bureauPanelOpenApp:app];
                    });
                })}];
            }
            BureauPanelPage *apps = [[BureauPanelPage alloc] init];
            apps.title = @"Ouvrir une appli";
            apps.bureauRows = @[rows];
            [page.navigationController pushViewController:apps animated:YES];
        })}];
    }
    if (online && paired && [self bureauSessionOpen:host]) {
        [session addObject:@{@"t": @"Déconnecter le PC…", @"i": @"xmark.circle", @"run": BureauCopy(^(BureauPanelPage *page) {
            dismissThen(page, ^{
                [weakSelf bureauConfirmCloseSession:host];
            });
        })}];
    }
    if (session.count > 0) {
        [sections addObject:session];
    }
    NSMutableArray *general = [NSMutableArray array];
    if (paired) {
        // A manual pin change deliberately releases the current session's retained position.
        [general addObject:@{@"t": @"Garder en tête", @"i": @"pin",
                             @"on": BureauCopy(^BOOL {
                                 return [[[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauPinned"] isEqualToString:key];
                             }),
                             @"set": BureauCopy(^(BOOL on) {
                                 MainFrameViewController *owner = weakSelf;
                                 if (!owner) return;
                                 owner->_bureauSessionHeroKey = nil;
                                 NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
                                 if (on) {
                                     [defaults setObject:key forKey:@"MoonlightBureauPinned"];
                                 } else if ([[defaults stringForKey:@"MoonlightBureauPinned"] isEqualToString:key]) {
                                     [defaults removeObjectForKey:@"MoonlightBureauPinned"];
                                 }
                                 BureauDiagEvent(@"pin", @{@"pc": host.name ?: @"", @"on": @(on)});
                                 [owner bureauReloadList];
                             })}];
    }
    [sections addObject:[general arrayByAddingObjectsFromArray:@[
        @{@"t": @"Renommer…", @"i": @"pencil", @"run": BureauCopy(^(BureauPanelPage *page) {
            dismissThen(page, ^{
                [weakSelf bureauRenameHost:host];
            });
        })},
        @{@"t": @"Dépannage", @"i": @"stethoscope", @"chevron": @YES, @"run": BureauCopy(^(BureauPanelPage *page) {
            BureauPanelPage *help = [[BureauPanelPage alloc] init];
            help.title = @"Dépannage";
            help.bureauRows = @[@[
                @{@"t": @"Diagnostic complet", @"i": @"waveform.path.ecg", @"run": BureauCopy(^(BureauPanelPage *p) {
                    dismissThen(p, ^{
                        [MainFrameViewController bureauRunDiagnosticForHost:host extra:nil];
                    });
                })},
                @{@"t": @"Mode diagnostic", @"i": @"list.bullet.clipboard",
                  @"on": BureauCopy(^BOOL {
                      return BureauDiagEnabled();
                  }),
                  @"set": BureauCopy(^(BOOL on) {
                      BureauDiagSetEnabled(on);
                  })},
                @{@"t": @"Tester le réseau", @"i": @"antenna.radiowaves.left.and.right", @"run": BureauCopy(^(BureauPanelPage *p) {
                    dismissThen(p, ^{
                        [weakSelf bureauNetworkTest];
                    });
                })},
            ]];
            [page.navigationController pushViewController:help animated:YES];
        })},
    ]]];
    [sections addObject:@[@{@"t": @"Retirer ce PC…", @"i": @"trash", @"red": @YES, @"run": BureauCopy(^(BureauPanelPage *page) {
        dismissThen(page, ^{
            [weakSelf bureauConfirmRemoveHost:host];
        });
    })}]];
    [sections addObject:@[@{@"t": @"Annuler", @"center": @YES, @"run": BureauCopy(^(BureauPanelPage *page) {
        [page.navigationController dismissViewControllerAnimated:YES completion:nil];
    })}]];

    BureauPanelPage *root = [[BureauPanelPage alloc] init];
    root.title = m.name;
    root.bureauHeader = [self bureauPanelHeaderFor:m];
    root.bureauRows = sections;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:root];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    sheet.prefersGrabberVisible = YES;
    if (@available(iOS 16.0, *)) {
        __weak BureauPanelPage *weakRoot = root;
        sheet.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"bureau.pc" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            CGFloat fit = weakRoot.bureauFitHeight;
            return MIN(fit > 0 ? fit : 440, context.maximumDetentValue);
        }]];
    } else {
        sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    }
    [self presentViewController:nav animated:YES completion:nil];
}

// The PC at the top of its panel: hearth (with its wall), name and state
- (UIView *)bureauPanelHeaderFor:(BureauCardModel *)m {
    UIView *header = [[UIView alloc] init];
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    box.translatesAutoresizingMaskIntoConstraints = NO;
    BureauBrickWallView *wall = [[BureauBrickWallView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    wall.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    BureauRowHearthView *hearth = [[BureauRowHearthView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    hearth.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    hearth.closing = m.closing;
    hearth.waking = m.waking;
    [hearth setState:m.flame animated:NO];
    [wall setShown:BureauReachIsWalled(m.reach) animated:NO];
    [box addSubview:wall];
    [box addSubview:hearth];
    UILabel *name = [[UILabel alloc] init];
    name.text = m.name;
    name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    name.adjustsFontForContentSizeCategory = YES;
    name.numberOfLines = 2;
    UILabel *status = [[UILabel alloc] init];
    NSString *reach = [self bureauReachText:m.reach];
    status.text = m.status;
    status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    status.adjustsFontForContentSizeCategory = YES;
    status.textColor = m.statusOn ? BureauAccent() : UIColor.secondaryLabelColor;
    status.numberOfLines = 2;
    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[name, status]];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.spacing = 1;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[box, labels]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = reach != nil ? [NSString stringWithFormat:@"%@, %@, %@", m.name, m.status, reach] : [NSString stringWithFormat:@"%@, %@", m.name, m.status];
    row.accessibilityTraits = UIAccessibilityTraitHeader;
    [header addSubview:row];
    NSLayoutConstraint *bottom = [row.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-10];
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [box.widthAnchor constraintEqualToConstant:44],
        [box.heightAnchor constraintEqualToConstant:44],
        [row.topAnchor constraintEqualToAnchor:header.topAnchor constant:22],
        [row.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:22],
        [row.trailingAnchor constraintLessThanOrEqualToAnchor:header.trailingAnchor constant:-20],
        bottom,
    ]];
    return header;
}

- (void)bureauRenameHost:(TemporaryHost *)host {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Renommer %@", BureauDisplayName(host)]
                                                                   message:@"Seulement sur cet iPhone."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = BureauDisplayName(host);
        field.placeholder = host.name;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeSentences;
        field.returnKeyType = UIReturnKeyDone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert = alert;
    __weak typeof(self) weakSelf = self;
    UIAlertAction *ok = [UIAlertAction actionWithTitle:@"Renommer" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        BureauSetDisplayName(host, weakAlert.textFields.firstObject.text ?: @"");
        BureauHaptic(BureauHapticSelection);
        [weakSelf bureauReloadList];
        [weakSelf updateHostShortcuts];
    }];
    [alert addAction:ok];
    alert.preferredAction = ok;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)bureauConfirmCloseSession:(TemporaryHost *)host {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Déconnecter %@ ?", BureauDisplayName(host)]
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
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Retirer %@ ?", BureauDisplayName(host)]
                                                                   message:@"Il faudra l'appairer de nouveau pour s'y connecter."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Retirer" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [[self bureauCellForHost:host].bureauHearth putOut];
        BureauAfter(0.45 + BureauMotionBreath, ^{
            NSString *key = BureauHostKey(host);
            BureauSetDisplayName(host, @"");
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            for (NSString *store in @[@"MoonlightBureauSections", @"MoonlightBureauReach"]) {
                NSMutableDictionary *values = [[defaults dictionaryForKey:store] mutableCopy];
                if (values[key] != nil) {
                    [values removeObjectForKey:key];
                    [defaults setObject:values forKey:store];
                }
            }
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

#pragma mark Moonlight Bureau: the bubble of a hearth

- (void)bureauShowTipForKey:(NSString *)key automatic:(BOOL)automatic {
    BureauCardModel *m = _bureauModels[key];
    BureauPCCardCell *cell = [self bureauCardForKey:key];
    // Touching the hearth whose bubble is open closes it
    BOOL same = _bureauTip != nil && [_bureauTipKey isEqualToString:key];
    [self bureauCloseTip];
    if (same || m == nil || cell == nil || m.reach == BureauReachUnknown || self.presentedViewController != nil) {
        return;
    }
    TemporaryHost *host = m.host;
    __weak typeof(self) weakSelf = self;
    if (!automatic) {
        _bureauTouchedAt = CACurrentMediaTime();
    }
    NSString *title = @"Seulement sur le même réseau";
    NSString *detail = nil, *action = nil;
    void (^handler)(void) = nil;
    // Blocks inside a switch need a scope of their own for each case
    switch (m.reach) {
        case BureauReachEverywhere: {
            title = @"Accessible partout";
            break;
        }
        case BureauReachOff: {
            if ([_bureauTailscale[@"paused"] boolValue]) {
                detail = @"Accès partout en pause sur cet iPhone";
                action = @"Réactiver";
                handler = ^{
                    [weakSelf bureauSetRemoteOn:YES];
                };
            } else {
                detail = @"Cet iPhone n'est plus connecté à Tailscale";
                action = @"Se connecter";
                handler = ^{
                    [weakSelf bureauOpenFreshTailscaleLogin];
                };
            }
            break;
        }
        case BureauReachNotLinked: {
            action = @"Comment faire ?";
            handler = ^{
                [weakSelf bureauExplainLink:host];
            };
            break;
        }
        case BureauReachOtherPC: {
            detail = [NSString stringWithFormat:@"Hors du réseau, l'appli joint un seul PC : %@", [self bureauRelayPCName]];
            break;
        }
        default:
            return;
    }
    BureauTipView *tip = [[BureauTipView alloc] initWithTitle:title detail:detail action:action handler:handler];
    tip.bureauAbove = cell.bureauStyle == BureauCardStyleHero;
    UICollectionView *cv = self.collectionView;
    CGRect visible = UIEdgeInsetsInsetRect(cv.bounds, cv.adjustedContentInset);
    [tip showPointingAt:cell.bureauHearthBox inView:cv visible:visible];
    _bureauTip = tip;
    _bureauTipKey = key;
    __weak BureauTipView *weakTip = tip;
    tip.onClose = ^{
        MainFrameViewController *strongSelf = weakSelf;
        if (strongSelf != nil && strongSelf->_bureauTip == weakTip) {
            strongSelf->_bureauTip = nil;
            strongSelf->_bureauTipKey = nil;
            strongSelf->_bureauTipTap.enabled = NO;
        }
    };
    if (!automatic) {
        BureauHaptic(BureauHapticSelection);
    }
    // The next touch anywhere closes it (but still does what it touched)
    if (_bureauTipTap == nil) {
        _bureauTipTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bureauTipTapped:)];
        _bureauTipTap.cancelsTouchesInView = NO;
        _bureauTipTap.delegate = self;
        [cv addGestureRecognizer:_bureauTipTap];
    }
    _bureauTipTap.enabled = YES;
    NSTimeInterval stay = action != nil ? 6 : 4;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(stay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakTip close];
    });
}

- (void)bureauTipTapped:(UITapGestureRecognizer *)tap {
    [self bureauCloseTip];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == _bureauTipTap) {
        // Not the bubble itself (its button), not a hearth (it opens or closes a bubble itself)
        return _bureauTip != nil && ![touch.view isDescendantOfView:_bureauTip] && touch.view.tag != BureauHearthBoxTag;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return gestureRecognizer == _bureauTipTap;
}

- (void)bureauCloseTip {
    BureauTipView *tip = _bureauTip;
    _bureauTip = nil;
    _bureauTipKey = nil;
    _bureauTipTap.enabled = NO;
    [tip close];
}

// The first wall ever shown: its bubble opens by itself, once
- (void)bureauMaybeShowFirstTip {
    if (_bureauTipScheduled || [[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauWallTipShown"]) {
        return;
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    if (_bureauHeroSide != nil && !_bureauHeroSide.hidden && _bureauHeroSide.bureauKey != nil) {
        [keys addObject:_bureauHeroSide.bureauKey];
    }
    for (UICollectionViewCell *cell in self.collectionView.visibleCells) {
        if ([cell isKindOfClass:[BureauPCCardCell class]] && ((BureauPCCardCell *)cell).bureauKey != nil) {
            [keys addObject:((BureauPCCardCell *)cell).bureauKey];
        }
    }
    for (NSString *key in keys) {
        if (!BureauReachIsWalled(_bureauModels[key].reach)) {
            continue;
        }
        _bureauTipScheduled = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MainFrameViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            strongSelf->_bureauTipScheduled = NO;
            if (strongSelf.view.window == nil || strongSelf.navigationController.topViewController != strongSelf ||
                strongSelf.presentedViewController != nil || strongSelf->_bureauTip != nil ||
                !BureauReachIsWalled(strongSelf->_bureauModels[key].reach)) {
                return;
            }
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauWallTipShown"];
            [strongSelf bureauShowTipForKey:key automatic:YES];
        });
        return;
    }
}

// "Comment faire ?" (a PC out of reach of "Accès partout"): the page says what to do
- (void)bureauExplainLink:(TemporaryHost *)host {
    [self bureauShowTailscale];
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

// Moonlight's own test: are the streaming ports blocked by this network?
- (void)bureauNetworkTest {
    UIView *busy = [MainFrameViewController bureauShowBusy:@"Test du réseau…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        unsigned int result = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *title = nil;
            NSString *message = nil;
            NSArray<NSArray<NSString *> *> *ports = nil;
            if (result == ML_TEST_RESULT_INCONCLUSIVE) {
                title = @"Test impossible";
                message = @"Les serveurs de test ne répondent pas. Vérifie la connexion Internet.";
            } else if (result != 0) {
                title = @"Ports bloqués sur ce réseau";
                message = @"La connexion directe peut échouer ici ; l'accès partout passe quand même.";
                ports = BureauPortRows(result);
            }
            [MainFrameViewController bureauHideBusy:busy then:^{
                if (result == 0) {
                    BureauHaptic(BureauHapticSuccess);
                    [MainFrameViewController bureauShowDone:@"Réseau compatible"];
                    return;
                }
                BureauMessageCard *alert = [BureauMessageCard cardWithTitle:title message:message];
                alert.symbol = @"antenna.radiowaves.left.and.right";
                alert.rows = ports;
                if (result == ML_TEST_RESULT_INCONCLUSIVE) {
                    [alert addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
                        [self bureauNetworkTest];
                    }];
                    [alert addButton:@"Fermer" style:BureauMessageCancel handler:nil];
                } else {
                    [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
                }
                BureauPresentMessage(self, alert, 0, BureauHapticWarning);
            }];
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
        if (answered) {
            BureauNoteAlive([[NSUserDefaults standardUserDefaults] stringForKey:@"MoonlightBureauLastHost"]);
        }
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
// The in-app Tailscale status as a dictionary (empty if unreadable)
static NSDictionary *BureauTailscaleStatusNow(void) {
    char *raw = MBTailscaleStatus();
    if (raw == NULL) {
        return @{};
    }
    NSDictionary *parsed = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:raw length:strlen(raw)] options:0 error:nil];
    free(raw);
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : @{};
}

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
    NSString *tsState = [ts[@"state"] isKindOfClass:[NSString class]] ? ts[@"state"] : @"";
    // Signed in to Tailscale (the account stays known during a pause)
    BOOL tsSignedIn = [ts[@"account"] isKindOfClass:[NSString class]] && [ts[@"account"] length] > 0 &&
        ![tsState isEqualToString:@"NeedsLogin"];
    BOOL tsPaused = [ts[@"paused"] boolValue];
    [ts removeObjectForKey:@"authURL"];
    [ts removeObjectForKey:@"account"];
    report[@"ts"] = ts;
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

    // Prefer the live authenticated route without changing the discovery channel.
    NSArray *addresses = [DiscoveryWorker bureauControlAddressesForHost:host];
    NSMutableArray *masked = [NSMutableArray array];
    for (NSString *a in addresses) {
        [masked addObject:BureauMaskAddress(a)];
    }
    // The report only goes to the user's own PC, over mutual TLS: keep the addresses the
    // app learnt (they explain how the PC is reached when "partout" is paused)
    NSArray *lanKnown = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"MoonlightBureauLanIPs"][host.uuid] : nil;
    NSString *tailnetKnown = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"MoonlightBureauTailnetIP"][host.uuid] : nil;
    if ([host usesNativeTransport]) tailnetKnown = [DiscoveryWorker bureauNativeTailnetAddressForHost:host];
    report[@"host"] = @{@"name": host.name ?: @"", @"paired": @(host.pairState == PairStatePaired), @"state": @(host.state),
                        @"addr": masked, @"apps": @(host.appList.count),
                        @"lan": [lanKnown isKindOfClass:[NSArray class]] ? lanKnown : @[],
                        @"tailnet": [tailnetKnown isKindOfClass:[NSString class]] ? tailnetKnown : @""};
    if (host == nil) {
        BureauAddIssue(issues, @"no_host", @"e", @"Aucun PC enregistré dans l'appli.");
    } else if (host.pairState != PairStatePaired) {
        BureauAddIssue(issues, @"unpaired", @"e", @"Ce PC n'est pas appairé avec ce téléphone.");
    }
    // Both ways to the PC are tested, whatever the current choice: "Accès partout" (the relay)
    // and the same network (its home address, when the iPhone is on that network)
    NSString *relayAddress = nil, *lanAddress = nil;
    BOOL sameNetwork = NO;
    for (NSString *a in addresses) {
        NSString *ip = [Utils addressPortStringToAddress:a] ?: @"";
        if ([a hasPrefix:@"127.0.0.1:"]) {
            relayAddress = relayAddress ?: a;
        } else if (BureauIsPrivateIPv4(ip) && !BureauIsTailnetIPv4(ip) && !sameNetwork) {
            sameNetwork = [DiscoveryWorker bureauIsOnPhoneNetwork:ip];
            if (sameNetwork || lanAddress == nil) {
                lanAddress = a;
            }
        }
    }
    BOOL hasRelay = relayAddress != nil;
    if (!hasRelay && [ts[@"forwarding"] boolValue]) {
        BureauAddIssue(issues, @"no_relay", @"w", @"Le PC n'a pas l'adresse du relais Tailscale : il ne sera pas joignable hors de chez toi.");
    }
    report[@"live"] = extra ?: [NSNull null];
    report[@"ui"] = [BureauMainFrame bureauUISnapshot] ?: [NSNull null];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // "Accès partout" paused: Tailscale runs for the test only (asked diagnostics, signed in)
        BOOL probed = NO;
        double probeReadyMs = -1;
        NSDictionary *probeState = nil;
        if (!silent && tsPaused && tsSignedIn && relayAddress != nil) {
            NSTimeInterval probeStart = [NSProcessInfo processInfo].systemUptime;
            probed = MBTailscaleProbe(1) == 1;
            BureauDiagEvent(@"probe", @{@"on": @(probed)});
            while (probed && [NSProcessInfo processInfo].systemUptime - probeStart < 15) {
                NSDictionary *p = BureauTailscaleStatusNow()[@"probe"];
                if ([p isKindOfClass:[NSDictionary class]] && [p[@"forwarding"] boolValue]) {
                    probeReadyMs = round(([NSProcessInfo processInfo].systemUptime - probeStart) * 1000);
                    probeState = p;
                    break;
                }
                usleep(300 * 1000);
            }
            if (probed && probeState == nil) {
                // Never reached the PC: stopped now, so the relay address fails at once below
                MBTailscaleProbe(0);
            }
        }

        // Each address: the active engine's identity probe (latency and answer).
        NSMutableArray *si = [NSMutableArray array];
        NSMutableDictionary *siOk = [NSMutableDictionary dictionary];
        BOOL anyOk = NO;
        double best = 1e9;
        for (NSString *address in addresses) {
            NSMutableArray *times = [NSMutableArray array];
            BOOL ok = NO;
            NSInteger status = 0;
            NSString *game = @"";
            for (int i = 0; i < 3; i++) {
                NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
                if ([host usesNativeTransport]) {
                    unsigned short base = [Utils addressPortStringToPort:address];
                    // A host reloaded from the database has its pinned TLS certificate,
                    // but not the live channel's native metadata. Test the authenticated
                    // companion directly instead of reporting a false media-probe failure.
                    ok = base > 3 && BureauCompanionReachable(
                        [Utils addressPortStringToAddress:address], base - 3, host.serverCert);
                    double ms = round(([NSProcessInfo processInfo].systemUptime - start) * 1000);
                    [times addObject:@(ms)];
                    status = ok ? 200 : 503;
                    if (!ok) break;
                    best = MIN(best, ms);
                    game = host.currentGame ?: @"";
                    continue;
                }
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
            siOk[address] = @(ok);
            [si addObject:@{@"a": BureauMaskAddress(address), @"ok": @(ok), @"st": @(status), @"ms": times, @"game": game}];
        }
        NSMutableDictionary *tests = [NSMutableDictionary dictionaryWithObject:si forKey:@"si"];
        if (host != nil && !anyOk) {
            BureauAddIssue(issues, @"si_fail", @"e", @"Le PC ne répond sur aucune adresse (Sunshine arrêté, PC éteint ou réseau bloqué).");
        } else if (anyOk && best > 1500) {
            BureauAddIssue(issues, @"si_slow", @"w", [NSString stringWithFormat:@"Le PC répond lentement (%.0f ms au mieux).", best]);
        }

        // PC helper (copy-paste, reports)
        NSString *helperAddress = nil;
        unsigned short helperPort = 0;
        NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
        NSString *seq = nil;
        for (NSString *address in addresses) {
            if (![siOk[address] boolValue]) continue;
            unsigned short base = [Utils addressPortStringToPort:address];
            if (base <= 3) continue;
            helperAddress = [Utils addressPortStringToAddress:address];
            helperPort = base - 3;
            seq = BureauHelperRequest(helperAddress, helperPort, host.serverCert, [@"MBSEQ1\n" dataUsingEncoding:NSUTF8StringEncoding], 3);
            if (seq != nil) break;
        }
        tests[@"helper"] = @{@"ok": @(seq != nil), @"ms": @(round(([NSProcessInfo processInfo].systemUptime - start) * 1000))};
        if (seq == nil) {
            BureauAddIssue(issues, @"helper", @"w", @"Presse-papiers du PC injoignable : copie et collage indisponibles.");
        }

        // Each way to the PC: its answer and the copy-paste service through it.
        // r: ok, fail, login (not signed in to Tailscale), untested, other_net (iPhone elsewhere)
        NSDictionary *(^testPath)(NSString *, NSString *) = ^NSDictionary *(NSString *address, NSString *r) {
            NSMutableDictionary *path = [NSMutableDictionary dictionaryWithObject:r forKey:@"r"];
            if (address == nil || ![r isEqualToString:@"ok"]) {
                return path;
            }
            path[@"a"] = BureauMaskAddress(address);
            BOOL answered = [siOk[address] boolValue];
            NSTimeInterval helperStart = [NSProcessInfo processInfo].systemUptime;
            BOOL helperOk = answered && BureauHelperRequest([Utils addressPortStringToAddress:address],
                (unsigned short)([Utils addressPortStringToPort:address] - 3), host.serverCert,
                [@"MBSEQ1\n" dataUsingEncoding:NSUTF8StringEncoding], 3) != nil;
            path[@"si"] = @(answered);
            path[@"helper"] = @(helperOk);
            path[@"hms"] = @(round(([NSProcessInfo processInfo].systemUptime - helperStart) * 1000));
            if (!answered) {
                path[@"r"] = @"fail";
            }
            return path;
        };
        NSString *partoutR = !tsSignedIn ? @"login" : (relayAddress == nil ? @"untested" :
            ((tsPaused && !probed) ? @"untested" : @"ok"));
        NSMutableDictionary *partout = [testPath(relayAddress, partoutR) mutableCopy];
        if (probed) {
            partout[@"probe_ms"] = @(probeReadyMs);
            partout[@"direct"] = probeState[@"direct"] ?: @NO;
            partout[@"relay"] = probeState[@"relay"] ?: @"";
            MBTailscaleProbe(0);
            BureauDiagEvent(@"probe", @{@"on": @NO, @"ready_ms": @(probeReadyMs)});
        }
        // Away from home the PC's home addresses are left out of the list (DiscoveryWorker): the
        // ones learnt there say the iPhone is on another network
        BOOL homeKnown = [lanKnown isKindOfClass:[NSArray class]] && lanKnown.count > 0;
        NSString *localR = lanAddress != nil ? (sameNetwork ? @"ok" : @"other_net") : (homeKnown ? @"other_net" : @"untested");
        NSDictionary *local = testPath(lanAddress, localR);
        tests[@"paths"] = @{@"partout": partout, @"local": local};
        BOOL noPcIssue = NO;
        for (NSDictionary *issue in issues) {
            noPcIssue = noPcIssue || [issue[@"c"] isEqualToString:@"ts_no_pc"];
        }
        if ([partout[@"r"] isEqualToString:@"fail"] && !noPcIssue) {
            BureauAddIssue(issues, @"path_partout", @"e", @"Accès partout : le PC ne répond pas (PC éteint, ou Tailscale ou Sunshine arrêté sur le PC).");
        }
        if ([local[@"r"] isEqualToString:@"fail"]) {
            BureauAddIssue(issues, @"path_local", @"e", @"Même réseau : le PC ne répond pas (pare-feu ou Sunshine arrêté sur le PC).");
        }
        if (seq != nil && [partout[@"si"] boolValue] && ![partout[@"helper"] boolValue]) {
            BureauAddIssue(issues, @"path_helper", @"w", @"Copier-coller injoignable par l'accès partout.");
        }
        if (seq != nil && [local[@"si"] boolValue] && ![local[@"helper"] boolValue]) {
            BureauAddIssue(issues, @"path_helper", @"w", @"Copier-coller injoignable sur le même réseau.");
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
        // A clipboard failure is diagnostic data, not a reason to suppress the report.
        BOOL sent = NO;
        for (NSString *address in addresses) {
            unsigned short base = [Utils addressPortStringToPort:address];
            if (base <= 3) continue;
            NSString *reply = BureauHelperRequest([Utils addressPortStringToAddress:address], base - 3,
                host.serverCert, payload, 10);
            if ([reply isEqualToString:@"OK"]) { sent = YES; break; }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            BureauDiagEvent(@"report", @{@"why": reason ?: @"", @"sent": @(sent), @"issues": @(issues.count)});
            if (silent) {
                return;
            }
            // A line per problem (the report has them all), then one per way to the PC
            NSUInteger problems = 0;
            NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
            for (NSDictionary *issue in issues) {
                if ([issue[@"s"] isEqualToString:@"i"]) {
                    continue;
                }
                problems++;
                if (rows.count < 5) {
                    [rows addObject:@[[issue[@"d"] description] ?: @"", @"", @"bad"]];
                }
            }
            if (problems > rows.count) {
                [rows addObject:@[[NSString stringWithFormat:@"Et %lu de plus, dans le rapport.", (unsigned long)(problems - rows.count)]]];
            }
            NSString *title = problems == 0 ? @"Aucun problème détecté"
                : (problems == 1 ? @"1 problème détecté" : [NSString stringWithFormat:@"%lu problèmes détectés", (unsigned long)problems]);
            NSDictionary *partoutWords = @{@"ok": @"OK", @"fail": @"PC injoignable", @"login": @"non connecté"};
            NSDictionary *localWords = @{@"ok": @"OK", @"fail": @"PC injoignable", @"other_net": @"non testé (autre réseau)",
                                         @"untested": @"non testé"};
            NSString *partoutWord = partoutWords[partout[@"r"]];
            if (partoutWord != nil) {
                [rows addObject:@[@"Accès partout", partoutWord, ([partout[@"r"] isEqualToString:@"ok"] ? @"ok" : @"bad")]];
            }
            NSString *localWord = localWords[local[@"r"]];
            if (localWord != nil && host != nil) {
                NSString *r = local[@"r"];
                [rows addObject:([r isEqualToString:@"ok"] ? @[@"Même réseau", localWord, @"ok"]
                                 : ([r isEqualToString:@"fail"] ? @[@"Même réseau", localWord, @"bad"] : @[@"Même réseau", localWord]))];
            }
            // The hearth of the PC as the test found it
            BOOL reached = [partout[@"r"] isEqualToString:@"ok"] || [local[@"r"] isEqualToString:@"ok"];
            BureauFlameState flame = BureauFlameOffline;
            if (host != nil && reached) {
                BOOL session = host.currentGame.length > 0 && ![host.currentGame isEqualToString:@"0"];
                flame = !BureauHostIsPaired(host) ? BureauFlameUnpaired : (session ? BureauFlameSession : BureauFlameOnline);
            }
            BureauMessageCard *alert = [BureauMessageCard cardWithTitle:title message:nil];
            alert.hearth = flame;
            alert.rows = rows;
            alert.note = sent ? @"Rapport envoyé au PC." : @"Rapport non envoyé au PC : partage-le si besoin.";
            [alert addButton:@"Partager le rapport" style:BureauMessagePrimary handler:^{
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
            }];
            [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
            [MainFrameViewController bureauHideBusy:busy then:^{
                BureauPresentMessage([self bureauTopViewController], alert, 0, BureauHapticNone);
            }];
        });
    });
}

// Long press on a PC: switch the journal on or off, with what it records
+ (void)bureauToggleDiagnosticMode {
    BOOL on = !BureauDiagEnabled();
    BureauDiagSetEnabled(on);
    BureauHaptic(BureauHapticSuccess);
    [self bureauShowDone:(on ? @"Mode diagnostic activé" : @"Mode diagnostic coupé")];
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
    if (BureauUsesNativeHost(host)) {
        NSString *reply = BureauQuitNativeHost(host, host.activeAddress);
        if (![reply isEqual:@"HISTORIQUE"]) {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"MoonlightBureauResumeAt"];
            return;
        }
    }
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
    if (host == nil || _selectedHost == nil || ![BureauHostKey(host) isEqualToString:BureauHostKey(_selectedHost)]) {
        return;   // another PC's apps came in: a wait for this one goes on
    }
    BOOL wanted = _bureauAutoLaunchUntil != nil && [_bureauAutoLaunchUntil timeIntervalSinceNow] > 0;
    _bureauAutoLaunchUntil = nil;
    _bureauPendingFetch = NO;
    // Its card stops saying "Connexion…"
    dispatch_async(dispatch_get_main_queue(), ^{
        [self bureauReloadList];
    });
    if (!wanted) {
        return;
    }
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
#if !TARGET_OS_TV
    BureauFrontSince = CACurrentMediaTime();
    [self bureauWatchCompanions];
#endif
    [self bureauTakeResumeRequest];
    
    [self beginForegroundRefresh];
    
    // Check for a pending shortcut action when returning to foreground
    [self handlePendingShortcutAction];
}

-(void)handleEnterBackground
{
    _background = YES;
    _catalogueGeneration++;
#if !TARGET_OS_TV
    [[BureauCanal shared] stopAll];
#endif
    
    [_discMan stopDiscovery];
}

#if !TARGET_OS_TV
// Moonlight Bureau: the main screen follows the phone (portrait or landscape)
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

// "Ajouter un PC" and the blur under the status bar follow the safe area (rotation, first layout)
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self bureauLayoutBars];
}

// After a rotation, lay everything out again for the final size
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    BureauDiagEvent(@"list_turn", @{@"to": @[@((int)size.width), @((int)size.height)]});
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self.collectionView.collectionViewLayout invalidateLayout];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        // The lead moves to the left in landscape, back to the top in portrait
        [self bureauReloadList];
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
#if DEBUG
    [self bureauCaptureIfAsked];
#endif
#endif
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
    // The reminder to extend "Accès partout" waits until the list has settled
    _bureauListShownAt = CACurrentMediaTime();
#endif
    
#if TARGET_OS_TV
    [self.navigationController setNavigationBarHidden:NO animated:NO];
#else
    // Accio PC: no bar at the top of "Mes PC" (title and gear are in the page)
    [self.navigationController setNavigationBarHidden:YES animated:NO];
#endif
    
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
    self.revealViewController.view.backgroundColor = BureauPageGround();
    self.revealViewController.rearViewController.view.hidden = YES;
    navBar.tintColor = nil;
    navBar.barStyle = UIBarStyleDefault;
    navBar.translucent = YES;
    self.navigationController.view.backgroundColor = BureauPageGround();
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
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"MoonlightBureauSettingsClosed" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauSettingsClosed)
                                                 name:@"MoonlightBureauSettingsClosed" object:nil];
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
    // Observe before discovery starts: a fast authenticated route may be found
    // while the appearance animation is still running.
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"AccioNativeRouteChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauWatchCompanions)
                                                 name:@"AccioNativeRouteChanged" object:nil];
    // Accio PC: no bar at the top of "Mes PC" (title and gear are in the page)
    [self.navigationController setNavigationBarHidden:YES animated:NO];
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
                                                       localizedTitle:BureauDisplayName(host)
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

#if !TARGET_OS_TV
// Engine metadata changes the transport only; the cards and gestures keep their existing state.
- (void)bureauWatchCompanions {
    if (_background) return;
    __weak typeof(self) weakSelf = self;
    NSMutableDictionary *pcs = [NSMutableDictionary dictionary];
    @synchronized (hostList) {
        for (TemporaryHost *host in hostList) {
            if (!host.uuid.length || !host.serverCert.length || host.pairState != PairStatePaired) continue;
            pcs[host.uuid] = @{@"addresses":[DiscoveryWorker bureauAddressesForHost:host] ?: @[], @"cert":host.serverCert};
        }
    }
    [BureauCanal shared].onMessage = ^(NSString *key, NSDictionary *message) {
        MainFrameViewController *owner = weakSelf;
        if (!owner) return;
        if ([message[@"type"] isEqual:@"ecran.modes"]) {
            if (BureauScreenRememberModes(key, message)) [owner bureauReloadList];
            return;
        }
        if (![message[@"type"] isEqual:@"pc.etat"]) return;
        NSDictionary *transport = message[@"diffusion"];
        unsigned short port = BureauNativePort(transport);
        NSData *pin = BureauNativePin(transport);
        if (!pin || !port) return;
        @synchronized (hostList) {
            for (TemporaryHost *host in hostList) {
                if ([host.uuid isEqual:key]) {
                    NSString *name = message[@"nom"];
                    if (owner->_bureauAssociation.native && owner->_selectedHost == host &&
                        [name isKindOfClass:NSString.class] && name.length) host.name = name;
                    host.nativeServerPin = pin;
                    host.nativePort = port;
                    [DiscoveryWorker bureauLearnNativeRouteForHost:host state:message];
                    // This is a transport hint tied to the existing TLS pin, never a new trust root.
                    [[NSUserDefaults standardUserDefaults] setObject:host.serverCert
                        forKey:[@"AccioNativeIdentity." stringByAppendingString:host.uuid]];
                    NSString *address = [[BureauCanal shared] activeAddress:key];
                    if (address.length) { host.activeAddress = address; host.state = StateOnline; }
                    NSDictionary *session = message[@"session"];
                    NSNumber *active = [session isKindOfClass:NSDictionary.class] ? session[@"active"] : nil;
                    if ([active isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)active) == CFBooleanGetTypeID()) {
                        if (!active.boolValue) host.currentGame = @"0";
                        else {
                            TemporaryApp *desktop = host.appList.count == 1 ? host.appList.anyObject : nil;
                            for (TemporaryApp *app in host.appList) {
                                if ([app.name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame ||
                                    [app.name caseInsensitiveCompare:@"Bureau"] == NSOrderedSame) desktop = app;
                            }
                            if (desktop.id.length) host.currentGame = desktop.id;
                        }
                    }
                    break;
                }
            }
        }
        [weakSelf bureauReloadList];
        [weakSelf updateHostShortcuts];
    };
    [[BureauCanal shared] watch:pcs];
    NSData *keys = [NSJSONSerialization dataWithJSONObject:pcs.allKeys options:0 error:nil];
    NSString *keysJSON = [[NSString alloc] initWithData:keys encoding:NSUTF8StringEncoding];
    if (keysJSON) MBTailscaleNativeRetain(keysJSON.UTF8String);
}
#endif

- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
#if !TARGET_OS_TV
    [self bureauWatchCompanions];
    if ((YES)) {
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
                                                       (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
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

#if TARGET_OS_TV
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
