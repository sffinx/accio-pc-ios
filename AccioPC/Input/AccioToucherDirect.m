// Accio PC — un doigt posé = clic gauche tenu à cet endroit ; tenu immobile, il devient
// un clic droit. Un second toucher juste après le premier, au même endroit, ne déplace
// pas le pointeur : le double-clic tombe au même point.

#import "AccioToucherDirect.h"
#import "../Stream/StreamInput.h"
#import "AccioVueFlux.h"
#include "StreamTypes.h"

static const float AccioDelaiClicDroit = 0.650f;
static const float AccioTolerancePression = 0.01f;   // part de l'écran
static const float AccioDelaiDoubleClic = 0.250f;
static const float AccioToleranceDoubleClic = 0.025f; // part de l'écran

@implementation AccioToucherDirect {
    __weak AccioVueFlux *_vue;
    NSTimer *_minuteurClicDroit;
    CGPoint _pointPose;
    NSTimeInterval _instantLeve;
    CGPoint _pointLeve;
}

- (instancetype)initAvecVue:(AccioVueFlux *)vue {
    if ((self = [super init])) {
        _vue = vue;
    }
    return self;
}

// Distance entre deux points, en part de la largeur et de la hauteur de la vue.
- (CGFloat)ecartRelatif:(CGPoint)a avec:(CGPoint)b {
    CGSize taille = _vue.bounds.size;
    return hypot(a.x / taille.width - b.x / taille.width, a.y / taille.height - b.y / taille.height);
}

- (void)clicDroit:(NSTimer *)minuteur {
    AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, ACCIO_SOURIS_GAUCHE);
    AccioSendMouseButtonEvent(ACCIO_BOUTON_ENFONCE, ACCIO_SOURIS_DROIT);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (event.allTouches.count > 1) return;
    UITouch *doigt = touches.anyObject;
    CGPoint point = [doigt locationInView:_vue];
    BOOL doubleClic = doigt.timestamp - _instantLeve <= AccioDelaiDoubleClic &&
        [self ecartRelatif:point avec:_pointLeve] <= AccioToleranceDoubleClic;
    if (!doubleClic) [_vue placerCurseur:point souris:NO];
    AccioSendMouseButtonEvent(ACCIO_BOUTON_ENFONCE, ACCIO_SOURIS_GAUCHE);
    _minuteurClicDroit = [NSTimer scheduledTimerWithTimeInterval:AccioDelaiClicDroit target:self
                                                        selector:@selector(clicDroit:) userInfo:nil repeats:NO];
    _pointPose = point;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (event.allTouches.count > 1) return;
    CGPoint point = [touches.anyObject locationInView:_vue];
    if ([self ecartRelatif:point avec:_pointPose] > AccioTolerancePression) {
        [_minuteurClicDroit invalidate];
        _minuteurClicDroit = nil;
    }
    [_vue placerCurseur:point souris:NO];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (event.allTouches.count != touches.count) return;
    [_minuteurClicDroit invalidate];
    _minuteurClicDroit = nil;
    // Le clic droit a pu commencer : les deux boutons sont relâchés.
    AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, ACCIO_SOURIS_GAUCHE);
    AccioSendMouseButtonEvent(ACCIO_BOUTON_RELACHE, ACCIO_SOURIS_DROIT);
    UITouch *doigt = touches.anyObject;
    _instantLeve = doigt.timestamp;
    _pointLeve = [doigt locationInView:_vue];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchesEnded:touches withEvent:event];
}

@end
