#import "AccioOutils.h"

static const unsigned short AccioPortSansPrecision = 47989;

// Sépare l'hôte et le texte du port. NO si une adresse entre crochets est mal formée.
static BOOL AccioSeparer(NSString *adresse, NSString **hote, NSString **port) {
    *hote = nil;
    *port = nil;
    if (![adresse containsString:@":"]) {
        *hote = adresse;
        return YES;
    }
    NSUInteger ouvre = [adresse rangeOfString:@"["].location, ferme = [adresse rangeOfString:@"]"].location;
    NSUInteger finHote;
    if (ouvre == NSNotFound && ferme == NSNotFound) {
        finHote = [adresse rangeOfString:@":"].location;
        *hote = [adresse substringToIndex:finHote];
    } else {
        if (ouvre == NSNotFound || ferme == NSNotFound || ferme < ouvre) return NO;
        *hote = [adresse substringWithRange:NSMakeRange(ouvre + 1, ferme - ouvre - 1)];
        finHote = ferme;
    }
    NSString *suite = [adresse substringFromIndex:finHote];
    NSUInteger deuxPoints = [suite rangeOfString:@":"].location;
    if (deuxPoints != NSNotFound) *port = [suite substringFromIndex:deuxPoints + 1];
    return YES;
}

@implementation AccioAdresse

+ (NSString *)hote:(NSString *)adresse {
    NSString *hote, *port;
    return AccioSeparer(adresse, &hote, &port) ? hote : nil;
}

+ (unsigned short)port:(NSString *)adresse {
    NSString *hote, *port;
    if (!AccioSeparer(adresse, &hote, &port) || port == nil) return AccioPortSansPrecision;
    return (unsigned short)port.integerValue;
}

+ (NSString *)avecHote:(NSString *)hote port:(unsigned short)port {
    if ([hote containsString:@":"]) return [NSString stringWithFormat:@"[%@]:%u", hote, port];
    return [NSString stringWithFormat:@"%@:%u", hote, port];
}

@end

static int AccioChiffreHex(unichar c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

@implementation AccioOctets

+ (NSString *)hex:(NSData *)octets {
    const uint8_t *source = octets.bytes;
    NSMutableString *texte = [NSMutableString stringWithCapacity:octets.length * 2];
    for (NSUInteger i = 0; i < octets.length; i++) [texte appendFormat:@"%02X", source[i]];
    return texte;
}

+ (NSData *)depuisHex:(NSString *)texte {
    if (texte == nil || texte.length % 2 != 0) return nil;
    NSMutableData *octets = [NSMutableData dataWithLength:texte.length / 2];
    uint8_t *cible = octets.mutableBytes;
    for (NSUInteger i = 0; i < octets.length; i++) {
        int fort = AccioChiffreHex([texte characterAtIndex:2 * i]);
        int faible = AccioChiffreHex([texte characterAtIndex:2 * i + 1]);
        if (fort < 0 || faible < 0) return nil;
        cible[i] = (uint8_t)(fort << 4 | faible);
    }
    return octets;
}

@end
