// Petits outils partagés : état d'un PC, adresses « hôte:port », octets en hexadécimal.

#import <Foundation/Foundation.h>

// pairState est enregistré dans la base locale : ces valeurs ne changent jamais.
typedef NS_ENUM(int, PairState) {
    PairStateUnknown = 0,
    PairStateUnpaired = 1,
    PairStatePaired = 2,
};

typedef NS_ENUM(int, State) {
    StateUnknown = 0,
    StateOffline = 1,
    StateOnline = 2,
};

// Adresses écrites « 192.0.2.10:47989 », « [2001:db8::1]:47989 » ou sans port.
@interface AccioAdresse : NSObject
// Hôte sans crochets ni port ; nil si les crochets sont mal placés.
+ (NSString *)hote:(NSString *)adresse;
// Port écrit, sinon 47989.
+ (unsigned short)port:(NSString *)adresse;
// Une adresse IPv6 est mise entre crochets.
+ (NSString *)avecHote:(NSString *)hote port:(unsigned short)port;
@end

@interface AccioOctets : NSObject
// Majuscules, deux chiffres par octet.
+ (NSString *)hex:(NSData *)octets;
// nil si la longueur est impaire ou si un caractère n'est pas hexadécimal.
+ (NSData *)depuisHex:(NSString *)texte;
@end
