#include "../Compatibility/InstallationIdentity.h"
// Identité TLS de ce téléphone : certificat et clé présentés aux PC, gardés dans le trousseau.

#import "AccioIdentite.h"
#import "Journal.h"
#import <Security/Security.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>

static NSData *AccioCertificat, *AccioCle, *AccioP12;

// Ce que `ecrire` a placé dans un tampon mémoire OpenSSL.
static NSData *AccioSortieBIO(int (^ecrire)(BIO *bio)) {
    BIO *bio = BIO_new(BIO_s_mem());
    if (bio == NULL) return nil;
    NSData *sortie = nil;
    char *octets = NULL;
    if (ecrire(bio) > 0) {
        long taille = BIO_get_mem_data(bio, &octets);
        if (taille > 0) sortie = [NSData dataWithBytes:octets length:(NSUInteger)taille];
    }
    BIO_free(bio);
    return sortie;
}

NSDictionary<NSString *, NSData *> *AccioIdentiteNeuve(void) {
    EVP_PKEY *cle = EVP_RSA_gen(2048);
    X509 *certificat = X509_new();
    PKCS12 *paquet = NULL;
    NSDictionary<NSString *, NSData *> *identite = nil;
    if (cle != NULL && certificat != NULL) {
        const long vingtAns = 20L * 365 * 24 * 60 * 60;
        X509_NAME *nom = X509_get_subject_name(certificat);
        BOOL signe = X509_set_version(certificat, X509_VERSION_3) == 1
            && ASN1_INTEGER_set(X509_get_serialNumber(certificat), 1) == 1
            && X509_gmtime_adj(X509_getm_notBefore(certificat), 0) != NULL
            && X509_gmtime_adj(X509_getm_notAfter(certificat), vingtAns) != NULL
            && X509_NAME_add_entry_by_txt(nom, "CN", MBSTRING_ASC, (const unsigned char *)"Accio PC", -1, -1, 0) == 1
            && X509_set_issuer_name(certificat, nom) == 1
            && X509_set_pubkey(certificat, cle) == 1
            && X509_sign(certificat, cle, EVP_sha256()) > 0;
        if (signe) paquet = PKCS12_create(ACCIO_PKCS12_PASSWORD, "Accio PC", cle, certificat, NULL, 0, 0, 0, 0, 0);
        if (paquet != NULL) {
            NSData *pem = AccioSortieBIO(^int(BIO *bio) { return PEM_write_bio_X509(bio, certificat); });
            NSData *clePem = AccioSortieBIO(^int(BIO *bio) {
                return PEM_write_bio_PrivateKey_traditional(bio, cle, NULL, NULL, 0, NULL, NULL);
            });
            NSData *p12 = AccioSortieBIO(^int(BIO *bio) { return i2d_PKCS12_bio(bio, paquet); });
            if (pem && clePem && p12) identite = @{@"client.crt": pem, @"client.key": clePem, @"client.p12": p12};
        }
    }
    PKCS12_free(paquet);
    X509_free(certificat);
    EVP_PKEY_free(cle);
    if (identite == nil) AccioTrace(AccioErreur, @"Création de l’identité impossible.");
    return identite;
}

@implementation AccioIdentite

+ (NSData *)certificat {
    if (AccioCertificat == nil) [self preparer];
    return AccioCertificat;
}

+ (NSData *)cle {
    if (AccioCle == nil) [self preparer];
    return AccioCle;
}

+ (void)preparer {
    @synchronized(self) {
        if (AccioCertificat && AccioP12 && AccioCle) return;
        if (cert && p12 && key) return;
        NSArray *names = @[@"client.crt", @"client.key", @"client.p12"];
        NSMutableDictionary *identity = [NSMutableDictionary dictionary];
        NSDictionary *item = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                               (__bridge id)kSecAttrService: NSBundle.mainBundle.bundleIdentifier,
                               (__bridge id)kSecAttrAccount: AccioKeychainAccount};
        NSMutableDictionary *query = [item mutableCopy];
        query[(__bridge id)kSecReturnData] = @YES;
        CFTypeRef stored = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &stored);
        NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        if (status == errSecSuccess) {
            NSDictionary *saved = [NSPropertyListSerialization propertyListWithData:CFBridgingRelease(stored) options:0 format:nil error:nil];
            if (![saved isKindOfClass:NSDictionary.class] || saved.count != names.count) {
                AccioTrace(AccioErreur, @"Identité du trousseau illisible.");
                return;
            }
            [identity addEntriesFromDictionary:saved];
        } else if (status == errSecItemNotFound) {
            for (NSString *name in names) {
                NSURL *url = [documents URLByAppendingPathComponent:name];
                NSError *error = nil;
                NSData *legacy = [NSData dataWithContentsOfURL:url options:0 error:&error];
                if (!legacy && !([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError)) {
                    AccioTrace(AccioErreur, @"Lecture de l’identité impossible (%ld).", (long)error.code);
                    return;
                }
                identity[name] = legacy;
            }
        } else {
            AccioTrace(AccioErreur, @"Trousseau indisponible (%d).", (int)status);
            return;
        }
        if (identity.count == 0) {
            [identity addEntriesFromDictionary:AccioIdentiteNeuve() ?: @{}];
        }
        for (NSString *name in names) {
            if (![identity[name] isKindOfClass:NSData.class] || [identity[name] length] == 0) {
                AccioTrace(AccioErreur, @"Identité d’appairage incomplète.");
                return;
            }
        }
        if (status == errSecItemNotFound) {
            NSData *encoded = [NSPropertyListSerialization dataWithPropertyList:identity format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
            if (!encoded) return;
            NSMutableDictionary *insert = [item mutableCopy];
            insert[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
            insert[(__bridge id)kSecValueData] = encoded;
            status = SecItemAdd((__bridge CFDictionaryRef)insert, NULL);
            if (status == errSecSuccess) status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &stored);
            if (status != errSecSuccess || ![CFBridgingRelease(stored) isEqual:encoded]) {
                AccioTrace(AccioErreur, @"Écriture du trousseau non vérifiée (%d).", (int)status);
                return;
            }
        }
        for (NSString *name in names) {
            NSURL *url = [documents URLByAppendingPathComponent:name];
            if ([[NSData dataWithContentsOfURL:url] isEqual:identity[name]]) {
                NSError *error = nil;
                if (![NSFileManager.defaultManager removeItemAtURL:url error:&error])
                    AccioTrace(AccioAlerte, @"Ancienne copie de l’identité encore présente (%ld).", (long)error.code);
            }
        }
        AccioCertificat = identity[names[0]];
        AccioCle = identity[names[1]];
        AccioP12 = identity[names[2]];
    }
}

@end
