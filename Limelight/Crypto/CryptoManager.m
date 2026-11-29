//
//  CryptoManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "CryptoManager.h"
#import <Security/Security.h>
#import "mkcert.h"

#include <openssl/sha.h>
#include <openssl/x509.h>
#include <openssl/pem.h>
#include <openssl/evp.h>

@implementation CryptoManager
static const int SHA1_HASH_LENGTH = 20;
static const int SHA256_HASH_LENGTH = 32;
static NSData* key = nil;
static NSData* cert = nil;
static NSData* p12 = nil;

- (NSData*) createAESKeyFromSaltSHA1:(NSData*)saltedPIN {
    return [[self SHA1HashData:saltedPIN] subdataWithRange:NSMakeRange(0, 16)];
}

- (NSData*) createAESKeyFromSaltSHA256:(NSData*)saltedPIN {
    return [[self SHA256HashData:saltedPIN] subdataWithRange:NSMakeRange(0, 16)];
}

- (NSData*) SHA1HashData:(NSData*)data {
    unsigned char sha1[SHA1_HASH_LENGTH];
    SHA1([data bytes], [data length], sha1);
    NSData* bytes = [NSData dataWithBytes:sha1 length:sizeof(sha1)];
    return bytes;
}

- (NSData*) SHA256HashData:(NSData*)data {
    unsigned char sha256[SHA256_HASH_LENGTH];
    SHA256([data bytes], [data length], sha256);
    NSData* bytes = [NSData dataWithBytes:sha256 length:sizeof(sha256)];
    return bytes;
}

- (NSData*) aesEncrypt:(NSData*)data withKey:(NSData*)key {
    EVP_CIPHER_CTX* cipher;
    int ciphertextLen;

    cipher = EVP_CIPHER_CTX_new();

    EVP_EncryptInit(cipher, EVP_aes_128_ecb(), [key bytes], NULL);
    EVP_CIPHER_CTX_set_padding(cipher, 0);

    NSMutableData* ciphertext = [NSMutableData dataWithLength:[data length]];
    EVP_EncryptUpdate(cipher,
                      [ciphertext mutableBytes],
                      &ciphertextLen,
                      [data bytes],
                      (int)[data length]);
    assert(ciphertextLen == [ciphertext length]);

    EVP_CIPHER_CTX_free(cipher);
    
    return ciphertext;
}

- (NSData*) aesDecrypt:(NSData*)data withKey:(NSData*)key {
    EVP_CIPHER_CTX* cipher;
    int plaintextLen;

    cipher = EVP_CIPHER_CTX_new();

    EVP_DecryptInit(cipher, EVP_aes_128_ecb(), [key bytes], NULL);
    EVP_CIPHER_CTX_set_padding(cipher, 0);

    NSMutableData* plaintext = [NSMutableData dataWithLength:[data length]];
    EVP_DecryptUpdate(cipher,
                      [plaintext mutableBytes],
                      &plaintextLen,
                      [data bytes],
                      (int)[data length]);
    assert(plaintextLen == [plaintext length]);

    EVP_CIPHER_CTX_free(cipher);
    
    return plaintext;
}

+ (NSData*) pemToDer:(NSData*)pemCertBytes {
    X509* x509;
    
    BIO* bio = BIO_new_mem_buf([pemCertBytes bytes], (int)[pemCertBytes length]);
    x509 = PEM_read_bio_X509(bio, NULL, NULL, NULL);
    BIO_free(bio);
    if (!x509) return nil;
    
    bio = BIO_new(BIO_s_mem());
    i2d_X509_bio(bio, x509);
    X509_free(x509);

    BUF_MEM* mem;
    BIO_get_mem_ptr(bio, &mem);
    
    NSData* ret = [[NSData alloc] initWithBytes:mem->data length:mem->length];
    BIO_free(bio);
    
    return ret;
}

- (bool) verifySignature:(NSData *)data withSignature:(NSData*)signature andCert:(NSData*)cert {
    X509* x509;
    BIO* bio = BIO_new_mem_buf([cert bytes], (int)[cert length]);
    x509 = PEM_read_bio_X509(bio, NULL, NULL, NULL);
    
    BIO_free(bio);
    
    if (!x509) {
        Log(LOG_E, @"Unable to parse certificate in memory");
        return NULL;
    }
    
    EVP_PKEY* pubKey = X509_get_pubkey(x509);
    EVP_MD_CTX *mdctx = NULL;
    mdctx = EVP_MD_CTX_create();
    EVP_DigestVerifyInit(mdctx, NULL, EVP_sha256(), NULL, pubKey);
    EVP_DigestVerifyUpdate(mdctx, [data bytes], [data length]);
    int result = EVP_DigestVerifyFinal(mdctx, (unsigned char*)[signature bytes], [signature length]);
    
    X509_free(x509);
    EVP_PKEY_free(pubKey);
    EVP_MD_CTX_destroy(mdctx);
    
    return result > 0;
}

- (NSData *)signData:(NSData *)data withKey:(NSData *)key {
    BIO* bio = BIO_new_mem_buf([key bytes], (int)[key length]);
    
    EVP_PKEY* pkey;
    pkey = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
    
    BIO_free(bio);
    
    if (!pkey) {
        Log(LOG_E, @"Unable to parse private key in memory!");
        return NULL;
    }
    
    EVP_MD_CTX *mdctx = NULL;
    mdctx = EVP_MD_CTX_create();
    EVP_DigestSignInit(mdctx, NULL, EVP_sha256(), NULL, pkey);
    EVP_DigestSignUpdate(mdctx, [data bytes], [data length]);
    size_t slen;
    EVP_DigestSignFinal(mdctx, NULL, &slen);
    unsigned char* signature = malloc(slen);
    int result = EVP_DigestSignFinal(mdctx, signature, &slen);
    
    EVP_PKEY_free(pkey);
    EVP_MD_CTX_destroy(mdctx);
    
    if (result <= 0) {
        free(signature);
        return NULL;
    }
    
    NSData* signedData = [NSData dataWithBytes:signature length:slen];
    free(signature);
    
    return signedData;
}

+ (NSData*)readCertFromFile { if (!cert) [self generateKeyPairUsingSSL]; return cert; }
+ (NSData*)readKeyFromFile { if (!key) [self generateKeyPairUsingSSL]; return key; }
+ (NSData*)readP12FromFile { if (!p12) [self generateKeyPairUsingSSL]; return p12; }

+ (NSData *)getSignatureFromCert:(NSData *)cert {
    BIO* bio = BIO_new_mem_buf([cert bytes], (int)[cert length]);
    X509* x509 = PEM_read_bio_X509(bio, NULL, NULL, NULL);
    BIO_free(bio);
    
    if (!x509) {
        Log(LOG_E, @"Unable to parse certificate in memory!");
        return NULL;
    }
    
#if (OPENSSL_VERSION_NUMBER < 0x10002000L)
    ASN1_BIT_STRING *asnSignature = x509->signature;
#elif (OPENSSL_VERSION_NUMBER < 0x10100000L)
    ASN1_BIT_STRING *asnSignature;
    X509_get0_signature(&asnSignature, NULL, x509);
#else
    const ASN1_BIT_STRING *asnSignature;
    X509_get0_signature(&asnSignature, NULL, x509);
#endif
    
    NSData* sig = [NSData dataWithBytes:asnSignature->data length:asnSignature->length];
    
    X509_free(x509);
    
    return sig;
}

+ (NSData*)getKeyFromCertKeyPair:(CertKeyPair*)certKeyPair {
    BIO* bio = BIO_new(BIO_s_mem());
    
    PEM_write_bio_PrivateKey_traditional(bio, certKeyPair->pkey, NULL, NULL, 0, NULL, NULL);
    
    BUF_MEM* mem;
    BIO_get_mem_ptr(bio, &mem);
    NSData* data = [NSData dataWithBytes:mem->data length:mem->length];
    BIO_free(bio);
    return data;
}

+ (NSData*)getP12FromCertKeyPair:(CertKeyPair*)certKeyPair {
    BIO* bio = BIO_new(BIO_s_mem());
    
    i2d_PKCS12_bio(bio, certKeyPair->p12);
    
    BUF_MEM* mem;
    BIO_get_mem_ptr(bio, &mem);
    NSData* data = [NSData dataWithBytes:mem->data length:mem->length];
    BIO_free(bio);
    return data;
}

+ (NSData*)getCertFromCertKeyPair:(CertKeyPair*)certKeyPair {
    BIO* bio = BIO_new(BIO_s_mem());
    
    PEM_write_bio_X509(bio, certKeyPair->x509);
    
    BUF_MEM* mem;
    BIO_get_mem_ptr(bio, &mem);
    NSData* data = [NSData dataWithBytes:mem->data length:mem->length];
    BIO_free(bio);
    return data;
}

+ (void)generateKeyPairUsingSSL {
    @synchronized(self) {
        if (cert && p12 && key) return;
        NSArray *names = @[@"client.crt", @"client.key", @"client.p12"];
        NSMutableDictionary *identity = [NSMutableDictionary dictionary];
#if TARGET_OS_TV
        for (NSString *name in names) identity[name] = [NSUserDefaults.standardUserDefaults dataForKey:name];
#else
        NSDictionary *item = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                               (__bridge id)kSecAttrService: NSBundle.mainBundle.bundleIdentifier,
                               (__bridge id)kSecAttrAccount: @"SunshineClientIdentity"};
        NSMutableDictionary *query = [item mutableCopy];
        query[(__bridge id)kSecReturnData] = @YES;
        CFTypeRef stored = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &stored);
        NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        if (status == errSecSuccess) {
            NSDictionary *saved = [NSPropertyListSerialization propertyListWithData:CFBridgingRelease(stored) options:0 format:nil error:nil];
            if (![saved isKindOfClass:NSDictionary.class] || saved.count != names.count) {
                Log(LOG_E, @"Identité du trousseau illisible.");
                return;
            }
            [identity addEntriesFromDictionary:saved];
        } else if (status == errSecItemNotFound) {
            for (NSString *name in names) {
                NSURL *url = [documents URLByAppendingPathComponent:name];
                NSError *error = nil;
                NSData *legacy = [NSData dataWithContentsOfURL:url options:0 error:&error];
                if (!legacy && !([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError)) {
                    Log(LOG_E, @"Lecture de l’identité impossible (%ld).", (long)error.code);
                    return;
                }
                identity[name] = legacy;
            }
        } else {
            Log(LOG_E, @"Trousseau indisponible (%d).", (int)status);
            return;
        }
#endif
        if (identity.count == 0) {
            CertKeyPair pair = generateCertKeyPair();
            identity[names[0]] = [self getCertFromCertKeyPair:&pair];
            identity[names[1]] = [self getKeyFromCertKeyPair:&pair];
            identity[names[2]] = [self getP12FromCertKeyPair:&pair];
            freeCertKeyPair(pair);
        }
        for (NSString *name in names) {
            if (![identity[name] isKindOfClass:NSData.class] || [identity[name] length] == 0) {
                Log(LOG_E, @"Identité d’appairage incomplète.");
                return;
            }
        }
#if TARGET_OS_TV
        for (NSString *name in names) [NSUserDefaults.standardUserDefaults setObject:identity[name] forKey:name];
#else
        if (status == errSecItemNotFound) {
            NSData *encoded = [NSPropertyListSerialization dataWithPropertyList:identity format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
            if (!encoded) return;
            NSMutableDictionary *insert = [item mutableCopy];
            insert[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
            insert[(__bridge id)kSecValueData] = encoded;
            status = SecItemAdd((__bridge CFDictionaryRef)insert, NULL);
            if (status == errSecSuccess) status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &stored);
            if (status != errSecSuccess || ![CFBridgingRelease(stored) isEqual:encoded]) {
                Log(LOG_E, @"Écriture du trousseau non vérifiée (%d).", (int)status);
                return;
            }
        }
        for (NSString *name in names) {
            NSURL *url = [documents URLByAppendingPathComponent:name];
            if ([[NSData dataWithContentsOfURL:url] isEqual:identity[name]]) {
                NSError *error = nil;
                if (![NSFileManager.defaultManager removeItemAtURL:url error:&error])
                    Log(LOG_W, @"Ancienne copie de l’identité encore présente (%ld).", (long)error.code);
            }
        }
#endif
        cert = identity[names[0]];
        key = identity[names[1]];
        p12 = identity[names[2]];
    }
}

@end
