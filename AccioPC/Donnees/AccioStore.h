// Base locale : PC associés, leurs applis et les réglages. Utilisable depuis n'importe quel fil ;
// chaque modification est écrite tout de suite.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "AccioHost.h"
#import "AccioApp.h"
#import "AccioSettings.h"

@interface AccioStore : NSObject

@property (class, nonatomic, readonly) AccioStore *shared;
// Copie des réglages ; ils sont créés au premier appel.
@property (nonatomic, readonly) AccioSettings *settings;

- (instancetype)initAvecFichier:(NSURL *)fichier;

// Copies des PC enregistrés, avec leurs applis.
- (NSArray<AccioHost *> *)hosts;
// Crée ou met à jour le PC de même uuid. Un champ nil ne remplace pas la valeur enregistrée.
- (void)saveHost:(AccioHost *)host;
// Applis d'un PC déjà enregistré ; celles qui ne sont plus dans host.appList sont supprimées.
- (void)saveAppsOfHost:(AccioHost *)host;
- (void)deleteHost:(AccioHost *)host;
- (void)deleteApp:(AccioApp *)app;

// Écrit tous les réglages de la copie, sauf uniqueId.
- (void)saveSettings:(AccioSettings *)settings;
- (void)changeSettings:(void (^)(AccioSettings *settings))modification;

@end

// Profil d'Accio PC (AccioProfil.m)
@interface AccioStore (Bureau)
- (void)applyBureauProfile;
- (void)applyBureauProfileIfNeeded;
+ (CGSize)bureauFullScreenSize;
+ (CGSize)bureauSafeAreaSize;
+ (BOOL)bureauImageIsFullScreen;
+ (void)bureauSetImageFullScreen:(BOOL)fullScreen;
- (void)bureauSaveResolution:(CGSize)size;
@end
