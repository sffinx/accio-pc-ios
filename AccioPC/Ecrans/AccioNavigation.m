// Accio PC — navigation de l'appli. Les orientations, les bords et la barre d'accueil viennent
// déjà de l'écran du dessus (catégorie AccioOrientation, dans AccioEcranSession.m) ; la capture
// du pointeur aussi, ici.

#import "AccioNavigation.h"

@implementation AccioNavigation

- (UIViewController *)childViewControllerForPointerLock {
    return self.topViewController;
}

@end
