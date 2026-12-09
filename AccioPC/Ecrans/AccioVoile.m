// Accio PC — voile d'attente, de la couleur du foyer. Il n'apparaît que si l'attente dure (pas
// d'éclair pour une réponse rapide) et en fondu ; il bloque pourtant les touchers tout de suite.

#import "AccioVoile.h"
#import "../Utility/BureauFire.h"
#import "../Utility/BureauPalette.h"

@implementation AccioVoile {
    BOOL _affiche;
    BureauFlameSpinnerView *_flamme;
}

- (instancetype)init {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
        self.modalPresentationStyle = UIModalPresentationOverCurrentContext;
    }
    return self;
}

- (void)loadView {
    UIView *vue = [[UIView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    vue.opaque = NO;
    vue.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.view = vue;
}

// La flamme d'attente, au centre, plutôt que la roue du système.
- (void)viewDidLoad {
    [super viewDidLoad];
    _flamme = [[BureauFlameSpinnerView alloc] initWithFrame:CGRectMake(0, 0, 30, 36)];
    [self.view addSubview:_flamme];
}

// Centrée à nouveau après une rotation.
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _flamme.center = CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bureauShowVeil:YES];
    self.view.alpha = 0;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [UIView animateWithDuration:0.25 delay:0.3 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.view.alpha = 1;
    } completion:nil];
}

- (void)bureauShowVeil:(BOOL)shown {
    self.view.backgroundColor = shown ? [BureauHearth() colorWithAlphaComponent:0.45] : UIColor.clearColor;
    _flamme.alpha = shown ? 1 : 0;
}

// Un message montré par-dessus l'attente (code d'association, erreur) a son propre fond et sa
// propre flamme : le voile et sa flamme s'effacent, et bloquent toujours les touchers. Ils
// reviennent si l'attente continue après son départ (les applis du PC après l'association).
// Avant la 0.11.2-alpha, une seconde flamme flottait au milieu de l'écran, au-dessus de la carte.
- (void)presentViewController:(UIViewController *)viewControllerToPresent animated:(BOOL)flag completion:(void (^)(void))completion {
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self bureauShowVeil:NO];
    } completion:nil];
    [super presentViewController:viewControllerToPresent animated:flag completion:completion];
}

- (void)dismissViewControllerAnimated:(BOOL)flag completion:(void (^)(void))completion {
    if (self.presentedViewController == nil) {
        [super dismissViewControllerAnimated:flag completion:completion];
        return;
    }
    [super dismissViewControllerAnimated:flag completion:^{
        if (self->_affiche && self.presentedViewController == nil) {
            [UIView animateWithDuration:0.25 delay:0.3 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
                [self bureauShowVeil:YES];
            } completion:nil];
        }
        if (completion) {
            completion();
        }
    }];
}

- (void)montrer:(void (^)(void))fin {
    if (_affiche) {
        AccioTrace(AccioErreur, @"Voile d'attente déjà affiché");
        if (fin) fin();
        return;
    }
    _affiche = YES;
    AccioTrace(AccioInfo, @"Voile d'attente : présentation");
    [[self ecranDuDessus] presentViewController:self animated:NO completion:^{
        AccioTrace(AccioInfo, @"Voile d'attente affiché");
        if (fin) fin();
    }];
}

// « affiche » ne repasse à NON qu'une fois le voile retiré : une demande d'affichage pendant le
// retrait (appli mise en pause puis reprise aussitôt) est alors ignorée, plutôt que de présenter
// deux fois le même écran, ce qui arrêterait l'appli.
- (void)cacher:(void (^)(void))fin {
    if (!_affiche) {
        if (fin) fin();
        return;
    }
    AccioTrace(AccioInfo, @"Voile d'attente : retrait");
    [self dismissViewControllerAnimated:NO completion:^{
        AccioTrace(AccioInfo, @"Voile d'attente retiré");
        self->_affiche = NO;
        if (fin) fin();
    }];
}

- (BOOL)affiche {
    return _affiche;
}

// Écran au premier plan : la racine de la fenêtre, ou ce qu'elle présente, en remontant.
- (UIViewController *)ecranDuDessus {
    UIViewController *ecran = UIApplication.sharedApplication.delegate.window.rootViewController;
    while (ecran.presentedViewController != nil) {
        ecran = ecran.presentedViewController;
    }
    return ecran;
}

@end
