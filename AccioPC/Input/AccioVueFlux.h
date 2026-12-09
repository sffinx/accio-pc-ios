// Accio PC — vue qui reçoit l'image du PC et tout ce que l'utilisateur fait dessus :
// toucher, stylet, souris, molette, clavier.

#import <UIKit/UIKit.h>
#import "AccioPC-Swift.h"
#import "AccioParametresSession.h"

NS_ASSUME_NONNULL_BEGIN

@protocol AccioVueFluxDelegue <NSObject>
// Un doigt vient de se poser ; « terminée » 2 s après le dernier geste.
- (void)interactionCommencee;
- (void)interactionTerminee;
@end

@interface AccioVueFlux : UIView <X1KitMouseDelegate, UITextFieldDelegate, UIPointerInteractionDelegate>

- (void)preparer:(id<AccioVueFluxDelegue>)delegue config:(AccioParametresSession *)config;

// Partie de la vue occupée par l'image, proportions du PC conservées.
- (CGSize)tailleImage;
// Pointeur du PC à cet endroit de la vue. Une vraie souris n'envoie que les changements.
- (void)placerCurseur:(CGPoint)point souris:(BOOL)souris;

@property (nonatomic, readonly) CGSize bureauVideoSize;
- (void)bureauSetVideoSize:(CGSize)size;
- (void)bureauSyncCursor;

@end

NS_ASSUME_NONNULL_END
