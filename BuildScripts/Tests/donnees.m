#import <Foundation/Foundation.h>
#import <CoreData/CoreData.h>
#import "AccioSchema.h"
#import "AccioStore.h"

#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #v); exit(1); } } while (0)

static NSArray *Tries(NSArray *elements) {
    return [elements sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
}

// En cas d'écart d'empreinte : de quoi corriger le schéma en une fois.
static void Decrire(const char *titre, NSManagedObjectModel *modele) {
    fprintf(stderr, "%s\n", titre);
    for (NSEntityDescription *table in Tries(modele.entities)) {
        fprintf(stderr, "  %s %s\n", table.name.UTF8String, table.versionHash.description.UTF8String);
        for (NSPropertyDescription *champ in Tries(table.properties)) {
            NSString *detail;
            if ([champ isKindOfClass:NSRelationshipDescription.class]) {
                NSRelationshipDescription *lien = (NSRelationshipDescription *)champ;
                detail = [NSString stringWithFormat:@"vers=%@ min=%lu max=%lu suppression=%lu ordonné=%d inverse=%@",
                          lien.destinationEntity.name, (unsigned long)lien.minCount, (unsigned long)lien.maxCount,
                          (unsigned long)lien.deleteRule, lien.ordered, lien.inverseRelationship.name];
            } else {
                NSAttributeDescription *attribut = (NSAttributeDescription *)champ;
                detail = [NSString stringWithFormat:@"type=%lu externe=%d", (unsigned long)attribut.attributeType,
                          attribut.allowsExternalBinaryDataStorage];
            }
            fprintf(stderr, "    %s facultatif=%d transitoire=%d %s %s\n", champ.name.UTF8String, champ.optional,
                    champ.transient, detail.UTF8String, champ.versionHash.description.UTF8String);
        }
    }
}

static NSManagedObject *Ajouter(NSManagedObjectContext *contexte, NSString *table, NSDictionary *valeurs) {
    NSManagedObject *fiche = [NSEntityDescription insertNewObjectForEntityForName:table inManagedObjectContext:contexte];
    [fiche setValuesForKeysWithDictionary:valeurs];
    return fiche;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        CHECK(argc == 3);
        NSManagedObjectModel *v160 = [[NSManagedObjectModel alloc] initWithContentsOfURL:[NSURL fileURLWithPath:@(argv[1])]];
        NSString *dossier = @(argv[2]);
        CHECK(v160 != nil);
        if (![v160.entityVersionHashesByName isEqual:AccioSchemaBase().entityVersionHashesByName]) {
            Decrire("Modèle de la version 160 :", v160);
            Decrire("Schéma actuel :", AccioSchemaBase());
            fprintf(stderr, "Échec : empreintes différentes\n");
            exit(1);
        }

        // Base remplie par le modèle de la 160, comme sur un téléphone qui se met à jour.
        NSURL *fichier = [NSURL fileURLWithPath:[dossier stringByAppendingPathComponent:@"Limelight_iOS.sqlite"]];
        NSData *certificat = [@"certificat épinglé" dataUsingEncoding:NSUTF8StringEncoding];
        @autoreleasepool {
            NSPersistentStoreCoordinator *coordinateur = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:v160];
            NSError *erreur = nil;
            CHECK([coordinateur addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:fichier options:nil error:&erreur]);
            NSManagedObjectContext *contexte = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSPrivateQueueConcurrencyType];
            contexte.persistentStoreCoordinator = coordinateur;
            [contexte performBlockAndWait:^{
                NSManagedObject *salon = Ajouter(contexte, @"Host", @{
                    @"name": @"PC du salon", @"uuid": @"UUID-1", @"localAddress": @"192.0.2.10",
                    @"ipv6Address": @"[(null):47989]:47989", @"serverCert": certificat, @"pairState": @2,
                    @"serverCodecModeSupport": @3});
                Ajouter(contexte, @"App", @{@"id": @"881448767", @"name": @"Bureau", @"host": salon});
                Ajouter(contexte, @"Host", @{@"name": @"Portable", @"uuid": @"UUID-2", @"address": @"192.0.2.20",
                                              @"ipv6Address": @"2001:db8::5", @"pairState": @2});
                Ajouter(contexte, @"Settings", @{
                    @"uniqueId": @"0123456789ABCDEF", @"bitrate": @30000, @"framerate": @120, @"width": @2796,
                    @"height": @1290, @"preferredCodec": @2, @"useFramePacing": @YES, @"multiController": @NO,
                    @"optimizeGames": @YES, @"onscreenControls": @0});
                NSError *echec = nil;
                CHECK([contexte save:&echec]);
            }];
        }
        NSDictionary *metadonnees = [NSPersistentStoreCoordinator metadataForPersistentStoreOfType:NSSQLiteStoreType
                                                                                              URL:fichier options:nil error:nil];
        CHECK([AccioSchemaBase() isConfiguration:nil compatibleWithStoreMetadata:metadonnees]);

        AccioStore *base = [[AccioStore alloc] initAvecFichier:fichier];
        CHECK(![NSFileManager.defaultManager fileExistsAtPath:[fichier.path stringByAppendingString:@".illisible"]]);
        NSArray<AccioHost *> *pcs = [base.hosts sortedArrayUsingSelector:@selector(comparerNom:)];
        CHECK(pcs.count == 2);
        AccioHost *salon = pcs[0], *portable = pcs[1];
        CHECK([salon.name isEqualToString:@"PC du salon"] && [salon.uuid isEqualToString:@"UUID-1"]);
        CHECK([salon.localAddress isEqualToString:@"192.0.2.10"] && salon.address == nil && salon.ipv6Address == nil);
        CHECK([salon.serverCert isEqualToData:certificat] && salon.pairState == PairStatePaired);
        CHECK(salon.serverCodecModeSupport == 3 && salon.state == StateUnknown && [salon.currentGame isEqualToString:@"0"]);
        CHECK(salon.appList.count == 1);
        AccioApp *bureau = salon.appList.anyObject;
        CHECK([bureau.id isEqualToString:@"881448767"] && [bureau.name isEqualToString:@"Bureau"] && bureau.host == salon);
        CHECK([portable.ipv6Address isEqualToString:@"[2001:db8::5]:47989"] && portable.pairState == PairStateUnpaired);

        AccioSettings *reglages = base.settings;
        CHECK([reglages.uniqueId isEqualToString:@"0123456789ABCDEF"]);
        CHECK(reglages.bitrate.intValue == 30000 && reglages.framerate.intValue == 120);
        CHECK(reglages.width.intValue == 2796 && reglages.height.intValue == 1290 && reglages.onscreenControls.intValue == 0);
        CHECK(reglages.preferredCodec == AccioCodecHEVC && reglages.useFramePacing && !reglages.multiController);
        CHECK(reglages.optimizeGames && reglages.audioConfig.intValue == 2 && !reglages.enableHdr);

        [base changeSettings:^(AccioSettings *s) {
            s.bitrate = @15000;
            s.preferredCodec = AccioCodecH264;
        }];
        // Copie incomplète, sans certificat : rien n'est effacé et l'association reste.
        AccioHost *partiel = [[AccioHost alloc] init];
        partiel.uuid = @"UUID-1";
        partiel.name = @"PC du salon";
        partiel.address = @"100.64.0.10";
        partiel.pairState = PairStateUnpaired;
        [base saveHost:partiel];
        AccioApp *jeu = [[AccioApp alloc] init];
        jeu.host = salon;
        jeu.id = @"7";
        jeu.name = @"Jeu";
        salon.appList = [NSSet setWithObject:jeu];
        [base saveAppsOfHost:salon];
        [base deleteHost:portable];

        AccioStore *relue = [[AccioStore alloc] initAvecFichier:fichier];
        NSArray<AccioHost *> *restants = relue.hosts;
        CHECK(restants.count == 1);
        AccioHost *apres = restants[0];
        CHECK([apres.address isEqualToString:@"100.64.0.10"] && [apres.localAddress isEqualToString:@"192.0.2.10"]);
        CHECK([apres.serverCert isEqualToData:certificat] && apres.pairState == PairStatePaired);
        CHECK(apres.appList.count == 1 && [[apres.appList.anyObject name] isEqualToString:@"Jeu"]);
        AccioSettings *relus = relue.settings;
        CHECK(relus.bitrate.intValue == 15000 && relus.preferredCodec == AccioCodecH264 && relus.framerate.intValue == 120);
        CHECK([relus.uniqueId isEqualToString:@"0123456789ABCDEF"]);
        [relue deleteApp:apres.appList.anyObject];
        CHECK(relue.hosts.firstObject.appList.count == 0);

        AccioStore *neuve = [[AccioStore alloc] initAvecFichier:
            [NSURL fileURLWithPath:[dossier stringByAppendingPathComponent:@"neuve.sqlite"]]];
        CHECK(neuve.hosts.count == 0 && neuve.settings.uniqueId.length == 16 && neuve.settings.bitrate.intValue == 10000);

        NSString *abimee = [dossier stringByAppendingPathComponent:@"abimee.sqlite"];
        CHECK([[@"pas une base" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:abimee atomically:YES]);
        AccioStore *reprise = [[AccioStore alloc] initAvecFichier:[NSURL fileURLWithPath:abimee]];
        CHECK([NSFileManager.defaultManager fileExistsAtPath:[abimee stringByAppendingString:@".illisible"]]);
        CHECK(reprise.hosts.count == 0 && reprise.settings.uniqueId.length == 16);

        CHECK([[AccioAdresse hote:@"[2001:db8::1]:52989"] isEqualToString:@"2001:db8::1"]);
        CHECK([AccioAdresse port:@"[2001:db8::1]:52989"] == 52989 && [AccioAdresse port:@"[2001:db8::1]"] == 47989);
        CHECK([[AccioAdresse hote:@"192.0.2.1:48010"] isEqualToString:@"192.0.2.1"] && [AccioAdresse port:@"192.0.2.1:48010"] == 48010);
        CHECK([[AccioAdresse hote:@"pc.local"] isEqualToString:@"pc.local"] && [AccioAdresse port:@"pc.local"] == 47989);
        CHECK([AccioAdresse hote:@"[2001:db8::1:5"] == nil && [AccioAdresse hote:nil] == nil);
        CHECK([[AccioAdresse avecHote:@"2001:db8::1" port:1] isEqualToString:@"[2001:db8::1]:1"]);
        CHECK([[AccioAdresse avecHote:@"192.0.2.1" port:2] isEqualToString:@"192.0.2.1:2"]);
        CHECK([[AccioOctets hex:[AccioOctets depuisHex:@"00aBfF"]] isEqualToString:@"00ABFF"]);
        CHECK([AccioOctets depuisHex:@"abc"] == nil && [AccioOctets depuisHex:@"zz"] == nil && [AccioOctets depuisHex:@""].length == 0);
        puts("Base locale : OK");
    }
    return 0;
}
