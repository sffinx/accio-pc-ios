#import <Foundation/Foundation.h>
#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #v); exit(1); } } while (0)
@interface Utils : NSObject
+ (NSData *)hexToBytes:(NSString *)hex;
+ (NSString *)addressAndPortToAddressPortString:(NSString *)address port:(unsigned short)port;
@end
#include "association-under-test.inc"

int main(void) {
    @autoreleasepool {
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
        puts("Association : QR historique et natif, code manuel, ports et moteur inconnus vérifiés.");
    }
}
