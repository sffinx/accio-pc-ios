#include "../Compatibility/InstallationIdentity.h"
#import "../Stream/StreamInput.h"
// Accio PC — vue de la diffusion. Les doigts vont au mode choisi (pavé tactile ou toucher
// direct) ; stylet, souris, molette et clavier sont traduits ici.

#import "AccioVueFlux.h"
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauPalette.h"
#import "../Stream/AccioConnexion.h"
#import <AVFoundation/AVFoundation.h>
@import GameController;
#include "StreamTypes.h"
#import "AccioStore.h"
#import "AccioClavier.h"
#import "AccioPaveTactile.h"
#import "AccioToucherDirect.h"

static const NSTimeInterval AccioFinInteraction = 2.0;
static const double AccioDiviseurX1 = 2.5;
// Molette continue (pavé d'iPad) : une hauteur de vue = 20 crans de 120.
static const short AccioMoletteVue = 120 * 20;
static const useconds_t AccioDureeTouche = 50 * 1000;

// Champ caché qui reçoit le clavier virtuel ; sans menu Annuler au toucher à trois doigts.
@interface AccioChampClavier : UITextField
@end

@implementation AccioChampClavier
- (UIEditingInteractionConfiguration)editingInteractionConfiguration {
    return UIEditingInteractionConfigurationNone;
}
@end

// Touche de la barre au-dessus du clavier virtuel. Code 0 = fermer le clavier.
@interface AccioToucheBarre : UIButton
@property (nonatomic) short code;
@property (nonatomic) BOOL bascule;  // reste enfoncée jusqu'au toucher suivant
@property (nonatomic) BOOL enfoncee;
@end

@implementation AccioToucheBarre
@end

static void AccioTaper(short code) {
    AccioSendKeyboardEvent(code, ACCIO_TOUCHE_ENFONCEE, 0);
    usleep(AccioDureeTouche);
    AccioSendKeyboardEvent(code, ACCIO_TOUCHE_RELACHEE, 0);
}

// Une touche traduite d'un caractère : modificateur tenu autour, codes non normalisés
// (pas forcément ceux d'un clavier américain).
static void AccioTaperTouche(AccioTouche touche) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        if (touche.modificateur != 0) {
            AccioSendKeyboardEvent(touche.toucheModificateur, ACCIO_TOUCHE_ENFONCEE, touche.modificateur);
        }
        AccioSendKeyboardEvent2(touche.touche, ACCIO_TOUCHE_ENFONCEE, touche.modificateur, ACCIO_TOUCHE_BRUTE);
        usleep(AccioDureeTouche);
        AccioSendKeyboardEvent2(touche.touche, ACCIO_TOUCHE_RELACHEE, touche.modificateur, ACCIO_TOUCHE_BRUTE);
        if (touche.modificateur != 0) {
            AccioSendKeyboardEvent(touche.toucheModificateur, ACCIO_TOUCHE_RELACHEE, touche.modificateur);
        }
    });
}

// iOS : azimut 0 vers l'ouest ; PC : rotation 0 vers le nord.
static uint16_t AccioRotationStylet(CGFloat azimut) {
    int32_t degres = (int32_t)((azimut - M_PI_2) * (180.f / M_PI));
    return (uint16_t)(degres < 0 ? degres + 360 : degres);
}

// iOS : altitude 0 couché sur l'écran ; PC : inclinaison 0 perpendiculaire à l'écran.
static uint8_t AccioInclinaisonStylet(CGFloat altitude) {
    uint8_t degres = (uint8_t)abs((int16_t)(altitude * (180.f / M_PI)));
    return 90 - MIN(90, degres);
}

@implementation AccioVueFlux {
    __weak id<AccioVueFluxDelegue> _delegue;
    UIResponder *_doigts;
    float _proportions;

    AccioChampClavier *_champ;
    BOOL _clavierOuvert;
    NSMutableSet<NSNumber *> *_touchesTenues;
    NSDictionary<NSString *, NSNumber *> *_touchesSpeciales;

    UIEventButtonMask _boutonsSouris;
    float _sourisX;
    float _sourisY;
    CGPoint _defilement;

    X1Mouse *_x1;
    double _x1X;
    double _x1Y;

    NSTimer *_minuteurInteraction;
    BOOL _encoreTouche;

    // Pointeur dessiné ici (fractions de l'image du PC)
    CALayer *_curseur;
    CGSize _curseurTaille;
    CGPoint _curseurChaud;
    CGPoint _curseurPosition;
    BOOL _curseurVisible;
    CFTimeInterval _curseurLocalA;
    // Positions envoyées, pour mesurer leur retour par le PC (cur_echo_ms)
    CGPoint _echoPoint[32];
    CFTimeInterval _echoTemps[32];
    NSUInteger _echoProchain;
    CFTimeInterval _echoDernier;
}

- (void)preparer:(id<AccioVueFluxDelegue>)delegue config:(AccioParametresSession *)config {
    _delegue = delegue;
    _proportions = (float)config.largeur / (float)config.hauteur;
    _bureauVideoSize = CGSizeMake(config.largeur, config.hauteur);
    AccioSettings *reglages = [AccioStore.shared settings];

    _touchesTenues = [NSMutableSet set];
    _champ = [[AccioChampClavier alloc] initWithFrame:CGRectZero];
    _champ.keyboardType = UIKeyboardTypeDefault;
    _champ.autocorrectionType = UITextAutocorrectionTypeNo;
    _champ.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _champ.spellCheckingType = UITextSpellCheckingTypeNo;
    [self addSubview:_champ];

    if (reglages.absoluteTouchMode) {
        _doigts = [[AccioToucherDirect alloc] initAvecVue:self];
    } else {
        _doigts = [[AccioPaveTactile alloc] initAvecVue:self];
    }

    // Souris par UIKit, qui reconnaît plus de modèles que GameController ; ignorée tant
    // qu'une souris GameController est là.
    [self addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
    [self ajouterMolette:UIScrollTypeMaskDiscrete action:@selector(moletteCrans:)];
    [self ajouterMolette:UIScrollTypeMaskContinuous action:@selector(moletteContinue:)];

    UIHoverGestureRecognizer *survol = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(styletSurvol:)];
    survol.allowedTouchTypes = @[@(UITouchTypePencil)];
    [self addGestureRecognizer:survol];

    _x1 = [[X1Mouse alloc] init];
    _x1.delegate = self;
    if (reglages.btMouseSupport) {
        [_x1 start];
    }

    // Le clavier matériel arrive à cette vue, pas à sa vue parente.
    [self becomeFirstResponder];
}

- (void)ajouterMolette:(UIScrollTypeMask)type action:(SEL)action {
    UIPanGestureRecognizer *molette = [[UIPanGestureRecognizer alloc] initWithTarget:self action:action];
    molette.maximumNumberOfTouches = 0;
    molette.allowedScrollTypesMask = type;
    molette.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
    [self addGestureRecognizer:molette];
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (BOOL)isMultipleTouchEnabled {
    return YES;
}

#pragma mark - Interaction

- (void)relancerInteraction {
    _encoreTouche = NO;
    BOOL nouvelle = _minuteurInteraction == nil;
    [_minuteurInteraction invalidate];
    _minuteurInteraction = [NSTimer scheduledTimerWithTimeInterval:AccioFinInteraction target:self
                                                          selector:@selector(interactionEcoulee:) userInfo:nil repeats:NO];
    if (nouvelle) {
        [_delegue interactionCommencee];
    }
}

- (void)interactionEcoulee:(NSTimer *)minuteur {
    if (_encoreTouche) {
        [self relancerInteraction];
        return;
    }
    _minuteurInteraction = nil;
    [_delegue interactionTerminee];
}

#pragma mark - Géométrie

- (CGSize)tailleImage {
    CGSize vue = self.bounds.size;
    if (vue.width > vue.height * _proportions) {
        return CGSizeMake(vue.height * _proportions, vue.height);
    }
    return CGSizeMake(vue.width, vue.width / _proportions);
}

- (CGRect)cadreImage {
    CGSize image = [self tailleImage];
    CGSize vue = self.bounds.size;
    return CGRectMake(vue.width / 2 - image.width / 2, vue.height / 2 - image.height / 2, image.width, image.height);
}

// Point dans l'image, borné à ses bords. Écarté d'un point vers le bord le plus proche :
// les gestes qui demandent de toucher le bord de l'écran du PC restent possibles.
- (CGPoint)pointDansImage:(CGPoint)point {
    float x = point.x - self.bounds.origin.x;
    float y = point.y - self.bounds.origin.y;
    x += x < self.bounds.size.width / 2 ? -1 : 1;
    y += y < self.bounds.size.height / 2 ? -1 : 1;
    CGRect image = [self cadreImage];
    return CGPointMake(MIN(MAX(x, image.origin.x), CGRectGetMaxX(image)) - image.origin.x,
                       MIN(MAX(y, image.origin.y), CGRectGetMaxY(image)) - image.origin.y);
}

- (void)placerCurseur:(CGPoint)point souris:(BOOL)souris {
    CGPoint position = [self pointDansImage:point];
    CGSize image = [self tailleImage];
    // Une souris réelle renvoie sa position à chaque appui de touche de modification :
    // seuls les vrais déplacements partent, et pas avant la première position connue.
    BOOL change = position.x != _sourisX || position.y != _sourisY;
    if (souris && !change) return;
    [self curseurLocal:point];
    if (!souris || _sourisX != 0 || _sourisY != 0) {
        AccioSendMousePositionEvent(position.x, position.y, image.width, image.height);
    }
    if (souris) {
        _sourisX = position.x;
        _sourisY = position.y;
    }
}

- (void)bureauSetVideoSize:(CGSize)size {
    NSAssert([NSThread isMainThread], @"Géométrie vidéo hors du fil principal");
    if (!isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0 ||
        CGSizeEqualToSize(size, _bureauVideoSize)) return;
    _bureauVideoSize = size;
    _proportions = (float)(size.width / size.height);
    // The picture and every pointer/zoom calculation share this video area.
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

// Accio PC: portrait support, the video layer is fitted (letterboxed) again when
// the view size changes, like the initial sizing in AccioRenduVideo.
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize videoSize = [self tailleImage];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *layer in self.layer.sublayers) {
        if ([layer.name isEqualToString:@"AccioVideo"]) {
            layer.position = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
            layer.bounds = CGRectMake(0, 0, videoSize.width, videoSize.height);
        }
    }
    [CATransaction commit];
    [self placerCalqueCurseur];
}

#pragma mark - Pointeur dessiné par l'appli

- (BOOL)curseurLocalActif {
    return _curseurLocalA > 0 && CACurrentMediaTime() - _curseurLocalA < 0.5;
}

- (BOOL)curseurDessine {
    return _curseur.contents != nil;
}

- (void)curseurForme:(UIImage *)forme taille:(CGSize)taille pointChaud:(CGPoint)pointChaud {
    if (!_curseur) {
        _curseur = [CALayer layer];
        _curseur.zPosition = 1000;
        _curseur.hidden = YES;
        [self.layer addSublayer:_curseur];
        BureauDiagEvent(@"cursor_client", nil);
    }
    _curseur.contents = (__bridge id)forme.CGImage;
    _curseurTaille = taille;
    _curseurChaud = pointChaud;
    [self placerCalqueCurseur];
}

- (void)curseurVisible:(BOOL)visible position:(CGPoint)position {
    BOOL changement = _curseurVisible != visible;
    _curseurVisible = visible;
    if (self.curseurLocalActif) {
        // Le doigt ou la souris mène : la position du PC n'est que l'écho d'un envoi
        [self mesurerEcho:position];
        if (changement) [self placerCalqueCurseur];
        return;
    }
    CGRect cadre = [self cadreImage];
    BOOL bouge = fabs(position.x - _curseurPosition.x) * cadre.size.width > 1.5 ||
                 fabs(position.y - _curseurPosition.y) * cadre.size.height > 1.5;
    _curseurPosition = position;
    [self placerCalqueCurseur];
    if (bouge && visible && self.curseurDessine && [_doigts respondsToSelector:@selector(bureauPlacerCurseur:)]) {
        [(AccioPaveTactile *)_doigts bureauPlacerCurseur:CGPointMake(cadre.origin.x + position.x * cadre.size.width,
                                                                     cadre.origin.y + position.y * cadre.size.height)];
    }
}

- (void)curseurLocal:(CGPoint)point {
    CGRect cadre = [self cadreImage];
    if (cadre.size.width < 1 || cadre.size.height < 1) return;
    _curseurPosition = CGPointMake(MIN(MAX((point.x - cadre.origin.x) / cadre.size.width, 0), 1),
                                   MIN(MAX((point.y - cadre.origin.y) / cadre.size.height, 0), 1));
    _curseurLocalA = CACurrentMediaTime();
    _echoPoint[_echoProchain % 32] = _curseurPosition;
    _echoTemps[_echoProchain % 32] = _curseurLocalA;
    _echoProchain++;
    [self placerCalqueCurseur];
}

// Temps entre l'envoi d'une position et son retour par le PC : ce que mettait le pointeur dessiné
// dans l'image à suivre le doigt (plus l'encodage et l'affichage de l'image).
- (void)mesurerEcho:(CGPoint)position {
    for (NSUInteger n = 0; n < MIN(_echoProchain, (NSUInteger)32); n++) {
        NSUInteger i = (_echoProchain - 1 - n) % 32;
        if (_echoTemps[i] <= _echoDernier) return;
        if (fabs(_echoPoint[i].x - position.x) < 0.0015 && fabs(_echoPoint[i].y - position.y) < 0.0015) {
            _echoDernier = _echoTemps[i];
            BureauDiagStat(@"cur_echo_ms", (CACurrentMediaTime() - _echoTemps[i]) * 1000.0);
            return;
        }
    }
}

- (void)placerCalqueCurseur {
    if (!_curseur) return;
    CGRect cadre = [self cadreImage];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _curseur.hidden = !_curseurVisible || cadre.size.width < 1 || cadre.size.height < 1;
    _curseur.bounds = CGRectMake(0, 0, _curseurTaille.width * cadre.size.width, _curseurTaille.height * cadre.size.height);
    _curseur.anchorPoint = _curseurChaud;
    _curseur.position = CGPointMake(cadre.origin.x + _curseurPosition.x * cadre.size.width,
                                    cadre.origin.y + _curseurPosition.y * cadre.size.height);
    [CATransaction commit];
}

- (void) bureauSyncCursor {
    if ([_doigts respondsToSelector:@selector(bureauSyncCursor)]) {
        [(id)_doigts bureauSyncCursor];
    }
}

#pragma mark - Stylet

// NO si le PC ne connaît pas le stylet : le toucher passe alors comme un doigt.
- (BOOL)envoyerStylet:(UITouch *)stylet {
    if (!(AccioGetHostFeatureFlags() & ACCIO_FONCTION_STYLET)) return NO;
    uint8_t type;
    switch (stylet.phase) {
        case UITouchPhaseBegan: type = ACCIO_TOUCHER_POSE; break;
        case UITouchPhaseMoved: type = ACCIO_TOUCHER_DEPLACE; break;
        case UITouchPhaseEnded: type = ACCIO_TOUCHER_LEVE; break;
        case UITouchPhaseCancelled: type = ACCIO_TOUCHER_ANNULE; break;
        default: return YES;
    }
    CGPoint point = [self pointDansImage:[stylet locationInView:self]];
    CGSize image = [self tailleImage];
    float pression = (stylet.force / stylet.maximumPossibleForce) / sin(stylet.altitudeAngle);
    return AccioSendPenEvent(type, ACCIO_OUTIL_STYLET, 0, point.x / image.width, point.y / image.height, pression, 0.0f, 0.0f,
                             AccioRotationStylet([stylet azimuthAngleInView:self]),
                             AccioInclinaisonStylet(stylet.altitudeAngle)) != ACCIO_NON_PRIS_EN_CHARGE;
}

// YES si l'un des touchers était un stylet pris en charge par le PC.
- (BOOL)envoyerStylets:(NSSet<UITouch *> *)touches {
    for (UITouch *toucher in touches) {
        if (toucher.type == UITouchTypePencil && [self envoyerStylet:toucher]) return YES;
    }
    return NO;
}

- (void)styletSurvol:(UIHoverGestureRecognizer *)survol {
    uint8_t type;
    if (survol.state == UIGestureRecognizerStateBegan || survol.state == UIGestureRecognizerStateChanged) {
        type = ACCIO_TOUCHER_SURVOL;
    } else if (survol.state == UIGestureRecognizerStateEnded) {
        type = ACCIO_TOUCHER_SURVOL_FINI;
    } else {
        return;
    }
    CGPoint point = [self pointDansImage:[survol locationInView:self]];
    CGSize image = [self tailleImage];
    AccioSendPenEvent(type, ACCIO_OUTIL_STYLET, 0, point.x / image.width, point.y / image.height, survol.zOffset, 0.0f, 0.0f,
                      AccioRotationStylet([survol azimuthAngleInView:self]), AccioInclinaisonStylet(survol.altitudeAngle));
}

#pragma mark - Souris par UIKit

static BOOL AccioSourisGameController(void) {
    return GCMouse.current != nil;
}

// YES si le toucher vient d'une souris (déjà traité ou laissé à GameController).
- (BOOL)boutonsSouris:(char)action touches:(NSSet<UITouch *> *)touches evenement:(UIEvent *)evenement {
    if (touches.anyObject.type != UITouchTypeIndirectPointer) return NO;
    if (AccioSourisGameController()) return YES;
    // Au relâchement, iOS compte encore le bouton relâché dans le masque.
    UIEventButtonMask masque = action == ACCIO_BOUTON_RELACHE ? _boutonsSouris & ~evenement.buttonMask : evenement.buttonMask;
    UIEventButtonMask changes = _boutonsSouris ^ masque;
    // Numéro iOS de chaque bouton du PC : iOS numérote le droit 2 et le milieu 3, le PC l'inverse.
    static const NSInteger AccioNumeroIOS[] = {0, 1, 3, 2, 4, 5};
    for (int bouton = ACCIO_SOURIS_GAUCHE; bouton <= ACCIO_SOURIS_X2; bouton++) {
        if (changes & UIEventButtonMaskForButtonNumber(AccioNumeroIOS[bouton])) {
            AccioSendMouseButtonEvent(action, bouton);
        }
    }
    _boutonsSouris = masque;
    return YES;
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                       regionForRequest:(UIPointerRegionRequest *)request
                          defaultRegion:(UIPointerRegion *)defaultRegion {
    if (AccioSourisGameController()) return nil;
    // Bouton tenu : le déplacement arrive par touchesMoved.
    if (_boutonsSouris == 0) {
        [self placerCurseur:request.location souris:YES];
    }
    return [UIPointerRegion regionWithRect:[self cadreImage] identifier:nil];
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    return [UIPointerStyle hiddenPointerStyle];
}

- (BOOL)molettePoursuivie:(UIPanGestureRecognizer *)molette {
    if (molette.state == UIGestureRecognizerStateBegan || molette.state == UIGestureRecognizerStateChanged) return YES;
    _defilement = CGPointZero;
    return NO;
}

- (void)moletteContinue:(UIPanGestureRecognizer *)molette {
    if (![self molettePoursuivie:molette]) return;
    CGPoint total = [molette translationInView:self];
    short vertical = ((total.y - _defilement.y) / self.bounds.size.height) * AccioMoletteVue;
    if (vertical != 0) {
        AccioSendHighResScrollEvent(vertical);
        _defilement = total;
    }
    // Calculé après l'envoi vertical, qui a déjà avancé la référence.
    short horizontal = ((total.x - _defilement.x) / self.bounds.size.width) * AccioMoletteVue;
    if (horizontal != 0) {
        AccioSendHighResHScrollEvent(-horizontal);
        _defilement = total;
    }
}

// Molette à crans : un cran par événement ; translationInView reste juste même très lentement.
- (void)moletteCrans:(UIPanGestureRecognizer *)molette {
    if (![self molettePoursuivie:molette]) return;
    CGPoint total = [molette translationInView:self];
    short vertical = total.y - _defilement.y;
    short horizontal = total.x - _defilement.x;
    if (vertical != 0) {
        AccioSendScrollEvent(vertical > 0 ? 1 : -1);
    }
    if (horizontal != 0) {
        AccioSendHScrollEvent(horizontal < 0 ? 1 : -1);
    }
    _defilement = total;
}

// Le menu copier/coller/annuler d'iOS au toucher à trois doigts gênerait le clavier.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)reconnaisseur {
    return reconnaisseur.name == nil || ![reconnaisseur.name hasPrefix:@"kbProductivity."];
}

#pragma mark - Touchers

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    AccioInputTouchSeen();
    if ([self boutonsSouris:ACCIO_BOUTON_ENFONCE touches:touches evenement:event]) return;
    AccioTrace(AccioDebug, @"Doigt posé");
    [self relancerInteraction];
    if ([self envoyerStylets:touches]) return;
    // Le mode reçoit aussi le troisième doigt, pour ne pas déclencher un geste à un ou deux doigts.
    [_doigts touchesBegan:touches withEvent:event];
    if (event.allTouches.count != 3) return;
    if ([_doigts isKindOfClass:AccioPaveTactile.class]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyToggleKeyboard object:nil];
    } else if (_clavierOuvert) {
        [self fermerClavier];
    } else {
        [self ouvrirClavier];
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if ([self envoyerStylets:touches]) return;
    UITouch *toucher = touches.anyObject;
    if (toucher.type == UITouchTypeIndirectPointer) {
        // Glisser avec un bouton tenu, dont le milieu et les boutons latéraux.
        if (!AccioSourisGameController()) {
            [self placerCurseur:[toucher locationInView:self] souris:YES];
        }
        return;
    }
    _encoreTouche = YES;
    [_doigts touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if ([self boutonsSouris:ACCIO_BOUTON_RELACHE touches:touches evenement:event]) return;
    AccioTrace(AccioDebug, @"Doigt levé");
    _encoreTouche = YES;
    if ([self envoyerStylets:touches]) return;
    [_doigts touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [_doigts touchesCancelled:touches withEvent:event];
    [self boutonsSouris:ACCIO_BOUTON_RELACHE touches:touches evenement:event];
    for (UITouch *toucher in touches) {
        if (toucher.type == UITouchTypePencil) {
            [self envoyerStylet:toucher];
        }
    }
}

#pragma mark - Clavier matériel

- (BOOL)envoyerPressions:(NSSet<UIPress *> *)pressions enfoncees:(BOOL)enfoncees {
    BOOL traite = NO;
    for (UIPress *pression in pressions) {
        // Une seule touche traduite suffit : le champ texte ne la reçoit pas en double.
        traite |= [AccioClavier envoyerPression:pression enfoncee:enfoncees];
    }
    return traite;
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (![self envoyerPressions:presses enfoncees:YES]) {
        [super pressesBegan:presses withEvent:event];
    }
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (![self envoyerPressions:presses enfoncees:NO]) {
        [super pressesEnded:presses withEvent:event];
    }
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    NSString *caracteres = @"abcdefghijklmnopqrstuvwxyz0123456789\t§[]\\'\"/.,`<>-´ç+¡º;ñ= ";
    _touchesSpeciales = @{@"\r": @0x0D, @"\b": @0x08, UIKeyInputEscape: @0x1B, UIKeyInputUpArrow: @0x26,
                          UIKeyInputDownArrow: @0x28, UIKeyInputLeftArrow: @0x25, UIKeyInputRightArrow: @0x27};
    NSMutableArray<UIKeyCommand *> *commandes = [NSMutableArray array];
    // Statique : un bloc ne peut pas capturer un tableau C.
    static const UIKeyModifierFlags simples[] = {0, UIKeyModifierShift, UIKeyModifierControl, UIKeyModifierAlternate};
    [caracteres enumerateSubstringsInRange:NSMakeRange(0, caracteres.length) options:NSStringEnumerationByComposedCharacterSequences
                                usingBlock:^(NSString *caractere, NSRange r, NSRange e, BOOL *fin) {
        for (int k = 0; k < 4; k++) {
            [commandes addObject:[UIKeyCommand keyCommandWithInput:caractere modifierFlags:simples[k] action:@selector(caractereTape:)]];
        }
    }];
    UIKeyModifierFlags combines[] = {0, UIKeyModifierShift, UIKeyModifierShift | UIKeyModifierAlternate,
                                     UIKeyModifierShift | UIKeyModifierControl, UIKeyModifierControl,
                                     UIKeyModifierControl | UIKeyModifierAlternate, UIKeyModifierAlternate};
    for (NSString *touche in _touchesSpeciales) {
        for (int k = 0; k < 7; k++) {
            [commandes addObject:[UIKeyCommand keyCommandWithInput:touche modifierFlags:combines[k] action:@selector(toucheSpecialeTapee:)]];
        }
    }
    return commandes;
}

- (void)caractereTape:(UIKeyCommand *)commande {
    AccioTaperTouche([AccioClavier toucheDuCaractere:[commande.input characterAtIndex:0] modificateurs:commande.modifierFlags]);
}

// Les modificateurs comme pour une espace, la touche d'après la table.
- (void)toucheSpecialeTapee:(UIKeyCommand *)commande {
    AccioTouche touche = [AccioClavier toucheDuCaractere:' ' modificateurs:commande.modifierFlags];
    touche.touche = _touchesSpeciales[commande.input].unsignedShortValue;
    AccioTaperTouche(touche);
}

#pragma mark - Clavier virtuel (mode toucher direct)

- (AccioToucheBarre *)toucheBarre:(NSString *)image code:(short)code bascule:(BOOL)bascule {
    AccioToucheBarre *touche = [AccioToucheBarre buttonWithType:UIButtonTypeCustom];
    touche.code = code;
    touche.bascule = bascule;
    // Symbole blanc sur fond noir ; « fermer le clavier » en rouge.
    UIImageSymbolConfiguration *graisse = [UIImageSymbolConfiguration configurationWithWeight:UIImageSymbolWeightSemibold];
    UIColor *teinte = code == 0 ? UIColor.systemRedColor : UIColor.whiteColor;
    UIImage *dessin = [[UIImage systemImageNamed:image withConfiguration:graisse] imageWithTintColor:teinte renderingMode:UIImageRenderingModeAlwaysOriginal];
    [touche setImage:dessin forState:UIControlStateNormal];
    touche.frame = CGRectMake(0, 0, 30, 30);
    touche.imageView.contentMode = UIViewContentModeScaleAspectFit;
    touche.imageView.backgroundColor = code == 0 ? UIColor.clearColor : UIColor.blackColor;
    touche.imageView.layer.cornerRadius = 10.0;
    // Icône à 6 pt du bord de son carré. Déprécié depuis iOS 15 sans UIButtonConfiguration,
    // mais toujours appliqué ; une configuration redessinerait la touche.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    touche.imageEdgeInsets = UIEdgeInsetsMake(6, 6, 6, 6);
#pragma clang diagnostic pop
    [touche addTarget:self action:@selector(toucheBarreTouchee:) forControlEvents:UIControlEventTouchUpInside];
    return touche;
}

- (UIToolbar *)barreClavier {
    NSMutableArray<UIBarButtonItem *> *elements = [NSMutableArray array];
    NSArray *touches = @[@[@"keyboard.chevron.compact.down", @0x00, @NO], @[@"squareshape.split.2x2", @0x5B, @YES],
                         @[@"escape", @0x1B, @NO], @[@"arrow.right.to.line", @0x09, @NO], @[@"shift", @0xA0, @YES],
                         @[@"control", @0xA2, @YES], @[@"option", @0xA4, @YES], @[@"delete.right", @0x2E, @NO]];
    for (NSArray *t in touches) {
        UIBarButtonItem *element = [[UIBarButtonItem alloc] initWithCustomView:[self toucheBarre:t[0] code:[t[1] shortValue] bascule:[t[2] boolValue]]];
        // iOS 26 : la capsule de verre propre à chaque élément décale les icônes.
        if (@available(iOS 26.0, *)) {
            element.hidesSharedBackground = YES;
        }
        [elements addObject:element];
    }
    [elements addObject:[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil]];
    UIToolbar *barre = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, self.bounds.size.width, 44)];
    barre.items = elements;
    return barre;
}

- (void)ouvrirClavier {
    AccioTrace(AccioDebug, @"Clavier ouvert");
    _champ.delegate = self;
    // « 0 » sert de repère : effacé, c'est un retour arrière ; tout ce qui suit a été tapé.
    _champ.text = @"0";
    _champ.inputAccessoryView = [self barreClavier];
    [_champ becomeFirstResponder];
    [_champ addTarget:self action:@selector(texteTape:) forControlEvents:UIControlEventEditingChanged];
    // Annuler dérèglerait le repère.
    [_champ.undoManager disableUndoRegistration];
    _clavierOuvert = YES;
}

- (void)fermerClavier {
    AccioTrace(AccioDebug, @"Clavier fermé");
    [_champ resignFirstResponder];
    _clavierOuvert = NO;
}

- (void)toucheBarreTouchee:(AccioToucheBarre *)touche {
    if (touche.bascule) {
        touche.enfoncee = !touche.enfoncee;
        touche.imageView.backgroundColor = touche.enfoncee ? [BureauAccentOnDark() colorWithAlphaComponent:0.36] : UIColor.blackColor;
    }
    short code = touche.code;
    if (code == 0) {
        [_champ resignFirstResponder];
        _clavierOuvert = NO;
    } else if (!touche.bascule) {
        AccioTaper(code);
    } else if (touche.enfoncee) {
        AccioSendKeyboardEvent(code, ACCIO_TOUCHE_ENFONCEE, 0);
        [_touchesTenues addObject:@(code)];
    } else {
        AccioSendKeyboardEvent(code, ACCIO_TOUCHE_RELACHEE, 0);
        [_touchesTenues removeObject:@(code)];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)champ {
    AccioTaper(0x0D);
    return NO;
}

// Clavier fermé : les touches tenues de la barre sont relâchées.
- (void)textFieldDidEndEditing:(UITextField *)champ {
    for (NSNumber *code in _touchesTenues) {
        AccioSendKeyboardEvent(code.shortValue, ACCIO_TOUCHE_RELACHEE, 0);
    }
    [_touchesTenues removeAllObjects];
}

- (void)texteTape:(UITextField *)champ {
    NSString *texte = champ.text;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        if (texte.length == 0) {
            AccioTaper(0x08);
            return;
        }
        NSMutableData *touches = [NSMutableData data];
        for (NSUInteger i = 1; i < texte.length; i++) {
            AccioTouche touche = [AccioClavier toucheDuCaractere:[texte characterAtIndex:i] modificateurs:0];
            if (touche.touche == 0) {
                // Un caractère sans touche : tout le texte part en UTF-8, sans le repère.
                const char *utf8 = texte.UTF8String;
                AccioSendUtf8TextEvent(utf8 + 1, (unsigned int)strlen(utf8) - 1);
                return;
            }
            [touches appendBytes:&touche length:sizeof touche];
        }
        const AccioTouche *liste = touches.bytes;
        for (NSUInteger i = 0; i < touches.length / sizeof(AccioTouche); i++) {
            AccioTaperTouche(liste[i]);
        }
    });
    champ.text = @"0";
    UITextPosition *fin = champ.endOfDocument;
    champ.selectedTextRange = [champ textRangeFromPosition:fin toPosition:fin];
}

#pragma mark - Souris Citrix X1

- (void)connectedStateDidChangeWithIdentifier:(NSUUID *)identifier isConnected:(BOOL)isConnected {
    AccioTrace(AccioInfo, @"Souris X1 %@ : %@", identifier, isConnected ? @"connectée" : @"déconnectée");
}

- (void)mouseDidMoveWithIdentifier:(NSUUID *)identifier deltaX:(int16_t)deltaX deltaY:(int16_t)deltaY {
    _x1X += deltaX / AccioDiviseurX1;
    _x1Y += deltaY / AccioDiviseurX1;
    short x = (short)_x1X;
    short y = (short)_x1Y;
    if (x == 0 && y == 0) return;
    AccioSendMouseMoveEvent(x, y);
    _x1X -= x;
    _x1Y -= y;
}

static int AccioBoutonX1(enum X1MouseButton bouton) {
    switch (bouton) {
        case X1MouseButtonLeft: return ACCIO_SOURIS_GAUCHE;
        case X1MouseButtonRight: return ACCIO_SOURIS_DROIT;
        case X1MouseButtonMiddle: return ACCIO_SOURIS_MILIEU;
        default: return -1;
    }
}

- (void)mouseDownWithIdentifier:(NSUUID *)identifier button:(enum X1MouseButton)button {
    AccioSendMouseButtonEvent(ACCIO_BOUTON_ENFONCE, AccioBoutonX1(button));
}

- (void)mouseUpWithIdentifier:(NSUUID *)identifier button:(enum X1MouseButton)button {
    AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, AccioBoutonX1(button));
}

- (void)wheelDidScrollWithIdentifier:(NSUUID *)identifier deltaZ:(int8_t)deltaZ {
    AccioSendScrollEvent(deltaZ);
}

@end
