#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#import "AccioIdentite.h"
#include <string.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>

#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #v); exit(1); } } while (0)

static BIO *Lecture(NSData *donnees) {
    return BIO_new_mem_buf(donnees.bytes, (int)donnees.length);
}

int main(void) {
    @autoreleasepool {
        NSDictionary<NSString *, NSData *> *identite = AccioIdentiteNeuve();
        CHECK(identite.count == 3);
        NSData *pem = identite[@"client.crt"], *clePem = identite[@"client.key"], *p12 = identite[@"client.p12"];
        CHECK(pem && clePem && p12);

        BIO *bio = Lecture(pem);
        X509 *certificat = PEM_read_bio_X509(bio, NULL, NULL, NULL);
        BIO_free(bio);
        bio = Lecture(clePem);
        EVP_PKEY *cle = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
        BIO_free(bio);
        CHECK(certificat != NULL && cle != NULL);
        // Même format de clé que les identités déjà enregistrées (PKCS#1).
        NSString *texteCle = [[NSString alloc] initWithData:clePem encoding:NSASCIIStringEncoding];
        CHECK([texteCle hasPrefix:@"-----BEGIN RSA PRIVATE KEY-----"]);
        CHECK(EVP_PKEY_is_a(cle, "RSA") && EVP_PKEY_get_bits(cle) == 2048);
        CHECK(X509_check_private_key(certificat, cle) == 1 && X509_verify(certificat, cle) == 1);
        CHECK(X509_get_version(certificat) == X509_VERSION_3);
        int jours = 0, secondes = 0;
        CHECK(ASN1_TIME_diff(&jours, &secondes, X509_get0_notBefore(certificat), X509_get0_notAfter(certificat)) == 1);
        CHECK(jours == 20 * 365 && secondes == 0);
        char nom[64] = {0};
        CHECK(X509_NAME_get_text_by_NID(X509_get_subject_name(certificat), NID_commonName, nom, sizeof nom) > 0);
        CHECK(strcmp(nom, "Accio PC") == 0);
        CHECK(X509_NAME_cmp(X509_get_subject_name(certificat), X509_get_issuer_name(certificat)) == 0);

        const unsigned char *debut = p12.bytes;
        PKCS12 *paquet = d2i_PKCS12(NULL, &debut, (long)p12.length);
        CHECK(paquet != NULL && PKCS12_verify_mac(paquet, ACCIO_PKCS12_PASSWORD, -1) == 1);
        EVP_PKEY *cleP12 = NULL;
        X509 *certificatP12 = NULL;
        CHECK(PKCS12_parse(paquet, ACCIO_PKCS12_PASSWORD, &cleP12, &certificatP12, NULL) == 1);
        CHECK(X509_cmp(certificatP12, certificat) == 0 && EVP_PKEY_eq(cleP12, cle) == 1);

        NSDictionary *autre = AccioIdentiteNeuve();
        CHECK(![autre[@"client.key"] isEqualToData:clePem]);

        X509_free(certificatP12);
        EVP_PKEY_free(cleP12);
        PKCS12_free(paquet);
        EVP_PKEY_free(cle);
        X509_free(certificat);
        puts("Identité neuve : OK");
    }
    return 0;
}
