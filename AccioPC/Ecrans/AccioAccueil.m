#include "../Compatibility/InstallationIdentity.h"
// Accio PC — « Mes PC » : la liste des PC, leur association, l'ouverture d'une session et
// l'accès partout.

@import AVFoundation;
@import ImageIO;
@import LocalAuthentication;

#import "AccioAccueil.h"
#import "AccioAppli.h"
#import <CommonCrypto/CommonDigest.h>
static void AccioPurgerRapportsAutomatiques(void);
#import "AccioEcranSession.h"
#import "AccioVoile.h"
#import "../Stream/TailscaleBridge.h"
#import "../Network/BureauNativeDiscovery.h"
#import "AccioApp.h"
#import "AccioCatalogue.h"
#import "AccioConnexion.h"
#import "AccioIdentite.h"
#import "AccioOutils.h"
#import "AccioReveil.h"
#import "AccioRoutes.h"
#import "AccioSession.h"
#import "AccioSettings.h"
#import "AccioStore.h"
#import <VideoToolbox/VideoToolbox.h>
#import <Network/Network.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <Security/Security.h>
#include <os/proc.h>
#include <sys/utsname.h>
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauPalette.h"
#import "../Utility/BureauMotion.h"
#import "../Utility/BureauFire.h"
#import "../Utility/BureauMessageCard.h"
#import "../Utility/BureauAssociation.h"
#import "../Utility/BureauCanal.h"
#import "AccioProprietaire.h"
#import "AccioSecours.h"
#import "accio_code.h"
#import "accio_punktfunk.h"
#import "AccioRenduVideo.h"
#include "AccioAV1.h"
#import <AVFoundation/AVFoundation.h>
#include <arpa/inet.h>

static __weak AccioAccueil *BureauMainFrame;
static NSString *BureauClosingHostUUID; // PC whose session is being closed: its row says so
static BOOL BureauUsesNativeHost(AccioHost *host);
static NSString *BureauQuitNativeHost(AccioHost *host, NSString *address);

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
    @synchronized ([AccioHost class]) {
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
    NSMutableDictionary *used = [[defaults dictionaryForKey:AccioKeyUsedAt] mutableCopy] ?: [NSMutableDictionary dictionary];
    used[key] = @([NSDate date].timeIntervalSince1970);
    [defaults setObject:used forKey:AccioKeyUsedAt];
}

static BOOL BureauRecentlyAlive(NSString *key) {
    if (key.length == 0) {
        return NO;
    }
    @synchronized ([AccioHost class]) {
        NSNumber *at = BureauAliveAt[key];
        return at != nil && CACurrentMediaTime() - at.doubleValue < BureauAliveGrace;
    }
}

// "Accès partout" being changed: @"on", @"off" or @"logout" until the new state is confirmed
static NSString *BureauRemoteGoal;
static CFTimeInterval BureauRemoteGoalSince;
static NSUInteger BureauRemoteOnlineBefore;   // PCs online when the change started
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
// Tailscale goes out through mobile data: the Wi-Fi in use blocks it (school, company, hotel).
static BOOL BureauViaCellulaire;
// 0 = automatic (on with mobile data), 1 = on by choice (any network, e.g. weak Wi-Fi),
// -1 = off by choice (forgotten back on an ordinary Wi-Fi)
static NSString *const BUREAU_DATA_CHOICE_KEY = AccioKeyDataModeChoice;

#import "StreamTypes.h"

// Accio PC: gradient background whose layer always has the view's size (rotation
// included). A sublayer kept the old width after a rotation: a lighter band cut on one side.
@interface BureauGradientView : UIView
@end
@implementation BureauGradientView
+ (Class)layerClass {
    return [BureauDegrade class];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    self.opaque = NO;
    if (self.window && self.layer.contentsScale != self.window.screen.scale) {
        self.layer.contentsScale = self.window.screen.scale;
        [self.layer setNeedsDisplay];
    }
}
@end

// Top of the list, once it goes under the status bar (0.11.2-alpha): the ground of the page itself,
// the size of the screen, cut at the top and fading into the list over its last 16 pt. The ground is
// lighter around the lead, so a plain colour would show a step; a blur before, grey over the dark.
@interface BureauTopShadeView : UIView
@property (nonatomic, readonly) BureauDegrade *ground;
@end

@implementation BureauTopShadeView {
    BureauDegrade *_fade;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        _ground = [BureauDegrade layer];
        _ground.type = kCAGradientLayerRadial;
        [self.layer addSublayer:_ground];
        _fade = [BureauDegrade layer];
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


#pragma mark - Accio PC: native settings sheet

// Blocks kept in dictionaries must live on the heap
static id BureauCopy(id block) {
    return [block copy];
}

// Appearance of the app (0.11.2-alpha): like the iPhone (until then the only way: an iPhone in dark
// mode never showed the light one), light or dark. The session screen keeps its own dark look.
static NSString *const BUREAU_APPEARANCE_KEY = AccioKeyAppearance;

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
    BureauDegrade *_glow;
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

    if (!self.hideIcon) {
        UIView *icon = [self bureauIconView];
        [_content addArrangedSubview:icon];
        [_content setCustomSpacing:12 afterView:icon];
    }
    UIFont *titleFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2] scaledFontForFont:[UIFont systemFontOfSize:22 weight:UIFontWeightSemibold]];
    _titleLabel = [self bureauLabel:_cardTitle font:titleFont color:UIColor.labelColor];
    _titleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    [_content addArrangedSubview:_titleLabel];
    if (_message.length > 0) {
        [_content addArrangedSubview:[self bureauLabel:_message font:[UIFont preferredFontForTextStyle:UIFontTextStyleCallout] color:UIColor.secondaryLabelColor]];
    }
    UIView *last = _content.arrangedSubviews.lastObject;
    if (self.accessory != nil) {
        [_content setCustomSpacing:16 afterView:last];
        [_content addArrangedSubview:self.accessory];
        last = self.accessory;
    }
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
            _glow = (BureauDegrade *)light.layer;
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
// at each change.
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
static NSString *const BUREAU_TS_SIGNED_KEY = AccioKeyTailscaleSignedIn;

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

static BOOL BureauRemoteReady(NSDictionary *status) {
    if ([status[@"paused"] boolValue] || ![status[@"state"] isEqual:@"Running"]) return NO;
    if ([status[@"forwarding"] boolValue]) return YES;
    for (AccioHost *host in [AccioAccueil bureauPairedHosts]) {
        if ([host usesNativeTransport] && host.uuid.length && MBTailscaleNativeReady(host.uuid.UTF8String) == 1) return YES;
    }
    return NO;
}

static BureauRemoteState BureauRemoteStateNow(void) {
    AccioAccueil *frame = BureauMainFrame;
    NSDictionary *ts = [frame bureauTailscaleStatus] ?: @{};
    NSString *state = [ts[@"state"] isKindOfClass:[NSString class]] ? ts[@"state"] : @"";
    if ([frame bureauSigningIn]) {
        return BureauRemoteSigningIn;
    }
    if ([ts[@"paused"] boolValue]) return BureauRemotePaused;
    if ([state isEqualToString:@"NeedsLogin"]) {
        return [[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_TS_SIGNED_KEY] ? BureauRemoteRelogin : BureauRemoteSetup;
    }
    if (BureauRemoteReady(ts)) {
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
        case BureauRemoteActive:    return BureauViaCellulaire ? @"Données mobiles" : @"Actif";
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

static NSString *BureauHostKey(AccioHost *host);
static NSString *BureauDisplayName(AccioHost *host);

typedef NS_ENUM(NSInteger, BureauScreenMode) {
    BureauScreenModeOff = 0,  // "Éteint": the virtual screen alone, the PC's screen back on at the end
    BureauScreenModeSide,     // "Côte à côte": the iPhone's screen first, the PC's screen beside it
    BureauScreenModeSame,     // "Même image": the iPhone's desktop copied on the PC, black bands there
    BureauScreenModeAsIs,     // "Tel quel": the PC's screen as it is, whole or filling the iPhone
};
static const NSInteger BureauScreenModeCount = 4;
static NSString *const BUREAU_SCREEN_CHOICE_KEY = AccioKeyScreenChoice; // PC key → identifier
static NSString *const BUREAU_SCREEN_FILL_KEY = AccioKeyScreenFill;     // PC key → "Plein écran"
static NSString *const BUREAU_SCREEN_MODES_KEY = AccioKeyScreenModes;   // PC key → what it can do
#if DEBUG
// Sample PCs of a simulator screenshot run (bureauCaptureIfAsked): Debug builds only
static NSArray<AccioHost *> *BureauCaptureHosts;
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
    AccioSettings *settings = [AccioStore.shared settings];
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
    BureauPeindreDegrade(ctx, r, @[(id)BureauScreenWall1().CGColor, (id)BureauScreenWall2().CGColor], nil, NO);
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
            UIColor *glow = BureauScreenGlow();
            NSArray *colors = @[(id)[glow colorWithAlphaComponent:0.34].CGColor, (id)[glow colorWithAlphaComponent:0.08].CGColor,
                                (id)[glow colorWithAlphaComponent:0].CGColor];
            BureauPeindreDegrade(ctx, CGRectMake(CGRectGetMidX(phone) - 56, CGRectGetMidY(phone) - 56, 112, 112),
                                 colors, @[@0, @0.55, @1], YES);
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
    CGFloat scale = MAX(self.traitCollection.displayScale, 1.0);
    self.layer.borderWidth = _chosen ? round(2.5 * scale) / scale : 0;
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
- (instancetype)initWithHost:(AccioHost *)host showName:(BOOL)showName;
@end

@implementation BureauScreenViewController {
    AccioHost *_host;
    NSString *_key;
    BOOL _showName;
    BureauScreenGridCell *_gridCell;   // kept: the tiles keep their state and their animations
    UITableViewCell *_fillCell;
    UISegmentedControl *_fill;
    CGFloat _laidWidth;
}

- (instancetype)initWithHost:(AccioHost *)host showName:(BOOL)showName {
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
        [AccioAccueil bureauShowDone:@"À la prochaine session"];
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
    AccioSettings *_s;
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
    _s = [AccioStore.shared settings];
    [self bureauBuild];
    __weak typeof(self) weakSelf = self;
    _remoteObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AccioKeyRemoteChanged object:nil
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

- (void)bureauOpenScreenPageFor:(AccioHost *)host showName:(BOOL)showName {
    BureauScreenViewController *page = [[BureauScreenViewController alloc] initWithHost:host showName:showName];
    [self.navigationController pushViewController:page animated:YES];
}

// Closed (OK or swiped down): a change of "Accès partout" made here shows on the list now
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeySettingsClosed object:nil];
}

- (void)bureauSave {
    [AccioStore.shared saveSettings:_s];
}

// Rows: @{t: title, k: kind (menu, switch, action, value), o: options [[label, value]], v: current value,
// set: block(value), run: block(), val: text on the right, red: destructive}
- (void)bureauBuild {
    __weak typeof(self) weakSelf = self;
    AccioSettings *s = _s;
    CGSize full = [AccioStore bureauFullScreenSize];
    CGSize safe = [AccioStore bureauSafeAreaSize];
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
                @"o": @[@[@"Système", @0], @[@"Claire", @1], @[@"Sombre", @2]],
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
                @"o": @[@[@"Automatique (recommandé)", @(AccioCodecAuto)], @[@"HEVC", @(AccioCodecHEVC)], @[@"H.264", @(AccioCodecH264)]],
                @"v": @((int)s.preferredCodec),
                @"set": BureauCopy(^(NSNumber *v) { s.preferredCodec = [v intValue]; })},
          ]},
        @{@"h": @"Données mobiles",
          @"f": @"60 i/s et 6 Mb/s au plus, débit adapté au réseau.",
          @"r": @[
              @{@"t": @"Économie de données", @"k": @"menu",
                @"o": @[@[@"Automatique", @0], @[@"Toujours", @1], @[@"Jamais", @(-1)]],
                @"v": @([AccioAccueil bureauDataModeChoice]),
                @"set": BureauCopy(^(NSNumber *v) { [AccioAccueil bureauSetDataModeChoice:[v integerValue]]; })},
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
              @{@"t": @"Terminer la session en quittant", @"k": @"switch",
                @"v": @([[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyQuitOnKill]),
                @"set": BureauCopy(^(NSNumber *v) { [[NSUserDefaults standardUserDefaults] setBool:[v boolValue] forKey:AccioKeyQuitOnKill]; })},
          ]},
        @{@"h": @"Accès partout",
          @"f": @"Par Tailscale.",
          @"r": remoteRows},
        @{@"h": @"Sécurité",
          @"f": @"Ces 12 mots permettent de récupérer l’accès à vos PC sur un nouvel appareil.",
          @"r": @[
              @{@"t": @"Phrase de secours", @"k": @"value", @"val": [AccioProprietaire phraseNotee] ? @"Notée" : @"À noter",
                @"run": BureauCopy(^{ [BureauMainFrame bureauShowPhrase]; })},
              @{@"t": @"Mes appareils", @"k": @"value", @"val": @"",
                @"run": BureauCopy(^{ [BureauMainFrame bureauShowOwnerDevices]; })},
          ]},
        @{@"h": @"Dépannage",
          @"f": [NSString stringWithFormat:@"Accio PC %@ (%@)",
                 info[@"CFBundleShortVersionString"] ?: @"", info[@"CFBundleVersion"] ?: @""],
          @"r": @[
              @{@"t": @"Secouer pour signaler", @"k": @"switch",
                @"v": @(![[NSUserDefaults standardUserDefaults] boolForKey:BureauDiagShakeOffKey]),
                @"set": BureauCopy(^(NSNumber *v) { [[NSUserDefaults standardUserDefaults] setBool:![v boolValue] forKey:BureauDiagShakeOffKey]; })},
              @{@"t": @"Rapports automatiques", @"k": @"value",
                @"val": [[NSUserDefaults standardUserDefaults] boolForKey:BureauDiagConsentement] ? @"Activés" : @"Désactivés",
                @"run": BureauCopy(^{ [weakSelf bureauConsentementDiagnostic]; })},
              @{@"t": @"Envoyer un rapport au PC…", @"k": @"action",
                @"run": BureauCopy(^{ [AccioAccueil bureauRunDiagnosticForHost:nil extra:nil]; })},
              @{@"t": @"Rétablir les réglages recommandés", @"k": @"action", @"red": @YES,
                @"run": BureauCopy(^{ [weakSelf bureauConfirmReset]; })},
          ]},
    ];
    // Écran du PC (0.12.0-alpha), after "Image": one row per paired PC, its name and its mode in a word
    NSArray<AccioHost *> *pcs = [AccioAccueil bureauPairedHosts];
    if (pcs.count > 0) {
        NSMutableArray *screenRows = [NSMutableArray array];
        BOOL several = pcs.count > 1;
        for (AccioHost *host in pcs) {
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
                                 @"f": @"Le mode Jeu peut réduire la latence des accessoires Bluetooth.",
                                 @"r": @[@{@"t": @"Mode Jeu", @"k": @"value", @"val": @"Géré par iOS",
                                           @"run": BureauCopy(^{ [weakSelf bureauExplainGameMode]; })}]}
                       atIndex:(remote == NSNotFound ? sections.count : remote)];
        _sections = sections;
    }
}

- (void)bureauExplainGameMode {
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Mode Jeu"
        message:@"Pour modifier le mode Jeu, ouvrez le centre de contrôle, puis « Incrustation dans les jeux » et « Commandes »."];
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

- (void)bureauConsentementDiagnostic {
    NSUserDefaults *choix = NSUserDefaults.standardUserDefaults;
    BOOL actif = [choix boolForKey:BureauDiagConsentement];
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:actif ? @"Désactiver les rapports automatiques ?" : @"Autoriser les rapports automatiques ?"
        message:actif ? @"Les prochains incidents ne seront plus transmis. L’envoi manuel reste disponible."
                      : @"En cas de problème, le PC associé reçoit les versions, les erreurs et les mesures de connexion. Si vous l’autorisez aussi sur le PC, il transmet un résumé au développeur d’Accio PC, sans capture ni note. Vous pouvez désactiver cet envoi à tout moment."];
    [card addButton:actif ? @"Désactiver" : @"Autoriser" style:BureauMessagePrimary handler:^{
        [choix setBool:!actif forKey:BureauDiagConsentement];
        if (actif) AccioPurgerRapportsAutomatiques();
        [self bureauBuild];
        [self.tableView reloadData];
    }];
    [card addButton:@"Annuler" style:BureauMessageCancel handler:nil];
    BureauPresentMessage(self, card, 0, BureauHapticNone);
}

- (void)bureauConfirmReset {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Rétablir les réglages recommandés ?"
                                                                   message:@"Bords visibles, 120 images/s, 30 Mb/s, HEVC, pavé tactile, son sur l'iPhone."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Rétablir" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [AccioStore.shared applyBureauProfile];
        self->_s = [AccioStore.shared settings];
        [self bureauBuild];
        [self.tableView reloadData];
        BureauHaptic(BureauHapticSuccess);
        [AccioAccueil bureauShowDone:@"Réglages rétablis"];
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
    BureauDegrade *_glow;     // halo behind the flame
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
        _track = BureauVectorLayer();
        _arc = BureauVectorLayer();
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
        _glow = [BureauDegrade layer];
        _glow.type = kCAGradientLayerRadial;
        _glow.frame = CGRectMake(4, 5, 24, 24);   // centred on the middle of the flame
        _glow.startPoint = CGPointMake(0.5, 0.5);
        _glow.endPoint = CGPointMake(1, 1);
        [_glowHolder addSublayer:_glow];
        _ember = BureauVectorLayer();
        BureauRingPinToBase(_ember);
        _ember.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(11, base.y - 1.4, 10, 3.2)].CGPath;
        _life = [CALayer layer];
        BureauRingPinToBase(_life);
        _flame = BureauVectorLayer();
        _core = BureauVectorLayer();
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

@interface AccioAccueil () <UINavigationControllerDelegate, UIGestureRecognizerDelegate, ASWebAuthenticationPresentationContextProviding, UIAdaptivePresentationControllerDelegate>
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
static NSString *BureauHostKey(AccioHost *host) {
    if (host.uuid.length > 0) {
        return host.uuid;
    }
    return [@"adresse:" stringByAppendingString:host.address ?: host.activeAddress ?: @"?"];
}

// Name given on this iPhone ("Renommer…"), else the PC's own name
static NSString *BureauDisplayName(AccioHost *host) {
    NSDictionary *names = [[NSUserDefaults standardUserDefaults] dictionaryForKey:AccioKeyNames];
    id custom = host.uuid.length > 0 ? names[host.uuid] : nil;
    if ([custom isKindOfClass:[NSString class]] && [custom length] > 0) {
        return custom;
    }
    return host.name.length > 0 ? host.name : @"PC";
}

static void BureauSetDisplayName(AccioHost *host, NSString *name) {
    if (host.uuid.length == 0) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *names = [[defaults dictionaryForKey:AccioKeyNames] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *clean = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length == 0 || [clean isEqualToString:host.name]) {
        [names removeObjectForKey:host.uuid];
    } else {
        names[host.uuid] = clean;
    }
    [defaults setObject:names forKey:AccioKeyNames];
}

// What a PC card shows; compared as a signature so only what changed is redrawn
@interface BureauCardModel : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) AccioHost *host;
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
        _floor = BureauVectorLayer();
        _floor.fillColor = nil;
        _floor.lineCap = kCALineCapRound;
        [self.layer addSublayer:_floor];
        _bricks = [NSMutableArray array];
        for (NSUInteger i = 0; i < BureauWallBricks().count; i++) {
            CAShapeLayer *brick = BureauVectorLayer();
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
    BureauDegrade *_heroGlow;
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
    _observer = [[NSNotificationCenter defaultCenter] addObserverForName:AccioKeyRemoteChanged object:nil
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
    if ((self.bureauAlone || self.navigationController.isBeingDismissed) && self.presentedViewController == nil) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeySettingsClosed object:nil];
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
    _heroGlow = (BureauDegrade *)light.layer;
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
    AccioAccueil *frame = BureauMainFrame;
    NSString *name = [frame bureauRelayPCName];
    return (name.length == 0 || [name isEqualToString:@"un autre PC"]) ? @"Votre PC" : name;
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
    AccioAccueil *frame = BureauMainFrame;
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
    BOOL trajetConnu = [ts[@"forwarding"] boolValue] && ts[@"direct"] != nil;
    NSUInteger paired = [frame bureauPairedCount];

    NSString *signature = [NSString stringWithFormat:@"%ld|%@|%@|%@|%@|%d|%d|%d|%lu|%d", (long)state, goalWord ?: @"", account,
                           expiry.firstObject ?: @"", relay, trajetConnu ? direct : -1, slow, searching, (unsigned long)paired, self.bureauFirstLaunch];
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
            title = @"Accès à distance";
            text = @"Associez les deux appareils au même compte Tailscale pour accéder au PC hors du réseau local.";
            showBy = YES;
            break;
        case BureauRemoteActive:
            flame = BureauFlameSession;
            wall = NO;
            title = @"Actif";
            text = [NSString stringWithFormat:@"%@ est accessible à distance.%@", relay,
                    BureauViaCellulaire ? @" La connexion utilise les données mobiles." : @""];
            break;
        case BureauRemoteNoPC:
            flame = BureauFlameUnpaired;
            title = @"Aucun PC trouvé";
            text = @"Le compte est connecté. Vérifiez l’accès à distance sur le PC.";
            break;
        case BureauRemotePaused:
            title = @"En pause";
            text = @"Seules les connexions sur le même réseau restent disponibles.";
            break;
        case BureauRemoteRelogin:
            title = @"Reconnexion nécessaire";
            text = @"La connexion à Tailscale a expiré ou a été révoquée. Reconnectez-vous pour rétablir l’accès à distance.";
            break;
        default:
            wall = NO;
            title = @"Démarrage…";
            text = slow ? @"Tailscale ne répond pas. Vérifiez votre connexion Internet." : @"";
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
                @{@"k": @"step", @"n": @1, @"t": @"Sur cet appareil",
                  @"s": waiting ? @"En attente de Tailscale…" : @"Connectez-vous à Tailscale.", @"wait": @(waiting)},
                @{@"k": @"step", @"n": @2, @"t": @"Sur le PC", @"s": @"Dans Accio PC, activez « Accès partout »."},
                @{@"k": @"step", @"n": @3, @"t": @"Compte Tailscale", @"s": @"Utilisez le même compte sur les deux appareils."},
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
                @{@"k": @"value", @"t": @"Liaison", @"val": !trajetConnu ? @"Non déterminée" : direct ? @"Directe" : @"Par relais", @"dot": @(!trajetConnu ? 0 : direct ? 1 : 2)},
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
                @{@"k": @"step", @"n": @1, @"t": @"Ouvrez Accio PC", @"s": @"Vérifiez que « Accès partout » est actif."},
                @{@"k": @"step", @"n": @2, @"t": @"Vérifiez le compte Tailscale", @"s": account.length > 0 ? account : @"Utilisez le même compte sur les deux appareils."},
                @{@"k": @"step", @"n": @3, @"t": @"Gardez le PC allumé", @"s": @"Vérifiez sa connexion Internet."},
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
    [words.trailingAnchor constraintEqualToAnchor:content.layoutMarginsGuide.trailingAnchor].active = YES;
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
    // VoiceOver lit chaque étape en une seule fois.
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
        _arrow = BureauVectorLayer();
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
@property (nonatomic, readonly) BureauDegrade *bureauGlow;   // the light of the lead's fire, nil otherwise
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

- (BureauDegrade *)bureauGlow {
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

- (BureauDegrade *)bureauGlow {
    return (BureauDegrade *)_light.layer;
}

- (void)bureauArrange {
    UIView *content = self.contentView;
    content.backgroundColor = UIColor.clearColor;
    _light = [[BureauGradientView alloc] init];
    _light.translatesAutoresizingMaskIntoConstraints = NO;
    _light.userInteractionEnabled = NO;
    BureauDegrade *glow = (BureauDegrade *)_light.layer;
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
    BureauDegrade *glow = (BureauDegrade *)_light.layer;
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

// Premier accès. Les deux choix restent dans le contenu défilant, y compris en paysage
// et en très grand texte. Aucun accès à la caméra avant le choix explicite du QR code.
@interface BureauEmptyCell : UICollectionViewCell
@property (nonatomic, copy) void (^scan)(void);
@property (nonatomic, copy) void (^manual)(void);
@property (nonatomic, copy) void (^recover)(void);
@property (nonatomic, copy) void (^address)(void);
+ (CGFloat)bureauNeededHeightForWidth:(CGFloat)width;
- (CGFloat)arrange:(CGFloat)width;
@end

@implementation BureauEmptyCell {
    UIStackView *_content;
    UIStackView *_intro;
    UIStackView *_choices;
}

static NSString *const BureauEmptyDetail = @"Ouvrez Accio PC sur votre ordinateur et choisissez « Associer un appareil ». Les deux appareils doivent être sur le même réseau.";

+ (CGFloat)bureauNeededHeightForWidth:(CGFloat)width {
    // Mesurer les mêmes composants que ceux affichés. La cellule de mesure ne rejoint
    // jamais une fenêtre. Pas de calcul de hauteur à partir du nombre de caractères.
    static BureauEmptyCell *sizing;
    static UIContentSizeCategory category;
    static CGFloat lastWidth, height;
    UIContentSizeCategory current = UIApplication.sharedApplication.preferredContentSizeCategory;
    if (!sizing || ![category isEqualToString:current]) {
        category = current;
        sizing = [[self alloc] initWithFrame:CGRectZero];
        lastWidth = 0;
    }
    if (lastWidth != width || height <= 0) {
        lastWidth = width;
        CGFloat inner = [sizing arrange:width];
        CGSize size = [sizing->_content systemLayoutSizeFittingSize:CGSizeMake(inner, UILayoutFittingCompressedSize.height)
            withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        height = ceil(size.height) + 32;
    }
    return height;
}

- (CGFloat)arrange:(CGFloat)width {
    BOOL wide = width >= 580 && !BureauBigText(self.traitCollection);
    _content.axis = wide ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    _content.alignment = wide ? UIStackViewAlignmentCenter : UIStackViewAlignmentFill;
    _content.distribution = wide ? UIStackViewDistributionFillEqually : UIStackViewDistributionFill;
    return MAX(1, MIN(wide ? 704 : 340, width - 24));
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.contentView.bounds;
    CGFloat width = [self arrange:bounds.size.width];
    CGSize size = [_content systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    _content.frame = CGRectIntegral(CGRectMake((bounds.size.width - width) / 2, MAX(0, (bounds.size.height - size.height) / 2), width, size.height));
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        BureauRowHearthView *hearth = [[BureauRowHearthView alloc] initWithFrame:CGRectMake(0, 0, 108, 108)];
        hearth.dormant = YES;
        UILabel *title = [[UILabel alloc] init];
        title.text = @"Votre PC à distance";
        title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2] scaledFontForFont:[UIFont systemFontOfSize:22 weight:UIFontWeightSemibold]];
        title.accessibilityTraits |= UIAccessibilityTraitHeader;
        UILabel *detail = [[UILabel alloc] init];
        detail.text = BureauEmptyDetail;
        detail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        detail.textColor = UIColor.secondaryLabelColor;
        for (UILabel *label in @[title, detail]) {
            label.adjustsFontForContentSizeCategory = YES;
            label.textAlignment = NSTextAlignmentCenter;
            label.numberOfLines = 0;
        }
        // Un conteneur pleine largeur laisse aux libellés toute la place pour revenir à la ligne.
        UIView *art = [[UIView alloc] init];
        hearth.translatesAutoresizingMaskIntoConstraints = NO;
        [art addSubview:hearth];
        [NSLayoutConstraint activateConstraints:@[
            [hearth.centerXAnchor constraintEqualToAnchor:art.centerXAnchor],
            [hearth.topAnchor constraintEqualToAnchor:art.topAnchor],
            [hearth.bottomAnchor constraintEqualToAnchor:art.bottomAnchor],
            [hearth.widthAnchor constraintEqualToConstant:108],
            [hearth.heightAnchor constraintEqualToConstant:108]
        ]];
        _intro = [[UIStackView alloc] initWithArrangedSubviews:@[art, title, detail]];
        _intro.axis = UILayoutConstraintAxisVertical;
        _intro.spacing = 10;
        __weak typeof(self) weakSelf = self;
        UIButton *scan = BureauGlassButton(@"Scanner le QR code", BureauMessagePrimary, self.traitCollection, ^{
            void (^run)(void) = weakSelf.scan;
            if (run) run();
        });
        UIButton *manual = BureauGlassButton(@"Saisir le code", BureauMessagePlain, self.traitCollection, ^{
            void (^run)(void) = weakSelf.manual;
            if (run) run();
        });
        for (UIButton *button in @[scan, manual]) {
            button.titleLabel.numberOfLines = 0;
            button.titleLabel.adjustsFontForContentSizeCategory = YES;
            UIButtonConfiguration *style = button.configuration;
            style.titleLineBreakMode = NSLineBreakByWordWrapping;
            button.configuration = style;
        }
        UIButtonConfiguration *options = [UIButtonConfiguration plainButtonConfiguration];
        options.title = @"Autres options";
        options.baseForegroundColor = BureauAccent();
        options.titleLineBreakMode = NSLineBreakByWordWrapping;
        UIButton *more = [UIButton buttonWithConfiguration:options primaryAction:nil];
        [more.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        more.showsMenuAsPrimaryAction = YES;
        more.menu = [UIMenu menuWithChildren:@[
            [UIAction actionWithTitle:@"Retrouver mes PC" image:[UIImage systemImageNamed:@"key"] identifier:nil handler:^(__kindof UIAction *a) {
                void (^run)(void) = weakSelf.recover;
                if (run) run();
            }],
            [UIAction actionWithTitle:@"Saisir une adresse" image:[UIImage systemImageNamed:@"network"] identifier:nil handler:^(__kindof UIAction *a) {
                void (^run)(void) = weakSelf.address;
                if (run) run();
            }]
        ]];
        _choices = [[UIStackView alloc] initWithArrangedSubviews:@[scan, manual, more]];
        _choices.axis = UILayoutConstraintAxisVertical;
        _choices.spacing = 10;
        _content = [[UIStackView alloc] initWithArrangedSubviews:@[_intro, _choices]];
        _content.spacing = 32;
        [self.contentView addSubview:_content];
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
    return [AccioAdresse avecHote:self.address port:self.port];
}

// ACCIO:3:<secret>:<fingerprint>:<address>[:<port>] (companion docs/collage.md, « Première
// association native »): secret = 80 bits in base 32, never sent (the name of the engine request
// and the proofs on the channel come from the key drawn from it); fingerprint = the first 128 bits
// of the SHA-256 of the engine certificate in base 32; address = the IPv4 in 8 hexadecimal digits;
// port only when it is not 48989
+ (instancetype)associationFromQRCode:(NSString *)text newer:(BOOL *)newer {
    if (newer != NULL) {
        *newer = NO;
    }
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@":"];
    if (parts.count < 2 || ![parts[0] isEqualToString:@"ACCIO"]) {
        return nil;
    }
    if (![parts[1] isEqualToString:@"3"]) {
        if (newer != NULL && BureauAllCharacters(parts[1], @"0123456789") && parts[1].integerValue > 3) {
            *newer = YES;
        }
        return nil;
    }
    if (parts.count != 5 && parts.count != 6) {
        return nil;
    }
    NSString *secret = parts[2];
    NSData *fingerprint = parts[3].length == 26 ? BureauBase32Decode(parts[3]) : nil;
    NSString *hex = parts[4];
    if (secret.length != 16 || !BureauAllCharacters(secret, BureauBase32Alphabet) || fingerprint.length != 16 ||
        hex.length != 8 || !BureauAllCharacters(hex, @"0123456789ABCDEF")) {
        return nil;
    }
    unsigned int port = 48989;
    if (parts.count == 6) {
        if (parts[5].length > 5 || !BureauAllCharacters(parts[5], @"0123456789")) {
            return nil;
        }
        port = (unsigned int)parts[5].integerValue;
    }
    // The engine listens 9 ports above, the channel 3 below
    if (port < 4 || port > 65526) {
        return nil;
    }
    unsigned int ip = 0;
    [[NSScanner scannerWithString:hex] scanHexInt:&ip];
    BureauAssociation *association = [[BureauAssociation alloc] init];
    association.secret = secret;
    association.fingerprint = fingerprint;
    association.address = [NSString stringWithFormat:@"%u.%u.%u.%u", (ip >> 24) & 0xFF, (ip >> 16) & 0xFF, (ip >> 8) & 0xFF, ip & 0xFF];
    association.port = (unsigned short)port;
    association.native = YES;
    return association;
}

+ (BOOL)isOlderQRCode:(NSString *)text {
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@":"];
    return parts.count >= 2 && [parts[0] isEqualToString:@"ACCIO"] &&
        ([parts[1] isEqualToString:@"1"] || [parts[1] isEqualToString:@"2"]);
}

// What the PC's box holds after the manual code: {"secret", "empreinte" (64 hexadecimal digits),
// "port", "nom", "moteur": "natif"} (companion, docs/collage.md)
+ (instancetype)associationFromBox:(NSData *)box address:(NSString *)address {
    NSDictionary *content = [NSJSONSerialization JSONObjectWithData:box options:0 error:NULL];
    if (![content isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *secret = content[@"secret"], *hex = content[@"empreinte"], *name = content[@"nom"];
    NSNumber *port = content[@"port"];
    if (![content[@"moteur"] isEqual:@"natif"] ||
        ![secret isKindOfClass:[NSString class]] || secret.length != 16 || !BureauAllCharacters(secret, BureauBase32Alphabet) ||
        ![hex isKindOfClass:[NSString class]] || hex.length != 64 || !BureauAllCharacters(hex.lowercaseString, @"0123456789abcdef") ||
        ![port isKindOfClass:[NSNumber class]] || port.integerValue < 4 || port.integerValue > 65526) {
        return nil;
    }
    BureauAssociation *association = [[BureauAssociation alloc] init];
    association.secret = secret;
    association.fingerprint = [AccioOctets depuisHex:hex];
    association.address = address;
    association.port = (unsigned short)port.integerValue;
    association.name = [name isKindOfClass:[NSString class]] ? name : nil;
    association.manual = YES;
    association.native = YES;
    return association.fingerprint.length == 32 ? association : nil;
}
@end

#pragma mark Scanner

@interface BureauScannerViewController () <AVCaptureMetadataOutputObjectsDelegate>
@end

@implementation BureauScannerViewController {
    UIScrollView *_scannerContent;
    UIView *_finder;                       // the camera, in a rounded square
    CAShapeLayer *_corners;                // emerald corners over it
    UIView *_unavailable;                  // instead of the picture: no camera, or refused
    UILabel *_unavailableLabel;
    UIButton *_allow;
    UIVisualEffectView *_hint;             // capsule at the bottom of the camera: what was seen
    UILabel *_hintLabel;
    UIButton *_code;
    UIButton *_address;
    UIButton *_recover;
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
    self.title = @"Scanner le QR code";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                           target:self action:@selector(bureauClose)];
    _sessionQueue = dispatch_queue_create("accio.scanner", DISPATCH_QUEUE_SERIAL);
    _scannerContent = [[UIScrollView alloc] init];
    _scannerContent.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.view addSubview:_scannerContent];

    _finder = [[UIView alloc] init];
    _finder.backgroundColor = BureauHearth();
    _finder.layer.cornerRadius = 28;
    _finder.layer.cornerCurve = kCACornerCurveContinuous;
    _finder.clipsToBounds = YES;
    // The camera is dark whatever the phone: its texts and buttons too
    _finder.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _finder.accessibilityLabel = @"Appareil photo";
    [_scannerContent addSubview:_finder];

    _corners = BureauVectorLayer();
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
    _allow = BureauGlassButton(@"Ouvrir les réglages", BureauMessagePrimary, self.traitCollection, ^{
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
    });
    _allow.hidden = YES;
    _allow.titleLabel.numberOfLines = 0;
    UIButtonConfiguration *allowStyle = _allow.configuration;
    allowStyle.titleLineBreakMode = NSLineBreakByWordWrapping;
    _allow.configuration = allowStyle;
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
    _recover = BureauGlassButton(@"Retrouver mes PC", BureauMessagePlain, self.traitCollection, ^{
        [weakSelf bureauLeave:^(BureauScannerViewController *s) {
            if (s.onRecover != nil) {
                s.onRecover();
            }
        }];
    });
    for (UIButton *button in @[_code, _address, _recover]) {
        button.translatesAutoresizingMaskIntoConstraints = YES;
        button.titleLabel.numberOfLines = 0;
        UIButtonConfiguration *style = button.configuration;
        style.titleLineBreakMode = NSLineBreakByWordWrapping;
        button.configuration = style;
        [_scannerContent addSubview:button];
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
    _done = YES;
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
    if (_done || !self.isViewLoaded || self.navigationController.isBeingDismissed) return;
#if DEBUG
    if ([[NSProcessInfo processInfo].arguments containsObject:@"camera-refusee"]) {
        [self bureauShowUnavailable:@"Accès à la caméra désactivé" allow:YES];
        return;
    }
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
                        [weakSelf bureauShowUnavailable:@"Accès à la caméra désactivé" allow:YES];
                    }
                });
            }];
            break;
        }
        case AVAuthorizationStatusRestricted:
            [self bureauShowUnavailable:@"Accès à la caméra limité" allow:NO];
            break;
        default:
            [self bureauShowUnavailable:@"Accès à la caméra désactivé" allow:YES];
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
            [self bureauHint:newer ? @"Mettez à jour l’app sur cet appareil."
                : [BureauAssociation isOlderQRCode:text] ? @"Mettez à jour Accio PC sur l’ordinateur." : @"Ce QR code ne permet pas d’associer un PC."];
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
    [filter setValue:[@"ACCIO:3:K7F2QXM4TRDA3VW2:Q4ZT7M2KX2FWD3RB6NYC3PHV5E:C0A8010A" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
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
    _scannerContent.frame = UIEdgeInsetsInsetRect(self.view.bounds, insets);
    CGRect safe = (CGRect){CGPointZero, _scannerContent.bounds.size};
    CGFloat margin = 20;
    CGFloat gap = 12;
    BOOL wide = safe.size.width >= 540 && safe.size.width > safe.size.height && !BureauBigText(self.traitCollection);
    CGFloat buttonsWidth = MAX(1, wide ? MIN(360, (safe.size.width - 3 * margin) / 2) : MIN(420, safe.size.width - 2 * margin));
    CGFloat codeHeight = MAX(50, [_code sizeThatFits:CGSizeMake(buttonsWidth, CGFLOAT_MAX)].height);
    CGFloat addressHeight = MAX(50, [_address sizeThatFits:CGSizeMake(buttonsWidth, CGFLOAT_MAX)].height);
    CGFloat recoverHeight = MAX(50, [_recover sizeThatFits:CGSizeMake(buttonsWidth, CGFLOAT_MAX)].height);
    CGFloat buttonsHeight = codeHeight + gap + addressHeight + gap + recoverHeight;
    CGFloat minimum = MIN(176, buttonsWidth);
    if (!_unavailable.hidden) {
        CGFloat inner = MAX(1, buttonsWidth - 40);
        CGFloat label = [_unavailableLabel sizeThatFits:CGSizeMake(inner, CGFLOAT_MAX)].height;
        CGFloat allow = _allow.hidden ? 0 : 18 + MAX(50, [_allow sizeThatFits:CGSizeMake(inner, CGFLOAT_MAX)].height);
        // La caméra reste carrée. En son absence, mesurer le message à la
        // largeur réellement affichée et laisser défiler les grandes tailles.
        minimum = MAX(minimum, ceil(56 + label + allow) + 2 * margin);
    }
    safe.size.height = MAX(safe.size.height, wide ? MAX(minimum, buttonsHeight) + 2 * margin : minimum + 4 * margin + buttonsHeight);
    _scannerContent.contentSize = safe.size;
    CGFloat side;
    CGRect finder;
    CGFloat buttonsX, buttonsY;
    if (wide) {
        side = MIN(safe.size.height - 2 * margin, safe.size.width - buttonsWidth - 3 * margin);
        if (!_unavailable.hidden) side = MAX(side, buttonsWidth);
        CGFloat total = side + margin + buttonsWidth;
        CGFloat x = safe.origin.x + (safe.size.width - total) / 2;
        CGFloat height = MAX(minimum, MIN(side, safe.size.height - 2 * margin));
        finder = CGRectMake(x, safe.origin.y + (safe.size.height - height) / 2, side, height);
        buttonsX = x + side + margin;
        buttonsY = safe.origin.y + (safe.size.height - buttonsHeight) / 2;
    } else {
        CGFloat room = safe.size.height - 2 * margin - 2 * margin - buttonsHeight;
        CGFloat height = MAX(minimum, MIN(buttonsWidth, room));
        side = _unavailable.hidden ? height : buttonsWidth;
        CGFloat total = height + 2 * margin + buttonsHeight;
        CGFloat top = safe.origin.y + MAX(margin, (safe.size.height - total) / 2 - margin);
        finder = CGRectMake(safe.origin.x + (safe.size.width - side) / 2, top, side, height);
        buttonsX = safe.origin.x + (safe.size.width - buttonsWidth) / 2;
        buttonsY = CGRectGetMaxY(finder) + 2 * margin;
    }
    _finder.frame = CGRectIntegral(finder);
    _code.frame = CGRectMake(buttonsX, buttonsY, buttonsWidth, codeHeight);
    _address.frame = CGRectMake(buttonsX, buttonsY + codeHeight + gap, buttonsWidth, addressHeight);
    _recover.frame = CGRectMake(buttonsX, CGRectGetMaxY(_address.frame) + gap, buttonsWidth, recoverHeight);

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
    CGFloat width = MAX(1, inside.size.width - 2 * margin);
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

@implementation AccioAccueil {
    AccioHost *_selectedHost;            // PC dont les applis sont demandées
    AccioDecouverte *_discMan;
    AccioParametresSession *_streamConfig;
    UIViewController *_pairAlert;
    AccioVoile *_voile;
    UIBarButtonItem *_settingsButton;
    NSArray *_sortedAppList;             // applis visibles du PC choisi, par nom
    BOOL _background;
    NSUInteger _catalogueGeneration;
    // Accio PC: launch the PC's app as soon as its list is known (shortcut, resume)
    NSDate* _bureauAutoLaunchUntil;
    NSArray<AccioHost*>* _bureauHostRows;   // PCs shown in the list, in order
    NSString* _bureauListSignature;             // what the rows showed at the last refresh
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
    LAContext *_bureauPhraseAuth;
    __weak BureauMessageCard *_bureauPhraseVisible;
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
    NSArray *_bureauManualCandidate;           // adresse explicite, jamais une preuve d’identité
    NSUInteger _bureauAssociationGeneration;   // a cancelled association drops its late answers
    NSUInteger _bureauOwnerGeneration;         // a cancelled search of the owner's PCs drops its answers
    CGFloat _bureauHostsWidth;
}
static NSMutableSet *hostList;          // PC connus, partagés par tous les écrans

- (void)bureauProposerConnexion:(AccioHost *)host pret:(BOOL)ready {
    if (_background || !self.view.window || self.presentedViewController ||
        self.navigationController.topViewController != self || host.pairState != PairStatePaired) return;
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:BureauDisplayName(host)
        message:ready ? @"PC associé" : @"Ce PC est associé, mais il ne répond plus. Vérifiez sa connexion au réseau."];
    card.hearth = ready ? BureauFlameOnline : BureauFlameUnpaired;
    __weak typeof(self) weakSelf = self;
    [card addButton:ready ? @"Se connecter" : @"Réessayer" style:BureauMessagePrimary handler:^{
        AccioAccueil *me = weakSelf;
        if (!me || me->_background || host.pairState != PairStatePaired) return;
        @synchronized (hostList) {
            if (![hostList containsObject:host]) return;
        }
        [me bureauOpenHost:host view:nil];
    }];
    [card addButton:@"Plus tard" style:BureauMessageCancel handler:nil];
    [self presentViewController:card animated:YES completion:nil];
}

// La preuve et le canal du PC choisi sont confirmés. L’association seule
// n’autorise pas le démarrage du bureau ni un changement d’écran sur le PC.
- (void)bureauPCAssocie:(AccioHost *)host pret:(BOOL)ready {
    if (!_bureauAssociation || host != _selectedHost) return;
    BureauHaptic(ready ? BureauHapticSuccess : BureauHapticWarning);
    BureauDiagEvent(@"assoc_ok", @{@"manual": @(_bureauAssociation.manual), @"canal": @(ready)});
    _bureauAssociation = nil;
    NSUInteger generation = ++_bureauAssociationGeneration;
    _bureauAutoLaunchUntil = nil;
    _bureauPendingFetch = NO;
    _bureauManualCandidate = nil;
    UIViewController *carte = _pairAlert;
    _pairAlert = nil;
    [_discMan demarrer];
    [self bureauReloadList];
    [carte dismissViewControllerAnimated:YES completion:^{
        if (generation == self->_bureauAssociationGeneration && host == self->_selectedHost) {
            [self bureauProposerConnexion:host pret:ready];
        }
    }];
}

- (void)updateTitle {
    self.title = @"Mes PC";
}

// Applis du PC choisi : celles en mémoire tout de suite, puis celles du PC. Une réponse arrivée
// après un passage en arrière-plan ou une demande plus récente est ignorée.
- (void)alreadyPaired {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self alreadyPaired]; });
        return;
    }
    if (_background) return;
    NSUInteger demande = ++_catalogueGeneration;
    dispatch_async(dispatch_get_main_queue(), ^{ [self bureauEndAssociation]; });
    AccioHost *pc = _selectedHost;
    if (pc == nil) {
        [self hideLoadingFrame:nil];
        return;
    }
    BOOL enMemoire = pc.appList.count > 0;
    AccioTrace(AccioInfo, @"Applis en mémoire : %d", enMemoire);
    if (enMemoire) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_background || demande != self->_catalogueGeneration) return;
            if (pc == self->_selectedHost) [self updateAppsForHost:pc];
            [self hideLoadingFrame:nil];
        });
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        // La recherche laisse ce PC de côté pendant la demande.
        [self->_discMan suspendre:pc];
        AccioCatalogue *catalogue = [AccioCatalogue duPC:pc];
        [self->_discMan reprendre:pc];
        if (catalogue.apps == nil) AccioTrace(AccioAlerte, @"Applis du PC indisponibles : %@", catalogue.erreur);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_background || demande != self->_catalogueGeneration) return;
            if (catalogue.apps != nil) [self updateApplist:catalogue.apps forHost:pc];
            if (pc != self->_selectedHost) {
                [self hideLoadingFrame:nil];
            } else if (catalogue.apps == nil) {
                [self bureauAppsIndisponibles:pc];
            } else {
                [self updateAppsForHost:pc];
                [self hideLoadingFrame:^{ [self bureauAutoLaunchIfPending:pc]; }];
            }
        });
    });
}

// Le PC n'a pas envoyé ses applis : retour à la liste, message, PC considéré hors ligne.
- (void)bureauAppsIndisponibles:(AccioHost *)host {
    BureauMessageCard* applistAlert = [BureauMessageCard cardWithTitle:@"Applis du PC indisponibles"
                                                 message:@"Le PC n'a pas envoyé ses applis. Si ça recommence, redémarre Accio PC sur le PC."];
    [applistAlert addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
        [self bureauOpenHost:host view:nil];
    }];
    [applistAlert addButton:@"Fermer" style:BureauMessageCancel handler:nil];
    [self hideLoadingFrame:^{
        [self showHostSelectionView];
        BureauPresentMessage([self activeViewController], applistAlert, 0, BureauHapticError);
    }];
    host.state = StateOffline;
}

// Appli modifiée sur le téléphone (masquée ou affichée) : enregistrée avec la liste de son PC.
- (void)updateAppEntry:(AccioApp *)app forHost:(AccioHost *)host {
    for (AccioApp *gardee in host.appList) {
        if (![gardee.id isEqualToString:app.id]) continue;
        gardee.name = app.name;
        gardee.hdrSupported = app.hdrSupported;
        gardee.hidden = app.hidden;
        host.appList = [NSMutableSet setWithSet:host.appList];
        [AccioStore.shared saveAppsOfHost:host];
        return;
    }
}

// Liste reçue du PC : noms et HDR mis à jour (« masquée » reste le choix du téléphone),
// nouvelles applis ajoutées, applis disparues retirées de la base.
- (void)updateApplist:(NSSet *)recues forHost:(AccioHost *)host {
    AccioStore *base = AccioStore.shared;
    NSMutableSet *liste = [NSMutableSet setWithSet:host.appList];
    NSMutableDictionary<NSString *, AccioApp *> *parIdentifiant = [NSMutableDictionary dictionary];
    for (AccioApp *gardee in liste) {
        if (gardee.id != nil) parIdentifiant[gardee.id] = gardee;
    }
    NSMutableSet<NSString *> *recus = [NSMutableSet set];
    for (AccioApp *recue in recues) {
        AccioApp *gardee = recue.id != nil ? parIdentifiant[recue.id] : nil;
        if (gardee != nil) {
            gardee.name = recue.name;
            gardee.hdrSupported = recue.hdrSupported;
        } else {
            recue.host = host;
            [liste addObject:recue];
            if (recue.id != nil) parIdentifiant[recue.id] = recue;
        }
        if (recue.id != nil) [recus addObject:recue.id];
    }
    for (AccioApp *app in liste.allObjects) {
        if (app.id != nil && [recus containsObject:app.id]) continue;
        [liste removeObject:app];
        [base deleteApp:app];
    }
    host.appList = liste;
    [base saveAppsOfHost:host];
    // Le PC peut maintenant avoir son raccourci sur l'écran d'accueil.
    [self updateHostShortcuts];
}

// Retour à la liste : plus aucun PC choisi.
- (void)showHostSelectionView {
    BureauHearthCover *cover = [BureauHearthCover current];
    if (cover.relight) {
        [cover hideAfter:0];
    }
    _selectedHost = nil;
    _sortedAppList = nil;
    [self updateTitle];
    [self bureauReloadList];
}

// PC touché (view), ou rouvert sans geste (view nil : actualisation discrète, sans voile).
// Ses applis sont demandées dès que son état est connu ; un PC hors ligne touché ouvre son panneau.
- (void)hostClicked:(AccioHost *)host view:(UIView *)view {
    BOOL touche = view != nil;
    if (touche && host.state != StateOnline) {
        [self hostLongClicked:host view:view];
        return;
    }
    AccioTrace(AccioDebug, @"PC choisi : %@", host.name);
    _selectedHost = host;
    [self updateTitle];
    if (touche) [self bureauBarreActive:NO];
    // Chemin rapide : PC en ligne, associé, applis en mémoire. Jamais au retour d'une session
    // (view nil) : l'appli en cours doit alors venir du PC.
    if (touche && host.state == StateOnline && host.pairState == PairStatePaired && host.appList.count > 0) {
        [self alreadyPaired];
        return;
    }
    void (^demander)(void) = ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            [self bureauDemanderApplis:host];
        });
    };
    if (touche) {
        [self showLoadingFrame:demander];
    } else {
        demander();
    }
}

// Hors du fil principal : attend l'état du PC, puis demande ses applis, ou abandonne s'il est
// hors ligne (sauf s'il répondait il y a un instant).
- (void)bureauDemanderApplis:(AccioHost *)host {
    while (host.state == StateUnknown) {
        sleep(1);
    }
    if (host.state == StateOffline && !BureauRecentlyAlive(BureauHostKey(host))) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideLoadingFrame:^{ [self showHostSelectionView]; }];
        });
        return;
    }
    // Native session state already comes from the pinned companion channel.
    // This also covers a cold catalogue and returning from a background session.
    if ([host usesNativeTransport] && host.pairState == PairStatePaired) {
        [self alreadyPaired];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self hideLoadingFrame:^{ [self bureauShowScanner]; }];
    });
}

// Écran au premier plan : la racine de la fenêtre, ou ce qu'elle présente, en remontant.
- (UIViewController *)activeViewController {
    UIViewController *ecran = UIApplication.sharedApplication.delegate.window.rootViewController;
    for (UIViewController *dessus = ecran.presentedViewController; dessus != nil; dessus = dessus.presentedViewController) {
        ecran = dessus;
    }
    return ecran;
}

- (void)hostLongClicked:(AccioHost *)host view:(UIView *)view {
    [self bureauShowPanelForKey:BureauHostKey(host)];
}

#pragma mark Accio PC: association (BureauAssociation.h)

// "Ajouter un PC": the camera reads the QR code of the PC; « Saisir le code » and « Saisir une
// adresse » (a PC without Accio PC) under it
- (void)bureauShowScanner {
    _bureauManualCandidate = nil;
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
    scanner.onRecover = ^{
        [weakSelf bureauShowRecovery];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:scanner];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
    [[self activeViewController] presentViewController:nav animated:YES completion:nil];
}

// Le PC accepte les minuscules ASCII, les espaces et les tirets. Ne jamais fabriquer une
// tentative avec le début d’une licence collée ou en supprimant un caractère ambigu.
static NSString *BureauFormatManualCode(NSString *text, NSUInteger *count) {
    NSString *alphabet = @"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSMutableString *shown = [NSMutableString string];
    NSUInteger n = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '-' || [spaces characterIsMember:c]) continue;
        if (c >= 'a' && c <= 'z') c -= 'a' - 'A';
        NSString *character = [NSString stringWithCharacters:&c length:1];
        if (n == 12 || ![alphabet containsString:character]) {
            if (count) *count = NSNotFound;
            return text;
        }
        if (n > 0 && n % 4 == 0) [shown appendString:@"-"];
        [shown appendString:character];
        n++;
    }
    if (count) *count = n;
    return shown;
}

// « Saisir le code »: the 12 characters shown beside the QR code on the PC
- (void)bureauAskManualCode:(NSString *)prefill {
    NSString *help = @"Saisissez les 12 caractères affichés avec le QR code sur votre PC.";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Code d’association" message:help preferredStyle:UIAlertControllerStyleAlert];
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
        field.accessibilityLabel = @"Code d’association, 12 caractères";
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
            weakAlert.message = count == NSNotFound ? @"Vérifiez les 12 caractères affichés sur le PC. Le code de licence ne convient pas ici." : help;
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
            [self->_discMan demarrer];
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
        [card addButton:(manual ? (code.length ? @"Vérifier le code" : @"Saisir un code") : @"Scanner à nouveau") style:BureauMessagePrimary handler:^{
            if (manual) {
                [self bureauAskManualCode:code];
            } else {
                [self bureauShowScanner];
            }
        }];
        [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
        BureauPresentMessage([self activeViewController], card, 0, BureauHapticError);
    };
    [_discMan demarrer];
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
    if (_bureauManualCandidate != nil) {
        [first addObject:_bureauManualCandidate];
        [seen addObject:[NSString stringWithFormat:@"%@:%@", _bureauManualCandidate[0], _bureauManualCandidate[1]]];
    }
    for (NSArray *candidate in [_discMan bureauNativeCodeCandidates]) {
        NSString *ip = candidate[0];
        if (![AccioRoutes bureauIsOnPhoneNetwork:ip]) continue;
        NSString *key = [NSString stringWithFormat:@"%@:%@", ip, candidate[1]];
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        [first addObject:candidate];
    }
    @synchronized (hostList) {
        for (AccioHost *host in hostList) {
            NSMutableArray *addresses = [[AccioRoutes bureauAddressesForHost:host] mutableCopy];
            if (host.activeAddress != nil) {
                [addresses insertObject:host.activeAddress atIndex:0];
            }
            for (NSString *hostPort in addresses) {
                NSString *ip = [AccioAdresse hote:hostPort];
                unsigned short port = [AccioAdresse port:hostPort];
                struct in_addr v4;
                if (ip.length == 0 || port <= 3 || inet_pton(AF_INET, ip.UTF8String, &v4) != 1 || [ip hasPrefix:@"127."] ||
                    ![AccioRoutes bureauIsOnPhoneNetwork:ip]) {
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
    // The key of the code, salted by the PC that answers (Argon2id, libs/acciocode)
    NSData *typedCode = [code dataUsingEncoding:NSASCIIStringEncoding];
    BOOL (^deriveKey)(const uint8_t *, uint8_t *) = ^BOOL(const uint8_t *salt, uint8_t *key) {
        return typedCode.length == 12 && accio_association_cle(typedCode.bytes, typedCode.length, salt, key);
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BureauAssociation *found = nil;
        BureauCodeResult worst = BureauCodeNone;
        uint32_t left = 0;
        for (NSArray *candidate in candidates) {
            if (self->_bureauAssociationGeneration != generation) {
                return;
            }
            NSString *ip = candidate[0];
            NSData *content = nil;
            uint32_t remaining = 0;
            BureauCodeResult result = BureauManualCode(ip, (unsigned short)([candidate[1] unsignedShortValue] - 3), deriveKey,
                                                       &content, &remaining);
            if (result == BureauCodeReceived) {
                found = [BureauAssociation associationFromBox:content address:ip];
                if (found != nil) {
                    break;
                }
                result = BureauCodeUnreadable;
            }
            // What to say if no PC accepts: the most telling answer
            if (result == BureauCodeCancelled || (result == BureauCodeWrong && worst != BureauCodeCancelled) ||
                (result == BureauCodeWrongPC && worst == BureauCodeNone)) {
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
                case BureauCodeWrong:
                    [self bureauAssociationFailed:@"Code incorrect"
                                          message:(left == 1 ? @"Encore 1 essai avec ce code." : [NSString stringWithFormat:@"Encore %u essais avec ce code.", left])
                                           manual:YES code:typed];
                    break;
                case BureauCodeCancelled:
                    [self bureauAssociationFailed:@"Code annulé" message:@"Trop de tentatives. Choisissez « Nouveau code » sur le PC."
                                           manual:YES code:nil];
                    break;
                case BureauCodeWrongPC:
                    [self bureauAssociationFailed:@"PC non reconnu" message:@"L’identité du PC ne correspond pas au code. Vérifiez le code sur l’ordinateur que vous souhaitez associer."
                                           manual:YES code:typed];
                    break;
                default:
                    [self bureauAssociationFailed:@"Aucun PC trouvé" message:@"Vérifiez que les deux appareils sont sur le même réseau et que le code est encore affiché sur le PC."
                                           manual:YES code:typed];
                    break;
            }
        });
    });
}

// QR code or manual code: the PC is added if needed, then paired with the token as device name;
// the PC types the code itself, and its certificate must have the fingerprint
// Finish only after the companion has authenticated this phone and announced the native transport.
- (void)bureauFinishNativeAssociation:(AccioHost *)host generation:(NSUInteger)generation attempts:(NSUInteger)attempts {
    if (_bureauAssociationGeneration != generation) return;
    if ([[BureauCanal shared] activeAddress:host.uuid].length && host.nativeServerPin.length == 32 && host.nativePort) {
        [AccioStore.shared saveHost:host];
        [self bureauPCAssocie:host pret:YES];
        return;
    }
    if (attempts == 0) {
        // La preuve a réussi. Le code est consommé. Ne jamais le redemander pour
        // une panne temporaire du canal après l’enregistrement du PC.
        [self bureauPCAssocie:host pret:NO];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [self bureauFinishNativeAssociation:host generation:generation attempts:attempts - 1];
    });
}

// Association v3: the engine request under the name drawn from the secret and, while it waits,
// the proof on the channel. The PC approves the request only after this app's proof; this app
// keeps the PC only after the PC's own proof, on the same connection. Returns the channel's
// certificate of the PC, nil otherwise. Blocking: at most about 16 s.
- (NSData *)bureauProveAssociation:(BureauAssociation *)association pin:(NSData *)pin generation:(NSUInteger)generation {
    NSData *secret = [association.secret dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *key = [NSMutableData dataWithLength:32];
    char requestName[17] = {0};
    if (secret.length != 16 || association.fingerprint.length < 16 || pin.length != 32 ||
        !accio_association_cle(secret.bytes, secret.length, association.fingerprint.bytes, key.mutableBytes) ||
        !accio_association_nom(key.bytes, requestName)) {
        BureauDiagEvent(@"assoc_cle", nil);
        return nil;
    }
    NSString *cert = [[NSString alloc] initWithData:[AccioIdentite certificat] encoding:NSUTF8StringEncoding];
    NSString *clientKey = [[NSString alloc] initWithData:[AccioIdentite cle] encoding:NSUTF8StringEncoding];
    if (!cert.length || !clientKey.length) {
        memset_s(key.mutableBytes, 32, 0, 32);
        return nil;
    }
    NSString *address = association.address, *name = @(requestName);
    unsigned short enginePort = association.port + 9;
    NSMutableData *approved = [NSMutableData dataWithLength:32];
    __block PunktfunkStatus knock = PUNKTFUNK_STATUS_TIMEOUT;
    dispatch_group_t request = dispatch_group_create();
    dispatch_group_async(request, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        knock = punktfunk_request_access(address.UTF8String, enginePort, cert.UTF8String, clientKey.UTF8String,
            pin.bytes, name.UTF8String, approved.mutableBytes, 15000);
    });
    NSData *certificate = nil;
    BOOL refused = NO, pinnedNow = NO;
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:14];
    while (!certificate && !refused && end.timeIntervalSinceNow > 0 && _bureauAssociationGeneration == generation) {
        certificate = BureauAssociationProve(address, association.port - 3, pin, key, &refused, &pinnedNow);
        if (!certificate && !refused) [NSThread sleepForTimeInterval:0.3];
    }
    memset_s(key.mutableBytes, 32, 0, 32);
    dispatch_group_wait(request, dispatch_time(DISPATCH_TIME_NOW, (int64_t)17 * NSEC_PER_SEC));
    BOOL approvedHere = knock == PUNKTFUNK_STATUS_OK && memcmp(approved.bytes, pin.bytes, 32) == 0;
    BureauDiagEvent(@"assoc_v3", @{@"preuve": @(certificate != nil), @"refus": @(refused), @"demande": @((int)knock)});
    if (certificate && !approvedHere) {
        if (pinnedNow) BureauHostPQForget(certificate);
        return nil;
    }
    return certificate;
}

- (void)bureauAssociateNative:(BureauAssociation *)association generation:(NSUInteger)generation {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        uint8_t observed[32];
        unsigned short port = association.port + 9;
        PunktfunkStatus status = punktfunk_probe(association.address.UTF8String, port, 3000, observed);
        BOOL pinned = status == PUNKTFUNK_STATUS_OK &&
            (association.fingerprint.length == 16 || association.fingerprint.length == 32) &&
            memcmp(observed, association.fingerprint.bytes, association.fingerprint.length) == 0;
        __block BOOL current = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{ current = self->_bureauAssociationGeneration == generation; });
        if (!current) return;
        NSData *observedPin = [NSData dataWithBytes:observed length:32];
        NSData *certificate = pinned ? [self bureauProveAssociation:association pin:observedPin generation:generation] : nil;
        NSData *approvedPin = certificate.length ? observedPin : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_bureauAssociationGeneration != generation) return;
            if (!certificate.length) {
                BOOL unreachable = status != PUNKTFUNK_STATUS_OK;
                [self bureauAssociationFailed:(unreachable ? @"PC injoignable" : pinned ? @"Association impossible" : @"PC non reconnu")
                    message:(unreachable ? @"Vérifiez que le PC est allumé et sur le même réseau que cet appareil." :
                        pinned ? @"Vérifiez que le code est toujours visible sur le PC, puis réessayez." : @"L’identité du PC ne correspond pas au code. Vérifiez le code sur votre ordinateur.")
                    manual:association.manual code:nil];
                return;
            }
            AccioHost *host = [self bureauKeepNativeHost:approvedPin certificate:certificate name:association.name
                                            addressPort:association.addressPort select:YES];
            [self bureauOwnerForgetHost:host];
            [self bureauFinishNativeAssociation:host generation:generation attempts:24];
        });
    });
}

// The PC is kept as a paired native PC (added if needed): its channel certificate, the engine's
// pin and its address. Main thread.
- (AccioHost *)bureauKeepNativeHost:(NSData *)pin certificate:(NSData *)certificate name:(NSString *)name
                        addressPort:(NSString *)addressPort select:(BOOL)select {
    NSString *uuid = [@"accio-natif-" stringByAppendingString:[AccioOctets hex:pin].lowercaseString];
    AccioHost *host = nil;
    @synchronized (hostList) {
        for (AccioHost *candidate in hostList) {
            if ([candidate.uuid isEqual:uuid] || [candidate.nativeServerPin isEqual:pin] || [candidate.serverCert isEqual:certificate]) {
                host = candidate;
                break;
            }
        }
        if (!host) {
            host = [[AccioHost alloc] init];
            host.uuid = uuid;
            host.name = name.length ? name : @"PC";
            host.appList = [NSSet set];
            host.serverCert = certificate;
            [hostList addObject:host];
        }
        host.address = addressPort;
        host.localAddress = addressPort;
        host.pairState = PairStatePaired;
        host.state = StateOffline;
        [[NSUserDefaults standardUserDefaults] setObject:host.serverCert
            forKey:[@"AccioNativeIdentity." stringByAppendingString:host.uuid]];
    }
    if (select) _selectedHost = host;
    [AccioStore.shared saveHost:host];
    [self updateHosts];
    [self bureauWatchCompanions];
    return host;
}

#pragma mark Accio PC: clé de propriétaire (AccioProprietaire.h)

// PC key → identifier of the owner key this PC holds (hex), as this phone left it
static NSString *const BureauOwnerHostKey = @"AccioProprietaire.";
// Device identifier (hex) → keys of the PCs still to remove it from (unreachable at the time)
static NSString *const BureauOwnerPendingKey = @"AccioProprietaireRetraits";
// Last time the recovery phrase was offered after a session
static NSString *const BureauPhraseOfferedKey = @"AccioPhraseProposee";
static NSMutableDictionary<NSString *, NSNumber *> *BureauOwnerTriedAt;

static NSString *BureauOwnerHexId(NSData *seed) {
    NSData *identifier = BureauOwnerIdentifier(seed);
    return identifier ? [AccioOctets hex:identifier].lowercaseString : nil;
}

static NSData *BureauOwnerBytes(NSString *hex) {
    if (hex.length != 64) return nil;
    NSMutableData *bytes = [NSMutableData dataWithLength:32];
    for (NSUInteger i = 0; i < 32; i++) {
        unsigned value = 0;
        NSScanner *scanner = [NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(2 * i, 2)]];
        if (![scanner scanHexInt:&value] || !scanner.isAtEnd) return nil;
        ((uint8_t *)bytes.mutableBytes)[i] = (uint8_t)value;
    }
    return bytes;
}

// Removals still to do on this PC (main thread or not: NSUserDefaults is thread-safe)
static NSArray<NSString *> *BureauOwnerPendingFor(NSString *key) {
    NSDictionary *pending = [NSUserDefaults.standardUserDefaults dictionaryForKey:BureauOwnerPendingKey];
    NSMutableArray<NSString *> *devices = [NSMutableArray array];
    [pending enumerateKeysAndObjectsUsingBlock:^(NSString *device, NSArray *pcs, BOOL *stop) {
        if ([pcs isKindOfClass:NSArray.class] && [pcs containsObject:key]) [devices addObject:device];
    }];
    return devices;
}

static void BureauOwnerPendingDone(NSString *device, NSString *key) {
    @synchronized (BureauOwnerPendingKey) {
        NSMutableDictionary *pending = [[NSUserDefaults.standardUserDefaults dictionaryForKey:BureauOwnerPendingKey] mutableCopy];
        NSMutableArray *pcs = [pending[device] mutableCopy];
        if (!pcs) return;
        [pcs removeObject:key];
        if (pcs.count) pending[device] = pcs;
        else [pending removeObjectForKey:device];
        [NSUserDefaults.standardUserDefaults setObject:pending forKey:BureauOwnerPendingKey];
    }
}

// A paired PC whose channel answered (pc.etat): it learns the owner key once, signed by the
// previous key after a renewal, then the removals left to do there. The owner key is made at the
// first need, invisible (Trousseau iCloud). In the background, at most every 5 min per PC.
- (void)bureauOwnerSync:(AccioHost *)host address:(NSString *)address {
    NSString *key = host.uuid;
    NSData *certificate = host.serverCert;
    NSString *ip = [AccioAdresse hote:address];
    unsigned short base = [AccioAdresse port:address];
    if (!key.length || !certificate.length || !ip.length || base <= 3) return;
    if (!BureauOwnerTriedAt) BureauOwnerTriedAt = [NSMutableDictionary dictionary];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSNumber *tried = BureauOwnerTriedAt[key];
    if (tried && now - tried.doubleValue < 300) return;
    BureauOwnerTriedAt[key] = @(now);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSData *seed = [AccioProprietaire graine:[AccioProprietaire entropieOuNouvelle]];
        NSString *current = BureauOwnerHexId(seed);
        if (!current) return;
        NSString *recordKey = [BureauOwnerHostKey stringByAppendingString:key];
        NSString *stored = [NSUserDefaults.standardUserDefaults stringForKey:recordKey];
        if (![stored isEqual:current]) {
            NSData *previousSeed = [AccioProprietaire graine:[AccioProprietaire entropiePrecedente]];
            BOOL renew = previousSeed && [stored isEqual:BureauOwnerHexId(previousSeed)];
            BureauOwnerResult result = renew ? BureauOwnerReplace(ip, base - 3, certificate, previousSeed, seed) : BureauOwnerRefused;
            if (result == BureauOwnerRefused) result = BureauOwnerRegister(ip, base - 3, certificate, seed);
            BureauDiagEvent(@"proprietaire_pc", @{@"r": @(result), @"renouvelle": @(renew)});
            if (result != BureauOwnerDone) return;
            [NSUserDefaults.standardUserDefaults setObject:current forKey:recordKey];
        }
        for (NSString *device in BureauOwnerPendingFor(key)) {
            BureauOwnerResult result = BureauOwnerRemove(ip, base - 3, certificate, seed, BureauOwnerBytes(device));
            // Unknown: this PC never had that device (noted there as removed all the same).
            // Refused: this PC will not take it from this key (removed there by another phone)
            if (result == BureauOwnerDone || result == BureauOwnerUnknown || result == BureauOwnerRefused) BureauOwnerPendingDone(device, key);
        }
    });
}

// Paired again from the PC (QR code or manual code): the PC may have forgotten this phone, so the
// owner key is registered there again at its next answer
- (void)bureauOwnerForgetHost:(AccioHost *)host {
    if (host.uuid.length) [NSUserDefaults.standardUserDefaults removeObjectForKey:[BureauOwnerHostKey stringByAppendingString:host.uuid]];
}

// Paired PCs with an address to reach them: @[host, ip, base port]
- (NSArray<NSArray *> *)bureauOwnerReachableHosts {
    NSMutableArray<NSArray *> *pcs = [NSMutableArray array];
    @synchronized (hostList) {
        for (AccioHost *host in hostList) {
            if (host.pairState != PairStatePaired || !host.serverCert.length || !host.uuid.length) continue;
            NSString *address = [[BureauCanal shared] activeAddress:host.uuid] ?: host.activeAddress ?: host.localAddress ?: host.address;
            NSString *ip = [AccioAdresse hote:address];
            unsigned short base = [AccioAdresse port:address];
            if (ip.length && base > 3) [pcs addObject:@[host, ip, @(base)]];
        }
    }
    return pcs;
}

// « J'ai changé de téléphone »: the owner key of the Trousseau iCloud if this phone has it,
// else the recovery phrase
- (void)bureauShowRecovery {
    NSData *entropy = [AccioProprietaire entropie];
    if (entropy) {
        [self bureauRecoverWith:entropy fromPhrase:NO];
        return;
    }
    [self bureauAskPhrase];
}

- (void)bureauAskPhrase {
    AccioSecoursSaisie *page = [[AccioSecoursSaisie alloc] init];
    __weak typeof(self) weakSelf = self;
    page.onEntropie = ^(NSData *entropy) {
        [weakSelf bureauRecoverWith:entropy fromPhrase:YES];
    };
    page.onScanner = ^{
        [weakSelf bureauShowScanner];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
    [[self activeViewController] presentViewController:nav animated:YES completion:nil];
}

// The PCs of this network that know the owner key: each is checked by its attestation, then lets
// this phone in (its own identities, never copied) while its engine request waits
- (void)bureauRecoverWith:(NSData *)entropy fromPhrase:(BOOL)fromPhrase {
    NSData *seed = [AccioProprietaire graine:entropy];
    NSString *owner = BureauOwnerHexId(seed);
    if (!owner) return;
    NSUInteger generation = ++_bureauOwnerGeneration;
    __weak typeof(self) weakSelf = self;
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Recherche de vos PC"
        message:fromPhrase ? @"Avec votre phrase de secours." : @"Avec la clé de votre trousseau iCloud."];
    card.symbol = @"magnifyingglass";
    card.waiting = @"Recherche sur ce réseau Wi-Fi…";
    [card addButton:@"Annuler" style:BureauMessageCancel handler:^{
        AccioAccueil *me = weakSelf;
        if (me) me->_bureauOwnerGeneration++;
    }];
    [[self activeViewController] presentViewController:card animated:YES completion:nil];
    NSString *certPem = [[NSString alloc] initWithData:[AccioIdentite certificat] encoding:NSUTF8StringEncoding];
    NSString *keyPem = [[NSString alloc] initWithData:[AccioIdentite cle] encoding:NSUTF8StringEncoding];
    NSString *requestName = [AccioProprietaire nomDemande:BureauDeviceFingerprint()];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // The PCs of this network announce themselves within a few seconds
        __block NSArray<NSArray *> *candidates = @[];
        for (int i = 0; i < 12; i++) {
            dispatch_sync(dispatch_get_main_queue(), ^{
                AccioAccueil *me = weakSelf;
                if (!me) return;
                NSMutableArray *local = [NSMutableArray array];
                for (NSArray *candidate in [me->_discMan bureauNativeCodeCandidates]) {
                    if ([AccioRoutes bureauIsOnPhoneNetwork:candidate[0]]) [local addObject:candidate];
                }
                candidates = local;
            });
            if (candidates.count && i >= 4) break;
            [NSThread sleepForTimeInterval:0.5];
        }
        NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSMutableDictionary *> *others = [NSMutableDictionary dictionary];
        NSUInteger found = 0;
        for (NSArray *candidate in candidates) {
            AccioAccueil *current = weakSelf;
            if (!current || current->_bureauOwnerGeneration != generation) return;
            current = nil;
            NSString *ip = candidate[0];
            unsigned short base = [candidate[1] unsignedShortValue];
            NSString *name = nil;
            NSData *certificate = nil;
            if (base <= 3 || BureauOwnerFind(ip, base - 3, seed, &name, &certificate) != BureauOwnerDone) continue;
            found++;
            NSString *pcName = name ?: @"PC";
            NSData *pin = BureauFingerprint(certificate);
            __block BOOL known = NO;
            dispatch_sync(dispatch_get_main_queue(), ^{
                @synchronized (hostList) {
                    for (AccioHost *host in hostList) {
                        if (host.pairState == PairStatePaired && [host.serverCert isEqual:certificate]) known = YES;
                    }
                }
            });
            BOOL admitted = known;
            BOOL removed = NO;
            if (!known && certPem.length && keyPem.length && requestName.length) {
                NSMutableData *approved = [NSMutableData dataWithLength:32];
                __block PunktfunkStatus knock = PUNKTFUNK_STATUS_TIMEOUT;
                dispatch_group_t request = dispatch_group_create();
                dispatch_group_async(request, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    knock = punktfunk_request_access(ip.UTF8String, (unsigned short)(base + 9), certPem.UTF8String, keyPem.UTF8String,
                        pin.bytes, requestName.UTF8String, approved.mutableBytes, 15000);
                });
                BureauOwnerResult result = BureauOwnerAdmit(ip, base - 3, certificate, seed);
                dispatch_group_wait(request, dispatch_time(DISPATCH_TIME_NOW, (int64_t)17 * NSEC_PER_SEC));
                admitted = result == BureauOwnerDone && knock == PUNKTFUNK_STATUS_OK && [approved isEqual:pin];
                if (result == BureauOwnerRemoved) removed = YES;
                BureauDiagEvent(@"proprietaire_admis", @{@"r": @(result), @"demande": @((int)knock)});
                if (admitted) {
                    NSString *addressPort = [NSString stringWithFormat:@"%@:%u", ip, base];
                    dispatch_sync(dispatch_get_main_queue(), ^{
                        [weakSelf bureauKeepNativeHost:pin certificate:certificate name:pcName addressPort:addressPort select:NO];
                    });
                } else {
                    BureauHostPQForget(certificate);
                }
            }
            if (!admitted) {
                // Removed from that PC: only an association from the PC brings this phone back
                [rows addObject:@[pcName, removed ? @"Retiré : scannez le code de ce PC" : @"Refusé : réessayez", @"bad"]];
                continue;
            }
            [rows addObject:@[pcName, known ? @"Déjà sur ce téléphone" : @"Accès ouvert à ce téléphone", @"ok"]];
            [NSUserDefaults.standardUserDefaults setObject:owner
                forKey:[BureauOwnerHostKey stringByAppendingString:[@"accio-natif-" stringByAppendingString:[AccioOctets hex:pin].lowercaseString]]];
            NSArray<NSDictionary *> *devices = nil;
            if (BureauOwnerDevices(ip, base - 3, certificate, seed, &devices) != BureauOwnerDone) continue;
            [AccioAccueil bureauOwnerCollect:devices from:pcName into:others];
        }
        if (found && fromPhrase) [AccioProprietaire adopter:entropy];
        dispatch_async(dispatch_get_main_queue(), ^{
            AccioAccueil *me = weakSelf;
            if (!me || me->_bureauOwnerGeneration != generation) return;
            [card dismissViewControllerAnimated:YES completion:^{
                [me bureauShowOwnerResults:rows devices:others.allValues seed:seed found:found fromPhrase:fromPhrase];
            }];
        });
    });
}

// The devices of a PC other than this phone, gathered by identifier across PCs
+ (void)bureauOwnerCollect:(NSArray<NSDictionary *> *)devices from:(NSString *)pcName
                      into:(NSMutableDictionary<NSString *, NSMutableDictionary *> *)others {
    for (NSDictionary *device in devices) {
        if ([device[@"moi"] isEqual:@YES]) continue;
        NSString *identifier = [device[@"id"] lowercaseString];
        NSMutableDictionary *entry = others[identifier];
        if (!entry) {
            NSString *name = [device[@"nom"] isKindOfClass:NSString.class] ? device[@"nom"] : @"Appareil";
            entry = [@{@"id": identifier, @"nom": name, @"vu": @0, @"pc": pcName, @"pcs": [NSMutableArray array]} mutableCopy];
            others[identifier] = entry;
        }
        [entry[@"pcs"] addObject:pcName];
        NSNumber *seen = [device[@"derniere_connexion"] isKindOfClass:NSNumber.class] ? device[@"derniere_connexion"] : @0;
        if (seen.longLongValue > [entry[@"vu"] longLongValue]) {
            entry[@"vu"] = seen;
            entry[@"pc"] = pcName;
        }
    }
}

static NSString *BureauOwnerSeen(NSDictionary *device) {
    long long seen = [device[@"vu"] longLongValue];
    if (seen <= 0) return [NSString stringWithFormat:@"Sur %@", device[@"pc"]];
    NSDateFormatter *format = [[NSDateFormatter alloc] init];
    format.locale = [NSLocale localeWithLocaleIdentifier:@"fr_FR"];
    format.dateFormat = @"d MMM";
    return [NSString stringWithFormat:@"Vu le %@ sur %@", [format stringFromDate:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)seen]], device[@"pc"]];
}

// PCs found (or reached) and the other devices of the owner, each with « Retirer »
- (void)bureauShowOwnerResults:(NSArray<NSArray<NSString *> *> *)rows devices:(NSArray<NSDictionary *> *)devices
                          seed:(NSData *)seed found:(NSUInteger)found fromPhrase:(BOOL)fromPhrase {
    [self bureauShowOwnerResults:rows devices:devices seed:seed found:found fromPhrase:fromPhrase devicesPage:NO];
}

- (void)bureauShowOwnerResults:(NSArray<NSArray<NSString *> *> *)rows devices:(NSArray<NSDictionary *> *)devices
                          seed:(NSData *)seed found:(NSUInteger)found fromPhrase:(BOOL)fromPhrase devicesPage:(BOOL)devicesPage {
    __weak typeof(self) weakSelf = self;
    NSString *title = found == 0 ? @"Aucun PC retrouvé" :
        (found == 1 ? @"1 PC retrouvé" : [NSString stringWithFormat:@"%lu PC retrouvés", (unsigned long)found]);
    NSString *message = found ? @"Ce téléphone a reçu ses propres identités : rien n'est copié de l'ancien." :
        (fromPhrase ? @"Aucun PC de ce réseau ne connaît cette phrase. Allumez vos PC, rejoignez leur réseau Wi-Fi, puis réessayez." :
                      @"Aucun PC de ce réseau ne connaît la clé de votre trousseau iCloud. Allumez vos PC et rejoignez leur réseau Wi-Fi, ou saisissez votre phrase de secours.");
    if (devicesPage) {
        title = @"Mes appareils";
        message = devices.count ? @"Les autres appareils qui ouvrent vos PC." : @"Aucun autre appareil n'ouvre vos PC joignables.";
    }
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:title message:message];
    if (devicesPage) card.symbol = @"iphone";
    else if (found) card.hearth = BureauFlameOnline;
    else card.symbol = @"magnifyingglass";
    NSMutableArray<NSArray<NSString *> *> *all = [rows mutableCopy];
    for (NSDictionary *device in devices) [all addObject:@[device[@"nom"], BureauOwnerSeen(device)]];
    card.rows = all;
    if (devices.count) card.note = @"Un appareil retiré ne peut plus ouvrir vos PC, même allumé et déverrouillé.";
    for (NSDictionary *device in devices) {
        [card addButton:[NSString stringWithFormat:@"Retirer « %@ »", device[@"nom"]] style:BureauMessageDestructive handler:^{
            [weakSelf bureauOwnerConfirmRemove:device seed:seed];
        }];
    }
    if (devicesPage) {
        [card addButton:@"OK" style:BureauMessageCancel handler:nil];
    } else if (found) {
        [card addButton:@"Terminer" style:BureauMessagePrimary handler:nil];
    } else {
        [card addButton:@"Réessayer" style:BureauMessagePrimary handler:^{
            [weakSelf bureauShowRecovery];
        }];
        if (!fromPhrase) {
            [card addButton:@"Saisir ma phrase" style:BureauMessagePlain handler:^{ [weakSelf bureauAskPhrase]; }];
        }
        [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
    }
    BureauPresentMessage([self activeViewController], card, 0, found ? BureauHapticSuccess : BureauHapticError);
}

// Réglages, « Mes appareils »: the owner's devices as the paired PCs reachable now know them
- (void)bureauShowOwnerDevices {
    NSData *seed = [AccioProprietaire graine:[AccioProprietaire entropie]];
    NSArray<NSArray *> *pcs = [self bureauOwnerReachableHosts];
    if (!seed || !pcs.count) {
        BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Mes appareils"
            message:@"Aucun PC associé n'est joignable. Les appareils de chaque PC s'affichent quand il répond."];
        card.symbol = @"iphone";
        [card addButton:@"OK" style:BureauMessageCancel handler:nil];
        BureauPresentMessage([self activeViewController], card, 0, BureauHapticNone);
        return;
    }
    NSUInteger generation = ++_bureauOwnerGeneration;
    __weak typeof(self) weakSelf = self;
    BureauMessageCard *waiting = [BureauMessageCard cardWithTitle:@"Mes appareils" message:nil];
    waiting.symbol = @"iphone";
    waiting.waiting = @"Interrogation de vos PC…";
    [waiting addButton:@"Annuler" style:BureauMessageCancel handler:^{
        AccioAccueil *me = weakSelf;
        if (me) me->_bureauOwnerGeneration++;
    }];
    [[self activeViewController] presentViewController:waiting animated:YES completion:nil];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSMutableDictionary *> *others = [NSMutableDictionary dictionary];
        NSUInteger reached = 0;
        for (NSArray *pc in pcs) {
            AccioHost *host = pc[0];
            NSArray<NSDictionary *> *devices = nil;
            NSString *name = BureauDisplayName(host);
            BureauOwnerResult result = BureauOwnerDevices(pc[1], (unsigned short)([pc[2] unsignedShortValue] - 3), host.serverCert, seed, &devices);
            if (result != BureauOwnerDone) {
                [rows addObject:@[name, result == BureauOwnerNetwork ? @"Injoignable" : @"Clé pas encore reçue", @"bad"]];
                continue;
            }
            reached++;
            [rows addObject:@[name, @"Joignable", @"ok"]];
            [AccioAccueil bureauOwnerCollect:devices from:name into:others];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            AccioAccueil *me = weakSelf;
            if (!me || me->_bureauOwnerGeneration != generation) return;
            [waiting dismissViewControllerAnimated:YES completion:^{
                [me bureauShowOwnerResults:rows devices:others.allValues seed:seed found:reached fromPhrase:NO devicesPage:YES];
            }];
        });
    });
}

- (void)bureauOwnerConfirmRemove:(NSDictionary *)device seed:(NSData *)seed {
    NSString *title = [NSString stringWithFormat:@"Retirer « %@ » ?", device[@"nom"]];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:@"Il ne pourra plus ouvrir vos PC. Votre phrase de secours changera aussi : cet appareil a pu recevoir l'ancienne par iCloud."
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Retirer" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [weakSelf bureauOwnerRemove:device seed:seed];
    }]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

// The device is removed from every paired PC reachable now, the others when they answer; then
// the owner key is renewed (the lost device may hold it through iCloud) on each PC reached
- (void)bureauOwnerRemove:(NSDictionary *)device seed:(NSData *)seed {
    NSString *identifier = device[@"id"];
    NSData *target = BureauOwnerBytes(identifier);
    NSArray<NSArray *> *pcs = [self bureauOwnerReachableHosts];
    if (!target || !seed) return;
    __weak typeof(self) weakSelf = self;
    BureauMessageCard *waiting = [BureauMessageCard cardWithTitle:[NSString stringWithFormat:@"Retrait de « %@ »", device[@"nom"]] message:nil];
    waiting.symbol = @"iphone.slash";
    waiting.waiting = @"Vos PC le retirent…";
    waiting.modal = YES;
    [[self activeViewController] presentViewController:waiting animated:YES completion:nil];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
        NSMutableArray<NSString *> *later = [NSMutableArray array];
        NSMutableArray<NSArray *> *reached = [NSMutableArray array];
        for (NSArray *pc in pcs) {
            AccioHost *host = pc[0];
            unsigned short port = (unsigned short)([pc[2] unsignedShortValue] - 3);
            BureauOwnerResult result = BureauOwnerRemove(pc[1], port, host.serverCert, seed, target);
            // Unknown: this PC never had that device, and now refuses it all the same.
            // Refused: this PC will not take the removal from this key
            if (result == BureauOwnerDone || result == BureauOwnerUnknown) {
                [reached addObject:pc];
                [rows addObject:@[BureauDisplayName(host), result == BureauOwnerDone ? @"Retiré" : @"Ne le connaissait pas, accès bloqué", @"ok"]];
            } else if (result == BureauOwnerRefused) {
                [reached addObject:pc];
                [rows addObject:@[BureauDisplayName(host), @"Refusé : retirez-le depuis ce PC", @"bad"]];
            } else {
                [later addObject:host.uuid];
                [rows addObject:@[BureauDisplayName(host), @"Injoignable : retiré à sa prochaine réponse", @"bad"]];
            }
        }
        if (later.count) {
            @synchronized (BureauOwnerPendingKey) {
                NSMutableDictionary *pending = [[NSUserDefaults.standardUserDefaults dictionaryForKey:BureauOwnerPendingKey] mutableCopy]
                    ?: [NSMutableDictionary dictionary];
                pending[identifier] = later;
                [NSUserDefaults.standardUserDefaults setObject:pending forKey:BureauOwnerPendingKey];
            }
        }
        // New owner key: each PC reached takes it now, signed by the current one; the others
        // at their next answer (bureauOwnerSync)
        NSData *renewed = [AccioProprietaire graine:[AccioProprietaire renouveler]];
        NSString *renewedId = BureauOwnerHexId(renewed);
        for (NSArray *pc in reached) {
            AccioHost *host = pc[0];
            if (!renewedId) break;
            unsigned short port = (unsigned short)([pc[2] unsignedShortValue] - 3);
            if (BureauOwnerReplace(pc[1], port, host.serverCert, seed, renewed) == BureauOwnerDone) {
                [NSUserDefaults.standardUserDefaults setObject:renewedId forKey:[BureauOwnerHostKey stringByAppendingString:host.uuid]];
            }
        }
        BureauDiagEvent(@"proprietaire_retire", @{@"pcs": @(reached.count), @"plus_tard": @(later.count), @"renouvelee": @(renewedId != nil)});
        dispatch_async(dispatch_get_main_queue(), ^{
            [waiting dismissViewControllerAnimated:YES completion:^{
                BureauMessageCard *card = [BureauMessageCard cardWithTitle:[NSString stringWithFormat:@"« %@ » retiré", device[@"nom"]]
                    message:renewedId ? @"Votre phrase de secours a changé : l'ancienne ne sert plus." : nil];
                card.symbol = @"checkmark.shield";
                card.rows = rows;
                card.note = @"Retirez aussi cet appareil de votre compte Apple (app Localiser) : tant qu'il y figure, le trousseau iCloud peut lui transmettre la nouvelle clé.";
                if (renewedId) {
                    [card addButton:@"Noter ma nouvelle phrase" style:BureauMessagePrimary handler:^{ [weakSelf bureauShowPhrase]; }];
                    [card addButton:@"Plus tard" style:BureauMessageCancel handler:nil];
                } else {
                    [card addButton:@"OK" style:BureauMessageCancel handler:nil];
                }
                BureauPresentMessage([weakSelf activeViewController], card, 0, BureauHapticSuccess);
            }];
        });
    });
}

// Recovery phrase, step 1: the 12 words to write down
- (void)bureauShowPhrase {
    if (_bureauPhraseAuth || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    LAContext *context = [[LAContext alloc] init];
    context.localizedCancelTitle = @"Annuler";
    context.localizedFallbackTitle = @"";
    NSError *error = nil;
    if (![context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&error]) {
        [self bureauPhraseAuthFailed:error];
        return;
    }
    _bureauPhraseAuth = context;
    __weak typeof(self) weakSelf = self;
    __weak UIViewController *source = [self activeViewController];
    [context evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics
            localizedReason:@"Confirmez votre identité pour afficher votre phrase de secours."
            reply:^(BOOL success, NSError *failure) {
        dispatch_async(dispatch_get_main_queue(), ^{
            AccioAccueil *owner = weakSelf;
            if (!owner || owner->_bureauPhraseAuth != context) return;
            owner->_bureauPhraseAuth = nil;
            [context invalidate];
            if (!source || [owner activeViewController] != source || !source.view.window ||
                UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
            if (success) {
                [owner bureauReadPhraseAfterAuthentication];
            } else if (failure.code != LAErrorUserCancel && failure.code != LAErrorSystemCancel &&
                       failure.code != LAErrorAppCancel) {
                [owner bureauPhraseAuthFailed:failure];
            }
        });
    }];
}

- (void)bureauPhraseAuthFailed:(NSError *)error {
    NSString *message = @"Votre phrase reste masquée. Vérifiez que Face ID ou Touch ID est configuré et autorisé pour Accio PC.";
    if (error.code == LAErrorBiometryLockout) {
        message = @"Déverrouillez cet appareil avec son code pour réactiver Face ID ou Touch ID, puis réessayez.";
    } else if (error.code == LAErrorAuthenticationFailed) {
        message = @"Votre identité n’a pas pu être confirmée. Votre phrase reste masquée.";
    }
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Vérification impossible" message:message];
    card.symbol = @"lock";
    __weak typeof(self) weakSelf = self;
    [card addButton:@"Réessayer" style:BureauMessagePrimary handler:^{ [weakSelf bureauShowPhrase]; }];
    [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
    BureauPresentMessage([self activeViewController], card, 0, BureauHapticWarning);
}

- (void)bureauReadPhraseAfterAuthentication {
    NSData *entropy = [AccioProprietaire entropieOuNouvelle];
    NSArray<NSString *> *words = [[AccioProprietaire phrase:entropy] componentsSeparatedByString:@" "];
    if (words.count != 12) {
        BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Phrase indisponible"
            message:@"Le trousseau de ce téléphone ne répond pas. Déverrouillez-le, puis réessayez."];
        card.symbol = @"key";
        [card addButton:@"OK" style:BureauMessageCancel handler:nil];
        BureauPresentMessage([self activeViewController], card, 0, BureauHapticError);
        return;
    }
    [self bureauPresentPhrase:words];
}

- (void)bureauPresentPhrase:(NSArray<NSString *> *)words {
    __weak typeof(self) weakSelf = self;
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Votre phrase de secours"
        message:@"Étape 1 sur 2. Notez les 12 mots dans l’ordre et conservez-les en lieu sûr."];
    card.hideIcon = YES;
    _bureauPhraseVisible = card;
    card.accessory = AccioSecoursGrille(words);
    card.note = @"Quiconque possède ces mots peut accéder à vos PC. Ne les partagez jamais, même avec l’assistance.";
    [card addButton:@"Je les ai notés" style:BureauMessagePrimary handler:^{
        NSMutableArray<NSNumber *> *asked = [NSMutableArray array];
        while (asked.count < 3) {
            NSNumber *position = @(arc4random_uniform(12));
            if (![asked containsObject:position]) [asked addObject:position];
        }
        [weakSelf bureauVerifyPhrase:words asked:asked];
    }];
    [card addButton:@"Plus tard" style:BureauMessageCancel handler:nil];
    BureauPresentMessage([self activeViewController], card, 0, BureauHapticNone);
}

// Step 2: three words of the paper, each among four (the others drawn from the list)
- (void)bureauVerifyPhrase:(NSArray<NSString *> *)words asked:(NSArray<NSNumber *> *)asked {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    __weak typeof(self) weakSelf = self;
    if (asked.count == 0) {
        [AccioProprietaire notePhrase];
        [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:BureauPhraseOfferedKey];
        BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Phrase de secours prête"
            message:@"Conservez les 12 mots en lieu sûr. Vous en aurez besoin si vous perdez l’accès à votre appareil."];
        card.symbol = @"checkmark.shield";
        [card addButton:@"Terminer" style:BureauMessagePrimary handler:nil];
        BureauPresentMessage([self activeViewController], card, 0, BureauHapticSuccess);
        return;
    }
    NSUInteger position = asked.firstObject.unsignedIntegerValue;
    NSString *right = words[position];
    NSMutableArray<NSString *> *choices = [NSMutableArray arrayWithObject:right];
    NSMutableData *random = [NSMutableData dataWithLength:16];
    while (choices.count < 4 && SecRandomCopyBytes(kSecRandomDefault, 16, random.mutableBytes) == errSecSuccess) {
        for (NSString *word in [[AccioProprietaire phrase:random] componentsSeparatedByString:@" "]) {
            if (choices.count < 4 && word.length && ![words containsObject:word] && ![choices containsObject:word]) [choices addObject:word];
        }
    }
    for (NSUInteger i = choices.count; i > 1; i--) [choices exchangeObjectAtIndex:i - 1 withObjectAtIndex:arc4random_uniform((uint32_t)i)];
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Vérification de la phrase"
        message:[NSString stringWithFormat:@"Étape 2 sur 2. Quel est le mot n° %lu ?", (unsigned long)position + 1]];
    _bureauPhraseVisible = card;
    card.hideIcon = YES;
    NSArray<NSNumber *> *rest = [asked subarrayWithRange:NSMakeRange(1, asked.count - 1)];
    for (NSString *choice in choices) {
        [card addButton:choice style:BureauMessagePlain handler:^{
            if ([choice isEqual:right]) {
                [weakSelf bureauVerifyPhrase:words asked:rest];
                return;
            }
            BureauMessageCard *wrong = [BureauMessageCard cardWithTitle:[NSString stringWithFormat:@"Ce n'est pas le mot n° %lu", (unsigned long)position + 1]
                message:@"Revoyez votre papier : un mot mal recopié rendrait la phrase inutilisable."];
            wrong.symbol = @"exclamationmark.triangle";
            [wrong addButton:@"Revoir les mots" style:BureauMessagePrimary handler:^{ [weakSelf bureauShowPhrase]; }];
            [wrong addButton:@"Plus tard" style:BureauMessageCancel handler:nil];
            BureauPresentMessage([weakSelf activeViewController], wrong, 0, BureauHapticError);
        }];
    }
    [card addButton:@"Revoir les mots" style:BureauMessageCancel handler:^{ [weakSelf bureauShowPhrase]; }];
    BureauPresentMessage([self activeViewController], card, 0, BureauHapticNone);
}

// After a session, once: the recovery phrase is offered while it was never written down (again a
// week after « Plus tard »)
- (void)bureauOfferPhraseIfDue {
    NSDate *offered = [[NSUserDefaults standardUserDefaults] objectForKey:BureauPhraseOfferedKey];
    if (BureauLandedAt <= 0 || self.presentedViewController != nil || [AccioAccueil bureauPairedHosts].count == 0 ||
        ([offered isKindOfClass:NSDate.class] && -offered.timeIntervalSinceNow < 7 * 24 * 3600)) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL due = [AccioProprietaire entropie] != nil && ![AccioProprietaire phraseNotee];
        if (!due) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            AccioAccueil *me = weakSelf;
            if (!me || me.presentedViewController != nil) return;
            [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:BureauPhraseOfferedKey];
            [me bureauPresentPhraseOffer];
        });
    });
}

- (void)bureauPresentPhraseOffer {
    __weak typeof(self) weakSelf = self;
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Gardez l'accès à vos PC, même sans ce téléphone"
        message:@"Ces 12 mots vous permettront de retrouver vos PC sans iCloud et de retirer l’accès à un appareil perdu."];
    card.symbol = @"key";
    [card addButton:@"Créer ma phrase · 2 min" style:BureauMessagePrimary handler:^{ [weakSelf bureauShowPhrase]; }];
    [card addButton:@"Plus tard" style:BureauMessageCancel handler:nil];
    BureauPresentMessage(self, card, 1.0, BureauHapticNone);
}

#if DEBUG
// Simulator screenshots of the owner key pages (captures.yml): sample words, PCs and devices
- (void)bureauCaptureSecours:(NSString *)what {
    uint8_t bytes[16];
    for (int i = 0; i < 16; i++) bytes[i] = (uint8_t)i;
    NSArray<NSString *> *words = [[AccioProprietaire phrase:[NSData dataWithBytes:bytes length:16]] componentsSeparatedByString:@" "];
    if ([what isEqual:@"secours-saisie"]) {
        AccioSecoursSaisie *page = [[AccioSecoursSaisie alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [self presentViewController:nav animated:YES completion:nil];
    } else if ([what isEqual:@"secours-phrase"]) {
        [self bureauPresentPhrase:words];
    } else if ([what isEqual:@"secours-verif"]) {
        [self bureauVerifyPhrase:words asked:@[@6, @1, @10]];
    } else if ([what isEqual:@"secours-proposee"]) {
        [self bureauPresentPhraseOffer];
    } else if ([what isEqual:@"secours-retrouves"]) {
        NSString *lost = [@"" stringByPaddingToLength:64 withString:@"ab" startingAtIndex:0];
        NSDictionary *device = @{@"id": lost, @"nom": @"iPhone 13", @"pc": @"PC Bureau",
                                 @"vu": @((long long)NSDate.date.timeIntervalSince1970 - 3 * 24 * 3600)};
        [self bureauShowOwnerResults:@[@[@"PC Bureau", @"Accès ouvert à ce téléphone", @"ok"],
                                       @[@"PC Salon", @"Accès ouvert à ce téléphone", @"ok"]]
                             devices:@[device] seed:nil found:2 fromPhrase:YES];
    } else if ([what isEqual:@"secours-aucun"]) {
        [self bureauShowOwnerResults:@[] devices:@[] seed:nil found:0 fromPhrase:NO];
    }
}
#endif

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
    [self bureauAssociationFailed:@"Association indisponible"
        message:@"Mettez à jour Accio PC sur votre ordinateur, puis réessayez." manual:association.manual code:nil];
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

- (void)addHostClicked {
    if (self.presentedViewController) return;
    _bureauManualCandidate = nil;
    __weak typeof(self) weakSelf = self;
    BureauMessageCard *choice = [BureauMessageCard cardWithTitle:@"Ajouter un PC"
        message:@"Sur votre ordinateur, ouvrez Accio PC et choisissez « Associer un appareil »."];
    choice.hearth = BureauFlameUnpaired;
    [choice addButton:@"Scanner le QR code" style:BureauMessagePrimary handler:^{ [weakSelf bureauShowScanner]; }];
    [choice addButton:@"Saisir le code" style:BureauMessagePlain handler:^{ [weakSelf bureauAskManualCode:nil]; }];
    [choice addButton:@"Annuler" style:BureauMessageCancel handler:nil];
    [self presentViewController:choice animated:YES completion:nil];
}

// "Ajouter un PC". After "PC introuvable", "Modifier l'adresse" comes back here with the address typed.
- (void)bureauAddHostWithAddress:(NSString *)prefill {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Ajouter un PC"
        message:@"Adresse IP du PC" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *add = [UIAlertAction actionWithTitle:@"Ajouter" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        self->_bureauManualCandidate = BureauManualCodeCandidate(weakAlert.textFields.firstObject.text);
        if (self->_bureauManualCandidate != nil) [self bureauAskManualCode:nil];
    }];
    add.enabled = BureauManualCodeCandidate(prefill) != nil;
    [alert addAction:add];
    alert.preferredAction = add;
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = prefill;
        field.placeholder = @"100.x.x.x";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        __weak UITextField *weakField = field;
        [field addAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
            add.enabled = BureauManualCodeCandidate(weakField.text) != nil;
        }] forControlEvents:UIControlEventEditingChanged];
    }];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

// Canaux de son demandés au PC : le réglage, dans la limite de la sortie audio actuelle.
static int AccioConfigurationSon(int voulus) {
    int sortie = (int)AVAudioSession.sharedInstance.maximumOutputNumberOfChannels;
    int canaux = MIN(voulus, sortie);
    AccioTrace(AccioInfo, @"Son : %d canaux (sortie : %d)", canaux, sortie);
    if (canaux >= 8) return ACCIO_SON_7_1;
    if (canaux >= 6) return ACCIO_SON_5_1;
    return ACCIO_SON_STEREO;
}

// Formats d'image proposés au PC : le codec choisi et les plus simples que lui. HEVC aussi
// au-delà de 4096 pixels ou pour le HDR, en 10 bits (HEVC et AV1) si l'écran affiche le HDR10.
// Image clé HEVC 4:4:4 de 256 × 256 (VPS, SPS, PPS, IDR en Annex-B), reprise de la sonde du
// client Apple de Punktfunk (MIT, voir NOTICES.md)
static const uint8_t AccioImage444[] = {
    0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0x0c, 0x01, 0xff, 0xff, 0x04, 0x08, 0x00, 0x00, 0x03, 0x00,
    0x9e, 0x28, 0x00, 0x00, 0x03, 0x00, 0x00, 0x3c, 0xba, 0x02, 0x40, 0x00, 0x00, 0x00, 0x01, 0x42,
    0x01, 0x01, 0x04, 0x08, 0x00, 0x00, 0x03, 0x00, 0x9e, 0x28, 0x00, 0x00, 0x03, 0x00, 0x00, 0x3c,
    0x90, 0x01, 0x01, 0x00, 0x80, 0xb2, 0xdd, 0x49, 0x26, 0x57, 0x80, 0xb4, 0x04, 0x00, 0x00, 0x03,
    0x00, 0x04, 0x00, 0x00, 0x03, 0x00, 0x78, 0x20, 0x00, 0x00, 0x00, 0x01, 0x44, 0x01, 0xc1, 0x72,
    0x86, 0x0c, 0x06, 0x24, 0x00, 0x00, 0x00, 0x01, 0x28, 0x01, 0xaf, 0x72, 0x15, 0xe8, 0x34, 0xeb,
    0xae, 0xfb, 0xfe, 0x75, 0x57, 0xca, 0xc1, 0x71, 0x43, 0x16, 0xf5, 0xc2, 0x40, 0xbd, 0x80, 0xa6,
    0x65, 0x35, 0x20, 0x28, 0x81, 0xa2, 0x5e, 0xc0, 0x93, 0x04, 0x10, 0x9b, 0x00, 0x34, 0xe0, 0x87,
    0x00, 0x00, 0x03, 0x00, 0x5b, 0x40,
};

// Vrai si l'iPhone décode le HEVC 4:4:4 par le matériel : sinon le PC envoie la couleur en
// 4:2:0 (franges violettes et vertes sur le texte). Seule preuve fiable : décoder l'image d'essai
// dans une session qui exige le matériel et obtenir des pixels 4:4:4. Résultat gardé.
static BOOL AccioSonde444(void) {
    const uint8_t *parametres[3] = {NULL};
    size_t tailles[3] = {0};
    const uint8_t *tranche = NULL;
    size_t tailleTranche = 0;
    size_t n = sizeof(AccioImage444);
    for (size_t i = 0; i + 4 < n;) {
        if (!(AccioImage444[i] == 0 && AccioImage444[i + 1] == 0 && AccioImage444[i + 2] == 0 && AccioImage444[i + 3] == 1)) {
            i++;
            continue;
        }
        size_t debut = i + 4, fin = debut;
        while (fin + 3 < n && !(AccioImage444[fin] == 0 && AccioImage444[fin + 1] == 0 && AccioImage444[fin + 2] == 0 && AccioImage444[fin + 3] == 1)) fin++;
        if (fin + 3 >= n) fin = n;
        int type = (AccioImage444[debut] >> 1) & 0x3F;
        if (type >= 32 && type <= 34) {
            parametres[type - 32] = AccioImage444 + debut;
            tailles[type - 32] = fin - debut;
        } else if (type == 19 || type == 20) {
            tranche = AccioImage444 + debut;
            tailleTranche = fin - debut;
        }
        i = fin;
    }
    if (!parametres[0] || !parametres[1] || !parametres[2] || !tranche) return NO;
    CMVideoFormatDescriptionRef description = NULL;
    if (CMVideoFormatDescriptionCreateFromHEVCParameterSets(NULL, 3, parametres, tailles, 4, NULL, &description) != noErr) return NO;
    BOOL resultat = NO;
    size_t longueur = tailleTranche + 4;
    uint8_t *donnees = malloc(longueur);
    donnees[0] = (uint8_t)(tailleTranche >> 24);
    donnees[1] = (uint8_t)(tailleTranche >> 16);
    donnees[2] = (uint8_t)(tailleTranche >> 8);
    donnees[3] = (uint8_t)tailleTranche;
    memcpy(donnees + 4, tranche, tailleTranche);
    CMBlockBufferRef bloc = NULL;
    CMSampleBufferRef echantillon = NULL;
    VTDecompressionSessionRef session = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, donnees, longueur, kCFAllocatorMalloc, NULL, 0, longueur, 0, &bloc) != noErr) {
        free(donnees);
        goto fin;
    }
    if (CMSampleBufferCreateReady(NULL, bloc, description, 1, 0, NULL, 1, &longueur, &echantillon) != noErr) goto fin;
    {
        NSDictionary *specification = @{(id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES};
        NSDictionary *sortie = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange)};
        if (VTDecompressionSessionCreate(NULL, description, (__bridge CFDictionaryRef)specification,
                                         (__bridge CFDictionaryRef)sortie, NULL, &session) != noErr) goto fin;
        __block OSType obtenu = 0;
        OSStatus etat = VTDecompressionSessionDecodeFrameWithOutputHandler(session, echantillon, 0, NULL,
            ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime duree) {
                if (status == noErr && image != NULL) obtenu = CVPixelBufferGetPixelFormatType(image);
            });
        VTDecompressionSessionWaitForAsynchronousFrames(session);
        resultat = etat == noErr && (obtenu == kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange ||
                                     obtenu == kCVPixelFormatType_444YpCbCr8BiPlanarFullRange);
    }
fin:
    if (session) {
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
    }
    if (echantillon) CFRelease(echantillon);
    if (bloc) CFRelease(bloc);
    CFRelease(description);
    return resultat;
}

static BOOL AccioDecode444(void) {
    static BOOL resultat;
    static dispatch_once_t une;
    dispatch_once(&une, ^{
        resultat = AccioSonde444();
        BureauDiagEvent(@"probe444", @{@"ok": @(resultat)});
    });
    return resultat;
}

// Image clé AV1 de 256 × 256, profil Main, 8 bits 4:2:0 : moitié gauche blanche, moitié droite
// noire avec une bande grise. Produite pour Accio PC par libaom (BSD-2-Clause) :
//   ffmpeg -f lavfi -i "color=c=black:s=256x256:r=1,drawbox=x=0:y=0:w=128:h=256:color=white:t=fill,
//   drawbox=x=128:y=96:w=128:h=64:color=0x808080:t=fill" -frames:v 1 -pix_fmt yuv420p
//   -c:v libaom-av1 -cpu-used 8 -crf 40 -b:v 0 -f obu
static const uint8_t AccioImageAV1[] = {
    0x12, 0x00, 0x0a, 0x0b, 0x00, 0x00, 0x00, 0x03, 0xbf, 0xff, 0xf9, 0xb5, 0xf2, 0x00, 0x80, 0x32,
    0x32, 0x10, 0x00, 0x94, 0x00, 0x00, 0x00, 0xa0, 0x00, 0x20, 0x01, 0xc4, 0xc8, 0x81, 0x4d, 0xd7,
    0xd1, 0xcf, 0xf0, 0xe9, 0x5c, 0x74, 0xcf, 0x29, 0xe8, 0xdb, 0xa1, 0xa2, 0xa3, 0xae, 0x8e, 0xa0,
    0x1a, 0x00, 0x4f, 0x70, 0x29, 0x23, 0x28, 0xf8, 0xb9, 0x14, 0xda, 0x85, 0xcf, 0xfc, 0x4b, 0xde,
    0x46, 0x92, 0x04,
};

// Luminance décodée attendue (plage vidéo) en trois points de l'image d'essai.
static const struct { size_t x, y; int luma; } AccioPointsAV1[] = {{64, 128, 235}, {192, 32, 16}, {192, 128, 126}};

static BOOL AccioPixelsAV1Justes(CVPixelBufferRef image) {
    if (CVPixelBufferGetPlaneCount(image) < 1 || CVPixelBufferGetWidthOfPlane(image, 0) != 256 ||
        CVPixelBufferGetHeightOfPlane(image, 0) != 256) return NO;
    if (CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return NO;
    const uint8_t *luma = CVPixelBufferGetBaseAddressOfPlane(image, 0);
    size_t ligne = CVPixelBufferGetBytesPerRowOfPlane(image, 0);
    BOOL justes = luma != NULL;
    for (size_t i = 0; justes && i < sizeof(AccioPointsAV1) / sizeof(AccioPointsAV1[0]); i++) {
        int lu = luma[AccioPointsAV1[i].y * ligne + AccioPointsAV1[i].x];
        justes = abs(lu - AccioPointsAV1[i].luma) <= 12;
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    return justes;
}

// Vrai si l'iPhone décode l'AV1 par le matériel (A17 Pro, M3 et suivants). La réponse de
// VTIsHardwareDecodeSupported ne prouve pas que l'image sort juste : l'image d'essai passe par le
// chemin de la session (description av1C, échantillon sans délimiteur) dans une session qui exige
// le matériel, puis trois pixels sont lus. Idée de la preuve : sonde 4:4:4 ci-dessus.
static BOOL AccioSondeAV1(void) {
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) return NO;
    CMVideoFormatDescriptionRef description = AccioCreerDescriptionAV1(AccioImageAV1, sizeof(AccioImageAV1), nil, nil);
    if (!description) return NO;
    BOOL resultat = NO;
    size_t capacite = sizeof(AccioImageAV1) + ACCIO_AV1_MARGE;
    uint8_t *donnees = malloc(capacite);
    size_t longueur = donnees ? AccioEchantillonAV1(AccioImageAV1, sizeof(AccioImageAV1), donnees, capacite) : 0;
    CMBlockBufferRef bloc = NULL;
    CMSampleBufferRef echantillon = NULL;
    VTDecompressionSessionRef session = NULL;
    if (!longueur || CMBlockBufferCreateWithMemoryBlock(NULL, donnees, longueur, kCFAllocatorMalloc, NULL, 0, longueur, 0, &bloc) != noErr) {
        free(donnees);
        goto fin;
    }
    if (CMSampleBufferCreateReady(NULL, bloc, description, 1, 0, NULL, 1, &longueur, &echantillon) != noErr) goto fin;
    {
        NSDictionary *specification = @{(id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES};
        NSDictionary *sortie = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
        if (VTDecompressionSessionCreate(NULL, description, (__bridge CFDictionaryRef)specification,
                                         (__bridge CFDictionaryRef)sortie, NULL, &session) != noErr) goto fin;
        __block BOOL justes = NO;
        OSStatus etat = VTDecompressionSessionDecodeFrameWithOutputHandler(session, echantillon, 0, NULL,
            ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime duree) {
                if (status == noErr && image != NULL) justes = AccioPixelsAV1Justes(image);
            });
        VTDecompressionSessionWaitForAsynchronousFrames(session);
        resultat = etat == noErr && justes;
    }
fin:
    if (session) {
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
    }
    if (echantillon) CFRelease(echantillon);
    if (bloc) CFRelease(bloc);
    CFRelease(description);
    return resultat;
}

static BOOL AccioDecodeAV1(void) {
    static BOOL resultat;
    static dispatch_once_t une;
    dispatch_once(&une, ^{
        resultat = AccioSondeAV1();
        BureauDiagEvent(@"probeAV1", @{@"ok": @(resultat), @"vt": @(VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))});
    });
    return resultat;
}

// Vrai sous 0,05 bit par pixel : la couleur complète y prend à la luminance les bits du texte
// (même seuil que le PC, qui ne connaît pas le plafond d'une session à débit automatique).
static BOOL AccioDebitMince(int kbps, int largeur, int hauteur, int imagesParSeconde) {
    return (int64_t)kbps * 1000 * 20 < (int64_t)largeur * hauteur * MAX(imagesParSeconde, 1);
}

// Automatique : AV1 si l'image d'essai le prouve, puis HEVC et H.264 ; le PC prend le meilleur
// qu'il encode (AV1 sur RTX 40, Radeon RX 7000, Intel Arc et plus récents), sinon HEVC.
// Un codec choisi limite l'offre à lui et aux plus simples. kbps : plafond de la session.
static int AccioFormatsVideo(AccioSettings *reglages, int largeur, int hauteur, int imagesParSeconde, int kbps) {
    BOOL hevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC);
    BOOL hdr10 = (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0;
    BOOL hdr = reglages.enableHdr;
    AccioCodec codec = reglages.preferredCodec;
    BOOL connu = codec == AccioCodecAuto || codec == AccioCodecH264 || codec == AccioCodecHEVC || codec == AccioCodecAV1;
    int formats = connu ? ACCIO_FORMAT_H264 : 0;
    if (connu && codec != AccioCodecH264 && hevc) formats |= ACCIO_FORMAT_HEVC;
    if ((codec == AccioCodecAuto || codec == AccioCodecAV1) && AccioDecodeAV1()) formats |= ACCIO_FORMAT_AV1;
    if (hevc && (hdr || largeur > 4096 || hauteur > 4096)) {
        formats |= ACCIO_FORMAT_HEVC;
        if (hdr && hdr10) formats |= ACCIO_FORMAT_HEVC_10;
    }
    if ((formats & ACCIO_FORMATS_AV1) && hdr && hdr10) formats |= ACCIO_FORMAT_AV1_10;
    // Couleur complète (texte net) quand le HEVC est proposé, que le débit la permet et que le
    // matériel la décode
    if ((formats & ACCIO_FORMAT_HEVC) && !(formats & ACCIO_FORMAT_HEVC_10) &&
        !AccioDebitMince(kbps, largeur, hauteur, imagesParSeconde) && AccioDecode444()) formats |= ACCIO_FORMAT_HEVC_444;
    return formats;
}

// Paramètres de la session à ouvrir avec cette appli : PC, identité, image, son et formats.
- (void)prepareToStreamApp:(AccioApp *)app {
    _bureauSessionHeroKey = BureauHostKey(app.host);
    if (app.host.uuid != nil) {
        [[NSUserDefaults standardUserDefaults] setObject:app.host.uuid forKey:AccioKeyLastHost];
        BureauNoteUsed(app.host.uuid);
    }
    _streamConfig = [[AccioParametresSession alloc] init];
    _streamConfig.hote = app.host.activeAddress;
    _streamConfig.certificat = app.host.serverCert;
    _streamConfig.bureauAddresses = [AccioRoutes bureauAddressesForHost:app.host];
    if (app.host.nativePort) {
        _streamConfig.nativePort = app.host.nativePort;
        _streamConfig.nativeRelayKey = app.host.uuid;
        _streamConfig.nativeServerPin = app.host.nativeServerPin;
        _streamConfig.nativeClientCertificate = [[NSString alloc] initWithData:[AccioIdentite certificat] encoding:NSUTF8StringEncoding];
        _streamConfig.nativeClientKey = [[NSString alloc] initWithData:[AccioIdentite cle] encoding:NSUTF8StringEncoding];
        NSData *pqCertificate = [AccioIdentite certificatPQ], *pqKey = [AccioIdentite clePQ];
        if (pqCertificate.length && pqKey.length) {
            _streamConfig.nativePqCertificate = [[NSString alloc] initWithData:pqCertificate encoding:NSUTF8StringEncoding];
            _streamConfig.nativePqKey = [[NSString alloc] initWithData:pqKey encoding:NSUTF8StringEncoding];
        }
        int pqHeld = BureauHostPQHeld(app.host.serverCert);
        if (pqHeld > 0) {
            _streamConfig.nativePqPin = BureauHostPQPin(app.host.serverCert);
            _streamConfig.nativePqConfirmed = pqHeld == 2;
        }
        NSString *screenKey = BureauHostKey(app.host);
        _streamConfig.bureauScreenMode = BureauScreenModeId(BureauScreenChoice(screenKey));
        _streamConfig.bureauScreenVersion = BureauScreenNextVersion(screenKey);
    }

    AccioSettings *streamSettings = AccioStore.shared.settings;
    int ecran = (int)UIScreen.mainScreen.maximumFramesPerSecond;
    _streamConfig.imagesParSeconde = streamSettings.framerate.intValue;
    if (_streamConfig.imagesParSeconde > ecran) {
        // Jamais plus d'images par seconde que l'écran n'en affiche.
        _streamConfig.imagesParSeconde = ecran;
        AccioTrace(AccioAlerte, @"Images par seconde limitées à %d par l'écran", ecran);
    }
    _streamConfig.largeur = streamSettings.width.intValue;
    _streamConfig.hauteur = streamSettings.height.intValue;
    _streamConfig.debit = streamSettings.bitrate.intValue;
    // Accio PC data mode, decided at each connection. Same definition (text stays
    // sharp); 60 images/s instead of 120 (a desktop does not need more, and it halves the
    // frames to send); bitrate ceiling lowered. A still desktop costs almost nothing in HEVC:
    // the ceiling only matters for video and scrolling.
    BureauSessionDataMode = [AccioAccueil bureauDataModeWanted];
    if (BureauSessionDataMode) {
        _streamConfig.imagesParSeconde = MIN(_streamConfig.imagesParSeconde, 60);
        _streamConfig.debit = MIN(_streamConfig.debit, [AccioAccueil bureauDataModeBitrate]);
        AccioTrace(AccioInfo, @"Accio PC: data mode, %d FPS, %d kb/s", _streamConfig.imagesParSeconde, _streamConfig.debit);
    }
    [[NSUserDefaults standardUserDefaults] setObject:[NSString stringWithFormat:@"%@x%@@%@", streamSettings.width, streamSettings.height, streamSettings.framerate]
                                              forKey:AccioKeySessionSize];
    BureauDiagEvent(@"prepare", @{@"app": app.name ?: @"", @"w": @(_streamConfig.largeur), @"h": @(_streamConfig.hauteur),
                                  @"fps": @(_streamConfig.imagesParSeconde), @"kbps": @(_streamConfig.debit), @"data": @(BureauSessionDataMode)});
    _streamConfig.inverserABXY = streamSettings.swapABXYButtons;
    _streamConfig.plusieursManettes = streamSettings.multiController;
    _streamConfig.audio = AccioConfigurationSon(streamSettings.audioConfig.intValue);
    _streamConfig.formatsVideo = AccioFormatsVideo(streamSettings, _streamConfig.largeur, _streamConfig.hauteur,
                                                   _streamConfig.imagesParSeconde, _streamConfig.debit);
}

// Une appli tourne déjà sur le PC : la reprendre, la fermer (puis lancer celle-ci), la masquer.
- (void)appLongClicked:(AccioApp *)app view:(UIView *)view {
    AccioTrace(AccioDebug, @"Choix pour l'appli %@", app.name);
    AccioApp *enCours = [self findRunningApp:app.host];
    BOOL memeAppli = enCours != nil && [app.id isEqualToString:enCours.id];
    NSString *message = nil;
    if (enCours != nil && !memeAppli) {
        message = [NSString stringWithFormat:@"%@ est ouverte sur le PC.", enCours.name];
    } else if (app.hidden) {
        message = @"Masquée";
    }
    UIAlertController *choix = [UIAlertController alertControllerWithTitle:app.name message:message
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    NSString *ouvrir = enCours == nil ? @"Lancer" : (memeAppli ? @"Reprendre" : @"Reprendre l'appli en cours");
    [choix addAction:[UIAlertAction actionWithTitle:ouvrir style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        AccioApp *cible = enCours ?: app;
        AccioTrace(AccioInfo, @"Ouverture de l'appli %@", cible.name);
        [self prepareToStreamApp:cible];
        [self bureauOuvrirSession];
    }]];
    if (enCours != nil) {
        NSString *fermer = memeAppli ? @"Quitter l'appli" : @"Quitter l'appli en cours et lancer";
        [choix addAction:[UIAlertAction actionWithTitle:fermer style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            AccioTrace(AccioInfo, @"Fermeture de l'appli %@", enCours.name);
            [self showLoadingFrame:^{
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                    [self bureauFermerAppliPour:app relancer:!memeAppli];
                });
            }];
        }]];
    }
    if (enCours == nil || !memeAppli || app.hidden) {
        NSString *titre = app.hidden ? @"Afficher l'appli" : @"Masquer l'appli";
        UIAlertActionStyle style = app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive;
        [choix addAction:[UIAlertAction actionWithTitle:titre style:style handler:^(UIAlertAction *action) {
            // Liste non redessinée : l'appli masquée disparaîtrait sous le doigt.
            app.hidden = !app.hidden;
            [self updateAppEntry:app forHost:app.host];
        }]];
    }
    [choix addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    // iPad : la feuille part du centre de la vue touchée.
    choix.popoverPresentationController.sourceView = view;
    choix.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2, view.bounds.size.height / 2, 1, 1);
    [[self activeViewController] presentViewController:choix animated:YES completion:nil];
}

// Hors du fil principal : le PC ferme son appli ouverte, puis la session de « app » s'ouvre si
// demandé. Un refus laisse un message.
- (void)bureauFermerAppliPour:(AccioApp *)app relancer:(BOOL)relancer {
    [_discMan suspendre:app.host];
    NSString *reply = BureauUsesNativeHost(app.host)
        ? BureauQuitNativeHost(app.host, app.host.activeAddress) : nil;
    BOOL quit = [reply isEqual:@"OK"];
    if (quit) app.host.currentGame = @"0";
    [_discMan reprendre:app.host];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!quit) {
            [self bureauAppliNonFermee:app];
        } else if (relancer) {
            [self prepareToStreamApp:app];
            [self hideLoadingFrame:^{ [self bureauOuvrirSession]; }];
        } else {
            [self hideLoadingFrame:nil];
        }
    });
}

- (void)bureauAppliNonFermee:(AccioApp *)app {
    BureauMessageCard* alert = [BureauMessageCard cardWithTitle:@"Impossible de quitter l'appli"
                                          message:@"Si l'appli a été lancée depuis un autre appareil, il faut la quitter depuis celui-ci."];
    alert.hearth = BureauFlameSession;
    [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
    [self updateAppsForHost:app.host];
    [self hideLoadingFrame:^{
        BureauPresentMessage([self activeViewController], alert, 0, BureauHapticError);
    }];
}

// Appli touchée : la session s'ouvre, sauf si une appli tourne déjà (choix d'abord).
- (void)appClicked:(AccioApp *)app view:(UIView *)view {
    AccioTrace(AccioDebug, @"Appli touchée : %@", app.name);
    if ([self findRunningApp:app.host] != nil) {
        [self appLongClicked:app view:view];
        return;
    }
    [self prepareToStreamApp:app];
    [self bureauOuvrirSession];
}

// Appli ouverte sur le PC (son jeu en cours), s'il y en a une.
- (AccioApp *)findRunningApp:(AccioHost *)host {
    NSString *enCours = host.currentGame;
    if (enCours == nil) return nil;
    for (AccioApp *app in host.appList) {
        if ([app.id isEqualToString:enCours]) return app;
    }
    return nil;
}

// Écran de session avec les paramètres préparés ; il naît de la flamme de ce PC et y retourne.
- (void)bureauOuvrirSession {
    AccioEcranSession *session = [[AccioEcranSession alloc] init];
    session.streamConfig = _streamConfig;
    _bureauSessionHostUUID = _selectedHost.uuid;
    [self.navigationController pushViewController:session animated:YES];
}

- (void)showLoadingFrame:(void (^)(void))completion {
    [_voile montrer:completion];
}

- (void)hideLoadingFrame:(void (^)(void))completion {
    [self bureauBarreActive:YES];
    [_voile cacher:completion];
}

// Boutons de la barre (cachée sur « Mes PC ») inactifs pendant une attente.
- (void)bureauBarreActive:(BOOL)active {
    UINavigationItem *haut = self.navigationController.navigationBar.topItem;
    haut.rightBarButtonItem.enabled = active;
    haut.leftBarButtonItem.enabled = active;
}

// La liste gère elle-même les zones sûres : aucun retrait ajouté, aucun décalage de côté.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    self.collectionView.contentInset = UIEdgeInsetsZero;
    if (self.collectionView.contentOffset.x != 0) {
        self.collectionView.contentOffset = CGPointMake(0, self.collectionView.contentOffset.y);
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    BureauMainFrame = self;
    BureauFrontSince = CACurrentMediaTime();
    self.navigationController.delegate = self;
    // Réglages : la roue dentée de la barre (cachée), placée par bureauSetupList.
    _settingsButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
                                                       style:UIBarButtonItemStylePlain target:nil action:nil];
    _settingsButton.accessibilityLabel = @"Réglages";
    // Accio PC: the gradient runs under the (transparent) navigation bar too
    self.extendedLayoutIncludesOpaqueBars = YES;
    self.edgesForExtendedLayout = UIRectEdgeAll;
    self.navigationController.navigationBar.translucent = YES;

    // Accio PC: in-app Tailscale status (green: connected, orange: login needed)
    _bureauTailscaleItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"network"]
                                                            style:UIBarButtonItemStylePlain
                                                           target:self
                                                           action:@selector(bureauShowTailscale)];
    _bureauTailscaleItem.accessibilityLabel = @"Accès à distance";
    NSArray *rightItems = self.navigationItem.rightBarButtonItems ?: @[];
    self.navigationItem.rightBarButtonItems = [rightItems arrayByAddingObject:_bureauTailscaleItem];
    _bureauTailscaleTimer = [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(bureauPollTailscale) userInfo:nil repeats:YES];
    [self bureauPollTailscale];
    _voile = [[AccioVoile alloc] init];
    [AccioIdentite preparer];
    if (hostList == nil) {
        hostList = [[NSMutableSet alloc] init];
    }
    UICollectionView *liste = self.collectionView;
    liste.delaysContentTouches = NO;
    liste.allowsMultipleSelection = NO;
    liste.multipleTouchEnabled = NO;
    [self retrieveSavedHosts];
    _discMan = [[AccioDecouverte alloc] initAvecPCs:hostList.allObjects delegue:self];
    [self bureauSetupList];
    if (hostList.count == 1) {
        // Fetches the app list in the background (no screen change on iOS): one tap connects
        [self hostClicked:hostList.anyObject view:nil];
    } else {
        [self updateTitle];
    }
}


// Premier plan retrouvé ou session finie : recherche relancée de zéro (les PC oubliés entre-temps
// reviennent) et applis du PC choisi redemandées.
- (void)beginForegroundRefresh {
    if (_background) return;
    [self updateHosts];
    [_discMan oublierVoisinage];
    [_discMan demarrer];
    AccioHost *pc = _selectedHost;
    if (pc != nil && pc.pairState == PairStatePaired) {
        [self hostClicked:pc view:nil];
    }
}

// Raccourci de l'écran d'accueil en attente.
- (void)handlePendingShortcutAction {
    AccioAppli *appli = (AccioAppli *)UIApplication.sharedApplication.delegate;
    NSString *demande = appli.pcUuidToLoad;
    if (demande == nil) return;
    appli.pcUuidToLoad = nil;
    AccioHost *pc = [self bureauPCDuRaccourci:demande];
    void (^reponse)(BOOL) = appli.shortcutCompletionHandler;
    appli.shortcutCompletionHandler = nil;
    if (reponse != nil) reponse(pc != nil);
    // Accio PC: the home-screen shortcut connects straight to the PC
    // (running app, otherwise "Desktop"), instead of only opening its app list
    if (pc != nil) {
        _bureauAutoLaunchUntil = [NSDate dateWithTimeIntervalSinceNow:60];
        [self hostClicked:pc view:nil];
    }
}

// PC d'un raccourci : son identifiant ; « * » (« Bureau du PC ») : le dernier utilisé, sinon le
// premier associé ou qui a des applis.
- (AccioHost *)bureauPCDuRaccourci:(NSString *)demande {
    BOOL dernier = [demande isEqualToString:@"*"];
    NSString *cle = dernier ? [NSUserDefaults.standardUserDefaults stringForKey:AccioKeyLastHost] : demande;
    @synchronized (hostList) {
        for (AccioHost *pc in hostList) {
            if (cle != nil && [pc.uuid isEqualToString:cle]) return pc;
        }
        if (dernier) {
            for (AccioHost *pc in hostList) {
                if (pc.pairState == PairStatePaired || pc.appList.count > 0) return pc;
            }
        }
    }
    return nil;
}

#pragma mark Accio PC: in-app Tailscale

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
    // WireGuard session protocol with the PC: hybrid post-quantum or classical (reported only)
    if ([ts[@"wg"] isKindOfClass:[NSString class]] && [ts[@"wg"] length] > 0 && ![ts[@"wg"] isEqual:_bureauTailscale[@"wg"]]) {
        BureauDiagEvent(@"ts_wg", @{@"p": ts[@"wg"]});
    }
    if (![ts[@"state"] isEqual:_bureauTailscale[@"state"]] || ![ts[@"forwarding"] isEqual:_bureauTailscale[@"forwarding"]] ||
        ![ts[@"target"] isEqual:_bureauTailscale[@"target"]] || ![ts[@"paused"] isEqual:_bureauTailscale[@"paused"]] ||
        ![ts[@"account"] isEqual:_bureauTailscale[@"account"]]) {
        BureauDiagEvent(@"ts", @{@"s": ts[@"state"] ?: @"", @"f": ts[@"forwarding"] ?: @NO, @"pc": ts[@"targetName"] ?: @"",
                                 @"pause": ts[@"paused"] ?: @NO});
        // The settings sheet, if open, shows it
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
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
        [AccioAccueil bureauShowDone:[NSString stringWithFormat:@"Prolongé jusqu'au %@", BureauExpiryDate(expiry)]];
    }
    // Signed in on the page of Tailscale: it closes by itself, the fire of the page catches
    if (_bureauAuthSession != nil && !_bureauRenewing && [ts[@"state"] isEqual:@"Running"]) {
        ASWebAuthenticationSession *session = _bureauAuthSession;
        _bureauAuthSession = nil;
        [session cancel];
        BureauHaptic(BureauHapticSuccess);
        BureauDiagEvent(@"ts_login_ok", nil);
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
    }
    [self bureauCheckRemoteGoal];
    [self bureauMaybeRemindRenewal];
    [AccioRoutes bureauSetRelayUp:[ts[@"forwarding"] boolValue]];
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
            AccioTrace(AccioInfo, @"Accio PC: Tailscale relay up, refreshing PCs");
            [_discMan arreter];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!self->_background) {
                    [self->_discMan oublierVoisinage];
                    [self->_discMan demarrer];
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
        ![[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyRemoteAsked] &&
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

// Each paired PC's addresses on its home network: its own answer there (the PC's local
// address), or its endpoints seen by Tailscale while the relay reaches it. With Tailscale paused,
// off or starting, the search finds it there when the iPhone is on that network (AccioRoutes).
// Its Tailscale address is kept too: the list knows which PC the relay reaches.
- (void)bureauLearnLanAddresses {
    NSDictionary *ts = _bureauTailscale ?: @{};
    NSString *target = [ts[@"target"] isKindOfClass:[NSString class]] ? ts[@"target"] : @"";
    NSArray *endpoints = [ts[@"lan"] isKindOfClass:[NSArray class]] ? ts[@"lan"] : @[];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *lan = [[defaults dictionaryForKey:AccioKeyLanIPs] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *tailnet = [[defaults dictionaryForKey:AccioKeyTailnetIP] mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL changed = NO;
    NSArray *hosts;
    @synchronized (hostList) {
        hosts = [hostList allObjects];
    }
    for (AccioHost *h in hosts) {
        if (h.uuid.length == 0 || !(h.pairState == PairStatePaired || h.serverCert != nil)) {
            continue;
        }
        NSArray *old = [lan[h.uuid] isKindOfClass:[NSArray class]] ? lan[h.uuid] : @[];
        NSMutableArray *ips = [old mutableCopy];
        for (NSString *a in @[h.localAddress ?: @"", h.activeAddress ?: @"", h.address ?: @""]) {
            if (a.length == 0) {
                continue;
            }
            NSString *ip = [AccioAdresse hote:a];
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
        NSString *tailnetIP = [h usesNativeTransport] ? [AccioRoutes bureauNativeTailnetAddressForHost:h] : tailnet[h.uuid];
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
        [defaults setObject:lan forKey:AccioKeyLanIPs];
        [defaults setObject:tailnet forKey:AccioKeyTailnetIP];
    }
}

// Paired PCs get the relay address 127.0.0.1:<their HTTP port>; their
// other addresses stay, so the Tailscale app (VPN) or the home network still work as well.
- (void)bureauUseRelayAddress {
    @synchronized (hostList) {
        for (AccioHost *host in hostList) {
            // Only PCs already paired with this phone; port = the PC's HTTP port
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
            AccioTrace(AccioInfo, @"Accio PC: %@ reachable through the in-app Tailscale relay", host.name);
            host.address = hostRelay;
            [AccioStore.shared saveHost:host];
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
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
    // A few seconds while Tailscale prepares the link: the page says it; elsewhere, the waiting box
    UIView *busy = [self bureauRemotePageShown] ? nil : [AccioAccueil bureauShowBusy:@"Ouverture de la connexion…"];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char *raw = MBTailscaleLogin();
        NSString *url = raw != NULL ? [NSString stringWithUTF8String:raw] : @"";
        free(raw);
        dispatch_async(dispatch_get_main_queue(), ^{
            [AccioAccueil bureauHideBusy:busy then:^{
                self->_bureauLoginStarting = NO;
                NSURL *link = url.length > 0 ? [NSURL URLWithString:url] : nil;
                if (link == nil) {
                    // Already connected, or no link: the page shows the state
                    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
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
            AccioAccueil *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            strongSelf->_bureauAuthSession = nil;
            if (strongSelf->_bureauRenewing) {
                // Given up while extending: the reminder comes back at its time
                BureauDiagEvent(@"ts_renew_cancel", nil);
                [strongSelf bureauRenewEnded];
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
        });
    }];
    session.presentationContextProvider = self;
    session.prefersEphemeralWebBrowserSession = NO;
    _bureauAuthSession = session;
    if (![session start]) {
        // Never seen: then Safari, the way of the builds before 0.8.0 (said in the journal)
        _bureauAuthSession = nil;
        AccioTrace(AccioAlerte, @"Accio PC: in-app Tailscale sign-in did not start, opening Safari");
        BureauDiagEvent(@"ts_login_safari", nil);
        if (_bureauRenewing) {
            [self bureauRenewEnded];
        }
        [[UIApplication sharedApplication] openURL:link options:@{} completionHandler:nil];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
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
    UIView *busy = [AccioAccueil bureauShowBusy:@"Ouverture de Tailscale…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL probed = paused && MBTailscaleProbe(1) == 1;
        char *raw = MBTailscaleRenew();
        NSString *url = raw != NULL ? [NSString stringWithUTF8String:raw] : @"";
        free(raw);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_bureauRenewProbe = probed;
            [AccioAccueil bureauHideBusy:busy then:^{
                NSURL *link = url.length > 0 ? [NSURL URLWithString:url] : nil;
                if (link == nil) {
                    self->_bureauRenewFrom = 0;
                    [self bureauRenewEnded];
                    BureauDiagEvent(@"ts_renew_fail", nil);
                    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Prolongation impossible"
                                                                       message:@"Tailscale ne répond pas. Vérifiez votre connexion Internet, puis réessayez."];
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
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
}

// The last 14 days of this iPhone's login: said when "Mes PC" shows (never in a session, never over
// another window), every 3 days, then every day for the last 3. The PC's own end is not reminded
// here: the PC companion will extend it (AGENTS.md of the phone, "Prolonger").
static NSString *const BUREAU_RENEW_REMINDED_KEY = AccioKeyRenewRemindedAt;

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
    BureauMessageCard *card = [BureauMessageCard cardWithTitle:[NSString stringWithFormat:@"Fin de l’accès à distance %@", when]
                                                       message:@"Après cette date, seules les connexions sur le même réseau resteront disponibles."];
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
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioKeyRemoteAsked];
    if ([self bureauRemotePageShown]) {
        return;
    }
    BureauRemoteViewController *page = [[BureauRemoteViewController alloc] init];
    page.bureauAlone = YES;
    page.bureauFirstLaunch = BureauRemoteStateNow() == BureauRemoteSetup;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.presentationController.delegate = self;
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
    _bureauModeRevealPending = NO;
    _bureauModeTipGoal = nil;
    BureauRemoteGoal = goal;
    BureauRemoteOnlineBefore = [self bureauOnlineCount];
    BureauRemoteGoalSince = CACurrentMediaTime();
    [self bureauHoldOtherRowsExcept:nil];
    if (![self bureauSettingsShown] && _bureauRemoteBusy == nil) {
        NSString *text = [goal isEqualToString:@"on"] ? @"Réactivation…" : ([goal isEqualToString:@"off"] ? @"Mise en pause…" : @"Déconnexion du compte…");
        _bureauRemoteBusy = [AccioAccueil bureauShowBusy:text];
    }
    [_bureauRemoteFastPoll invalidate];
    if (![goal isEqualToString:@"logout"]) {
        // Même sans réponse valide du pont, la liste ne doit jamais rester figée.
        CFTimeInterval debut = BureauRemoteGoalSince;
        __weak typeof(self) weakSelf = self;
        BureauAfter(15, ^{
            if (BureauRemoteGoal && BureauRemoteGoalSince == debut) [weakSelf bureauEndRemoteGoal:NO];
        });
        _bureauRemoteFastPoll = [NSTimer scheduledTimerWithTimeInterval:0.3 target:self selector:@selector(bureauPollTailscale) userInfo:nil repeats:YES];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
}

// PCs shown online or in session (the diagnostic compares it around a change of "Accès partout")
- (NSUInteger)bureauOnlineCount {
    NSUInteger n = 0;
    for (AccioHost *h in _bureauHostRows) {
        if (h.state == StateOnline) n++;
    }
    return n;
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
    BOOL actif = BureauRemoteReady(_bureauTailscale);
    BOOL done = [goal isEqualToString:@"on"]
        ? (!paused && (actif || [state isEqualToString:@"NeedsLogin"]))
        : (paused && ![state isEqualToString:@"Running"]);
    if (done || CACurrentMediaTime() - BureauRemoteGoalSince > 15) {
        [self bureauEndRemoteGoal:done];
    }
}

- (void)bureauEndRemoteGoal:(BOOL)confirmed {
    NSString *goal = BureauRemoteGoal;
    NSString *goalWord = [goal isEqualToString:@"on"] ? @"actif" : @"pause";
    if (!confirmed) {
        BureauDiagAnomaly(@"remote_stuck", [NSString stringWithFormat:@"Accès partout : passage en « %@ » non confirmé après 15 s.", goalWord]);
    }
    // 5 s later, the PCs online before should still be: else the switch lost them
    NSUInteger before = BureauRemoteOnlineBefore;
    __weak typeof(self) weakSelfLost = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSUInteger now = [weakSelfLost bureauOnlineCount];
        if (weakSelfLost != nil && now < before) {
            BureauDiagAnomaly(@"remote_lost", [NSString stringWithFormat:@"Accès partout passé en « %@ » : %lu PC en ligne au lieu de %lu, 5 s après.",
                                                goalWord, (unsigned long)now, (unsigned long)before]);
        }
    });
    BureauDiagEvent(@"remote_done", @{@"goal": BureauRemoteGoal ?: @"", @"ok": @(confirmed),
                                      @"ms": @(round((CACurrentMediaTime() - BureauRemoteGoalSince) * 1000))});
    BureauRemoteGoal = nil;
    [_bureauRemoteFastPoll invalidate];
    _bureauRemoteFastPoll = nil;
    [AccioAccueil bureauHideBusy:_bureauRemoteBusy];
    _bureauRemoteBusy = nil;
    // The paths to the PCs change: none of them is shown off for a search that fails meanwhile
    for (AccioHost *h in _bureauHostRows) {
        if (h.state == StateOnline) {
            BureauNoteAlive(BureauHostKey(h));
        }
    }
    // The list shows the new state in front of the person: the walls fall or rise (not quietly),
    // then the bubble of a hearth opens by itself and says what they mean. Changed from the
    // settings sheet: the cards wait for it to close.
    _bureauModeTipGoal = confirmed ? goal : nil;
    if ([self bureauSettingsShown] || self.view.window == nil) {
        _bureauHoldGeneration++;   // the timed release of the hold waits as well
        _bureauModeRevealPending = YES;
    } else {
        [self bureauRevealModeChange];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)controller {
    [self bureauSettingsClosed];
}

- (void)bureauSettingsClosed {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_bureauModeRevealPending && self.view.window && ![self bureauSettingsShown]) {
            [self bureauRevealModeChange];
        }
    });
}

- (void)bureauRevealModeChange {
    _bureauModeRevealPending = NO;
    _bureauHoldGeneration++;
    [_bureauQuietRows minusSet:[NSSet setWithArray:_bureauHeldRows.allKeys ?: @[]]];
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
    NSMutableArray<AccioHost *> *hosts = [NSMutableArray array];
    BureauCardModel *lead = _bureauHeroKey != nil ? _bureauModels[_bureauHeroKey] : nil;
    if (lead.host != nil) {
        [hosts addObject:lead.host];
    }
    [hosts addObjectsFromArray:_bureauHostRows];
    for (AccioHost *h in hosts) {
        NSString *key = BureauHostKey(h);
        BureauCardModel *m = _bureauModels[key];
        if (!BureauHostIsPaired(h) || m == nil || m.reach == BureauReachUnknown || [self bureauCardForKey:key] == nil) {
            continue;
        }
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioKeyWallTipShown];
        [self bureauShowTipForKey:key automatic:YES];
        return;
    }
}

- (void)bureauConfirmTailscaleLogout {
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"Se déconnecter de Tailscale ?"
                                                                    message:@"Seules les connexions sur le même réseau resteront possibles jusqu’à votre prochaine connexion à Tailscale."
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

#pragma mark Accio PC: data mode


// Watches the network: mobile data or a phone hotspot ("expensive"), or iOS Low Data Mode
// ("constrained"). Back on an ordinary Wi-Fi, a "mode off" choice is forgotten, so the
// mode is on again next time on mobile data.
+ (void)bureauStartNetworkWatch {
    static nw_path_monitor_t monitor;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [self bureauStartMobileDataRescue];
        monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(monitor, dispatch_get_main_queue());
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            BOOL expensive = nw_path_is_expensive(path);
            BOOL constrained = nw_path_is_constrained(path);
            BureauPathWifi = nw_path_uses_interface_type(path, nw_interface_type_wifi);
            BureauPathCell = nw_path_uses_interface_type(path, nw_interface_type_cellular);
            [self bureauPathChanged:path];
            if (nw_path_get_status(path) == nw_path_status_satisfied) [AccioAccueil bureauReprendreRapports];
            BureauDiagEvent(@"net", @{@"ok": @(nw_path_get_status(path) == nw_path_status_satisfied), @"exp": @(expensive),
                                      @"con": @(constrained), @"wifi": @(BureauPathWifi), @"cell": @(BureauPathCell)});
            BOOL wasMobile = BureauPathExpensive || BureauPathConstrained;
            BOOL known = BureauPathKnown;
            BureauPathExpensive = expensive;
            BureauPathConstrained = constrained;
            BureauPathKnown = YES;
            if (!expensive && !constrained && [AccioAccueil bureauDataModeChoice] < 0) {
                [AccioAccueil bureauSetDataModeChoice:0];
            }
            if (known && wasMobile != (expensive || constrained)) {
                [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyNetworkCostChanged object:nil];
            }
        });
        nw_path_monitor_start(monitor);
        [AccioAccueil bureauWatchAnomalies];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            [AccioAccueil bureauReprendreRapports];
        }];
    });
}

#pragma mark Accio PC: mobile data when a Wi-Fi blocks Tailscale

// A Wi-Fi that lets the phone online but blocks Tailscale (filtered school, company or hotel
// network) left "Accès partout" starting for as long as the phone stayed on it: 37 s on
// 2026-12-10, until Wi-Fi was turned off by hand. On a Wi-Fi, Tailscale has 6 s to start (2 s
// on an open network), or 8 s to reach the PC again when it reached it before the change. Then,
// if mobile data is up, Tailscale's sockets are bound to it (IP_BOUND_IF, the way Tailscale's
// own Apple apps follow the path iOS chooses) while everything else stays on the Wi-Fi. A new
// network gives the Wi-Fi a fresh try. The session then counts as mobile data (data mode).
static NSString *BureauMainInterface, *BureauCellInterface;
static CFTimeInterval BureauWifiTrialSince;
static BOOL BureauWifiTrialHadPC, BureauInterfaceTold;
static CFTimeInterval BureauPCLostSince;

static NSString *BureauFirstInterface(nw_path_t path) {
    __block NSString *name = nil;
    nw_path_enumerate_interfaces(path, ^bool(nw_interface_t interface) {
        name = [NSString stringWithUTF8String:nw_interface_get_name(interface)];
        return false;
    });
    return name;
}

static void BureauTellTailscaleInterface(NSString *name) {
    if (name.length == 0) {
        return;
    }
    BureauInterfaceTold = YES;
    NSString *copy = [name copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MBTailscaleUseInterface(copy.UTF8String);
    });
}

+ (void)bureauSetViaMobileData:(BOOL)on {
    if (on == BureauViaCellulaire) {
        return;
    }
    BOOL wasMobile = [self bureauOnMobileData];
    BureauViaCellulaire = on;
    BureauDiagEvent(@"ts_cell", @{@"on": @(on)});
    BureauTellTailscaleInterface(on ? BureauCellInterface : BureauMainInterface);
    if (wasMobile != [self bureauOnMobileData]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyNetworkCostChanged object:nil];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRemoteChanged object:nil];
}

// The interface and its gateways: another Wi-Fi keeps the name en0, not its gateway.
static NSString *BureauNetworkKey(nw_path_t path, NSString *interface) {
    NSMutableString *key = [NSMutableString stringWithString:interface ?: @"-"];
    nw_path_enumerate_gateways(path, ^bool(nw_endpoint_t gateway) {
        char *address = nw_endpoint_copy_address_string(gateway);
        if (address != NULL) {
            [key appendFormat:@" %s", address];
            free(address);
        }
        return true;
    });
    return key;
}

+ (void)bureauPathChanged:(nw_path_t)path {
    static NSString *lastKey;
    NSString *main = BureauFirstInterface(path);
    NSString *key = BureauNetworkKey(path, main);
    BureauMainInterface = main;
    if ([key isEqualToString:lastKey]) {
        return;
    }
    lastKey = key;
    // A new network: the Wi-Fi gets its own try again
    NSDictionary *ts = [AccioAccueil bureauTailscaleStatus];
    BureauWifiTrialHadPC = [ts[@"forwarding"] boolValue];
    BureauWifiTrialSince = BureauPathWifi ? CACurrentMediaTime() : 0;
    BureauPCLostSince = 0;
    if (BureauViaCellulaire) {
        [self bureauSetViaMobileData:NO];
    } else if (BureauInterfaceTold) {
        BureauTellTailscaleInterface(main);
    }
}

+ (NSDictionary *)bureauTailscaleStatus {
    char *raw = MBTailscaleStatus();
    if (raw == NULL) {
        return @{};
    }
    NSDictionary *ts = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:raw length:strlen(raw)] options:0 error:nil];
    free(raw);
    return [ts isKindOfClass:[NSDictionary class]] ? ts : @{};
}

+ (void)bureauStartMobileDataRescue {
    static nw_path_monitor_t cellular;
    static dispatch_source_t timer;
    cellular = nw_path_monitor_create_with_type(nw_interface_type_cellular);
    nw_path_monitor_set_queue(cellular, dispatch_get_main_queue());
    nw_path_monitor_set_update_handler(cellular, ^(nw_path_t path) {
        BureauCellInterface = nw_path_get_status(path) == nw_path_status_satisfied ? BureauFirstInterface(path) : nil;
        if (BureauCellInterface == nil && BureauViaCellulaire) {
            [self bureauSetViaMobileData:NO];
        }
    });
    nw_path_monitor_start(cellular);
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(timer, ^{
        if (BureauWifiTrialSince <= 0 || BureauViaCellulaire || !BureauPathWifi || BureauCellInterface == nil) {
            return;
        }
        NSDictionary *ts = [self bureauTailscaleStatus];
        if ([ts[@"paused"] boolValue] || [ts[@"state"] isEqual:@"NeedsLogin"] || [ts[@"state"] isEqual:@"Stopped"]) {
            return;
        }
        CFTimeInterval now = CACurrentMediaTime();
        BOOL running = [ts[@"state"] isEqual:@"Running"];
        BOOL reaches = [ts[@"forwarding"] boolValue];
        if (running && reaches) {
            // The Wi-Fi works: no more watching until the next network
            BureauWifiTrialSince = 0;
            return;
        }
        BOOL blocked = !running && now - BureauWifiTrialSince >= 6;
        if (running && BureauWifiTrialHadPC) {
            if (BureauPCLostSince <= 0) {
                BureauPCLostSince = now;
            }
            blocked = now - MAX(BureauPCLostSince, BureauWifiTrialSince) >= 8;
        } else if (running) {
            // Running, but no PC known to reach: nothing tells a blocked Wi-Fi from a PC that is off
            BureauWifiTrialSince = 0;
            return;
        }
        if (blocked) {
            BureauWifiTrialSince = 0;
            [self bureauSetViaMobileData:YES];
        }
    });
    dispatch_resume(timer);
}

+ (BOOL)bureauOnMobileData {
    return BureauPathExpensive || BureauPathConstrained || BureauViaCellulaire;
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

#pragma mark Accio PC: close the PC session from the home screen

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
    CAShapeLayer *check = BureauVectorLayer();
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

static BOOL BureauUsesNativeHost(AccioHost *host) {
    return [host usesNativeTransport];
}

// Only an authenticated historical reply permits the old transport after a rollback.
static NSString *BureauQuitNativeHost(AccioHost *host, NSString *address) {
    if (!address.length) return nil;
    unsigned short base = [AccioAdresse port:address];
    if (base <= 3) return nil;
    NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
    NSString *reply = BureauHelperRequest([AccioAdresse hote:address],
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
    NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyLastHost];
    AccioHost *host = nil;
    for (AccioHost *h in [AccioStore.shared hosts]) {
        if ((uuid != nil && [h.uuid isEqualToString:uuid]) || (uuid == nil && h.pairState == PairStatePaired)) {
            host = h;
            break;
        }
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Same order as the search: the relay while it reaches the PC, its home-network address
        // when the iPhone is on that network (first with Tailscale paused or off), then the others
        NSArray *addresses = [AccioRoutes bureauControlAddressesForHost:host];
        BOOL native = BureauUsesNativeHost(host);
        BOOL answered = NO, closed = NO;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:25];
        while (host != nil && native && !answered && [deadline timeIntervalSinceNow] > 0) {
            for (NSString *address in addresses) {
                host.activeAddress = address;
                NSString *reply = BureauQuitNativeHost(host, address);
                if ([reply isEqual:@"OK"] || [reply isEqual:@"ERREUR"]) {
                    answered = YES;
                    closed = [reply isEqual:@"OK"];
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
                [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeySessionClosed object:nil];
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
    NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyLastHost];
    BureauNoteAlive(uuid);
}

// L’hôte a déjà confirmé la fermeture. Ne pas lui envoyer une seconde commande.
+ (void)bureauSessionEndedByPC {
    AccioAccueil *list = BureauMainFrame;
    NSString *uuid = list ? list->_bureauSessionHostUUID : nil;
    [self bureauUpdateQuitShortcut:NO];
    BureauAfterLanding(^{
        if (!list || list.navigationController.topViewController != list) return;
        if (uuid.length > 0) {
            [self bureauMarkSessionClosed:uuid];
            [BureauMainFrame bureauReloadList];
        }
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            BureauHaptic(BureauHapticSuccess);
            BureauDiagEvent(@"quit_host_feedback", nil);
        }
    });
}

+ (void)bureauMarkSessionClosed:(NSString *)uuid {
    @synchronized (hostList) {
        for (AccioHost *h in hostList) {
            if ([h.uuid isEqualToString:uuid]) h.currentGame = @"0";
        }
    }
}

+ (void)bureauCloseSessionOnPC {
    NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyLastHost];
    AccioAccueil *list = BureauMainFrame;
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
                    [self bureauMarkSessionClosed:uuid];
                }
                BureauHaptic(BureauHapticSuccess);
                [BureauMainFrame bureauReloadList];
                return;
            }
            [BureauMainFrame bureauReloadList];
            BureauMessageCard *alert = [BureauMessageCard cardWithTitle:@"PC injoignable"
                message:@"La diffusion est arrêtée. Le PC n’a pas confirmé la fermeture de la session. Une fois la connexion rétablie, choisissez « Déconnecter le PC » dans son menu."];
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
    [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyStopStreamForQuit object:nil];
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
                              : @"Vérifiez que le PC est allumé et connecté. À distance, vérifiez aussi « Accès partout » sur les deux appareils.")];
        [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
        // The fire said it (haptic with it); the words come once it is out
        BureauPresentMessage([self bureauTopViewController], alert, BureauMotionAfterFireOut, BureauHapticNone);
    }];
}

#pragma mark Accio PC: native PC list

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
    BureauDegrade *ground = (BureauDegrade *)_bureauGround.layer;
    ground.type = kCAGradientLayerRadial;
    ground.startPoint = CGPointMake(0.5, 0.3);
    ground.endPoint = CGPointMake(1.15, 1.0);
    cv.backgroundView = _bureauGround;
    cv.backgroundColor = BureauPageGround();
    BureauApplyAppearance();
    _bureauHeroKey = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyHero];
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
        return @"À associer";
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
        BureauEmptyCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"BureauEmpty" forIndexPath:indexPath];
        __weak typeof(self) weakSelf = self;
        cell.scan = ^{ [weakSelf bureauShowScanner]; };
        cell.manual = ^{
            AccioAccueil *me = weakSelf;
            if (!me || me.presentedViewController) return;
            me->_bureauManualCandidate = nil;
            [me bureauAskManualCode:nil];
        };
        cell.recover = ^{ [weakSelf bureauShowRecovery]; };
        cell.address = ^{ [weakSelf bureauAddHostWithAddress:nil]; };
        return cell;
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

#pragma mark Accio PC: the PC in the lead (0.11.0-alpha, "Le foyer")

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
// Otherwise: the PC kept in the lead (⋯ › Garder en tête); an open session (the most recent if
// two); the last used PC if it answers, else another paired PC that answers
// (whether reached locally or through "Accès partout"); the last used, even off; with no paired PC,
// the first one found, to pair it
- (NSString *)bureauChooseHero:(NSDictionary<NSString *, BureauCardModel *> *)models hosts:(NSArray<AccioHost *> *)hosts {
    BureauCardModel *selected = _bureauSessionHeroKey ? models[_bureauSessionHeroKey] : nil;
    if (selected && BureauHostIsPaired(selected.host)) {
        return _bureauSessionHeroKey;
    }
    _bureauSessionHeroKey = nil;
    if (models.count == 0) {
        return nil;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *usedAt = [defaults dictionaryForKey:AccioKeyUsedAt] ?: @{};
    NSString *last = [defaults stringForKey:AccioKeyLastHost];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (AccioHost *h in hosts) {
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
    // "Garder en tête" is an explicit choice: it outranks a session left open on another PC.
    NSString *pinned = [defaults stringForKey:AccioKeyPinned];
    if (pinned != nil && models[pinned] != nil && BureauHostIsPaired(models[pinned].host)) {
        return pinned;
    }
    for (NSString *key in byUse) {
        BureauCardModel *m = models[key];
        if (BureauHostIsPaired(m.host) && m.flame == BureauFlameSession) {
            return key;
        }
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
    BureauDegrade *pageGround = (BureauDegrade *)_bureauGround.layer;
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
    BureauDegrade *gradient = (BureauDegrade *)_bureauAddFade.layer;
    gradient.colors = @[(id)[ground colorWithAlphaComponent:0].CGColor, (id)ground.CGColor];
    if (_bureauGround != nil) {
        BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
        // oklch(0.23 0.012 158) #18201C in the dark, a breath lighter than the list grey in the light
        UIColor *middle = dark ? BureauSRGB(0.0941, 0.1255, 0.1098) : BureauSRGB(0.9686, 0.9725, 0.9686);
        ((BureauDegrade *)_bureauGround.layer).colors = @[(id)middle.CGColor, (id)ground.CGColor];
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
    CGFloat room = _bureauAddBar.hidden ? 0 : 20 + button + 4 + 12;
    if (fabs(cv.contentInset.bottom - room) > 0.5) {
        cv.contentInset = UIEdgeInsetsMake(cv.contentInset.top, 0, room, 0);
        cv.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, MAX(0, room - 12), 0);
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

#pragma mark Accio PC: pull to refresh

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
    [_discMan arreter];
    [_discMan oublierVoisinage];
    [_discMan demarrer];
    [_bureauRefreshTimer invalidate];
    _bureauRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(bureauRefreshTick) userInfo:nil repeats:YES];
}

- (void)bureauRefreshTick {
    NSTimeInterval elapsed = [NSProcessInfo processInfo].systemUptime - _bureauRefreshStart;
    BOOL all = YES;
    for (AccioHost *h in _bureauHostRows) {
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
    nav.presentationController.delegate = self;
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
    if ([what hasPrefix:@"secours-"]) {
        __weak typeof(self) weakSelf = self;
        BureauAfter(1.0, ^{ [weakSelf bureauCaptureSecours:what]; });
        return;
    }
    NSArray<NSString *> *names = @[@"PC Bureau", @"PC Salon", @"PC portable", @"Mini PC du grenier"];
    NSMutableArray<AccioHost *> *hosts = [NSMutableArray array];
    for (NSUInteger i = 0; i < names.count; i++) {
        AccioHost *host = [[AccioHost alloc] init];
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
        if ([what isEqualToString:@"premier"]) return;
        if ([what isEqualToString:@"manuel"]) {
            [weakSelf bureauAskManualCode:nil];
            return;
        }
        if ([what isEqualToString:@"camera-refusee"]) {
            [weakSelf bureauShowScanner];
            return;
        }
        if ([what isEqualToString:@"associe"] || [what isEqualToString:@"associe-hors-ligne"]) {
            [weakSelf bureauProposerConnexion:hosts[1] pret:[what isEqualToString:@"associe"]];
            return;
        }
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
    for (AccioHost *h in _bureauHostRows) {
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
    // Une activation a son propre délai de confirmation. Ne jamais libérer
    // silencieusement les foyers avant le retour de la feuille de réglages.
    if (!BureauRemoteGoal) [self bureauReleaseRowsAfter:12];
    else ++_bureauHoldGeneration;
}

// Lets the held cards go after `delay` (the latest call wins); what changed meanwhile shows quietly
- (void)bureauReleaseRowsAfter:(NSTimeInterval)delay {
    if (_bureauHeldRows == nil) {
        return;
    }
    NSUInteger generation = ++_bureauHoldGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AccioAccueil *strongSelf = weakSelf;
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

- (BOOL)bureauHostIsClosing:(AccioHost *)h {
    return BureauClosingHostUUID != nil && [h.uuid isEqualToString:BureauClosingHostUUID];
}

- (BOOL)bureauHostIsWaking:(AccioHost *)h {
    NSDate *until = h.uuid != nil ? _bureauWakeUntil[h.uuid] : nil;
    return until != nil && [until timeIntervalSinceNow] > 0;
}

// "Réveiller": the card says "Réveil…" and its ember is blown on until the PC answers (90 s at most)
- (void)bureauStartWaking:(AccioHost *)host {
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

- (void)bureauWakeHost:(AccioHost *)host {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [AccioReveil reveiller:host];
    });
    BureauHaptic(BureauHapticTap);
    BureauDiagEvent(@"wake", @{@"pc": host.name ?: @""});
    [self bureauStartWaking:host];
}

- (BOOL)bureauSessionOpen:(AccioHost *)host {
    return host.currentGame.length > 0 && ![host.currentGame isEqualToString:@"0"];
}

static BOOL BureauHostIsPaired(AccioHost *host) {
    return host.pairState == PairStatePaired || host.serverCert != nil;
}

static BOOL BureauHostCanWake(AccioHost *host) {
    return host.mac != nil && ![host.mac isEqualToString:@"00:00:00:00:00:00"];
}

// Waiting to connect to this PC (it has not answered yet, or its apps are being fetched)
- (BOOL)bureauHostIsPending:(AccioHost *)host {
    return host != nil && _selectedHost != nil && [BureauHostKey(host) isEqualToString:BureauHostKey(_selectedHost)]
        && _bureauAutoLaunchUntil != nil && [_bureauAutoLaunchUntil timeIntervalSinceNow] > 0;
}

#pragma mark Accio PC: reachable everywhere or on the same network only

// Native PCs each own a relay; only historical profiles use the global destination.
- (BOOL)bureauHostIsRelayTarget:(AccioHost *)host strict:(BOOL)strict {
    if ([host usesNativeTransport]) return MBTailscaleNativeReady(host.uuid.UTF8String) == 1;
    NSString *target = [_bureauTailscale[@"target"] isKindOfClass:[NSString class]] ? _bureauTailscale[@"target"] : @"";
    NSString *knownTailnet = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:AccioKeyTailnetIP][host.uuid] : nil;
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
    for (AccioHost *h in _bureauHostRows) {
        if (BureauHostIsPaired(h)) {
            paired++;
        }
    }
    return paired == 1;
}

- (NSString *)bureauRelayPCName {
    for (AccioHost *h in _bureauHostRows) {
        if (BureauHostIsPaired(h) && [self bureauHostIsRelayTarget:h strict:YES]) {
            return BureauDisplayName(h);
        }
    }
    NSString *name = [_bureauTailscale[@"targetName"] isKindOfClass:[NSString class]] ? _bureauTailscale[@"targetName"] : @"";
    return name.length > 0 ? name : @"un autre PC";
}

+ (NSArray<AccioHost *> *)bureauPairedHosts {
#if DEBUG
    if (BureauCaptureHosts != nil) {
        return BureauCaptureHosts;
    }
#endif
    NSArray *all;
    @synchronized (hostList) {
        all = [hostList allObjects] ?: @[];
    }
    NSPredicate *paired = [NSPredicate predicateWithBlock:^BOOL(AccioHost *host, NSDictionary *bindings) {
        return BureauHostIsPaired(host);
    }];
    return [[all filteredArrayUsingPredicate:paired] sortedArrayUsingComparator:^NSComparisonResult(AccioHost *a, AccioHost *b) {
        return [BureauDisplayName(a) localizedStandardCompare:BureauDisplayName(b)];
    }];
}

- (NSUInteger)bureauPairedCount {
    NSUInteger count = 0;
    for (AccioHost *h in _bureauHostRows) {
        if (BureauHostIsPaired(h)) {
            count++;
        }
    }
    return count;
}

- (BureauReach)bureauStoredReach:(NSString *)key {
    id value = [[NSUserDefaults standardUserDefaults] dictionaryForKey:AccioKeyReach][key];
    return [value isKindOfClass:[NSNumber class]] ? (BureauReach)[value integerValue] : BureauReachUnknown;
}

- (BureauReach)bureauReachForHost:(AccioHost *)host {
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

#pragma mark Accio PC: cards

// Shown online: it answers, or it answered moments ago and one search failed since
- (BOOL)bureauHostShownOnline:(AccioHost *)host {
    return host.state == StateOnline || (host.state == StateOffline && BureauRecentlyAlive(BureauHostKey(host)));
}

// Shown off only once it has really stopped answering, and not while the search starts again
- (BOOL)bureauHostShownOffline:(AccioHost *)host {
    return host.state == StateOffline && !BureauRecentlyAlive(BureauHostKey(host)) &&
        CACurrentMediaTime() - BureauFrontSince >= BureauFrontGrace;
}

// What the card of a PC shows (state, fire, button, wall)
- (BureauCardModel *)bureauModelForHost:(AccioHost *)host {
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
        m.status = @"Non associé";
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
        NSString *last = [[NSUserDefaults standardUserDefaults] dictionaryForKey:AccioKeySections][key];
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
    AccioHost *host = _selectedHost;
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
    NSArray *hosts = [all sortedArrayUsingComparator:^NSComparisonResult(AccioHost *a, AccioHost *b) {
        return [BureauDisplayName(a) localizedStandardCompare:BureauDisplayName(b)];
    }];
    _bureauHostRows = hosts;
    if (_bureauAddBar.hidden != (hosts.count == 0)) {
        _bureauAddBar.hidden = hosts.count == 0;
        [self bureauLayoutBars];
    }
    [self bureauTidyPending];

    NSMutableDictionary<NSString *, BureauCardModel *> *models = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray *> *bySection = [NSMutableDictionary dictionary];
    NSArray *order = @[BureauSectionAvailable, BureauSectionOffline, BureauSectionUnpaired];
    for (NSString *sid in order) {
        bySection[sid] = [NSMutableArray array];
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *sections = [[defaults dictionaryForKey:AccioKeySections] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *reaches = [[defaults dictionaryForKey:AccioKeyReach] mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL sectionsChanged = NO, reachesChanged = NO;
    for (AccioHost *host in hosts) {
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
        [defaults setObject:sections forKey:AccioKeySections];
    }
    if (reachesChanged) {
        [defaults setObject:reaches forKey:AccioKeyReach];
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
            @"pinned": @([hero isEqualToString:[defaults stringForKey:AccioKeyPinned]]),
            @"session": @(models[hero].flame == BureauFlameSession)});
        [defaults setObject:hero forKey:AccioKeyHero];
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
        AccioAccueil *strongSelf = weakSelf;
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
            title = @"Associer";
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
            title = @"Associer";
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
    BureauDegrade *glow = cell.bureauGlow;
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
        // The first PC found after the app opened: how long the person waited
        static BOOL bureauFirstFound = NO;
        if (!bureauFirstFound && (m.flame == BureauFlameOnline || m.flame == BureauFlameSession)) {
            bureauFirstFound = YES;
            double waited = BureauDiagUptime();
            BureauDiagStat(@"find_ms", waited * 1000);
            if (waited > 3) {
                BureauDiagAnomaly(@"find_slow", [NSString stringWithFormat:@"Premier PC trouvé %.1f s après l'ouverture de l'appli.", waited]);
            }
        }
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

- (BureauPCCardCell *)bureauCellForHost:(AccioHost *)host {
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
    BOOL opening = operation == UINavigationControllerOperationPush && fromVC == self && [toVC isKindOfClass:[AccioEcranSession class]];
    BOOL closing = operation == UINavigationControllerOperationPop && toVC == self && [fromVC isKindOfClass:[AccioEcranSession class]];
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

#pragma mark Accio PC: what the buttons of a card do

- (void)bureauCardMain:(NSString *)key {
    _bureauTouchedAt = CACurrentMediaTime();
    BureauCardModel *m = _bureauModels[key];
    AccioHost *host = m.host;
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
- (void)bureauOpenHost:(AccioHost *)host view:(UIView *)view {
    if (host.state == StateOnline && host.pairState != PairStatePaired) {
        // L’utilisateur choisit comment associer le PC avant tout accès à la caméra.
        BureauHaptic(BureauHapticTap);
        [self addHostClicked];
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
    AccioSettings *now = [AccioStore.shared settings];
    NSString *wanted = [NSString stringWithFormat:@"%@x%@@%@", now.width, now.height, now.framerate];
    NSString *opened = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeySessionSize];
    if ([self bureauSessionOpen:host] && opened != nil && ![opened isEqualToString:wanted] && ![AccioAccueil bureauSessionInDataMode]) {
        BureauDiagEvent(@"restart_for_settings", @{@"was": opened, @"now": wanted});
        _selectedHost = host;
        if (host.uuid != nil) {
            [[NSUserDefaults standardUserDefaults] setObject:host.uuid forKey:AccioKeyLastHost];
        }
        [AccioAccueil bureauRestartSessionForNewResolution];
        return;
    }
    AccioApp *app = [self findRunningApp:host];
    if (app == nil) {
        for (AccioApp *candidate in host.appList) {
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
        _selectedHost = host;
        _bureauAutoLaunchUntil = nil;
        _bureauPendingFetch = NO;
        [self prepareToStreamApp:app];
        [self bureauOuvrirSession];
        return;
    }
    // App list not known yet: fetched quietly (the card says "Connexion…"), then it connects
    [self bureauWaitAndConnect:host];
}

- (void)bureauWaitAndConnect:(AccioHost *)host {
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
    AccioHost *host = _selectedHost;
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

- (void)bureauPanelOpenApp:(AccioApp *)app {
    [self appClicked:app view:nil];
}

#pragma mark Accio PC: the ⋯ panel of a PC

- (void)bureauShowPanelForKey:(NSString *)key {
    _bureauTouchedAt = CACurrentMediaTime();
    BureauCardModel *m = _bureauModels[key];
    AccioHost *host = m.host;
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
    for (AccioApp *app in [[host.appList allObjects] sortedArrayUsingSelector:@selector(comparerNom:)]) {
        if (!app.hidden) {
            [visibleApps addObject:app];
        }
    }
    NSMutableArray *sections = [NSMutableArray array];
    NSMutableArray *session = [NSMutableArray array];
    if (online && paired && visibleApps.count > 1) {
        [session addObject:@{@"t": @"Ouvrir une appli", @"i": @"square.grid.2x2", @"chevron": @YES, @"run": BureauCopy(^(BureauPanelPage *page) {
            NSMutableArray *rows = [NSMutableArray array];
            for (AccioApp *app in visibleApps) {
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
                                 return [[[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyPinned] isEqualToString:key];
                             }),
                             @"set": BureauCopy(^(BOOL on) {
                                 AccioAccueil *owner = weakSelf;
                                 if (!owner) return;
                                 owner->_bureauSessionHeroKey = nil;
                                 NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
                                 if (on) {
                                     [defaults setObject:key forKey:AccioKeyPinned];
                                 } else if ([[defaults stringForKey:AccioKeyPinned] isEqualToString:key]) {
                                     [defaults removeObjectForKey:AccioKeyPinned];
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
                        [AccioAccueil bureauRunDiagnosticForHost:host extra:nil];
                    });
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

- (void)bureauRenameHost:(AccioHost *)host {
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

- (void)bureauConfirmCloseSession:(AccioHost *)host {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Déconnecter %@ ?", BureauDisplayName(host)]
                                                                   message:@"La session ouverte sur le PC se ferme."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Déconnecter" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        if (host.uuid != nil) {
            [[NSUserDefaults standardUserDefaults] setObject:host.uuid forKey:AccioKeyLastHost];
        }
        [AccioAccueil bureauCloseSessionOnPC];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)bureauConfirmRemoveHost:(AccioHost *)host {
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
            for (NSString *store in @[AccioKeySections, AccioKeyReach]) {
                NSMutableDictionary *values = [[defaults dictionaryForKey:store] mutableCopy];
                if (values[key] != nil) {
                    [values removeObjectForKey:key];
                    [defaults setObject:values forKey:store];
                }
            }
            [self->_discMan retirer:host];
            [AccioStore.shared deleteHost:host];
            @synchronized (hostList) {
                [hostList removeObject:host];
            }
            [self bureauReloadList];
            [self updateHostShortcuts];
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark Accio PC: the bubble of a hearth

- (void)bureauShowTipForKey:(NSString *)key automatic:(BOOL)automatic {
    BureauCardModel *m = _bureauModels[key];
    BureauPCCardCell *cell = [self bureauCardForKey:key];
    // Touching the hearth whose bubble is open closes it
    BOOL same = _bureauTip != nil && [_bureauTipKey isEqualToString:key];
    [self bureauCloseTip];
    if (same || m == nil || cell == nil || m.reach == BureauReachUnknown || self.presentedViewController != nil) {
        return;
    }
    AccioHost *host = m.host;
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
        AccioAccueil *strongSelf = weakSelf;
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
    if (_bureauTipScheduled || [[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyWallTipShown]) {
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
            AccioAccueil *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            strongSelf->_bureauTipScheduled = NO;
            if (strongSelf.view.window == nil || strongSelf.navigationController.topViewController != strongSelf ||
                strongSelf.presentedViewController != nil || strongSelf->_bureauTip != nil ||
                !BureauReachIsWalled(strongSelf->_bureauModels[key].reach)) {
                return;
            }
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:AccioKeyWallTipShown];
            [strongSelf bureauShowTipForKey:key automatic:YES];
        });
        return;
    }
}

// "Comment faire ?" (a PC out of reach of "Accès partout"): the page says what to do
- (void)bureauExplainLink:(AccioHost *)host {
    [self bureauShowTailscale];
}

// Test local à l’application, sur le canal authentifié du PC choisi.
- (void)bureauNetworkTest {
    AccioHost *host = _selectedHost ?: [AccioAccueil bureauPairedHosts].firstObject;
    UIView *busy = [AccioAccueil bureauShowBusy:@"Test du réseau…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *state = host.serverCert.length && host.uuid.length ? [[BureauCanal shared]
            waitForState:host.uuid certificate:host.serverCert timeout:5] : nil;
        BOOL reachable = BureauNativePin(state[@"diffusion"]) != nil && BureauNativePort(state[@"diffusion"]) != 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            [AccioAccueil bureauHideBusy:busy then:^{
                if (reachable) {
                    BureauHaptic(BureauHapticSuccess);
                    [AccioAccueil bureauShowDone:@"PC joignable"];
                    return;
                }
                BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Test impossible"
                    message:host ? @"Le PC ne répond pas." : @"Aucun PC associé."];
                card.symbol = @"antenna.radiowaves.left.and.right";
                [card addButton:@"Réessayer" style:BureauMessagePrimary handler:^{ [self bureauNetworkTest]; }];
                [card addButton:@"Fermer" style:BureauMessageCancel handler:nil];
                BureauPresentMessage(self, card, 0, BureauHapticWarning);
            }];
        });
    });
}

#pragma mark Accio PC: image mode and interface checks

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
        [AccioAccueil bureauHideBusy:busy];
        BureauDiagEvent(@"relaunch", @{@"ok": @(answered)});
        if (answered) {
            BureauNoteAlive([[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyLastHost]);
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyRelaunch object:nil];
    }];
}

// Automatic check of the list rows: inside the visible width, not under the side safe areas
- (void)bureauCheckTiles {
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
    UIEdgeInsets in = cv.safeAreaInsets;
    UIViewController *top = [AccioAccueil bureauTopViewController];
    return @{@"mode": @"liste",
             @"cv": @[@(round(cv.bounds.origin.x)), @(round(cv.bounds.origin.y)), @(round(cv.bounds.size.width)), @(round(cv.bounds.size.height))],
             @"ins": @[@(in.top), @(in.left), @(in.bottom), @(in.right)],
             @"tiles": cells, @"apps": @(_sortedAppList.count),
             @"top": NSStringFromClass([top class]) ?: @"", @"loading": @(_voile.affiche),
             @"full": @([AccioStore bureauImageIsFullScreen])};
}

#pragma mark Accio PC: diagnostic report

// File locale protégée par iOS, liée au certificat du PC choisi.
// L’empreinte reste dans le conteneur de l’application et ne fait pas partie du rapport.
static NSURL *AccioDossierRapports(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *base = [fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    if (!base) return nil;
    NSURL *dir = [base URLByAppendingPathComponent:@"Rapports" isDirectory:YES];
    if (![fm createDirectoryAtURL:dir withIntermediateDirectories:YES
                        attributes:@{NSFileProtectionKey:NSFileProtectionComplete} error:nil]) return nil;
    if (![dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil]) return nil;
    return dir;
}

static NSData *AccioDestinataire(NSData *certificat) {
    if (!certificat.length) return nil;
    uint8_t empreinte[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(certificat.bytes, (CC_LONG)certificat.length, empreinte);
    return [NSData dataWithBytes:empreinte length:sizeof(empreinte)];
}

static BOOL AccioTransmettreRapport(NSData *json, NSData *certificat, NSArray *adresses, BOOL automatique) {
    if (!json.length || !certificat.length || json.length > 4 * 1024 * 1024) return NO;
    NSMutableData *charge = [[[NSString stringWithFormat:@"MBDIAG1 %lu\n", (unsigned long)json.length]
                              dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [charge appendData:json];
    for (NSString *adresse in adresses) {
        if (automatique && ![NSUserDefaults.standardUserDefaults boolForKey:BureauDiagConsentement]) return NO;
        unsigned short port = [AccioAdresse port:adresse];
        if (port <= 3) continue;
        NSString *reponse = BureauHelperRequest([AccioAdresse hote:adresse], port - 3, certificat, charge, 10);
        if ([reponse isEqualToString:@"OK"]) return YES;
    }
    return NO;
}

static BOOL AccioConserverRapport(NSData *json, NSData *certificat, BOOL automatique) {
    if (!json.length || !certificat.length) return NO;
    if (automatique && ![NSUserDefaults.standardUserDefaults boolForKey:BureauDiagConsentement]) return NO;
    NSURL *dir = AccioDossierRapports();
    if (!dir) return NO;
    NSArray *fichiers = [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil options:0 error:nil];
    if (!fichiers || fichiers.count >= (automatique ? 5 : 8)) return NO;
    NSDictionary *contenu = @{@"date": NSDate.date, @"pc": AccioDestinataire(certificat), @"rapport": json};
    NSData *archive = [NSPropertyListSerialization dataWithPropertyList:contenu format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    NSURL *p = [[dir URLByAppendingPathComponent:NSUUID.UUID.UUIDString] URLByAppendingPathExtension:automatique ? @"auto" : @"manuel"];
    BOOL ok = [archive writeToURL:p options:NSDataWritingAtomic | NSDataWritingFileProtectionComplete error:nil];
    if (automatique && ![NSUserDefaults.standardUserDefaults boolForKey:BureauDiagConsentement]) {
        [NSFileManager.defaultManager removeItemAtURL:p error:nil];
        return NO;
    }
    return ok;
}

static void AccioPurgerRapportsAutomatiques(void) {
    NSURL *dir = AccioDossierRapports();
    if (!dir) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *p in [fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil options:0 error:nil]) {
        if ([p.pathExtension isEqualToString:@"auto"]) [fm removeItemAtURL:p error:nil];
    }
}

+ (void)bureauReprendreRapports {
    static BOOL actif = NO;
    if (actif || !UIApplication.sharedApplication.protectedDataAvailable) return;
    actif = YES;
    NSArray<AccioHost *> *appareils = [[AccioStore.shared hosts] copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSURL *dir = AccioDossierRapports();
        NSFileManager *fm = NSFileManager.defaultManager;
        NSArray *fichiers = dir ? [fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil options:0 error:nil] : nil;
        for (NSURL *p in fichiers) {
            BOOL automatique = [p.pathExtension isEqualToString:@"auto"];
            if (!automatique && ![p.pathExtension isEqualToString:@"manuel"]) continue;
            NSData *archive = [NSData dataWithContentsOfURL:p];
            if (!archive) continue;
            NSDictionary *r = [NSPropertyListSerialization propertyListWithData:archive options:NSPropertyListImmutable format:nil error:nil];
            if (![r isKindOfClass:NSDictionary.class] || ![r[@"date"] isKindOfClass:NSDate.class] ||
                ![r[@"rapport"] isKindOfClass:NSData.class] || [r[@"date"] timeIntervalSinceNow] <= -72 * 3600 ||
                (automatique && ![NSUserDefaults.standardUserDefaults boolForKey:BureauDiagConsentement])) {
                [fm removeItemAtURL:p error:nil];
                continue;
            }
            for (AccioHost *pc in appareils) {
                NSData *certificat = pc.serverCert;
                if (!BureauHostIsPaired(pc) || ![AccioDestinataire(certificat) isEqual:r[@"pc"]]) continue;
                __block NSArray *adresses;
                dispatch_sync(dispatch_get_main_queue(), ^{
                    adresses = [AccioRoutes bureauControlAddressesForHost:pc];
                });
                if (AccioTransmettreRapport(r[@"rapport"], certificat, adresses, automatique)) [fm removeItemAtURL:p error:nil];
                break;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ actif = NO; });
    });
}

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
    NSString *ip = [AccioAdresse hote:address] ?: address;
    if ([ip hasPrefix:@"127."] || [ip hasPrefix:@"100."] || [ip hasPrefix:@"192.168."] || [ip hasPrefix:@"10."] ||
        [ip hasPrefix:@"172."] || [ip containsString:@":"]) {
        return address;
    }
    NSArray *parts = [ip componentsSeparatedByString:@"."];
    if (parts.count != 4) {
        return @"masqué";
    }
    return [NSString stringWithFormat:@"%@.%@.x.x:%u", parts[0], parts[1], [AccioAdresse port:address]];
}

static void BureauAddIssue(NSMutableArray *issues, NSString *code, NSString *severity, NSString *detail) {
    [issues addObject:@{@"c": code, @"s": severity, @"d": detail}];
}

// Long press on a PC > "Diagnostic complet", or the session menu (extra = live stream figures).
// Runs active tests, adds automatic checks and the diagnostic journal, sends the compact JSON to
// the PC (logs\diagnostic-tel\ through the clipboard helper) and offers to share it.
+ (void)bureauRunDiagnosticForHost:(AccioHost *)chosen extra:(NSDictionary *)extra {
    [self bureauPreparerRapport:[AccioAppli captureDiagnostic] pour:chosen mesures:extra];
}

// Shaking the iPhone: the capture taken before, a note, what the app already found, then the
// report to the PC. Nothing opens twice, nor over a card already shown.
+ (void)bureauReportFromShake:(NSData *)capture {
    [self bureauPreparerRapport:capture pour:nil mesures:[AccioEcranSession bureauCurrentLiveFigures]];
}

+ (void)bureauPreparerRapport:(NSData *)capture pour:(AccioHost *)chosen mesures:(NSDictionary *)mesures {
    static BOOL open = NO;
    UIViewController *top = [self bureauTopViewController];
    if (open || [top isKindOfClass:[BureauMessageCard class]]) {
        return;
    }
    BureauDiagEvent(@"shake", @{@"shot": @(capture.length > 0)});
    NSDictionary *live = [AccioEcranSession bureauCurrentLiveFigures];
    __block NSData *kept = capture;

    // Capture and note side by side, in a well
    UIView *well = [[UIView alloc] init];
    well.backgroundColor = UIColor.tertiarySystemFillColor;
    well.layer.cornerRadius = 22;
    well.layer.cornerCurve = kCACornerCurveContinuous;
    UIImage *image = capture.length > 0 ? [UIImage imageWithData:capture] : nil;
    UIView *shot = nil;
    if (image != nil) {
        CGFloat ratio = image.size.width / MAX(image.size.height, 1);
        UIImageView *picture = [[UIImageView alloc] initWithImage:image];
        picture.contentMode = UIViewContentModeScaleAspectFit;
        picture.clipsToBounds = YES;
        picture.layer.cornerRadius = 14;
        picture.layer.cornerCurve = kCACornerCurveContinuous;
        picture.layer.borderWidth = BureauHairline(top.view);
        picture.layer.borderColor = [[BureauAccent() resolvedColorWithTraitCollection:top.traitCollection] colorWithAlphaComponent:0.24].CGColor;
        picture.translatesAutoresizingMaskIntoConstraints = NO;
        picture.isAccessibilityElement = YES;
        picture.accessibilityLabel = @"Capture d'écran";
        picture.userInteractionEnabled = YES;
        UIButton *remove = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration *small = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
        [remove setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:small] forState:UIControlStateNormal];
        remove.tintColor = UIColor.whiteColor;
        remove.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
        remove.layer.cornerRadius = 12;
        remove.accessibilityLabel = @"Retirer la capture";
        remove.translatesAutoresizingMaskIntoConstraints = NO;
        [picture addSubview:remove];
        CGFloat height = 132;
        CGFloat width = MIN(MAX(height * ratio, 74), 200);
        [NSLayoutConstraint activateConstraints:@[
            [picture.widthAnchor constraintEqualToConstant:width],
            [picture.heightAnchor constraintEqualToConstant:height],
            [remove.widthAnchor constraintEqualToConstant:24],
            [remove.heightAnchor constraintEqualToConstant:24],
            [remove.topAnchor constraintEqualToAnchor:picture.topAnchor constant:6],
            [remove.trailingAnchor constraintEqualToAnchor:picture.trailingAnchor constant:-6],
        ]];
        __weak UIImageView *weakPicture = picture;
        [remove addAction:[UIAction actionWithHandler:^(UIAction *a) {
            kept = nil;
            BureauSpring(BureauMotionQuick, ^{
                weakPicture.hidden = YES;
                weakPicture.alpha = 0;
            }, nil);
        }] forControlEvents:UIControlEventTouchUpInside];
        shot = picture;
    }
    UITextView *text = [[UITextView alloc] init];
    text.backgroundColor = UIColor.clearColor;
    text.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    text.adjustsFontForContentSizeCategory = YES;
    text.textColor = UIColor.labelColor;
    text.textContainerInset = UIEdgeInsetsMake(6, 0, 6, 0);
    text.textContainer.lineFragmentPadding = 0;
    text.accessibilityLabel = @"Ce qui s’est passé";
    text.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *placeholder = [[UILabel alloc] init];
    placeholder.text = @"Ce qui s’est passé";
    placeholder.font = text.font;
    placeholder.adjustsFontForContentSizeCategory = YES;
    placeholder.textColor = UIColor.tertiaryLabelColor;
    placeholder.translatesAutoresizingMaskIntoConstraints = NO;
    placeholder.isAccessibilityElement = NO;
    [text addSubview:placeholder];
    __weak UITextView *weakText = text;
    __weak UILabel *weakPlaceholder = placeholder;
    id typing = [[NSNotificationCenter defaultCenter] addObserverForName:UITextViewTextDidChangeNotification object:text queue:nil usingBlock:^(NSNotification *n) {
        weakPlaceholder.hidden = weakText.text.length > 0;
    }];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:(shot != nil ? @[shot, text] : @[text])];
    line.axis = UILayoutConstraintAxisHorizontal;
    line.alignment = UIStackViewAlignmentTop;
    line.spacing = 12;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [well addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [line.leadingAnchor constraintEqualToAnchor:well.leadingAnchor constant:12],
        [line.trailingAnchor constraintEqualToAnchor:well.trailingAnchor constant:-12],
        [line.topAnchor constraintEqualToAnchor:well.topAnchor constant:12],
        [line.bottomAnchor constraintEqualToAnchor:well.bottomAnchor constant:-12],
        [text.heightAnchor constraintGreaterThanOrEqualToConstant:132],
        [placeholder.leadingAnchor constraintEqualToAnchor:text.leadingAnchor],
        [placeholder.topAnchor constraintEqualToAnchor:text.topAnchor constant:6],
        [placeholder.widthAnchor constraintLessThanOrEqualToAnchor:text.widthAnchor],
    ]];

    // What the app already found: the anomalies of the journal, then the way to the PC in session
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    NSDictionary *anomalies = BureauDiagSnapshot()[@"an"];
    NSArray *codes = [anomalies keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"t"] compare:a[@"t"]];
    }];
    for (NSString *c in codes) {
        if (rows.count == 3) break;
        [rows addObject:@[[anomalies[c][@"d"] description] ?: @"", @"", @"bad"]];
    }
    if (live != nil) {
        AccioHost *host = nil;
        NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyLastHost];
        for (AccioHost *h in [AccioStore.shared hosts]) {
            if ([h.uuid isEqualToString:uuid]) host = h;
        }
        BOOL partout = [host.activeAddress hasPrefix:@"127.0.0.1:"];
        NSString *rtt = live[@"rtt"] != nil ? [NSString stringWithFormat:@"%.0f ms", [live[@"rtt"] doubleValue]] : @"";
        [rows addObject:@[(partout ? @"Accès partout" : @"Même réseau"), rtt, @"ok"]];
    }

    BureauMessageCard *card = [BureauMessageCard cardWithTitle:@"Envoyer un rapport au PC ?"
        message:kept.length ? @"Le PC associé recevra le diagnostic et votre note. Retirez la capture si elle contient des informations privées. Ne saisissez aucun mot de passe ni code d’accès." : @"Le PC associé recevra le diagnostic et votre note. Ne saisissez aucun mot de passe ni code d’accès."];
    card.hideIcon = YES;
    card.accessory = well;
    card.rows = rows;
    card.alwaysDark = live != nil;
    [card addButton:@"Envoyer au PC" style:BureauMessagePrimary handler:^{
        open = NO;
        [[NSNotificationCenter defaultCenter] removeObserver:typing];
        NSString *note = [text.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [self bureauRunDiagnosticForHost:chosen extra:mesures silent:NO reason:@"manuel"
                                    note:note capture:kept ?: [NSData data]];
    }];
    [card addButton:@"Annuler" style:BureauMessageCancel handler:^{
        open = NO;
        [[NSNotificationCenter defaultCenter] removeObserver:typing];
    }];
    open = YES;
    BureauPresentMessage(top, card, 0, BureauHapticNone);
}

// An anomaly sends a report by itself, 8 s later (the events that follow
// are included), at most one every 2 minutes and once per kind of anomaly while the app
// runs: a repeat only raises its count, which the next report carries. Without any window.
+ (void)bureauWatchAnomalies {
    static BOOL pending = NO;
    static NSDate *last = nil;
    static NSMutableSet<NSString *> *reported;
    reported = [NSMutableSet set];
    [[NSNotificationCenter defaultCenter] addObserverForName:AccioKeyDiagAnomaly object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        if (![NSUserDefaults.standardUserDefaults boolForKey:BureauDiagConsentement]) return;
        NSString *code = note.userInfo[@"c"] ?: @"?";
        if (pending || [reported containsObject:code] || (last != nil && [last timeIntervalSinceNow] > -120)) {
            return;
        }
        pending = YES;
        [reported addObject:code];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            pending = NO;
            if (![NSUserDefaults.standardUserDefaults boolForKey:BureauDiagConsentement]) return;
            last = [NSDate date];
            [self bureauRunDiagnosticForHost:nil extra:[AccioEcranSession bureauCurrentLiveFigures]
                                      silent:YES reason:[@"auto:" stringByAppendingString:code]];
        });
    }];
}

+ (void)bureauRunDiagnosticForHost:(AccioHost *)chosen extra:(NSDictionary *)extra silent:(BOOL)silent reason:(NSString *)reason {
    [self bureauRunDiagnosticForHost:chosen extra:extra silent:silent reason:reason note:nil capture:nil];
}

+ (void)bureauRunDiagnosticForHost:(AccioHost *)chosen extra:(NSDictionary *)extra silent:(BOOL)silent reason:(NSString *)reason
                              note:(NSString *)note capture:(NSData *)capture {
    if (silent && ![NSUserDefaults.standardUserDefaults boolForKey:BureauDiagConsentement]) return;
    AccioHost *host = chosen;
    if (host == nil) {
        NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyLastHost];
        for (AccioHost *h in [AccioStore.shared hosts]) {
            if ((uuid != nil && [h.uuid isEqualToString:uuid]) || (uuid == nil && h.pairState == PairStatePaired)) {
                host = h;
                break;
            }
        }
    }
    NSData *certificat = BureauHostIsPaired(host) ? [host.serverCert copy] : nil;
    if (silent && !certificat.length) return;
    UIView *busy = silent ? nil : [self bureauShowBusy:@"Diagnostic en cours…"];

    // Main-thread facts first (UIKit)
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    NSMutableArray *issues = [NSMutableArray array];
    report[@"v"] = @1;
    report[@"rapport"] = NSUUID.UUID.UUIDString.lowercaseString;
    report[@"why"] = reason ?: @"";
    if (note.length > 0) {
        report[@"note"] = note;
    }
    if (capture.length > 0) {
        report[@"capture"] = [capture base64EncodedStringWithOptions:0];
    }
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
    report[@"app"] = @{@"v": info[@"CFBundleShortVersionString"] ?: @"", @"b": info[@"CFBundleVersion"] ?: @"",
                       @"c": info[@"AccioCommit"] ?: @""};

    struct utsname systemInfo;
    uname(&systemInfo);
    UIScreen *screen = [UIScreen mainScreen];
    UIWindow *window = [UIApplication sharedApplication].delegate.window;
    UIEdgeInsets safe = window.safeAreaInsets;
    [UIDevice currentDevice].batteryMonitoringEnabled = YES;
    CGSize full = [AccioStore bureauFullScreenSize];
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

    AccioSettings *settings = [AccioStore.shared settings];
    int fps = [settings.framerate intValue];
    report[@"set"] = @{@"w": settings.width ?: @0, @"h": settings.height ?: @0, @"fps": settings.framerate ?: @0,
                       @"kbps": settings.bitrate ?: @0, @"codec": @(settings.preferredCodec),
                       @"display_sync": @"automatique", @"legacy_pacing": @(settings.useFramePacing),
                       @"abs_touch": @(settings.absoluteTouchMode), @"data_choice": @([self bureauDataModeChoice]),
                       @"data_wanted": @([self bureauDataModeWanted])};
    CGSize safeSize = [AccioStore bureauSafeAreaSize];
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
    } else if ([tsState isEqualToString:@"Running"] && !BureauRemoteReady(ts)) {
        BureauAddIssue(issues, @"ts_no_pc", @"e", @"Tailscale connecté, mais aucun PC joignable (PC éteint, accès partout ou Accio PC arrêté sur le PC).");
    }
    // Only when the PC is reached through Tailscale: on the same Wi-Fi the relay is just the
    // idle backup link and does not slow the session down.
    BOOL viaTailscale = [host.activeAddress hasPrefix:@"127.0.0.1:"];
    if (viaTailscale && [ts[@"forwarding"] boolValue] && ts[@"direct"] != nil && ![ts[@"direct"] boolValue] && [ts[@"tx"] longLongValue] > 0) {
        BureauAddIssue(issues, @"ts_relay", @"w", [NSString stringWithFormat:@"Liaison Tailscale par relais (%@), pas en direct : débit limité.", ts[@"relay"] ?: @"?"]);
    }
    // Tailscale cannot be told to require its hybrid handshake: a classical WireGuard session is
    // reported. The session and the companion channel inside it stay hybrid in every case.
    if (viaTailscale && [ts[@"forwarding"] boolValue] && [ts[@"wg"] isKindOfClass:[NSString class]] &&
        [ts[@"wg"] length] > 0 && ![ts[@"wg"] isEqualToString:@"wg-v1-ts-pqh-v1"]) {
        BureauAddIssue(issues, @"ts_wg_classique", @"i", [NSString stringWithFormat:@"Liaison Tailscale sans échange post-quantique (%@) : Tailscale du PC antérieur à 1.106.3 ou échange hybride coupé par Tailscale. La session reste protégée par l'échange hybride d'Accio PC.", ts[@"wg"]]);
    }
    if ([ts[@"error"] isKindOfClass:[NSString class]] && [ts[@"error"] length] > 0) {
        BureauAddIssue(issues, @"ts_err", @"w", [NSString stringWithFormat:@"Tailscale : %@", ts[@"error"]]);
    }

    // Prefer the live authenticated route without changing the discovery channel.
    NSArray *addresses = [AccioRoutes bureauControlAddressesForHost:host];
    NSMutableArray *masked = [NSMutableArray array];
    for (NSString *a in addresses) {
        [masked addObject:BureauMaskAddress(a)];
    }
    // The report only goes to the user's own PC, over mutual TLS: keep the addresses the
    // app learnt (they explain how the PC is reached when "partout" is paused)
    NSArray *lanKnown = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:AccioKeyLanIPs][host.uuid] : nil;
    NSString *tailnetKnown = host.uuid.length > 0 ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:AccioKeyTailnetIP][host.uuid] : nil;
    if ([host usesNativeTransport]) tailnetKnown = [AccioRoutes bureauNativeTailnetAddressForHost:host];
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
        NSString *ip = [AccioAdresse hote:a] ?: @"";
        if ([a hasPrefix:@"127.0.0.1:"]) {
            relayAddress = relayAddress ?: a;
        } else if (BureauIsPrivateIPv4(ip) && !BureauIsTailnetIPv4(ip) && !sameNetwork) {
            sameNetwork = [AccioRoutes bureauIsOnPhoneNetwork:ip];
            if (sameNetwork || lanAddress == nil) {
                lanAddress = a;
            }
        }
    }
    BOOL hasRelay = relayAddress != nil;
    if (!hasRelay && [ts[@"forwarding"] boolValue]) {
        BureauAddIssue(issues, @"no_relay", @"w", @"Le PC n'a pas l'adresse du relais Tailscale : il ne sera pas joignable hors du réseau local.");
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
                    unsigned short base = [AccioAdresse port:address];
                    // A host reloaded from the database has its pinned TLS certificate,
                    // but not the live channel's native metadata. Test the authenticated
                    // companion directly instead of reporting a false media-probe failure.
                    ok = base > 3 && BureauCompanionReachable(
                        [AccioAdresse hote:address], base - 3, host.serverCert);
                    double ms = round(([NSProcessInfo processInfo].systemUptime - start) * 1000);
                    [times addObject:@(ms)];
                    status = ok ? 200 : 503;
                    if (!ok) break;
                    best = MIN(best, ms);
                    game = host.currentGame ?: @"";
                    continue;
                }
                status = 409;
                break;
            }
            anyOk = anyOk || ok;
            siOk[address] = @(ok);
            [si addObject:@{@"a": BureauMaskAddress(address), @"ok": @(ok), @"st": @(status), @"ms": times, @"game": game}];
        }
        NSMutableDictionary *tests = [NSMutableDictionary dictionaryWithObject:si forKey:@"si"];
        if (host != nil && !anyOk) {
            BureauAddIssue(issues, @"si_fail", @"e", @"Le PC ne répond sur aucune adresse (compagnon arrêté, PC éteint ou réseau bloqué).");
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
            unsigned short base = [AccioAdresse port:address];
            if (base <= 3) continue;
            helperAddress = [AccioAdresse hote:address];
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
            BOOL helperOk = answered && BureauHelperRequest([AccioAdresse hote:address],
                (unsigned short)([AccioAdresse port:address] - 3), host.serverCert,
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
        // Away from home the PC's home addresses are left out of the list (AccioRoutes): the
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
            BureauAddIssue(issues, @"path_partout", @"e", @"Accès partout : le PC ne répond pas (PC éteint, ou accès partout ou Accio PC arrêté sur le PC).");
        }
        if ([local[@"r"] isEqualToString:@"fail"]) {
            BureauAddIssue(issues, @"path_local", @"e", @"Même réseau : le PC ne répond pas (pare-feu ou Accio PC arrêté sur le PC).");
        }
        if (seq != nil && [partout[@"si"] boolValue] && ![partout[@"helper"] boolValue]) {
            BureauAddIssue(issues, @"path_helper", @"w", @"Copier-coller injoignable par l'accès partout.");
        }
        if (seq != nil && [local[@"si"] boolValue] && ![local[@"helper"] boolValue]) {
            BureauAddIssue(issues, @"path_helper", @"w", @"Copier-coller injoignable sur le même réseau.");
        }
        report[@"tests"] = tests;

        // Journal and its anomalies
        NSDictionary *snapshot = BureauDiagSnapshot();
        report[@"diag"] = snapshot;
        NSDictionary *anomalies = snapshot[@"an"];
        for (NSString *code in anomalies) {
            BureauAddIssue(issues, [@"an_" stringByAppendingString:code], @"w",
                           [NSString stringWithFormat:@"%@ (%@ fois)", anomalies[code][@"d"], anomalies[code][@"n"]]);
        }
        [issues sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSArray *order = @[@"e", @"w", @"i"];
            return [@([order indexOfObject:a[@"s"]]) compare:@([order indexOfObject:b[@"s"]])];
        }];
        report[@"issues"] = issues;

        // Le rapport détaillé reste réservé à une demande manuelle vers le PC associé.
        // Aucun journal libre, nom, adresse, code d’association ou certificat en envoi automatique.
        NSDictionary *sortant;
        if (silent) {
            NSMutableDictionary *performances = [NSMutableDictionary dictionary];
            for (NSString *cle in @[@"fps", @"req_fps", @"drop_pct", @"rtt", @"rtt_var", @"host_ms", @"kbps", @"video_w", @"video_h"]) {
                NSNumber *nombre = extra[cle];
                if ([nombre isKindOfClass:NSNumber.class] && isfinite(nombre.doubleValue)) performances[cle] = nombre;
            }
            NSDictionary *app = report[@"app"];
            NSDictionary *dev = report[@"dev"];
            sortant = @{@"v": @1, @"rapport": report[@"rapport"], @"automatique": @YES, @"partager_mesures": @YES, @"app": @{@"v": app[@"v"] ?: @"", @"b": app[@"b"] ?: @""},
                        @"ios": dev[@"ios"] ?: @"", @"hz": dev[@"hz"] ?: @0, @"px": dev[@"px"] ?: @[],
                        @"net": report[@"net"], @"performances": performances, @"erreurs": @(issues.count)};
        } else {
            sortant = BureauDiagRapportManuel(report);
        }
        NSData *json = BureauDiagEncoderRapport(sortant);
        if (!json) BureauDiagAnomaly(@"report_size", @"Le rapport dépasse la capacité du compagnon ou ne peut pas être encodé.");
        BOOL associe = certificat.length && [certificat isEqual:host.serverCert] && BureauHostIsPaired(host);
        BOOL sent = associe && AccioTransmettreRapport(json, certificat, addresses, silent);
        BOOL attente = !sent && associe && AccioConserverRapport(json, certificat, silent);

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
            alert.note = sent ? @"Le PC a confirmé la réception du rapport." : attente ? @"Rapport en attente. L’application réessaiera pendant 72 h au retour du réseau ou à la prochaine ouverture." : json ? @"Rapport non envoyé. Vérifiez la connexion au PC ou conservez une copie." : @"Le rapport n’a pas pu être créé. Réessayez sans la capture.";
            if (json) [alert addButton:@"Partager le rapport" style:BureauMessagePrimary handler:^{
                [self bureauShareReport:json];
            }];
            [alert addButton:@"OK" style:BureauMessageCancel handler:nil];
            [AccioAccueil bureauHideBusy:busy then:^{
                BureauPresentMessage([self bureauTopViewController], alert, 0, BureauHapticNone);
            }];
        });
    });
}

// The report as a file, in the share sheet
+ (void)bureauShareReport:(NSData *)json {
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
}

#pragma mark Accio PC: direct launch and resume

// App closed from the app switcher with the option on: close the session on the PC
// (synchronous: iOS ends the app right after applicationWillTerminate returns)
- (void)bureauQuitOnTerminate {
    AccioHost *host = _selectedHost;
    if (host == nil) {
        NSString *uuid = [[NSUserDefaults standardUserDefaults] stringForKey:AccioKeyLastHost];
        @synchronized (hostList) {
            for (AccioHost *h in hostList) {
                if ([h.uuid isEqualToString:uuid]) {
                    host = h;
                }
            }
        }
    }
    if (host == nil || host.pairState != PairStatePaired) {
        return;
    }
    AccioTrace(AccioInfo, @"Accio PC: app closed, quitting the session on %@", host.name);
    if (BureauUsesNativeHost(host)) {
        BureauQuitNativeHost(host, host.activeAddress);
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:AccioKeyResumeAt];
}

static NSString *const BUREAU_RESUME_KEY = AccioKeyResumeAt;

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

- (void)bureauAutoLaunchIfPending:(AccioHost *)host {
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
    AccioApp *app = [self findRunningApp:host];
    if (app == nil) {
        for (AccioApp *candidate in host.appList) {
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
    AccioTrace(AccioInfo, @"Accio PC: direct launch of %@", app.name);
    [self prepareToStreamApp:app];
    [self bureauOuvrirSession];
}

- (void)handleReturnToForeground {
    _background = NO;
    BureauFrontSince = CACurrentMediaTime();
    [self bureauWatchCompanions];
    [self bureauTakeResumeRequest];
    [self beginForegroundRefresh];
    [self handlePendingShortcutAction];
}

// Premier plan quitté : les réponses en vol seront ignorées, la recherche s'arrête.
- (void)bureauObservePhrase {
    NSNotificationCenter *centre = NSNotificationCenter.defaultCenter;
    [centre removeObserver:self name:UIApplicationDidEnterBackgroundNotification object:nil];
    [centre addObserver:self selector:@selector(bureauForgetPhrase) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [centre addObserver:self selector:@selector(bureauHidePhrase) name:UIApplicationWillResignActiveNotification object:nil];
}

- (void)bureauForgetPhrase {
    [_bureauPhraseAuth invalidate];
    _bureauPhraseAuth = nil;
    [self bureauHidePhrase];
}

- (void)bureauHidePhrase {
    BureauMessageCard *card = _bureauPhraseVisible;
    _bureauPhraseVisible = nil;
    if (card) {
        card.view.hidden = YES;
        if (!card.isBeingDismissed) [card dismissViewControllerAnimated:NO completion:nil];
    }
}

- (void)handleEnterBackground {
    _background = YES;
    _catalogueGeneration++;
    [[BureauCanal shared] stopAll];
    [_discMan arreter];
}

// Accio PC: the main screen follows the phone (portrait or landscape)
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

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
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

    // Accio PC: default phone profile on first launch
    [AccioStore.shared applyBureauProfileIfNeeded];
#if DEBUG
    [self bureauCaptureIfAsked];
#endif
    
    [self.navigationController setNeedsUpdateOfPrefersPointerLocked];
    // The reminder to extend "Accès partout" waits until the list has settled
    _bureauListShownAt = CACurrentMediaTime();
    [self bureauOfferPhraseIfDue];
    
    // Accio PC: no bar at the top of "Mes PC" (title and gear are in the page)
    [self.navigationController setNavigationBarHidden:YES animated:NO];
    
    self.view.window.tintColor = BureauAccent();
    self.navigationController.delegate = self;
    // Accio PC: plain system bar, same look whether the list is scrolled or not (no title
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
    // Fond de page derrière la navigation (visible pendant une rotation ou une transition).
    self.navigationController.view.backgroundColor = BureauPageGround();
    navBar.tintColor = nil;
    navBar.barStyle = UIBarStyleDefault;
    navBar.translucent = YES;
    self.navigationController.view.backgroundColor = BureauPageGround();
    [self bureauReloadList];
    // En plein écran, la fermeture peut précéder la réinscription aux notifications.
    [self bureauSettingsClosed];

    [self handlePendingShortcutAction];

    // Accio PC: back from the background after the stream was cut by iOS
    if ([self bureauTakeResumeRequest]) {
        [self hostClicked:_selectedHost view:nil];
    }
    
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AccioKeySessionClosed object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(beginForegroundRefresh)
                                                 name:AccioKeySessionClosed object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AccioKeySettingsClosed object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauSettingsClosed)
                                                 name:AccioKeySettingsClosed object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AccioKeyRelaunch object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauRelaunchDesktop)
                                                 name:AccioKeyRelaunch object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AccioKeyWillTerminate object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauQuitOnTerminate)
                                                 name:AccioKeyWillTerminate object:nil];
    NSNotificationCenter *centre = NSNotificationCenter.defaultCenter;
    [centre addObserver:self selector:@selector(handleReturnToForeground) name:UIApplicationDidBecomeActiveNotification object:nil];
    [centre removeObserver:self name:UIApplicationWillResignActiveNotification object:nil];
    [self bureauObservePhrase];
    [centre addObserver:self selector:@selector(handleEnterBackground) name:UIApplicationWillResignActiveNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Observe before discovery starts: a fast authenticated route may be found
    // while the appearance animation is still running.
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"AccioNativeRouteChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauWatchCompanions)
                                                 name:@"AccioNativeRouteChanged" object:nil];
    // Accio PC: no bar at the top of "Mes PC" (title and gear are in the page)
    [self.navigationController setNavigationBarHidden:YES animated:NO];
    // Aussi au retour d'une session fermée sur une erreur : aucun retour au premier plan n'est
    // alors signalé.
    [self beginForegroundRefresh];
}

// Pendant une session : recherche arrêtée (une nouvelle repart au retour) et plus aucune
// notification, sauf la fermeture de l'appli.
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [_discMan arreter];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    // Une feuille en plein écran peut masquer l’accueil pendant la consultation de la phrase.
    [self bureauObservePhrase];
    // ...except closing the app, which matters most while streaming
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bureauQuitOnTerminate)
                                                 name:AccioKeyWillTerminate object:nil];
}

// PC enregistrés ; adresse active : locale, sinon externe, sinon principale, sinon IPv6.
- (void)retrieveSavedHosts {
    NSArray *enregistres = [AccioStore.shared hosts];
    @synchronized (hostList) {
        [hostList addObjectsFromArray:enregistres];
        for (AccioHost *pc in hostList) {
            if (pc.activeAddress == nil) {
                pc.activeAddress = pc.localAddress ?: pc.externalAddress ?: pc.address ?: pc.ipv6Address;
            }
        }
    }
}

// Liste de la recherche, copiée : la recherche peut la changer avant le passage au fil principal.
- (void)pcsTrouves:(NSArray *)hosts {
    NSArray *trouves = [hosts copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (AccioHost *pc in trouves) {
            AccioTrace(AccioDebug, @"PC trouvé : %@ (adresse %@, locale %@, externe %@, IPv6 %@, %@)",
                       pc.name, pc.address, pc.localAddress, pc.externalAddress, pc.ipv6Address, pc.uuid);
        }
        @synchronized (hostList) {
            [hostList removeAllObjects];
            [hostList addObjectsFromArray:trouves];
        }
        [self updateHosts];
    });
}

// Raccourcis de l'écran d'accueil : un par PC qui a des applis (s'il y en a au moins deux),
// précédés de « Déconnecter » pendant une session.
- (void)updateHostShortcuts {
    NSMutableArray *quickActions = [NSMutableArray array];
    BOOL sessionOpen = NO;
    @synchronized (hostList) {
        for (AccioHost *host in hostList) {
            // L'association peut être encore inconnue ; la liste d'applis, elle, est gardée.
            if (host.appList.count > 0) {
                [quickActions addObject:[[UIApplicationShortcutItem alloc] initWithType:@"PC"
                    localizedTitle:BureauDisplayName(host) localizedSubtitle:@"Connexion directe"
                    icon:[UIApplicationShortcutIcon iconWithType:UIApplicationShortcutIconTypePlay]
                    userInfo:@{@"UUID": host.uuid}]];
            }
            if (host.pairState == PairStatePaired && host.state == StateOnline &&
                host.currentGame.length > 0 && ![host.currentGame isEqualToString:@"0"]) {
                sessionOpen = YES;
            }
        }
    }
    if (quickActions.count < 2) {
        [quickActions removeAllObjects];
    }
    if (sessionOpen) {
        [quickActions insertObject:[AccioAccueil bureauQuitShortcutItem] atIndex:0];
    }
    UIApplication.sharedApplication.shortcutItems = quickActions;
}

// Engine metadata changes the transport only; the cards and gestures keep their existing state.
- (void)bureauWatchCompanions {
    if (_background) return;
    __weak typeof(self) weakSelf = self;
    NSMutableDictionary *pcs = [NSMutableDictionary dictionary];
    @synchronized (hostList) {
        for (AccioHost *host in hostList) {
            if (!host.uuid.length || !host.serverCert.length || host.pairState != PairStatePaired) continue;
            pcs[host.uuid] = @{@"addresses":[AccioRoutes bureauAddressesForHost:host] ?: @[], @"cert":host.serverCert};
        }
    }
    [BureauCanal shared].onMessage = ^(NSString *key, NSDictionary *message) {
        AccioAccueil *owner = weakSelf;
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
            for (AccioHost *host in hostList) {
                if ([host.uuid isEqual:key]) {
                    NSString *name = message[@"nom"];
                    if (owner->_bureauAssociation.native && owner->_selectedHost == host &&
                        [name isKindOfClass:NSString.class] && name.length) host.name = name;
                    host.nativeServerPin = pin;
                    host.nativePort = port;
                    [AccioRoutes bureauLearnNativeRouteForHost:host state:message];
                    // This is a transport hint tied to the existing TLS pin, never a new trust root.
                    [[NSUserDefaults standardUserDefaults] setObject:host.serverCert
                        forKey:[@"AccioNativeIdentity." stringByAppendingString:host.uuid]];
                    NSString *address = [[BureauCanal shared] activeAddress:key];
                    if (address.length) { host.activeAddress = address; host.state = StateOnline; }
                    if (address.length) [owner bureauOwnerSync:host address:address];
                    NSDictionary *session = message[@"session"];
                    NSNumber *active = [session isKindOfClass:NSDictionary.class] ? session[@"active"] : nil;
                    if ([active isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)active) == CFBooleanGetTypeID()) {
                        if (!active.boolValue) host.currentGame = @"0";
                        else {
                            AccioApp *desktop = host.appList.count == 1 ? host.appList.anyObject : nil;
                            for (AccioApp *app in host.appList) {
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

- (void)updateHosts {
    AccioTrace(AccioInfo, @"Liste des PC mise à jour");
    [self bureauWatchCompanions];
    [self bureauReloadList];
    [self updateHostShortcuts];
    [self updateTitle];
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

// Applis visibles (non masquées) du PC choisi, par nom.
- (void)updateAppsForHost:(AccioHost *)host {
    if (host != _selectedHost) {
        AccioTrace(AccioAlerte, @"Applis reçues pour un autre PC que celui choisi");
        return;
    }
    NSArray *visibles = [host.appList.allObjects filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"hidden == NO"]];
    _sortedAppList = [visibles sortedArrayUsingSelector:@selector(comparerNom:)];
    [self bureauReloadList];
}

// Un toucher hors d'un champ ferme le clavier.
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (BOOL)shouldAutorotate {
    return YES;
}

// Clavier ou télécommande : l'élément qui a le focus est un peu estompé.
- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    context.nextFocusedView.alpha = 0.8;
    context.previouslyFocusedView.alpha = 1.0;
}

@end
