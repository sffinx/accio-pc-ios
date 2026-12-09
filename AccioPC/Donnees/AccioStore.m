#include "../Compatibility/InstallationIdentity.h"
#import "AccioStore.h"
#import "AccioSchema.h"
#import "Journal.h"

@implementation AccioSettings
@end

static NSArray<NSString *> *AccioClesReglages(void) {
    return @[@"bitrate", @"framerate", @"height", @"width", @"audioConfig", @"onscreenControls",
             @"preferredCodec", @"useFramePacing", @"multiController", @"swapABXYButtons", @"playAudioOnPC",
             @"optimizeGames", @"enableHdr", @"btMouseSupport", @"absoluteTouchMode", @"statsOverlay"];
}

// Les anciennes versions gardaient l'IPv6 sans crochets, ou « (null) » quand il n'y en avait pas.
static NSString *AccioIPv6Lisible(NSString *valeur) {
    if (valeur.length == 0 || [valeur containsString:@"(null)"]) return nil;
    return [valeur containsString:@"["] ? valeur : [AccioAdresse avecHote:valeur port:47989];
}

static AccioHost *AccioCopiePC(NSManagedObject *fiche) {
    AccioHost *pc = [[AccioHost alloc] init];
    pc.name = [fiche valueForKey:@"name"];
    pc.uuid = [fiche valueForKey:@"uuid"];
    pc.address = [fiche valueForKey:@"address"];
    pc.externalAddress = [fiche valueForKey:@"externalAddress"];
    pc.localAddress = [fiche valueForKey:@"localAddress"];
    pc.ipv6Address = AccioIPv6Lisible([fiche valueForKey:@"ipv6Address"]);
    pc.mac = [fiche valueForKey:@"mac"];
    pc.serverCert = [fiche valueForKey:@"serverCert"];
    pc.serverCodecModeSupport = [[fiche valueForKey:@"serverCodecModeSupport"] intValue];
    // Sans certificat épinglé, un état « associé » enregistré ne vaut plus.
    pc.pairState = pc.serverCert ? [[fiche valueForKey:@"pairState"] intValue] : PairStateUnpaired;
    NSMutableSet *applis = [NSMutableSet set];
    for (NSManagedObject *ficheAppli in [fiche valueForKey:@"appList"]) {
        AccioApp *app = [[AccioApp alloc] init];
        app.host = pc;
        app.id = [ficheAppli valueForKey:@"id"];
        app.name = [ficheAppli valueForKey:@"name"];
        app.hdrSupported = [[ficheAppli valueForKey:@"hdrSupported"] boolValue];
        app.hidden = [[ficheAppli valueForKey:@"hidden"] boolValue];
        [applis addObject:app];
    }
    pc.appList = applis;
    return pc;
}

static AccioSettings *AccioCopieReglages(NSManagedObject *fiche) {
    AccioSettings *copie = [[AccioSettings alloc] init];
    for (NSString *cle in AccioClesReglages()) {
        id valeur = [fiche valueForKey:cle];
        if (valeur != nil) [copie setValue:valeur forKey:cle];
    }
    copie.uniqueId = [fiche valueForKey:@"uniqueId"];
    return copie;
}

static BOOL AccioOuvrirBase(NSPersistentStoreCoordinator *coordinateur, NSURL *fichier, NSError **erreur) {
    NSDictionary *options = @{NSMigratePersistentStoresAutomaticallyOption: @YES,
                              NSInferMappingModelAutomaticallyOption: @YES};
    return [coordinateur addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:fichier
                                            options:options error:erreur] != nil;
}

// Une base illisible est mise de côté avec ses journaux SQLite, pas effacée.
static void AccioMettreDeCote(NSURL *fichier) {
    for (NSString *suffixe in @[@"", @"-wal", @"-shm"]) {
        NSString *source = [fichier.path stringByAppendingString:suffixe];
        NSString *cible = [source stringByAppendingString:@".illisible"];
        [NSFileManager.defaultManager removeItemAtPath:cible error:nil];
        [NSFileManager.defaultManager moveItemAtPath:source toPath:cible error:nil];
    }
}

@implementation AccioStore {
    NSManagedObjectContext *_contexte;
}

+ (AccioStore *)shared {
    static AccioStore *commune;
    static dispatch_once_t une;
    dispatch_once(&une, ^{
        NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                                inDomains:NSUserDomainMask].lastObject;
        commune = [[AccioStore alloc] initAvecFichier:[documents URLByAppendingPathComponent:AccioDatabaseFilename]];
    });
    return commune;
}

- (instancetype)initAvecFichier:(NSURL *)fichier {
    if (!(self = [super init])) return nil;
    NSPersistentStoreCoordinator *coordinateur =
        [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:AccioSchemaBase()];
    NSError *erreur = nil;
    if (!AccioOuvrirBase(coordinateur, fichier, &erreur)) {
        AccioTrace(AccioErreur, @"Base locale illisible, mise de côté : %@", erreur);
        AccioMettreDeCote(fichier);
        if (!AccioOuvrirBase(coordinateur, fichier, &erreur))
            AccioTrace(AccioErreur, @"Base locale impossible à créer : %@", erreur);
    }
    _contexte = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSPrivateQueueConcurrencyType];
    _contexte.persistentStoreCoordinator = coordinateur;
    return self;
}

#pragma mark Sur la file du contexte

- (NSArray<NSManagedObject *> *)fiches:(NSString *)table filtre:(NSPredicate *)filtre {
    NSFetchRequest *requete = [NSFetchRequest fetchRequestWithEntityName:table];
    requete.predicate = filtre;
    NSError *erreur = nil;
    NSArray *fiches = [_contexte executeFetchRequest:requete error:&erreur];
    if (fiches == nil) AccioTrace(AccioErreur, @"Lecture de la base impossible : %@", erreur);
    return fiches ?: @[];
}

- (NSManagedObject *)fichePC:(NSString *)uuid {
    if (uuid == nil) return nil;
    return [self fiches:@"Host" filtre:[NSPredicate predicateWithFormat:@"%K == %@", @"uuid", uuid]].firstObject;
}

- (NSManagedObject *)ficheAppli:(AccioApp *)app {
    NSString *pc = app.host.uuid;
    if (app.id == nil || pc == nil) return nil;
    NSPredicate *filtre = [NSPredicate predicateWithFormat:@"%K == %@ AND %K == %@", @"id", app.id, @"host.uuid", pc];
    return [self fiches:@"App" filtre:filtre].firstObject;
}

- (NSManagedObject *)ficheReglages {
    NSManagedObject *fiche = [self fiches:@"Settings" filtre:nil].firstObject;
    if (fiche == nil)
        fiche = [NSEntityDescription insertNewObjectForEntityForName:@"Settings" inManagedObjectContext:_contexte];
    if ([[fiche valueForKey:@"uniqueId"] length] == 0) {
        uint8_t hasard[8];
        arc4random_buf(hasard, sizeof hasard);
        [fiche setValue:[AccioOctets hex:[NSData dataWithBytes:hasard length:sizeof hasard]] forKey:@"uniqueId"];
        [self enregistrer];
    }
    return fiche;
}

- (void)enregistrer {
    NSError *erreur = nil;
    if (_contexte.hasChanges && ![_contexte save:&erreur]) {
        AccioTrace(AccioErreur, @"Écriture de la base impossible : %@", erreur);
        [_contexte rollback];
    }
}

#pragma mark PC et applis

- (NSArray<AccioHost *> *)hosts {
    NSMutableArray<AccioHost *> *copies = [NSMutableArray array];
    [_contexte performBlockAndWait:^{
        for (NSManagedObject *fiche in [self fiches:@"Host" filtre:nil]) [copies addObject:AccioCopiePC(fiche)];
    }];
    return copies;
}

- (void)saveHost:(AccioHost *)host {
    [_contexte performBlockAndWait:^{
        NSManagedObject *fiche = [self fichePC:host.uuid];
        if (fiche == nil)
            fiche = [NSEntityDescription insertNewObjectForEntityForName:@"Host" inManagedObjectContext:self->_contexte];
        for (NSString *cle in @[@"address", @"externalAddress", @"localAddress", @"ipv6Address", @"mac", @"serverCert"]) {
            id valeur = [host valueForKey:cle];
            if (valeur != nil) [fiche setValue:valeur forKey:cle];
        }
        [fiche setValue:host.name forKey:@"name"];
        [fiche setValue:host.uuid forKey:@"uuid"];
        [fiche setValue:@(host.serverCodecModeSupport) forKey:@"serverCodecModeSupport"];
        // A PC found by mDNS is polled over HTTP, without the pinned certificate: the PC then always
        // answers "not paired". Keep the saved pair state in that case; a poll made with the
        // certificate (HTTPS, then HTTP after a 401) still records a real unpairing.
        if (host.serverCert != nil || [fiche valueForKey:@"serverCert"] == nil)
            [fiche setValue:@(host.pairState) forKey:@"pairState"];
        [self enregistrer];
    }];
}

- (void)saveAppsOfHost:(AccioHost *)host {
    [_contexte performBlockAndWait:^{
        NSManagedObject *fichePC = [self fichePC:host.uuid];
        if (fichePC == nil) return;
        NSMutableSet<NSManagedObject *> *gardees = [NSMutableSet set];
        for (AccioApp *app in host.appList) {
            NSManagedObject *fiche = [self ficheAppli:app];
            if (fiche == nil)
                fiche = [NSEntityDescription insertNewObjectForEntityForName:@"App" inManagedObjectContext:self->_contexte];
            [fiche setValue:app.id forKey:@"id"];
            [fiche setValue:app.name forKey:@"name"];
            [fiche setValue:@(app.hdrSupported) forKey:@"hdrSupported"];
            [fiche setValue:@(app.hidden) forKey:@"hidden"];
            [fiche setValue:fichePC forKey:@"host"];
            [gardees addObject:fiche];
        }
        for (NSManagedObject *ancienne in [[fichePC valueForKey:@"appList"] copy]) {
            if (![gardees containsObject:ancienne]) [self->_contexte deleteObject:ancienne];
        }
        [fichePC setValue:gardees forKey:@"appList"];
        [self enregistrer];
    }];
}

- (void)deleteHost:(AccioHost *)host {
    [_contexte performBlockAndWait:^{
        NSManagedObject *fiche = [self fichePC:host.uuid];
        if (fiche == nil) return;
        [self->_contexte deleteObject:fiche];
        [self enregistrer];
    }];
}

- (void)deleteApp:(AccioApp *)app {
    [_contexte performBlockAndWait:^{
        NSManagedObject *fiche = [self ficheAppli:app];
        if (fiche == nil) return;
        [self->_contexte deleteObject:fiche];
        [self enregistrer];
    }];
}

#pragma mark Réglages

- (AccioSettings *)settings {
    __block AccioSettings *copie;
    [_contexte performBlockAndWait:^{
        copie = AccioCopieReglages([self ficheReglages]);
    }];
    return copie;
}

- (void)saveSettings:(AccioSettings *)settings {
    [self changeSettings:^(AccioSettings *enregistres) {
        for (NSString *cle in AccioClesReglages()) {
            id valeur = [settings valueForKey:cle];
            if (valeur != nil) [enregistres setValue:valeur forKey:cle];
        }
    }];
}

- (void)changeSettings:(void (^)(AccioSettings *settings))modification {
    [_contexte performBlockAndWait:^{
        NSManagedObject *fiche = [self ficheReglages];
        AccioSettings *copie = AccioCopieReglages(fiche);
        modification(copie);
        for (NSString *cle in AccioClesReglages()) {
            id valeur = [copie valueForKey:cle];
            if (valeur != nil) [fiche setValue:valeur forKey:cle];
        }
        [self enregistrer];
    }];
}

@end
