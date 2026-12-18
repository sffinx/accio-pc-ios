#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#import "../../AccioPC/Network/BureauNativeDiscovery.h"
#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #v); exit(1); } } while (0)
#import "AccioOutils.h"
#include "association-under-test.inc"

int main(void) {
    @autoreleasepool {
        NSUInteger count = 0;
        CHECK([BureauFormatManualCode(nil, &count) isEqual:@""] && count == 0);
        CHECK([BureauFormatManualCode(@"abcde", &count) isEqual:@"ABCD-E"] && count == 5);
        CHECK([BureauFormatManualCode(@" abcd-Efgh\u00a0jkLm ", &count) isEqual:@"ABCD-EFGH-JKLM"] && count == 12);
        for (NSString *invalid in @[@"ABCDEFGHJKLM2", @"ABCDEFGHJKLMNPQRSTUVWXYZ23",
                                     @"ABCDEFGH0JKLM", @"ABCD_EFGH_JKLM", @"ABCD-EFGH-JKLß"]) {
            CHECK([BureauFormatManualCode(invalid, &count) isEqual:invalid] && count == NSNotFound);
        }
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
        // QR v3: secret, fingerprint, address, optional port. Versions 1 and 2 are older
        // companions (update the PC), 4 and later a newer one (update the app).
        NSString *body = @"ABCDEFGHIJKLMNOP:AAAAAAAAAAAAAAAAAAAAAAAAAA:7F000001";
        for (int version = 1; version <= 4; version++) {
            BOOL newer = NO;
            NSString *qr = [NSString stringWithFormat:@"ACCIO:%d:%@", version, body];
            BureauAssociation *a = [BureauAssociation associationFromQRCode:qr newer:&newer];
            CHECK([BureauAssociation isOlderQRCode:qr] == (version < 3));
            if (version != 3) { CHECK(!a && newer == (version == 4)); continue; }
            CHECK(a && !newer && a.native && !a.manual);
            CHECK(a.port == 48989 && a.fingerprint.length == 16 && [a.address isEqual:@"127.0.0.1"]);
            CHECK([a.secret isEqual:@"ABCDEFGHIJKLMNOP"]);
        }
        NSString *withPort = [NSString stringWithFormat:@"ACCIO:3:%@:51989", body];
        CHECK([BureauAssociation associationFromQRCode:withPort newer:NULL].port == 51989);
        // The version 2 layout (with the 4-digit code) is not read as version 3
        CHECK(![BureauAssociation associationFromQRCode:@"ACCIO:3:ABCDEFGHIJKLMNOP:AAAAAAAAAAAAAAAAAAAAAAAAAA:1234:7F000001" newer:NULL]);
        for (NSString *qr in @[@"ACCIO:3:ABCDEFGHIJKLMNO:AAAAAAAAAAAAAAAAAAAAAAAAAA:7F000001",
                               @"ACCIO:3:ABCDEFGHIJKLMNO1:AAAAAAAAAAAAAAAAAAAAAAAAAA:7F000001",
                               @"ACCIO:3:ABCDEFGHIJKLMNOP:AAAAAAAAAAAAAAAAAAAAAAAAAB:7F000001",
                               @"ACCIO:3:ABCDEFGHIJKLMNOP:AAAAAAAAAAAAAAAAAAAAAAAAAA:7F00000G"])
            CHECK(![BureauAssociation associationFromQRCode:qr newer:NULL]);
        for (NSString *port in @[@"0", @"3", @"65527", @"65536", @"-1", @"abc"]) {
            NSString *qr = [NSString stringWithFormat:@"ACCIO:3:%@:%@", body, port];
            CHECK(![BureauAssociation associationFromQRCode:qr newer:NULL]);
        }
        // Manual code box: the same secret and the complete fingerprint, native engine only
        NSMutableDictionary *box = [@{@"secret":@"ABCDEFGHIJKLMNOP", @"empreinte":[@"ab" stringByPaddingToLength:64 withString:@"ab" startingAtIndex:0],
            @"port":@51989, @"nom":@"Bureau", @"moteur":@"natif"} mutableCopy];
        NSData *data = [NSJSONSerialization dataWithJSONObject:box options:0 error:NULL];
        BureauAssociation *manual = [BureauAssociation associationFromBox:data address:@"127.0.0.1"];
        CHECK(manual && manual.manual && manual.native && manual.fingerprint.length == 32 && [manual.secret isEqual:@"ABCDEFGHIJKLMNOP"]);
        CHECK(manual.port == 51989 && [manual.name isEqual:@"Bureau"]);
        for (id engine in @[NSNull.null, @"historique", @"autre", @42]) {
            if (engine == NSNull.null) [box removeObjectForKey:@"moteur"];
            else box[@"moteur"] = engine;
            CHECK(![BureauAssociation associationFromBox:[NSJSONSerialization dataWithJSONObject:box options:0 error:NULL] address:@"127.0.0.1"]);
        }
        box[@"moteur"] = @"natif";
        [box removeObjectForKey:@"secret"];
        box[@"jeton"] = @"ABCDEFGHIJKLMNOP";
        CHECK(![BureauAssociation associationFromBox:[NSJSONSerialization dataWithJSONObject:box options:0 error:NULL] address:@"127.0.0.1"]);
        puts("Association : découverte native indépendante des PC connus, ports, QR v3, boîte du code et refus des annonces invalides vérifiés.");
    }
}
