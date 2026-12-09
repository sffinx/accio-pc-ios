// Accio PC — voile d'attente posé sur l'écran pendant une demande au PC.

#import <UIKit/UIKit.h>

@interface AccioVoile : UIViewController

// Présenté par-dessus l'écran du premier plan ; « fin » est appelé une fois en place (ou tout
// de suite s'il l'était déjà).
- (void)montrer:(void (^)(void))fin;
// Retiré ; « fin » est appelé une fois retiré (ou tout de suite s'il ne l'était pas).
- (void)cacher:(void (^)(void))fin;
@property (nonatomic, readonly) BOOL affiche;

@end
