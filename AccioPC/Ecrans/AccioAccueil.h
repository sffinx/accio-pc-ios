// Accio PC — « Mes PC » : liste des PC, association, ouverture d'une session, accès partout.

#import <UIKit/UIKit.h>
#import "AccioDecouverte.h"
#import "AccioParametresSession.h"

@interface AccioAccueil : UICollectionViewController <AccioDecouverteDelegue>

// Reconnexion au retour de l'appli au premier plan.
+ (void)bureauRequestResume;
+ (void)bureauCancelResume;

// Mode données : sur réseau mobile (ou mode données réduites d'iOS), 60 i/s et débit plafonné.
+ (void)bureauStartNetworkWatch;
+ (BOOL)bureauOnMobileData;
+ (NSInteger)bureauDataModeChoice;          // 0 automatique, 1 activé, -1 désactivé
+ (void)bureauSetDataModeChoice:(NSInteger)choice;
+ (BOOL)bureauDataModeWanted;
+ (BOOL)bureauSessionInDataMode;
+ (int)bureauDataModeBitrate;

// Action « Déconnecter le PC » de l'écran d'accueil, présente pendant une session.
+ (void)bureauUpdateQuitShortcut:(BOOL)sessionOpen;
+ (void)bureauQuitSessionFromShortcut;
// « Se déconnecter » pendant une session : ferme la session sur le PC, l'appli reste ouverte.
+ (void)bureauCloseSessionOnPC;
// La session a joint le PC : sa carte n'est pas déclarée hors ligne par une recherche ratée juste après.
+ (void)bureauNoteLastHostAlive;

// Diagnostic complet (tests, contrôles, journal) envoyé au PC et partageable.
+ (void)bureauRunDiagnosticForHost:(AccioHost *)host extra:(NSDictionary *)extra;
+ (void)bureauRunDiagnosticForHost:(AccioHost *)host extra:(NSDictionary *)extra silent:(BOOL)silent reason:(NSString *)reason;
// Secousse : carte « Signaler un problème » avec la capture prise avant (JPEG), puis rapport.
+ (void)bureauReportFromShake:(NSData *)capture;
// Changement de mode d'image : ferme la session sur le PC et en ouvre une nouvelle.
+ (void)bureauRestartSessionForNewResolution;
// Fenêtre de l'accès à distance (Tailscale), aussi ouverte depuis les réglages.
- (void)bureauShowTailscale;
// « Accès partout » activé ou non (une pause garde la connexion Tailscale), déconnexion de Tailscale.
- (void)bureauSetRemoteOn:(BOOL)on;
- (void)bureauConfirmTailscaleLogout;
// Page « Accès partout » : état de Tailscale, connexion (dans l'appli), PC joint.
- (NSDictionary *)bureauTailscaleStatus;
- (BOOL)bureauSigningIn;
- (NSTimeInterval)bureauTailscaleRunningFor;
- (NSString *)bureauRelayPCName;
- (NSUInteger)bureauPairedCount;
// PC associés, par nom, comme dans « Mes PC » (réglages, « Écran du PC »).
+ (NSArray<AccioHost *> *)bureauPairedHosts;
- (void)bureauOpenFreshTailscaleLogin;
// « Prolonger » : prolonge la connexion Tailscale du téléphone avant sa fin, sans couper de session.
- (void)bureauRenewTailscale;
- (void)bureauSearchPCAgain;
// Vibration légère quand la session fermée revient dans sa ligne (déconnexion choisie).
+ (void)bureauExpectLanding;
+ (void)bureauSessionEndedByPC;
// Petite confirmation avec une coche qui se dessine.
+ (void)bureauShowDone:(NSString *)text;
+ (UIView *)bureauShowBusy:(NSString *)text;
+ (void)bureauHideBusy:(UIView *)box;
+ (void)bureauHideBusy:(UIView *)box then:(void (^)(void))then;
// Clé de propriétaire (réglages, « Sécurité ») : phrase de secours à noter, appareils à retirer.
- (void)bureauShowPhrase;
- (void)bureauShowOwnerDevices;

@end
