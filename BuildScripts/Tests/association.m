#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#import "../../AccioPC/Network/BureauNativeDiscovery.h"
#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #v); exit(1); } } while (0)
@interface Utils : NSObject
+ (NSData *)hexToBytes:(NSString *)hex;
+ (NSString *)addressAndPortToAddressPortString:(NSString *)address port:(unsigned short)port;
@end
#include "association-under-test.inc"

int main(void) {
    @autoreleasepool {
        CHECK(([BureauManualCodeCandidate(@" 192.0.2.10 ") isEqual:@[@"192.0.2.10", @48989]]));
        CHECK(([BureauManualCodeCandidate(@"100.64.0.10:52989") isEqual:@[@"100.64.0.10", @52989]]));
        CHECK(([BureauManualCodeCandidate(@"[2001:db8::1]:52989") isEqual:@[@"2001:db8::1", @52989]]));
        CHECK(([BureauManualCodeCandidate(@"2001:db8::1") isEqual:@[@"2001:db8::1", @48989]]));
        CHECK(BureauManualCodeCandidate(nil) == nil);
        for (NSString *invalid in @[@"", @" ", @"0.0.0.0", @"127.0.0.1", @"255.255.255.255", @"::", @"::1", @"ff02::1",
             @"192.0.2.10:", @"192.0.2.10:3", @"192.0.2.10:65527", @"192.0.2.10:+12", @"192.0.2.10:12x", @"[2001:db8::1]x", @"[2001:db8::1"])
            CHECK(BureauManualCodeCandidate(invalid) == nil);
        NSData *proto = [@"punktfunk/2" dataUsingEncoding:NSUTF8StringEncoding];
        struct sockaddr_in address = {.sin_family=AF_INET};
        CHECK(inet_pton(AF_INET, "192.0.2.10", &address.sin_addr) == 1);
        NSData *record = [NSData dataWithBytes:&address length:sizeof(address)];
        NSArray *candidates = BureauNativeCodeCandidates(@[record, record], 52998, proto);
        CHECK(candidates.count == 1);
        CHECK(([candidates[0] isEqual:@[@"192.0.2.10", @52989]]));
        CHECK([candidates[0][1] unsignedShortValue] - 3 == 52986);
        CHECK(BureauNativeCodeCandidates(@[record], 12, proto).count == 0);
        CHECK(BureauNativeCodeCandidates(@[record], 65536, proto).count == 0);
        CHECK(BureauNativeCodeCandidates(@[record], 52998, nil).count == 0);
        CHECK(BureauNativeCodeCandidates(@[record], 52998, [@"punktfunk/1" dataUsingEncoding:NSUTF8StringEncoding]).count == 0);
        CHECK(BureauNativeCodeCandidates(@[[NSMutableData dataWithLength:1]], 52998, proto).count == 0);
        for (NSString *invalid in @[@"0.0.0.0", @"127.0.0.1", @"224.0.0.251", @"255.255.255.255"]) {
            CHECK(inet_pton(AF_INET, invalid.UTF8String, &address.sin_addr) == 1);
            NSData *bad = [NSData dataWithBytes:&address length:sizeof(address)];
            CHECK(BureauNativeCodeCandidates(@[bad], 52998, proto).count == 0);
        }
        NSString *body = @"ABCDEFGHIJKLMNOP:AAAAAAAAAAAAAAAAAAAAAAAAAA:1234:7F000001";
        for (int version = 1; version <= 3; version++) {
            BOOL newer = NO;
            BureauAssociation *a = [BureauAssociation associationFromQRCode:
                [NSString stringWithFormat:@"ACCIO:%d:%@", version, body] newer:&newer];
            if (version == 3) { CHECK(!a && newer); continue; }
            CHECK(a && !newer && a.native == (version == 2));
            CHECK(a.port == 48989 && a.fingerprint.length == 16 && [a.address isEqual:@"127.0.0.1"]);
            CHECK([a.token isEqual:@"ABCDEFGHIJKLMNOP"] && [a.pin isEqual:@"1234"]);
        }
        for (NSString *port in @[@"0", @"3", @"65527", @"65536", @"-1", @"abc"]) {
            NSString *qr = [NSString stringWithFormat:@"ACCIO:2:%@:%@", body, port];
            CHECK(![BureauAssociation associationFromQRCode:qr newer:NULL]);
        }
        NSMutableDictionary *box = [@{@"jeton":@"ABCDEFGHIJKLMNOP", @"empreinte":[@"ab" stringByPaddingToLength:64 withString:@"ab" startingAtIndex:0],
            @"code":@"1234", @"port":@51989, @"nom":@"Bureau"} mutableCopy];
        for (id engine in @[NSNull.null, @"historique", @"natif", @"autre", @42]) {
            if (engine == NSNull.null) [box removeObjectForKey:@"moteur"];
            else box[@"moteur"] = engine;
            NSData *data = [NSJSONSerialization dataWithJSONObject:box options:0 error:NULL];
            BureauAssociation *a = [BureauAssociation associationFromBox:data address:@"127.0.0.1"];
            if ([engine isEqual:@"autre"] || [engine isEqual:@42]) CHECK(!a);
            else CHECK(a && a.manual && a.fingerprint.length == 32 && a.native == [engine isEqual:@"natif"]);
        }
        puts("Association : découverte native indépendante des PC connus, ports, QR, code et refus des annonces invalides vérifiés.");
    }
}
