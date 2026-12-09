#import "AccioSchema.h"

static NSAttributeDescription *AccioChamp(NSString *nom, NSAttributeType type, BOOL facultatif, id initiale) {
    NSAttributeDescription *champ = [[NSAttributeDescription alloc] init];
    champ.name = nom;
    champ.attributeType = type;
    champ.optional = facultatif;
    champ.defaultValue = initiale;
    return champ;
}

static NSEntityDescription *AccioTable(NSString *nom) {
    NSEntityDescription *table = [[NSEntityDescription alloc] init];
    table.name = nom;
    table.managedObjectClassName = NSStringFromClass(NSManagedObject.class);
    return table;
}

NSManagedObjectModel *AccioSchemaBase(void) {
    static NSManagedObjectModel *schema;
    static dispatch_once_t une;
    dispatch_once(&une, ^{
        const NSAttributeType texte = NSStringAttributeType, nombre = NSInteger32AttributeType;
        const NSAttributeType ouiNon = NSBooleanAttributeType, octets = NSBinaryDataAttributeType;
        NSEntityDescription *pc = AccioTable(@"Host"), *appli = AccioTable(@"App");
        NSEntityDescription *reglages = AccioTable(@"Settings");

        // Un PC possède ses applis : les supprimer avec lui.
        NSRelationshipDescription *applis = [[NSRelationshipDescription alloc] init];
        NSRelationshipDescription *proprietaire = [[NSRelationshipDescription alloc] init];
        applis.name = @"appList";
        applis.destinationEntity = appli;
        applis.optional = YES;
        applis.minCount = 0;
        applis.maxCount = 0;
        applis.deleteRule = NSCascadeDeleteRule;
        proprietaire.name = @"host";
        proprietaire.destinationEntity = pc;
        proprietaire.optional = NO;
        proprietaire.minCount = 0;
        proprietaire.maxCount = 1;
        proprietaire.deleteRule = NSNullifyDeleteRule;
        applis.inverseRelationship = proprietaire;
        proprietaire.inverseRelationship = applis;

        pc.properties = @[
            AccioChamp(@"name", texte, NO, nil),
            AccioChamp(@"uuid", texte, YES, nil),
            AccioChamp(@"address", texte, YES, nil),
            AccioChamp(@"externalAddress", texte, YES, nil),
            AccioChamp(@"localAddress", texte, YES, nil),
            AccioChamp(@"ipv6Address", texte, YES, nil),
            AccioChamp(@"mac", texte, YES, nil),
            AccioChamp(@"serverCert", octets, YES, nil),
            AccioChamp(@"pairState", nombre, YES, @0),
            AccioChamp(@"serverCodecModeSupport", nombre, NO, @0),
            applis,
        ];
        appli.properties = @[
            AccioChamp(@"id", texte, NO, nil),
            AccioChamp(@"name", texte, NO, nil),
            AccioChamp(@"hdrSupported", ouiNon, NO, @NO),
            AccioChamp(@"hidden", ouiNon, NO, @NO),
            proprietaire,
        ];
        reglages.properties = @[
            AccioChamp(@"uniqueId", texte, NO, nil),
            AccioChamp(@"bitrate", nombre, NO, @10000),
            AccioChamp(@"framerate", nombre, NO, @60),
            AccioChamp(@"width", nombre, NO, @1280),
            AccioChamp(@"height", nombre, NO, @720),
            AccioChamp(@"audioConfig", nombre, NO, @2),
            AccioChamp(@"onscreenControls", nombre, NO, @1),
            AccioChamp(@"preferredCodec", nombre, NO, @0),
            AccioChamp(@"deviceGyroMode", nombre, YES, @0),
            AccioChamp(@"useFramePacing", ouiNon, NO, @NO),
            AccioChamp(@"multiController", ouiNon, NO, @YES),
            AccioChamp(@"swapABXYButtons", ouiNon, NO, @NO),
            AccioChamp(@"playAudioOnPC", ouiNon, NO, @NO),
            AccioChamp(@"optimizeGames", ouiNon, NO, @YES),
            AccioChamp(@"enableHdr", ouiNon, NO, @NO),
            AccioChamp(@"btMouseSupport", ouiNon, NO, @NO),
            AccioChamp(@"absoluteTouchMode", ouiNon, NO, @NO),
            AccioChamp(@"statsOverlay", ouiNon, NO, @NO),
        ];

        schema = [[NSManagedObjectModel alloc] init];
        schema.entities = @[pc, appli, reglages];
    });
    return schema;
}
