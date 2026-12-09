// Accio PC — le paquet part vers chaque adresse connue du PC puis vers tout le réseau local,
// sur deux ports fixes et sur cinq ports placés comme la base du PC (47989 par défaut).

#import "AccioReveil.h"
#import "AccioHost.h"
#import "AccioOutils.h"
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

static const unsigned short AccioPortsFixes[] = {9, 47009};
static const unsigned short AccioEcartsBase[] = {9, 10, 11, 13, 21};

// 6 octets à FF, puis 16 fois l'adresse matérielle.
static NSData *AccioPaquetMagique(NSString *mac) {
    NSMutableData *paquet = [NSMutableData dataWithLength:6];
    memset(paquet.mutableBytes, 0xFF, paquet.length);
    NSData *octets = [AccioOctets depuisHex:[mac stringByReplacingOccurrencesOfString:@":" withString:@""]];
    for (int i = 0; octets != nil && i < 16; i++) [paquet appendData:octets];
    return paquet;
}

static void AccioEnvoyer(int prise, struct sockaddr_storage *cible, socklen_t taille,
                         unsigned short port, NSData *paquet) {
    if (cible->ss_family == AF_INET) {
        ((struct sockaddr_in *)cible)->sin_port = htons(port);
    } else if (cible->ss_family == AF_INET6) {
        ((struct sockaddr_in6 *)cible)->sin6_port = htons(port);
    }
    ssize_t envoye = sendto(prise, paquet.bytes, paquet.length, 0, (struct sockaddr *)cible, taille);
    AccioTrace(AccioInfo, @"Réveil : port %u, résultat %zd", port, envoye);
}

@implementation AccioReveil

+ (void)reveiller:(AccioHost *)host {
    NSData *paquet = AccioPaquetMagique(host.mac);
    NSString *adresses[] = {host.localAddress, host.externalAddress, host.address, host.ipv6Address,
                            @"255.255.255.255"};
    for (size_t k = 0; k < sizeof(adresses) / sizeof(adresses[0]); k++) {
        if (adresses[k] != nil) [self envoyer:paquet vers:adresses[k]];
    }
}

+ (void)envoyer:(NSData *)paquet vers:(NSString *)adresse {
    NSString *hote = [AccioAdresse hote:adresse];
    unsigned short base = [AccioAdresse port:adresse];
    struct addrinfo indices = {0};
    indices.ai_family = AF_UNSPEC;
    indices.ai_flags = AI_ADDRCONFIG;
    struct addrinfo *resultats = NULL;
    if (hote == nil || getaddrinfo(hote.UTF8String, NULL, &indices, &resultats) != 0 || resultats == NULL) {
        AccioTrace(AccioErreur, @"Réveil : adresse introuvable");
        return;
    }
    // Une adresse peut donner de l'IPv4 et de l'IPv6 : une prise par résultat.
    for (struct addrinfo *r = resultats; r != NULL; r = r->ai_next) {
        int prise = socket(r->ai_family, SOCK_DGRAM, IPPROTO_UDP);
        if (prise < 0) {
            AccioTrace(AccioErreur, @"Réveil : prise UDP refusée");
            continue;
        }
        int oui = 1;
        setsockopt(prise, SOL_SOCKET, SO_BROADCAST, &oui, sizeof(oui));
        struct sockaddr_storage cible = {0};
        memcpy(&cible, r->ai_addr, r->ai_addrlen);
        for (size_t i = 0; i < sizeof(AccioPortsFixes) / sizeof(AccioPortsFixes[0]); i++) {
            AccioEnvoyer(prise, &cible, r->ai_addrlen, AccioPortsFixes[i], paquet);
        }
        for (size_t i = 0; i < sizeof(AccioEcartsBase) / sizeof(AccioEcartsBase[0]); i++) {
            AccioEnvoyer(prise, &cible, r->ai_addrlen, (unsigned short)(base + AccioEcartsBase[i]), paquet);
        }
        close(prise);
    }
    freeaddrinfo(resultats);
}

@end
