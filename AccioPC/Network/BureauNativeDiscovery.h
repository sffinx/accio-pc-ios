#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <string.h>

// Une adresse saisie n’accorde aucune confiance : elle cible uniquement la preuve du code manuel.
// Le port optionnel est la base Accio, comme dans le QR ; le canal utilise base - 3.
NS_INLINE NSArray *BureauManualCodeCandidate(NSString *text) {
    if (![text isKindOfClass:NSString.class] || text.length == 0) return nil;
    NSString *host = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *number = nil;
    if ([host hasPrefix:@"["]) {
        NSRange end = [host rangeOfString:@"]"];
        if (end.location == NSNotFound) return nil;
        NSString *suffix = [host substringFromIndex:end.location + 1];
        if (suffix.length && ![suffix hasPrefix:@":"]) return nil;
        if (suffix.length) number = [suffix substringFromIndex:1];
        host = [host substringWithRange:NSMakeRange(1, end.location - 1)];
    } else {
        NSArray *parts = [host componentsSeparatedByString:@":"];
        if (parts.count == 2) { host = parts[0]; number = parts[1]; }
    }
    struct in_addr address;
    struct in6_addr v6;
    if (inet_pton(AF_INET, host.UTF8String, &address) == 1) {
        uint32_t ip = ntohl(address.s_addr);
        if (ip == 0 || (ip >> 24) == 127 || (ip >> 28) >= 14) return nil;
    } else if (inet_pton(AF_INET6, host.UTF8String, &v6) != 1 ||
               IN6_IS_ADDR_UNSPECIFIED(&v6) || IN6_IS_ADDR_LOOPBACK(&v6) || IN6_IS_ADDR_MULTICAST(&v6)) {
        return nil;
    }
    NSInteger port = 48989;
    if (number != nil) {
        if (number.length == 0 || number.length > 5 ||
            [number rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location != NSNotFound) return nil;
        port = number.integerValue;
    }
    if (port <= 3 || port > 65526) return nil;
    return @[host, @(port)];
}

// Une annonce ne donne que des adresses candidates. Ni son nom ni son empreinte ne sont
// une preuve d'identité : la preuve du code manuel, puis le certificat épinglé, restent obligatoires.
NS_INLINE NSArray<NSArray *> *BureauNativeCodeCandidates(NSArray<NSData *> *addresses,
                                                        NSInteger mediaPort, NSData *protocol) {
    if (![protocol isKindOfClass:NSData.class]) return @[];
    NSString *name = [[NSString alloc] initWithData:protocol encoding:NSUTF8StringEncoding];
    if (![name isEqualToString:@"punktfunk/2"] || mediaPort < 13 || mediaPort > 65535) return @[];
    NSMutableArray *result = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSData *data in addresses) {
        if (data.length < sizeof(struct sockaddr_in)) continue;
        struct sockaddr_in address;
        memcpy(&address, data.bytes, sizeof(address));
        if (address.sin_family != AF_INET) continue;
        uint32_t ip = ntohl(address.sin_addr.s_addr);
        if (ip == 0 || (ip >> 24) == 127 || (ip >> 28) >= 14) continue;
        char text[INET_ADDRSTRLEN];
        if (inet_ntop(AF_INET, &address.sin_addr, text, sizeof(text)) == NULL) continue;
        NSString *host = [NSString stringWithUTF8String:text];
        if ([seen containsObject:host]) continue;
        [seen addObject:host];
        // Même base que le QR : média = base + 9 ; code du compagnon = base - 3.
        [result addObject:@[host, @(mediaPort - 9)]];
    }
    return result;
}
