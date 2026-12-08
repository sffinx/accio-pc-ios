#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <string.h>

// Une annonce ne donne que des adresses candidates. Ni son nom ni son empreinte ne sont
// une preuve d'identité : le code SPAKE2, puis le certificat épinglé, restent obligatoires.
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
