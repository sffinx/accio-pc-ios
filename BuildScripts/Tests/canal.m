#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <openssl/ssl.h>
#include <openssl/pem.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/select.h>
#include <errno.h>

#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #v); exit(1); } } while (0)
static NSString *fixture;
static NSString *nativePin = @"00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
static BOOL withoutPQIdentity;
@interface AccioIdentite : NSObject
+ (NSData *)certificat;
+ (NSData *)cle;
+ (NSData *)certificatPQ;
+ (NSData *)clePQ;
@end
@implementation AccioIdentite
+ (NSData *)certificat { return [NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"client.pem"]]; }
+ (NSData *)cle { return [NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"client.key"]]; }
+ (NSData *)certificatPQ {
    return withoutPQIdentity ? nil : [NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"clientpq.pem"]];
}
+ (NSData *)clePQ {
    return withoutPQIdentity ? nil : [NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"clientpq.key"]];
}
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
static NSMutableData *pqSign(NSString *who, uint8_t role, const uint8_t exporter[32]) {
    FILE *f = fopen([[fixture stringByAppendingPathComponent:[who stringByAppendingString:@".key"]] fileSystemRepresentation], "rb");
    CHECK(f);
    EVP_PKEY *key = PEM_read_PrivateKey(f, NULL, NULL, NULL); fclose(f); CHECK(key);
    EVP_MD_CTX *ctx = EVP_MD_CTX_new(); CHECK(ctx);
    NSData *message = BureauPQMessage(role, exporter);
    NSMutableData *signature = [NSMutableData dataWithLength:BureauPQSignature];
    size_t length = signature.length;
    CHECK(EVP_DigestSignInit_ex(ctx, NULL, NULL, NULL, NULL, key, NULL) == 1);
    CHECK(EVP_DigestSign(ctx, signature.mutableBytes, &length, message.bytes, message.length) == 1);
    CHECK(length == BureauPQSignature);
    EVP_MD_CTX_free(ctx); EVP_PKEY_free(key);
    return signature;
}
// The PC side of the hybrid proof (ACCIOPQ1), as accio_pc_securite::preuve does it: the app's
// ML-DSA-87 proof is checked for this connection, then the PC answers. reply 0: its proof;
// 1: the proof of another PC key; 2: no proof; 3: a corrupted signature; 4: an invalid held byte.
static void pqServe(SSL *tls, int reply, uint8_t held) {
    uint8_t exporter[32];
    CHECK(SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauPQLabel, strlen(BureauPQLabel),
                                     NULL, 0, 0) == 1);
    char line[32] = {0};
    size_t used = 0;
    while (used + 1 < sizeof(line) && SSL_read(tls, line + used, 1) == 1 && line[used] != '\n') used++;
    CHECK(line[used] == '\n'); line[used] = 0;
    unsigned long length = 0;
    CHECK(sscanf(line, "ACCIOPQ1 %lu", &length) == 1);
    NSMutableData *proof = [NSMutableData dataWithLength:length];
    CHECK(BureauSSLReadAll(tls, proof.mutableBytes, length));
    const uint8_t *bytes = proof.bytes;
    size_t certificateLength = (size_t)bytes[0] << 8 | bytes[1];
    CHECK(length == 2 + certificateLength + BureauPQSignature);
    NSData *certificate = [NSData dataWithBytes:bytes + 2 length:certificateLength];
    CHECK([certificate isEqual:der(@"clientpq")]);
    CHECK(BureauPQVerify(certificate, bytes + 2 + certificateLength, BureauPQSignature, 'A', exporter));
    // Bound to its role and to this connection.
    CHECK(!BureauPQVerify(certificate, bytes + 2 + certificateLength, BureauPQSignature, 'P', exporter));
    uint8_t other[32] = {0};
    CHECK(!BureauPQVerify(certificate, bytes + 2 + certificateLength, BureauPQSignature, 'A', other));
    NSMutableData *body = [NSMutableData dataWithBytes:(uint8_t[]){reply == 4 ? 3 : held} length:1];
    if (reply != 2) {
        NSString *who = reply == 1 ? @"pcpq2" : @"pcpq";
        NSData *pc = der(who);
        [body appendBytes:(uint8_t[]){(uint8_t)(pc.length >> 8), (uint8_t)pc.length} length:2];
        [body appendData:pc];
        NSMutableData *signature = pqSign(who, 'P', exporter);
        if (reply == 3) ((uint8_t *)signature.mutableBytes)[100] ^= 1;
        [body appendData:signature];
    }
    NSMutableData *message = [[[NSString stringWithFormat:@"ACCIOPQ1 %lu\n", (unsigned long)body.length]
        dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [message appendData:body];
    CHECK(BureauCanalWrite(tls, message));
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
            pqServe(tls, 0, 2);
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
// Hybrid proof against a helper request: reply as in pqServe, or 5 when the app has no ML-DSA-87
// identity (it must close before any request). Success or the recorded refusal.
static void pqScenario(int reply, uint8_t held, NSString *refusal) {
    @synchronized (diagnostics) { [diagnostics removeAllObjects]; }
    withoutPQIdentity = reply == 5;
    int listener = socket(AF_INET, SOCK_STREAM, 0); CHECK(listener >= 0);
    struct sockaddr_in address = {.sin_family=AF_INET, .sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    CHECK(bind(listener, (struct sockaddr *)&address, sizeof(address)) == 0);
    CHECK(listen(listener, 1) == 0);
    socklen_t length = sizeof(address);
    CHECK(getsockname(listener, (struct sockaddr *)&address, &length) == 0);
    unsigned short port = ntohs(address.sin_port);
    dispatch_group_t server = dispatch_group_create();
    dispatch_group_async(server, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int fd = accept(listener, NULL, NULL); CHECK(fd >= 0); close(listener);
        int one = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        struct timeval timeout = {3, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        SSL_CTX *ctx = SSL_CTX_new(TLS_server_method()); CHECK(ctx);
        CHECK(SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION));
        CHECK(SSL_CTX_set1_groups_list(ctx, "X25519MLKEM768"));
        CHECK(SSL_CTX_use_certificate_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.pem"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_use_PrivateKey_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.key"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_load_verify_locations(ctx, [[fixture stringByAppendingPathComponent:@"client.pem"] fileSystemRepresentation], NULL));
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, NULL);
        SSL *tls = SSL_new(ctx); CHECK(tls); CHECK(SSL_set_fd(tls, fd));
        CHECK(SSL_accept(tls) == 1);
        char request[64] = {0};
        if (reply == 5) {
            CHECK(SSL_read(tls, request, sizeof(request) - 1) <= 0);
        } else {
            pqServe(tls, reply, held);
            int n = SSL_read(tls, request, sizeof(request) - 1);
            if (refusal) {
                CHECK(n <= 0); // The app closed without sending its request.
            } else {
                CHECK(n > 0 && strcmp(request, "MBSEQ1\n") == 0);
                CHECK(BureauCanalWrite(tls, [@"MBSEQ 42\n" dataUsingEncoding:NSUTF8StringEncoding]));
            }
        }
        SSL_free(tls); SSL_CTX_free(ctx); close(fd);
    });
    NSString *answer = BureauHelperRequest(@"127.0.0.1", port, der(@"pc"),
        [@"MBSEQ1\n" dataUsingEncoding:NSUTF8StringEncoding], 3);
    CHECK(dispatch_group_wait(server, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
    if (refusal) {
        CHECK(answer == nil);
        if (refusal.length) CHECK(diagnosed(refusal));
    } else {
        CHECK([answer isEqual:@"MBSEQ 42"]);
    }
    withoutPQIdentity = NO;
}
// The association key of the companion's fixed vector (secret "0123456789", fingerprint 0x11 × 16;
// securite/src/association.rs and libs/acciocode).
static NSData *hexData(const char *hex) {
    NSMutableData *data = [NSMutableData dataWithLength:strlen(hex) / 2];
    for (size_t i = 0; i < data.length; i++) {
        unsigned int byte = 0;
        CHECK(sscanf(hex + 2 * i, "%2x", &byte) == 1);
        ((uint8_t *)data.mutableBytes)[i] = (uint8_t)byte;
    }
    return data;
}
static NSString *hexString(const uint8_t *bytes, size_t length) {
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < length; i++) [text appendFormat:@"%02x", bytes[i]];
    return text;
}
// Association v3 (ACCIOASSOC3), the PC side as the companion does it: hybrid preamble, then the
// app's proof checked for this connection. reply 0: the PC's proof; 1: a refusal; 2: the PC's
// proof for another connection; 3: a proof with another key.
static NSData *assocScenario(NSData *key, int reply, BOOL *refused, BOOL *pinnedNow) {
    @synchronized (diagnostics) { [diagnostics removeAllObjects]; }
    int listener = socket(AF_INET, SOCK_STREAM, 0); CHECK(listener >= 0);
    struct sockaddr_in address = {.sin_family=AF_INET, .sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    CHECK(bind(listener, (struct sockaddr *)&address, sizeof(address)) == 0);
    CHECK(listen(listener, 1) == 0);
    socklen_t length = sizeof(address);
    CHECK(getsockname(listener, (struct sockaddr *)&address, &length) == 0);
    unsigned short port = ntohs(address.sin_port);
    dispatch_group_t server = dispatch_group_create();
    dispatch_group_async(server, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int fd = accept(listener, NULL, NULL); CHECK(fd >= 0); close(listener);
        int one = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        struct timeval timeout = {3, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        SSL_CTX *ctx = SSL_CTX_new(TLS_server_method()); CHECK(ctx);
        CHECK(SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION));
        CHECK(SSL_CTX_set1_groups_list(ctx, "X25519MLKEM768"));
        CHECK(SSL_CTX_use_certificate_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.pem"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_use_PrivateKey_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.key"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_load_verify_locations(ctx, [[fixture stringByAppendingPathComponent:@"client.pem"] fileSystemRepresentation], NULL));
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, NULL);
        SSL *tls = SSL_new(ctx); CHECK(tls); CHECK(SSL_set_fd(tls, fd));
        CHECK(SSL_accept(tls) == 1);
        // The device names the PC's native identity, as on the companion
        const char *sni = SSL_get_servername(tls, TLSEXT_NAMETYPE_host_name);
        CHECK(sni && strncmp(sni, "accio.", 6) == 0);
        pqServe(tls, 0, 0);
        uint8_t exporter[32], expected[32];
        CHECK(SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauAssocLabel, strlen(BureauAssocLabel),
                                         NULL, 0, 0) == 1);
        char line[100] = {0};
        size_t used = 0;
        while (used + 1 < sizeof(line) && SSL_read(tls, line + used, 1) == 1 && line[used] != '\n') used++;
        CHECK(line[used] == '\n'); line[used] = 0;
        CHECK(used == 12 + 64 && strncmp(line, "ACCIOASSOC3 ", 12) == 0);
        CHECK(BureauAssociationMAC(key, 'A', exporter, expected));
        CHECK([[NSString stringWithUTF8String:line + 12] isEqual:hexString(expected, 32)]);
        // Bound to its role
        CHECK(BureauAssociationMAC(key, 'P', exporter, expected));
        CHECK(![[NSString stringWithUTF8String:line + 12] isEqual:hexString(expected, 32)]);
        NSString *answer = @"refus";
        if (reply != 1) {
            uint8_t other[32] = {0};
            NSMutableData *otherKey = [key mutableCopy];
            ((uint8_t *)otherKey.mutableBytes)[0] ^= 1;
            CHECK(BureauAssociationMAC(reply == 3 ? otherKey : key, 'P', reply == 2 ? other : exporter, expected));
            answer = hexString(expected, 32);
        }
        CHECK(BureauCanalWrite(tls, [[NSString stringWithFormat:@"ACCIOASSOC3 %@\n", answer] dataUsingEncoding:NSUTF8StringEncoding]));
        SSL_free(tls); SSL_CTX_free(ctx); close(fd);
    });
    NSData *certificate = BureauAssociationProve(@"127.0.0.1", port, BureauCertificateHash(der(@"pc")), key, refused, pinnedNow);
    CHECK(dispatch_group_wait(server, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
    return certificate;
}
// Manual code against a PC that shows it: reply 0 proves the code and sends its content, 1 says
// the code is wrong, 2 proves for another connection, 3 has no code under way.
static const uint8_t codeKey[32] = {
    0xbe, 0x7f, 0x0b, 0x74, 0x79, 0x2f, 0x5b, 0xa4, 0xc0, 0x92, 0xad, 0xa4, 0x97, 0x41, 0xde, 0x44,
    0x06, 0x78, 0x99, 0xfe, 0x71, 0x1d, 0x3f, 0x62, 0xe0, 0x3b, 0xb1, 0xbf, 0x98, 0xd7, 0x14, 0x2a};
static BureauCodeResult codeScenario(int reply, NSData **content, uint32_t *remaining) {
    @synchronized (diagnostics) { [diagnostics removeAllObjects]; }
    int listener = socket(AF_INET, SOCK_STREAM, 0); CHECK(listener >= 0);
    struct sockaddr_in address = {.sin_family=AF_INET, .sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    CHECK(bind(listener, (struct sockaddr *)&address, sizeof(address)) == 0);
    CHECK(listen(listener, 1) == 0);
    socklen_t length = sizeof(address);
    CHECK(getsockname(listener, (struct sockaddr *)&address, &length) == 0);
    unsigned short port = ntohs(address.sin_port);
    NSData *key = [NSData dataWithBytes:codeKey length:32];
    dispatch_group_t server = dispatch_group_create();
    dispatch_group_async(server, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int fd = accept(listener, NULL, NULL); CHECK(fd >= 0); close(listener);
        int one = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        struct timeval timeout = {3, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        SSL_CTX *ctx = SSL_CTX_new(TLS_server_method()); CHECK(ctx);
        CHECK(SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION));
        CHECK(SSL_CTX_set1_groups_list(ctx, "X25519MLKEM768"));
        CHECK(SSL_CTX_use_certificate_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.pem"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_use_PrivateKey_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.key"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_load_verify_locations(ctx, [[fixture stringByAppendingPathComponent:@"client.pem"] fileSystemRepresentation], NULL));
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, NULL);
        SSL *tls = SSL_new(ctx); CHECK(tls); CHECK(SSL_set_fd(tls, fd));
        CHECK(SSL_accept(tls) == 1);
        // The app does not know which PC this is yet: no identity named
        CHECK(SSL_get_servername(tls, TLSEXT_NAMETYPE_host_name) == NULL);
        pqServe(tls, 0, 0);
        uint8_t exporter[32], expected[32];
        CHECK(SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauCodeLabel, strlen(BureauCodeLabel),
                                         NULL, 0, 0) == 1);
        NSMutableData *line = [NSMutableData data];
        CHECK(BureauCodeLine(tls, line, 96) && [line isEqual:[@"ACCIOCODE2" dataUsingEncoding:NSASCIIStringEncoding]]);
        if (reply == 3) {
            CHECK(BureauCanalWrite(tls, [@"ACCIOCODE2 aucun\n" dataUsingEncoding:NSASCIIStringEncoding]));
        } else {
            CHECK(BureauCanalWrite(tls, [@"ACCIOCODE2 33333333333333333333333333333333\n" dataUsingEncoding:NSASCIIStringEncoding]));
            CHECK(BureauCodeLine(tls, line, 96));
            NSString *text = [[NSString alloc] initWithData:line encoding:NSASCIIStringEncoding];
            CHECK(BureauAssociationMAC(key, 'A', exporter, expected));
            CHECK([text isEqual:[@"ACCIOCODE2 " stringByAppendingString:hexString(expected, 32)]]);
            NSString *answer = @"ACCIOCODE2 faux 3\n";
            if (reply != 1) {
                uint8_t other[32] = {0};
                CHECK(BureauAssociationMAC(key, 'P', reply == 2 ? other : exporter, expected));
                answer = [NSString stringWithFormat:@"ACCIOCODE2 %@\n{\"secret\":\"S\"}\n", hexString(expected, 32)];
            }
            CHECK(BureauCanalWrite(tls, [answer dataUsingEncoding:NSASCIIStringEncoding]));
        }
        SSL_free(tls); SSL_CTX_free(ctx); close(fd);
    });
    BureauCodeResult result = BureauManualCode(@"127.0.0.1", port, ^BOOL(const uint8_t *salt, uint8_t *derived) {
        for (int i = 0; i < 16; i++) CHECK(salt[i] == 0x33);
        memcpy(derived, codeKey, 32);
        return YES;
    }, content, remaining);
    CHECK(dispatch_group_wait(server, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
    return result;
}
// Owner key (ACCIOPROP1), the PC side as the companion does it. Seeds: the companion's vector
// (entropy 00..0f) and another one for the replacement.
static NSData *ownerSeed(void) { return hexData("034b341c59a8015fdcd63c54a36f09be28b8237f2c29e6e058394a563df0e0e8"); }
static NSData *ownerOtherSeed(void) { return hexData("1111111111111111111111111111111111111111111111111111111111111111"); }
static NSString *ownerLine(SSL *tls) {
    NSMutableData *line = [NSMutableData data];
    CHECK(BureauCodeLine(tls, line, 256));
    return [[NSString alloc] initWithData:line encoding:NSASCIIStringEncoding];
}
static NSData *ownerRead(SSL *tls, size_t length) {
    NSMutableData *body = [NSMutableData dataWithLength:length];
    CHECK(BureauSSLReadAll(tls, body.mutableBytes, length));
    return body;
}
static NSData *ownerPublic(NSData *seed) {
    EVP_PKEY *key = BureauOwnerKey(seed); CHECK(key);
    NSData *publicKey = BureauOwnerPublic(key); CHECK(publicKey);
    EVP_PKEY_free(key);
    return publicKey;
}
static NSData *ownerSign(NSData *seed, uint8_t act, const uint8_t a[32], const uint8_t b[32]) {
    EVP_PKEY *key = BureauOwnerKey(seed); CHECK(key);
    NSData *signature = BureauOwnerSign(key, act, a, b); CHECK(signature);
    EVP_PKEY_free(key);
    return signature;
}
// A PC on a loopback port: hybrid TLS 1.3, the app's certificate required, its proof (ACCIOPQ1)
// checked and answered with the PC's ML-DSA-87 proof, then serve(tls, exporter of the owner key).
static unsigned short ownerServer(dispatch_group_t group, BOOL named, void (^serve)(SSL *tls, const uint8_t *exporter)) {
    int listener = socket(AF_INET, SOCK_STREAM, 0); CHECK(listener >= 0);
    struct sockaddr_in address = {.sin_family=AF_INET, .sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    CHECK(bind(listener, (struct sockaddr *)&address, sizeof(address)) == 0);
    CHECK(listen(listener, 1) == 0);
    socklen_t length = sizeof(address);
    CHECK(getsockname(listener, (struct sockaddr *)&address, &length) == 0);
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int fd = accept(listener, NULL, NULL); CHECK(fd >= 0); close(listener);
        int one = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        struct timeval timeout = {3, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        SSL_CTX *ctx = SSL_CTX_new(TLS_server_method()); CHECK(ctx);
        CHECK(SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION));
        CHECK(SSL_CTX_set1_groups_list(ctx, "X25519MLKEM768"));
        CHECK(SSL_CTX_use_certificate_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.pem"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_use_PrivateKey_file(ctx, [[fixture stringByAppendingPathComponent:@"pc.key"] fileSystemRepresentation], SSL_FILETYPE_PEM));
        CHECK(SSL_CTX_load_verify_locations(ctx, [[fixture stringByAppendingPathComponent:@"client.pem"] fileSystemRepresentation], NULL));
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, NULL);
        SSL *tls = SSL_new(ctx); CHECK(tls); CHECK(SSL_set_fd(tls, fd));
        CHECK(SSL_accept(tls) == 1);
        // A PC already known is named by its identity; a PC still to find is not
        const char *sni = SSL_get_servername(tls, TLSEXT_NAMETYPE_host_name);
        CHECK(named ? (sni && strncmp(sni, "accio.", 6) == 0) : sni == NULL);
        pqServe(tls, 0, 2);
        uint8_t exporter[32];
        CHECK(SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauOwnerLabel, strlen(BureauOwnerLabel),
                                         NULL, 0, 0) == 1);
        serve(tls, exporter);
        SSL_free(tls); SSL_CTX_free(ctx); close(fd);
    });
    return ntohs(address.sin_port);
}
static void ownerWait(dispatch_group_t group) {
    CHECK(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
}
// reply 0: the owner's attestation of this PC; 1: unknown key; 2: an attestation of another
// ML-DSA-87 identity; 3: the fingerprint of another PC.
static BureauOwnerResult ownerFindScenario(int reply, NSString **name, NSData **certificate) {
    @synchronized (diagnostics) { [diagnostics removeAllObjects]; }
    dispatch_group_t group = dispatch_group_create();
    NSData *seed = ownerSeed();
    unsigned short port = ownerServer(group, NO, ^(SSL *tls, const uint8_t *exporter) {
        (void)exporter;
        NSString *owner = hexString(BureauCertificateHash(ownerPublic(seed)).bytes, 32);
        CHECK([ownerLine(tls) isEqual:[@"ACCIOPROP1 attestation " stringByAppendingString:owner]]);
        if (reply == 1) {
            CHECK(BureauCanalWrite(tls, [@"ACCIOPROP1 inconnu\n" dataUsingEncoding:NSASCIIStringEncoding]));
            return;
        }
        NSData *pq = BureauCertificateHash(der(reply == 2 ? @"pcpq2" : @"pcpq"));
        NSData *engine = BureauCertificateHash(der(@"pc"));
        NSData *attestation = ownerSign(seed, 'P', pq.bytes, engine.bytes);
        NSString *fingerprint = reply == 3 ? hexString(BureauCertificateHash(der(@"client")).bytes, 32) : hexString(engine.bytes, 32);
        NSMutableData *answer = [[[NSString stringWithFormat:@"ACCIOPROP1 attestation %lu\n", (unsigned long)attestation.length]
            dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
        [answer appendData:attestation];
        [answer appendData:[[NSString stringWithFormat:@"{\"nom\":\"Bureau\",\"empreinte\":\"%@\"}\n", fingerprint.uppercaseString]
            dataUsingEncoding:NSASCIIStringEncoding]];
        CHECK(BureauCanalWrite(tls, answer));
    });
    BureauOwnerResult result = BureauOwnerFind(@"127.0.0.1", port, seed, name, certificate);
    ownerWait(group);
    return result;
}
static void ownerTests(void) {
    NSData *pc = der(@"pc"), *pcPQ = BureauCertificateHash(der(@"pcpq"));
    NSData *seed = ownerSeed(), *other = ownerOtherSeed();
    NSData *device = BureauCertificateHash(der(@"client"));
    // The companion's vectors (aws-lc), also OpenSSL 3.5.9: key from the seed, identifier
    NSData *publicKey = ownerPublic(seed);
    CHECK([hexString(publicKey.bytes, 8) isEqual:@"26ba60368bd3f7d5"]);
    CHECK([hexString(BureauOwnerIdentifier(seed).bytes, 32) isEqual:@"d62a44d16d20d652fc1187aea3ef928f6ce4a0fd8d7e3a353447911cf5160a74"]);
    CHECK(BureauOwnerIdentifier([NSData data]) == nil);
    CHECK([BureauDeviceFingerprint() isEqual:device]);
    // Signatures bound to their act and to their values
    uint8_t a[32], b[32];
    memset(a, 0x11, sizeof(a)); memset(b, 0x22, sizeof(b));
    NSData *signature = ownerSign(seed, 'A', a, b);
    CHECK(BureauOwnerVerify(publicKey, 'A', a, b, signature));
    CHECK(!BureauOwnerVerify(publicKey, 'X', a, b, signature));
    CHECK(!BureauOwnerVerify(publicKey, 'A', b, a, signature));
    CHECK(!BureauOwnerVerify(ownerPublic(other), 'A', a, b, signature));
    // Finding a PC: nothing kept from a PC that does not know the key or whose attestation does
    // not hold, not even its ML-DSA-87 key seen in the preamble
    [NSUserDefaults.standardUserDefaults removeObjectForKey:BureauPQKey(pc)];
    NSString *name = nil;
    NSData *certificate = nil;
    CHECK(ownerFindScenario(1, &name, &certificate) == BureauOwnerUnknown && !name && !certificate);
    CHECK(BureauHostPQPin(pc) == nil);
    CHECK(ownerFindScenario(2, &name, &certificate) == BureauOwnerWrongPC && !certificate);
    CHECK(diagnosed(@"proprietaire_attestation_fausse") && BureauHostPQPin(pc) == nil);
    CHECK(ownerFindScenario(3, &name, &certificate) == BureauOwnerWrongPC && !certificate);
    CHECK(BureauHostPQPin(pc) == nil);
    CHECK(ownerFindScenario(0, &name, &certificate) == BureauOwnerDone);
    CHECK([name isEqual:@"Bureau"] && [certificate isEqual:pc] && [BureauHostPQPin(pc) isEqual:pcPQ]);
    // Admission: the owner signs this connection and this app's certificate
    // reply 0: admitted; 1: refused; 2: this phone was removed from that PC
    for (int reply = 0; reply < 3; reply++) {
        dispatch_group_t group = dispatch_group_create();
        unsigned short port = ownerServer(group, YES, ^(SSL *tls, const uint8_t *exporter) {
            NSString *expected = [NSString stringWithFormat:@"ACCIOPROP1 admettre %@ 4627",
                                  hexString(BureauOwnerIdentifier(seed).bytes, 32)];
            CHECK([ownerLine(tls) isEqual:expected]);
            NSData *received = ownerRead(tls, 4627);
            CHECK(BureauOwnerVerify(publicKey, 'A', exporter, device.bytes, received));
            uint8_t elsewhere[32] = {0};
            CHECK(!BureauOwnerVerify(publicKey, 'A', elsewhere, device.bytes, received));
            NSArray<NSString *> *answers = @[@"ACCIOPROP1 ok\n", @"ACCIOPROP1 refus\n", @"ACCIOPROP1 retire\n"];
            CHECK(BureauCanalWrite(tls, [answers[reply] dataUsingEncoding:NSASCIIStringEncoding]));
        });
        BureauOwnerResult result = BureauOwnerAdmit(@"127.0.0.1", port, pc, seed);
        ownerWait(group);
        BureauOwnerResult expected[] = {BureauOwnerDone, BureauOwnerRefused, BureauOwnerRemoved};
        CHECK(result == expected[reply]);
    }
    // Registration: the attestation of the identity the PC proved, and of its certificate
    dispatch_group_t group = dispatch_group_create();
    unsigned short port = ownerServer(group, YES, ^(SSL *tls, const uint8_t *exporter) {
        (void)exporter;
        CHECK([ownerLine(tls) isEqual:@"ACCIOPROP1 enregistrer 7219"]);
        NSData *body = ownerRead(tls, 7219);
        CHECK([[body subdataWithRange:NSMakeRange(0, 2592)] isEqual:publicKey]);
        CHECK(BureauOwnerVerify(publicKey, 'P', pcPQ.bytes, BureauCertificateHash(pc).bytes,
                                [body subdataWithRange:NSMakeRange(2592, 4627)]));
        CHECK(BureauCanalWrite(tls, [@"ACCIOPROP1 ok\n" dataUsingEncoding:NSASCIIStringEncoding]));
    });
    CHECK(BureauOwnerRegister(@"127.0.0.1", port, pc, seed) == BureauOwnerDone);
    ownerWait(group);
    // Devices of the owner on this PC
    group = dispatch_group_create();
    port = ownerServer(group, YES, ^(SSL *tls, const uint8_t *exporter) {
        (void)exporter;
        CHECK([ownerLine(tls) isEqual:[@"ACCIOPROP1 appareils " stringByAppendingString:hexString(BureauOwnerIdentifier(seed).bytes, 32)]]);
        NSString *list = [NSString stringWithFormat:@"[{\"id\":\"%@\",\"nom\":\"iPhone\",\"derniere_connexion\":1,\"moi\":true},"
                          "{\"id\":\"court\"}]", hexString(device.bytes, 32)];
        NSMutableData *answer = [[[NSString stringWithFormat:@"ACCIOPROP1 appareils %lu\n", (unsigned long)list.length]
            dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
        [answer appendData:[list dataUsingEncoding:NSASCIIStringEncoding]];
        CHECK(BureauCanalWrite(tls, answer));
    });
    NSArray<NSDictionary *> *devices = nil;
    CHECK(BureauOwnerDevices(@"127.0.0.1", port, pc, seed, &devices) == BureauOwnerDone);
    ownerWait(group);
    CHECK(devices.count == 1 && [devices[0][@"nom"] isEqual:@"iPhone"] && [devices[0][@"moi"] isEqual:@YES]);
    // Removal of a lost device, bound to this connection. reply 0: removed; 1: unknown to this
    // PC (noted there as removed all the same)
    NSData *lost = hexData("abababababababababababababababababababababababababababababababab");
    for (int reply = 0; reply < 2; reply++) {
        group = dispatch_group_create();
        port = ownerServer(group, YES, ^(SSL *tls, const uint8_t *exporter) {
            NSString *expected = [NSString stringWithFormat:@"ACCIOPROP1 retirer %@ %@ 4627",
                                  hexString(BureauOwnerIdentifier(seed).bytes, 32), hexString(lost.bytes, 32)];
            CHECK([ownerLine(tls) isEqual:expected]);
            CHECK(BureauOwnerVerify(publicKey, 'X', exporter, lost.bytes, ownerRead(tls, 4627)));
            NSString *answer = reply == 0 ? @"ACCIOPROP1 ok\n" : @"ACCIOPROP1 inconnu\n";
            CHECK(BureauCanalWrite(tls, [answer dataUsingEncoding:NSASCIIStringEncoding]));
        });
        BureauOwnerResult result = BureauOwnerRemove(@"127.0.0.1", port, pc, seed, lost);
        ownerWait(group);
        CHECK(result == (reply == 0 ? BureauOwnerDone : BureauOwnerUnknown));
    }
    // Replacement: the new key attests this PC, the current key signs the new identifier
    group = dispatch_group_create();
    NSData *otherPublic = ownerPublic(other);
    port = ownerServer(group, YES, ^(SSL *tls, const uint8_t *exporter) {
        NSString *expected = [NSString stringWithFormat:@"ACCIOPROP1 remplacer %@ 11846",
                              hexString(BureauOwnerIdentifier(seed).bytes, 32)];
        CHECK([ownerLine(tls) isEqual:expected]);
        NSData *body = ownerRead(tls, 11846);
        CHECK([[body subdataWithRange:NSMakeRange(0, 2592)] isEqual:otherPublic]);
        CHECK(BureauOwnerVerify(otherPublic, 'P', pcPQ.bytes, BureauCertificateHash(pc).bytes,
                                [body subdataWithRange:NSMakeRange(2592, 4627)]));
        CHECK(BureauOwnerVerify(publicKey, 'R', exporter, BureauCertificateHash(otherPublic).bytes,
                                [body subdataWithRange:NSMakeRange(2592 + 4627, 4627)]));
        CHECK(BureauCanalWrite(tls, [@"ACCIOPROP1 refus\n" dataUsingEncoding:NSASCIIStringEncoding]));
    });
    CHECK(BureauOwnerReplace(@"127.0.0.1", port, pc, seed, other) == BureauOwnerRefused);
    ownerWait(group);
    CHECK(BureauOwnerReplace(@"127.0.0.1", 1, pc, seed, seed) == BureauOwnerUnreadable);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:BureauPQKey(pc)];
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
        // Hybrid proof: a PC without ML-DSA-87 identity is accepted while none is known for it,
        // and nothing is kept; the app without its own identity never sends a request.
        NSData *pc = der(@"pc"), *pcPQ = BureauCertificateHash(der(@"pcpq"));
        [NSUserDefaults.standardUserDefaults removeObjectForKey:BureauPQKey(pc)];
        pqScenario(5, 0, @"pq_identite");
        pqScenario(2, 0, nil);
        CHECK(BureauHostPQPin(pc) == nil && BureauHostPQHeld(pc) == 0);
        pqScenario(0, 1, nil); // First proof of the PC: kept, as what it holds of the app's key.
        CHECK([BureauHostPQPin(pc) isEqual:pcPQ] && BureauHostPQHeld(pc) == 1);
        CHECK(diagnosed(@"pq_pc_retenu"));
        for (int protocol = 0; protocol < 4; protocol++) {
            BOOL hybrid = protocol == 0 || protocol == 3;
            for (int kind = 0; kind < 10; kind++) {
                if (hybrid || kind == 0 || kind == 4 || kind == 6) scenario(kind, protocol);
            }
        }
        CHECK([BureauHostPQPin(pc) isEqual:pcPQ] && BureauHostPQHeld(pc) == 2);
        // Once known, the PC's ML-DSA-87 key is required: never another, never none, never forged.
        pqScenario(1, 2, @"pq_autre_identite");
        pqScenario(2, 2, @"pq_preuve_absente");
        pqScenario(3, 2, @"pq_preuve_invalide");
        pqScenario(4, 2, @"");
        CHECK([BureauHostPQPin(pc) isEqual:pcPQ] && BureauHostPQHeld(pc) == 2);
        pqScenario(0, 2, nil);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:BureauPQKey(pc)];
        // Association v3: the companion's vectors (also OpenSSL 3.5.9 and libs/acciocode).
        NSData *key = hexData("9079ed0c4cede2b123aa244127fc6f545e01c959085a4bc836b1bbbeef24b3c6");
        uint8_t vectorExporter[32], mac[32];
        memset(vectorExporter, 0x22, sizeof(vectorExporter));
        CHECK(BureauAssociationMAC(key, 'A', vectorExporter, mac));
        CHECK([hexString(mac, 32) isEqual:@"d22607984acaa9a0f796f494b15e99f8900db40c572667bc4c20af4e84b0ea2b"]);
        CHECK(BureauAssociationMAC(key, 'P', vectorExporter, mac));
        CHECK([hexString(mac, 32) isEqual:@"42fe0bb1dd20866ea2f5af16d7540b3eadf32864ab5cd4a0822a76d0891d55b1"]);
        // A refusal, a PC proof made for another connection, a PC without the key: nothing kept,
        // not even the PC's ML-DSA-87 key seen in the preamble.
        BOOL refused = NO, pinnedNow = NO;
        CHECK(!assocScenario(key, 1, &refused, &pinnedNow) && refused && !pinnedNow && diagnosed(@"assoc_refus"));
        CHECK(BureauHostPQPin(pc) == nil);
        CHECK(!assocScenario(key, 2, &refused, &pinnedNow) && refused && diagnosed(@"assoc_pc_preuve_fausse"));
        CHECK(BureauHostPQPin(pc) == nil);
        CHECK(!assocScenario(key, 3, &refused, &pinnedNow) && refused && diagnosed(@"assoc_pc_preuve_fausse"));
        CHECK(BureauHostPQPin(pc) == nil);
        // The PC proves: its certificate and its ML-DSA-87 key are kept.
        CHECK([assocScenario(key, 0, &refused, &pinnedNow) isEqual:pc] && !refused && pinnedNow);
        CHECK([BureauHostPQPin(pc) isEqual:pcPQ] && diagnosed(@"assoc_pc_prouve"));
        // A later failed association with this PC keeps the key known before it.
        CHECK(!assocScenario(key, 1, &refused, &pinnedNow) && refused && !pinnedNow);
        CHECK([BureauHostPQPin(pc) isEqual:pcPQ]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:BureauPQKey(pc)];
        // Manual code: the companion's vectors (OpenSSL 3.5.9), then the exchange.
        uint8_t codeExporter[32];
        memset(codeExporter, 0x44, sizeof(codeExporter));
        NSData *codeKeyData = [NSData dataWithBytes:codeKey length:32];
        CHECK(BureauAssociationMAC(codeKeyData, 'A', codeExporter, mac));
        CHECK([hexString(mac, 32) isEqual:@"9e40f9dde04fba47d2851151e1f0a5bc6fac727088f6f3f7ca95dd16fa53232f"]);
        CHECK(BureauAssociationMAC(codeKeyData, 'P', codeExporter, mac));
        CHECK([hexString(mac, 32) isEqual:@"760e044533e61ed92a20a89eb81034a981acd12d6c4397d5ee4c1893fb1ff77c"]);
        NSData *content = nil;
        uint32_t remaining = 0;
        CHECK(codeScenario(3, &content, &remaining) == BureauCodeNone && content == nil);
        CHECK(BureauHostPQPin(pc) == nil);
        CHECK(codeScenario(1, &content, &remaining) == BureauCodeWrong && remaining == 3 && content == nil);
        CHECK(BureauHostPQPin(pc) == nil);
        CHECK(codeScenario(2, &content, &remaining) == BureauCodeWrongPC && content == nil && diagnosed(@"code_pc_preuve_fausse"));
        CHECK(BureauHostPQPin(pc) == nil);
        CHECK(codeScenario(0, &content, &remaining) == BureauCodeReceived);
        CHECK([content isEqual:[@"{\"secret\":\"S\"}" dataUsingEncoding:NSASCIIStringEncoding]]);
        CHECK([BureauHostPQPin(pc) isEqual:pcPQ]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:BureauPQKey(pc)];
        ownerTests();
        puts("Clé de propriétaire : vecteurs du compagnon, PC retrouvé seulement par son attestation (rien gardé sinon), admission, enregistrement, appareils, retrait et remplacement signés pour la connexion.");
        puts("Code manuel : vecteurs du compagnon, aucun code, code faux, PC sans preuve (rien gardé), contenu reçu après la preuve du PC.");
        puts("Association v3 : vecteurs du compagnon, preuve liée à la connexion, PC gardé seulement après sa propre preuve.");
        puts("Preuve hybride ML-DSA-87 : liée à la connexion dans les deux sens, clé du PC retenue puis exigée (autre clé, absence et signature fausse refusées).");
        puts("Canal ACCIO1 : TLS 1.3 hybride ML-KEM imposé (X25519MLKEM768, SecP256r1MLKEM768), serveurs TLS 1.2/1.3 classiques refusés et signalés, authentification et protocole validés.");
    }
}
