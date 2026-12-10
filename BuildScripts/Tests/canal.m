#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <openssl/ssl.h>
#include <openssl/pem.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/select.h>
#include <errno.h>

#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #v); exit(1); } } while (0)
static NSString *fixture;
static NSString *nativePin = @"00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
@interface AccioIdentite : NSObject
+ (NSData *)certificat;
+ (NSData *)cle;
@end
@implementation AccioIdentite
+ (NSData *)certificat { return [NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"client.pem"]]; }
+ (NSData *)cle { return [NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"client.key"]]; }
@end
@interface AccioAdresse : NSObject
+ (unsigned short)port:(NSString *)value;
+ (NSString *)hote:(NSString *)value;
@end
@implementation AccioAdresse
+ (unsigned short)port:(NSString *)value { return (unsigned short)[value.pathExtension intValue]; }
+ (NSString *)hote:(NSString *)value { (void)value; return @"127.0.0.1"; }
@end
// Diagnostic events of the transport under test, recorded instead of written to the report.
static NSMutableArray<NSString *> *diagnostics;
void BureauDiagEvent(NSString *code, NSDictionary *data) {
    (void)data;
    @synchronized (diagnostics) { [diagnostics addObject:code]; }
}
static BOOL diagnosed(NSString *code) {
    @synchronized (diagnostics) { return [diagnostics containsObject:code]; }
}
#include "canal-under-test.inc"

static BOOL until(BOOL (^condition)(void), double seconds) {
    NSTimeInterval end = BureauCanalNow() + seconds;
    while (!condition() && BureauCanalNow() < end)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return condition();
}
static NSData *der(NSString *who) {
    FILE *f = fopen([[fixture stringByAppendingPathComponent:[who stringByAppendingString:@".pem"]] fileSystemRepresentation], "rb");
    CHECK(f);
    X509 *cert = PEM_read_X509(f, NULL, NULL, NULL); fclose(f); CHECK(cert);
    unsigned char *bytes = NULL;
    int size = i2d_X509(cert, &bytes); CHECK(size > 0);
    NSData *result = [NSData dataWithBytes:bytes length:(NSUInteger)size];
    OPENSSL_free(bytes); X509_free(cert); return result;
}
// protocol 0: TLS 1.3 X25519MLKEM768; 3: TLS 1.3 SecP256r1MLKEM768 (both accepted).
// protocol 1: TLS 1.3 P-256 only; 2: TLS 1.2 P-256 only (classical servers, always refused).
static void scenario(int kind, int protocol) {
    BOOL hybrid = protocol == 0 || protocol == 3;
    @synchronized (diagnostics) { [diagnostics removeAllObjects]; }
    int listener = socket(AF_INET, SOCK_STREAM, 0); CHECK(listener >= 0);
    struct sockaddr_in address = {.sin_family=AF_INET, .sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    CHECK(bind(listener, (struct sockaddr *)&address, sizeof(address)) == 0);
    CHECK(listen(listener, 1) == 0);
    socklen_t length = sizeof(address);
    CHECK(getsockname(listener, (struct sockaddr *)&address, &length) == 0);
    unsigned short port = ntohs(address.sin_port); CHECK(port < 65532);
    dispatch_group_t server = dispatch_group_create();
    __block BOOL accepted = NO, mutation = NO;
    dispatch_group_async(server, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int fd = accept(listener, NULL, NULL); CHECK(fd >= 0); close(listener);
        int one = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        struct timeval timeout = {3, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        SSL_CTX *ctx = SSL_CTX_new(TLS_server_method()); CHECK(ctx);
        const char *group = protocol == 0 ? "X25519MLKEM768" : protocol == 3 ? "SecP256r1MLKEM768" : "P-256";
        int version = protocol == 2 ? TLS1_2_VERSION : TLS1_3_VERSION;
        CHECK(SSL_CTX_set_min_proto_version(ctx, version));
        CHECK(SSL_CTX_set_max_proto_version(ctx, version));
        CHECK(SSL_CTX_set1_groups_list(ctx, group));
        CHECK(SSL_CTX_use_certificate_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.pem"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_use_PrivateKey_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.key"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_load_verify_locations(ctx, [[fixture stringByAppendingPathComponent:@"client.pem"] fileSystemRepresentation], NULL));
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, NULL);
        SSL *tls = SSL_new(ctx); CHECK(tls); CHECK(SSL_set_fd(tls, fd));
        accepted = SSL_accept(tls) == 1;
        if (accepted) {
            CHECK(hybrid); // The app never completes a handshake with a classical server.
            CHECK(SSL_version(tls) == version);
            const char *name = SSL_group_to_name(tls, SSL_get_negotiated_group(tls));
            CHECK(name && strcmp(name, group) == 0);
            NSData *hash = BureauCertificateHash(der(@"pc"));
            const uint8_t *bytes = hash.bytes;
            NSMutableString *expectedName = [NSMutableString stringWithString:@"accio."];
            for (NSUInteger i = 0; i < hash.length; i++) {
                if (i == 16) [expectedName appendString:@"."];
                [expectedName appendFormat:@"%02x", bytes[i]];
            }
            const char *selected = SSL_get_servername(tls, TLSEXT_NAMETYPE_host_name);
            CHECK(selected && strcmp(selected, expectedName.UTF8String) == 0);
            if (kind == 4 || kind == 5) {
                SSL_free(tls); SSL_CTX_free(ctx); close(fd);
                return;
            }
            char request[4096] = {0};
            int n = SSL_read(tls, request, sizeof(request) - 1); CHECK(n > 0);
            if (kind >= 6 && kind <= 8) {
                const char *expected = kind == 6 ? "MBSEQ1\n" : kind == 7 ? "MBQUIT1\n" : "MBDIAG1 2\n{}";
                CHECK(strcmp(request, expected) == 0);
                NSData *reply = [(kind == 6 ? @"MBSEQ 42\n" : @"OK\n") dataUsingEncoding:NSUTF8StringEncoding];
                CHECK(BureauCanalWrite(tls, reply));
                SSL_free(tls); SSL_CTX_free(ctx); close(fd);
                return;
            }
            CHECK(strstr(request, "ACCIO1\n") == request);
            CHECK(strstr(request, "protocole_min") != NULL);
            NSString *hello = kind == 2 ? @"{\"type\":\"bonjour\",\"protocole\":1,\"capacites\":[\"inconnue\"]}\n" :
                @"{\"type\":\"bonjour\",\"protocole\":1,\"capacites\":[\"etat\"]}\n";
            if (kind == 9) hello = @"{\"type\":\"bonjour\",\"protocole\":1,\"capacites\":[\"etat\",\"ecran_modes\"]}\n";
            CHECK(BureauCanalWrite(tls, [hello dataUsingEncoding:NSUTF8StringEncoding]));
            if (kind == 0 || kind == 9) {
                [NSThread sleepForTimeInterval:0.15]; // Catalogue requested before the first state.
                NSData *state = BureauCanalJSON(@{@"type":@"pc.etat", @"diffusion":@{
                    @"moteur":@"natif", @"protocole":@1, @"port":@48998, @"empreinte":nativePin}});
                CHECK(BureauCanalWrite(tls, [state subdataWithRange:NSMakeRange(0, 7)]));
                CHECK(BureauCanalWrite(tls, [state subdataWithRange:NSMakeRange(7, state.length - 7)]));
            } else if (kind == 3) {
                CHECK(BureauCanalWrite(tls, [NSMutableData dataWithLength:BureauCanalLimit]));
            }
            NSMutableData *commands = [NSMutableData data];
            BOOL closeCommand = NO;
            while (!closeCommand && (n = SSL_read(tls, request, sizeof(request) - 1)) > 0) {
                request[n] = 0;
                if (strstr(request, "ecran.choix")) mutation = YES;
                if (kind == 9) {
                    [commands appendBytes:request length:(NSUInteger)n];
                    const uint8_t *end;
                    while ((end = memchr(commands.bytes, '\n', commands.length))) {
                        NSUInteger length = (NSUInteger)(end - (const uint8_t *)commands.bytes);
                        NSData *line = [commands subdataWithRange:NSMakeRange(0, length)];
                        [commands replaceBytesInRange:NSMakeRange(0, length + 1) withBytes:NULL length:0];
                        NSDictionary *command = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
                        CHECK([command[@"type"] isEqual:@"ecran.choix"]);
                        if ([command[@"version"] isEqual:@3]) { closeCommand = YES; break; }
                        if ([command[@"version"] isEqual:@2]) continue; // Deliberately unanswered.
                        CHECK(BureauCanalWrite(tls, BureauCanalJSON(@{@"type":@"ecran.choix", @"id":@(-1)})));
                        CHECK(BureauCanalWrite(tls, BureauCanalJSON(@{@"type":@"ecran.choix", @"id":command[@"id"],
                            @"choix":command[@"mode"], @"mode":command[@"mode"], @"version":command[@"version"]})));
                    }
                }
            }
        }
        SSL_free(tls); SSL_CTX_free(ctx); close(fd);
    });
    if (!hybrid) {
        // Each client path of the app against a classical server: refused and recorded.
        if (kind == 4) {
            CHECK(!BureauCompanionReachable(@"127.0.0.1", port, der(@"pc")));
        } else if (kind == 6) {
            CHECK(BureauHelperRequest(@"127.0.0.1", port, der(@"pc"),
                [@"MBSEQ1\n" dataUsingEncoding:NSUTF8StringEncoding], 3) == nil);
        } else {
            BureauCanal *channel = BureauCanal.shared;
            channel.onMessage = ^(NSString *key, NSDictionary *message) { (void)key; (void)message; CHECK(NO); };
            [channel watch:@{@"pc":@{@"addresses":@[[NSString stringWithFormat:@"local.%u", port + 3]], @"cert":der(@"pc")}}];
            CHECK([channel waitForState:@"pc" certificate:der(@"pc") timeout:1] == nil);
            CHECK([channel activeAddress:@"pc"] == nil);
            [channel stopAll];
        }
        CHECK(dispatch_group_wait(server, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
        CHECK(!accepted);
        CHECK(diagnosed(@"tls_hybride_refuse"));
        return;
    }
    if (kind >= 4 && kind <= 8) {
        if (kind < 6) {
            // The probe works after database reload and rejects a different identity.
            BOOL reachable = BureauCompanionReachable(@"127.0.0.1", port, der(kind == 5 ? @"client" : @"pc"));
            CHECK(reachable == (kind == 4));
        } else {
            NSString *request = kind == 6 ? @"MBSEQ1\n" : kind == 7 ? @"MBQUIT1\n" : @"MBDIAG1 2\n{}";
            NSString *reply = BureauHelperRequest(@"127.0.0.1", port, der(@"pc"),
                [request dataUsingEncoding:NSUTF8StringEncoding], 3);
            CHECK([reply isEqual:(kind == 6 ? @"MBSEQ 42" : @"OK")]);
        }
        CHECK(dispatch_group_wait(server, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
        return;
    }
    __block BOOL gotState = NO, refused = NO;
    BureauCanal *channel = BureauCanal.shared;
    channel.onMessage = ^(NSString *key, NSDictionary *message) {
        CHECK([key isEqual:@"pc"]);
        if ([message[@"type"] isEqual:@"pc.etat"]) {
            gotState = YES;
            CHECK([message[@"diffusion"][@"port"] isEqual:@48998]);
            CHECK([BureauNativePin(message[@"diffusion"]) isEqual:BureauNativePin(@{@"empreinte":nativePin})]);
        }
        if ([message[@"erreur"] isEqual:@"capacite_absente"]) refused = YES;
    };
    [channel watch:@{@"pc":@{@"addresses":@[[NSString stringWithFormat:@"local.%u", port + 3]], @"cert":der(kind == 1 ? @"client" : @"pc")}}];
    if (kind == 0 || kind == 9) {
        CHECK([channel waitForState:@"pc" certificate:der(@"client") timeout:1] == nil);
        NSDictionary *state = [channel waitForState:@"pc" certificate:der(@"pc") timeout:3];
        CHECK([state[@"type"] isEqual:@"pc.etat"]);
        CHECK(BureauNativePort(state[@"diffusion"]) == 48998);
        CHECK(!gotState); // Readiness must not depend on the main-queue UI callback.
        CHECK(until(^BOOL{ return gotState; }, 5));
        CHECK([channel isLive:@"pc"]);
        CHECK(([[channel activeAddress:@"pc"] isEqual:[NSString stringWithFormat:@"local.%u", port + 3]]));
        NSDictionary *command = @{@"type":@"ecran.choix", @"mode":@"eteint", @"version":@1};
        CHECK([channel request:command to:@"pc" certificate:der(@"client") timeout:1] == nil);
        NSDictionary *reply = [channel request:command to:@"pc" certificate:der(@"pc") timeout:1];
        if (kind == 0) {
            CHECK([reply[@"erreur"] isEqual:@"capacite_absente"]);
            CHECK(until(^BOOL{ return refused; }, 2));
        } else {
            CHECK([reply[@"mode"] isEqual:@"eteint"] && [reply[@"version"] isEqual:@1]);
            command = @{@"type":@"ecran.choix", @"mode":@"eteint", @"version":@2};
            NSTimeInterval started = BureauCanalNow();
            CHECK([channel request:command to:@"pc" certificate:der(@"pc") timeout:0.1] == nil);
            CHECK(BureauCanalNow() - started < 1);
            command = @{@"type":@"ecran.choix", @"mode":@"eteint", @"version":@3};
            CHECK([channel request:command to:@"pc" certificate:der(@"pc") timeout:1] == nil);
        }
    } else {
        CHECK(dispatch_group_wait(server, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
        CHECK(!gotState);
    }
    [channel stopAll];
    CHECK(![channel isLive:@"pc"]);
    CHECK([channel activeAddress:@"pc"] == nil);
    CHECK([channel waitForState:@"pc" certificate:der(@"pc") timeout:1] == nil);
    CHECK(dispatch_group_wait(server, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
    CHECK(accepted == (kind != 1)); CHECK(mutation == (kind == 9));
}
int main(int argc, const char **argv) {
    @autoreleasepool {
        CHECK(argc == 2); fixture = [NSString stringWithUTF8String:argv[1]];
        diagnostics = [NSMutableArray array];
        BureauCanalWorker *silent = [[BureauCanalWorker alloc] initWithDefinition:@{}];
        NSTimeInterval started = BureauCanalNow();
        CHECK([silent waitForState:0.05] == nil);
        CHECK(BureauCanalNow() - started < 1);
        dispatch_group_t waiting = dispatch_group_create();
        dispatch_group_async(waiting, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            CHECK([silent waitForState:5] == nil);
        });
        [NSThread sleepForTimeInterval:0.05];
        [silent stop];
        CHECK(dispatch_group_wait(waiting, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0);
        NSData *pin = BureauNativePin(@{@"empreinte":nativePin});
        CHECK(pin.length == 32);
        for (NSUInteger i = 0; i < 32; i++) CHECK(((const uint8_t *)pin.bytes)[i] == (i % 16) * 17);
        CHECK([pin isEqual:BureauNativePin(@{@"empreinte":nativePin.uppercaseString})]);
        for (id invalid in @[@"", @"00", @1, NSNull.null,
                [nativePin stringByAppendingString:@"0"],
                [nativePin stringByReplacingCharactersInRange:NSMakeRange(0, 1) withString:@"g"],
                [nativePin stringByReplacingCharactersInRange:NSMakeRange(0, 1) withString:@" "]]) {
            CHECK(BureauNativePin(@{@"empreinte":invalid}) == nil);
        }
        for (int protocol = 0; protocol < 4; protocol++) {
            BOOL hybrid = protocol == 0 || protocol == 3;
            for (int kind = 0; kind < 10; kind++) {
                if (hybrid || kind == 0 || kind == 4 || kind == 6) scenario(kind, protocol);
            }
        }
        puts("Canal ACCIO1 : TLS 1.3 hybride ML-KEM imposé (X25519MLKEM768, SecP256r1MLKEM768), serveurs TLS 1.2/1.3 classiques refusés et signalés, authentification et protocole validés.");
    }
}
