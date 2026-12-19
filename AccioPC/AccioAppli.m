#include "Compatibility/InstallationIdentity.h"
// Accio PC, délégué de l’appli. La fenêtre est construite ici (aucun storyboard) et n’apparaît
// qu'à la fin du lancement : services et raccourci sont prêts quand « Mes PC » se charge.

#import "AccioAppli.h"
#import "AccioPC-Swift.h"
#import "Ecrans/AccioAccueil.h"
#import "Ecrans/AccioNavigation.h"
#import "Stream/TailscaleBridge.h"
#import "Utility/BureauDiag.h"
#import "Utility/BureauAssociation.h"
#import "Utility/BureauPalette.h"
#import "Stream/AccioRenduVideo.h"

// La fenêtre de l'appli reçoit la secousse : capture de ce qui est à l'écran (l'image du PC en
// session), puis la carte « Signaler un problème ». Clavier ouvert : la secousse reste
// « annuler la frappe » d'iOS.
@interface AccioFenetre : UIWindow
- (NSData *)bureauCapture;
@end

@implementation AccioFenetre

- (void)motionEnded:(UIEventSubtype)motion withEvent:(UIEvent *)event {
    if (motion != UIEventSubtypeMotionShake || BureauDiagKeyboardShown() ||
        [[NSUserDefaults standardUserDefaults] boolForKey:BureauDiagShakeOffKey]) {
        [super motionEnded:motion withEvent:event];
        return;
    }
    [AccioAccueil bureauReportFromShake:[self bureauCapture]];
}

// JPEG of 1600 px at most on the long side: readable, a few hundred kilobytes
- (NSData *)bureauCapture {
    // Un clavier physique peut laisser le code visible sans clavier à l’écran.
    // Le rapport reste disponible, sans photo ni contenu des champs de saisie.
    for (UIViewController *page = self.rootViewController; page; page = page.presentedViewController) {
        UIViewController *contenu = [page isKindOfClass:UINavigationController.class]
            ? ((UINavigationController *)page).visibleViewController : page;
        if ([contenu isKindOfClass:BureauScannerViewController.class] ||
            ([contenu isKindOfClass:UIAlertController.class] && ((UIAlertController *)contenu).textFields.count)) {
            return nil;
        }
    }
    UIImage *image = [AccioRenduVideo imageAffichee];
    if (image == nil) {
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.bounds];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [self drawViewHierarchyInRect:self.bounds afterScreenUpdates:NO];
        }];
    }
    CGSize size = image.size;
    CGFloat scale = MIN(1, 1600 / MAX(MAX(size.width * image.scale, size.height * image.scale), 1));
    CGSize target = CGSizeMake(round(size.width * image.scale * scale), round(size.height * image.scale * scale));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    UIImage *small = [[[UIGraphicsImageRenderer alloc] initWithSize:target format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:(CGRect){CGPointZero, target}];
    }];
    return UIImageJPEGRepresentation(small, 0.6);
}

@end

@implementation AccioAppli

+ (NSData *)captureDiagnostic {
    UIWindow *fenetre = UIApplication.sharedApplication.delegate.window;
    if (![fenetre isKindOfClass:AccioFenetre.class] || BureauDiagKeyboardShown()) return nil;
    return [(AccioFenetre *)fenetre bureauCapture];
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    [AccioActiviteSession nettoyerAuLancement];
    [self bureauPreparerFenetre];
    [self bureauDemarrerServices];
    UIApplicationShortcutItem *shortcut = launchOptions[UIApplicationLaunchOptionsShortcutItemKey];
    BOOL suite = shortcut == nil || [self bureauLancementParRaccourci:shortcut];
    [self.window makeKeyAndVisible];
    return suite;
}

// « Mes PC » à la racine d'une navigation ; la liste installe ensuite sa propre disposition.
- (void)bureauPreparerFenetre {
    self.window = [[AccioFenetre alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UICollectionViewFlowLayout *disposition = [[UICollectionViewFlowLayout alloc] init];
    AccioAccueil *accueil = [[AccioAccueil alloc] initWithCollectionViewLayout:disposition];
    self.window.rootViewController = [[AccioNavigation alloc] initWithRootViewController:accueil];
}

- (void)bureauDemarrerServices {
    BureauDiagInstall();
    // Accio PC: one accent colour (OKLCH hue 158, light/dark) for the whole interface
    self.window.tintColor = BureauAccent();
    [UISwitch appearance].onTintColor = BureauAccent();
    // Réseau privé intégré : une route native par PC associé.
    // L’identité existante reste dans Application Support/tailscale.
    NSURL *support = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *tsDir = [support URLByAppendingPathComponent:@"tailscale" isDirectory:YES];
    NSError *stateError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtURL:tsDir withIntermediateDirectories:YES attributes:nil error:&stateError] ||
        ![tsDir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:&stateError]) {
        AccioTrace(AccioErreur, @"Protection de l’état Tailscale impossible (%ld).", (long)stateError.code);
    } else {
        MBTailscaleStart((char *)tsDir.fileSystemRepresentation, (char *)"accio-pc-ios", (char *)"", 0, 0);
    }
    [AccioAccueil bureauStartNetworkWatch];
}

// Lancement depuis un raccourci : NON, pour qu'UIKit ne transmette pas une seconde fois la même
// action (performActionForShortcutItem).
- (BOOL)bureauLancementParRaccourci:(UIApplicationShortcutItem *)shortcut {
    if ([shortcut.type isEqualToString:@"BureauQuit"]) {
        [AccioAccueil bureauCancelResume];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [AccioAccueil bureauQuitSessionFromShortcut];
        });
        return NO;
    }
    // Static "Bureau du PC" action (Info.plist) has no UUID: last PC used
    _pcUuidToLoad = (NSString*)[shortcut.userInfo objectForKey:@"UUID"] ?: @"*";
    return NO;
}

// Raccourci touché pendant que l'appli tourne.
- (void)application:(UIApplication *)application performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    if ([shortcutItem.type isEqualToString:@"BureauQuit"]) {
        [AccioAccueil bureauCancelResume];
        [AccioAccueil bureauQuitSessionFromShortcut];
        completionHandler(YES);
        return;
    }
    _pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"] ?: @"*";
    self.shortcutCompletionHandler = completionHandler;
}

- (void)applicationWillTerminate:(UIApplication *)application {
    // Accio PC: app swiped away from the app switcher. iOS sends this to an app that is
    // running in the background (ours keeps running with background audio), not to a suspended
    // one. Option "Fermer la session sur le PC": ask the PC to close it (a few seconds at most).
    if ([[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyQuitOnKill]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyWillTerminate object:nil];
    }
}

@end
