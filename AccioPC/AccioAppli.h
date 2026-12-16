// Accio PC — délégué de l'appli : fenêtre, services au lancement, raccourcis de l'écran d'accueil.

#import <UIKit/UIKit.h>

@interface AccioAppli : UIResponder <UIApplicationDelegate>
+ (NSData *)captureDiagnostic;

@property (nonatomic) UIWindow *window;
// PC demandé par un raccourci (« * » : le dernier utilisé), pris en charge par « Mes PC ».
@property (nonatomic) NSString *pcUuidToLoad;
@property (nonatomic, copy) void (^shortcutCompletionHandler)(BOOL);

@end
