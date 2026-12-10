// Identité ML-DSA-87 (FIPS 204) de ce téléphone, créée par le moteur natif (aws-lc) au premier
// besoin et gardée dans le trousseau, à côté de l'identité classique. Fichier à part : le banc
// d'essai de l'identité classique se compile sans le moteur natif.

#import "AccioIdentite.h"
#import "Journal.h"
#import <Security/Security.h>
#include <openssl/crypto.h>
#include <stdlib.h>
#include <string.h>

#import "accio_punktfunk.h"

static NSData *AccioCertificatPQ, *AccioClePQ;
static NSString *const AccioCompteTrousseauPQ = @"AccioIdentitePQ";
// Tampons de PEM du moteur : un certificat ML-DSA-87 fait environ 10 Kio en PEM.
static const size_t AccioCapacitePQ = 16384;

@implementation AccioIdentite (PostQuantique)

+ (NSData *)certificatPQ {
    if (AccioCertificatPQ == nil) [self preparerPQ];
    return AccioCertificatPQ;
}

+ (NSData *)clePQ {
    if (AccioClePQ == nil) [self preparerPQ];
    return AccioClePQ;
}

// Lit l'identité ML-DSA-87 du trousseau, ou la crée (moteur natif, aws-lc) et vérifie son écriture.
+ (void)preparerPQ {
    @synchronized(self) {
        if (AccioCertificatPQ && AccioClePQ) return;
        NSDictionary *item = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                               (__bridge id)kSecAttrService: NSBundle.mainBundle.bundleIdentifier,
                               (__bridge id)kSecAttrAccount: AccioCompteTrousseauPQ};
        NSMutableDictionary *query = [item mutableCopy];
        query[(__bridge id)kSecReturnData] = @YES;
        CFTypeRef stored = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &stored);
        NSDictionary *identite = nil;
        if (status == errSecSuccess) {
            identite = [NSPropertyListSerialization propertyListWithData:CFBridgingRelease(stored) options:0 format:nil error:nil];
        } else if (status == errSecItemNotFound) {
            char *certificat = calloc(AccioCapacitePQ, 1), *cle = calloc(AccioCapacitePQ, 1);
            if (certificat && cle && punktfunk_generate_identity_mldsa87(certificat, AccioCapacitePQ, cle, AccioCapacitePQ) == PUNKTFUNK_STATUS_OK) {
                identite = @{@"cert": [NSData dataWithBytes:certificat length:strlen(certificat)],
                             @"key": [NSData dataWithBytes:cle length:strlen(cle)]};
            }
            if (cle) OPENSSL_cleanse(cle, AccioCapacitePQ);
            free(certificat);
            free(cle);
            NSData *encoded = identite ? [NSPropertyListSerialization dataWithPropertyList:identite
                format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] : nil;
            if (!encoded) {
                AccioTrace(AccioErreur, @"Création de l’identité post-quantique impossible.");
                return;
            }
            NSMutableDictionary *insert = [item mutableCopy];
            insert[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
            insert[(__bridge id)kSecValueData] = encoded;
            status = SecItemAdd((__bridge CFDictionaryRef)insert, NULL);
            if (status == errSecSuccess) status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &stored);
            if (status != errSecSuccess || ![CFBridgingRelease(stored) isEqual:encoded]) {
                AccioTrace(AccioErreur, @"Écriture de l’identité post-quantique non vérifiée (%d).", (int)status);
                return;
            }
        } else {
            AccioTrace(AccioErreur, @"Trousseau indisponible pour l’identité post-quantique (%d).", (int)status);
            return;
        }
        NSData *certificat = [identite isKindOfClass:NSDictionary.class] ? identite[@"cert"] : nil;
        NSData *cle = [identite isKindOfClass:NSDictionary.class] ? identite[@"key"] : nil;
        if (![certificat isKindOfClass:NSData.class] || ![cle isKindOfClass:NSData.class] || !certificat.length || !cle.length) {
            AccioTrace(AccioErreur, @"Identité post-quantique du trousseau illisible.");
            return;
        }
        AccioCertificatPQ = certificat;
        AccioClePQ = cle;
    }
}

@end
