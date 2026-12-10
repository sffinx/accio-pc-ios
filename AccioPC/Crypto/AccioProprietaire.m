// Clé de propriétaire : entropie dans le Trousseau iCloud, phrase de secours (libs/acciocode).

#import "AccioProprietaire.h"
#import "Journal.h"
#import <Security/Security.h>
#include <openssl/crypto.h>

#import "accio_code.h"

static NSString *const AccioCompteProprietaire = @"AccioProprietaire";
static const NSUInteger AccioEntropie = 16;

@implementation AccioProprietaire

// Élément du trousseau : synchronisé par le trousseau iCloud, jamais limité à cet appareil.
+ (NSDictionary *)element {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: NSBundle.mainBundle.bundleIdentifier ?: @"AccioPC",
             (__bridge id)kSecAttrAccount: AccioCompteProprietaire,
             (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny};
}

// {entropie, precedente, notee} ; @{} si aucun ; nil si le trousseau est illisible.
+ (NSDictionary *)lire {
    NSMutableDictionary *query = [[self element] mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef stored = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &stored);
    if (status == errSecItemNotFound) return @{};
    if (status != errSecSuccess) {
        AccioTrace(AccioErreur, @"Trousseau indisponible pour la clé de propriétaire (%d).", (int)status);
        return nil;
    }
    NSDictionary *contenu = [NSPropertyListSerialization propertyListWithData:CFBridgingRelease(stored) options:0
                                                                       format:nil error:nil];
    NSData *entropie = [contenu isKindOfClass:NSDictionary.class] ? contenu[@"entropie"] : nil;
    if (![entropie isKindOfClass:NSData.class] || entropie.length != AccioEntropie) {
        AccioTrace(AccioErreur, @"Clé de propriétaire du trousseau illisible.");
        return nil;
    }
    return contenu;
}

// Écrit le contenu puis vérifie sa relecture ; NO si le trousseau refuse.
+ (BOOL)ecrire:(NSDictionary *)contenu {
    NSData *encode = [NSPropertyListSerialization dataWithPropertyList:contenu format:NSPropertyListBinaryFormat_v1_0
                                                               options:0 error:nil];
    if (!encode) return NO;
    NSDictionary *maj = @{(__bridge id)kSecValueData: encode};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)[self element], (__bridge CFDictionaryRef)maj);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *ajout = [[self element] mutableCopy];
        ajout[(__bridge id)kSecAttrSynchronizable] = @YES;
        ajout[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlocked;
        ajout[(__bridge id)kSecValueData] = encode;
        status = SecItemAdd((__bridge CFDictionaryRef)ajout, NULL);
    }
    NSDictionary *relu = status == errSecSuccess ? [self lire] : nil;
    if (![relu isEqual:contenu]) {
        AccioTrace(AccioErreur, @"Écriture de la clé de propriétaire non vérifiée (%d).", (int)status);
        return NO;
    }
    return YES;
}

+ (NSData *)entropie {
    @synchronized (self) { return [self lire][@"entropie"]; }
}

+ (NSData *)entropiePrecedente {
    @synchronized (self) {
        NSData *precedente = [self lire][@"precedente"];
        return [precedente isKindOfClass:NSData.class] && precedente.length == AccioEntropie ? precedente : nil;
    }
}

+ (NSData *)entropieNeuve {
    NSMutableData *entropie = [NSMutableData dataWithLength:AccioEntropie];
    return SecRandomCopyBytes(kSecRandomDefault, AccioEntropie, entropie.mutableBytes) == errSecSuccess ? entropie : nil;
}

+ (NSData *)entropieOuNouvelle {
    @synchronized (self) {
        NSDictionary *contenu = [self lire];
        if (!contenu) return nil;
        if (contenu[@"entropie"]) return contenu[@"entropie"];
        NSData *entropie = [self entropieNeuve];
        if (!entropie || ![self ecrire:@{@"entropie": entropie, @"notee": @NO}]) return nil;
        AccioTrace(AccioInfo, @"Clé de propriétaire créée.");
        return entropie;
    }
}

+ (BOOL)adopter:(NSData *)entropie {
    if (entropie.length != AccioEntropie) return NO;
    @synchronized (self) {
        NSDictionary *contenu = [self lire];
        if (!contenu) return NO;
        if ([contenu[@"entropie"] isEqual:entropie]) return [self ecrire:@{@"entropie": entropie, @"notee": @YES}];
        NSMutableDictionary *nouveau = [@{@"entropie": entropie, @"notee": @YES} mutableCopy];
        if (contenu[@"entropie"]) nouveau[@"precedente"] = contenu[@"entropie"];
        return [self ecrire:nouveau];
    }
}

+ (NSData *)renouveler {
    @synchronized (self) {
        NSDictionary *contenu = [self lire];
        NSData *actuelle = contenu[@"entropie"], *entropie = [self entropieNeuve];
        if (!actuelle || !entropie) return nil;
        if (![self ecrire:@{@"entropie": entropie, @"precedente": actuelle, @"notee": @NO}]) return nil;
        AccioTrace(AccioInfo, @"Clé de propriétaire renouvelée.");
        return entropie;
    }
}

+ (void)oublierPrecedente {
    @synchronized (self) {
        NSMutableDictionary *contenu = [[self lire] mutableCopy];
        if (!contenu[@"precedente"]) return;
        [contenu removeObjectForKey:@"precedente"];
        [self ecrire:contenu];
    }
}

+ (BOOL)phraseNotee {
    @synchronized (self) { return [[self lire][@"notee"] isEqual:@YES]; }
}

+ (void)notePhrase {
    @synchronized (self) {
        NSMutableDictionary *contenu = [[self lire] mutableCopy];
        if (!contenu[@"entropie"]) return;
        contenu[@"notee"] = @YES;
        [self ecrire:contenu];
    }
}

+ (NSData *)graine:(NSData *)entropie {
    NSMutableData *graine = [NSMutableData dataWithLength:32];
    if (entropie.length != AccioEntropie || !accio_proprietaire_graine(entropie.bytes, graine.mutableBytes)) return nil;
    return graine;
}

+ (NSString *)phrase:(NSData *)entropie {
    char mots[256] = {0};
    if (entropie.length != AccioEntropie || !accio_phrase_mots(entropie.bytes, mots, sizeof(mots))) return nil;
    NSString *phrase = [NSString stringWithUTF8String:mots].precomposedStringWithCanonicalMapping;
    OPENSSL_cleanse(mots, sizeof(mots));
    return phrase;
}

+ (NSData *)entropieDePhrase:(NSString *)saisie {
    NSMutableData *entropie = [NSMutableData dataWithLength:AccioEntropie];
    const char *texte = saisie.decomposedStringWithCanonicalMapping.UTF8String;
    if (!texte || !accio_phrase_entropie(texte, entropie.mutableBytes)) return nil;
    return entropie;
}

+ (NSArray<NSString *> *)suggestions:(NSString *)debut nombre:(NSUInteger)nombre {
    char sortie[512] = {0};
    const char *texte = debut.decomposedStringWithCanonicalMapping.UTF8String;
    if (!texte || nombre == 0 || !accio_phrase_suggestions(texte, MIN(nombre, (NSUInteger)16), sortie, sizeof(sortie))) return @[];
    NSMutableArray<NSString *> *mots = [NSMutableArray array];
    for (NSString *mot in [[NSString stringWithUTF8String:sortie] componentsSeparatedByString:@"\n"]) {
        if (mot.length) [mots addObject:mot.precomposedStringWithCanonicalMapping];
    }
    return mots;
}

+ (NSString *)nomDemande:(NSData *)empreinte {
    char nom[17] = {0};
    if (empreinte.length != 32 || !accio_proprietaire_nom_demande(empreinte.bytes, nom)) return nil;
    return [NSString stringWithUTF8String:nom];
}

@end
