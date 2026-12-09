// Accio PC — écran d'une session : l'image du PC, les entrées, la barre d'outils, les messages.

#import <UIKit/UIKit.h>
#import "AccioConnexion.h"
#import "AccioManettes.h"
#import "AccioParametresSession.h"
#import "AccioVueFlux.h"

@interface AccioEcranSession : UIViewController <AccioSessionDelegue, AccioManettesDelegue, AccioVueFluxDelegue, UIScrollViewDelegate>

@property (nonatomic) AccioParametresSession *streamConfig;

// Diagnostic : chiffres de la session affichée (nil sans session).
+ (NSDictionary *)bureauCurrentLiveFigures;

@end
