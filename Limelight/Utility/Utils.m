//
//  Utils.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "Utils.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <netdb.h>

@implementation Utils
NSString *const deviceName = @"roth";

+ (NSData*) randomBytes:(NSInteger)length {
    char* bytes = malloc(length);
    arc4random_buf(bytes, length);
    NSData* randomData = [NSData dataWithBytes:bytes length:length];
    free(bytes);
    return randomData;
}

+ (NSData*) hexToBytes:(NSString*) hex {
    NSData *ascii = [hex dataUsingEncoding:NSASCIIStringEncoding];
    if (!ascii || ascii.length % 2 != 0) return nil;
    const unsigned char *p = ascii.bytes;
    NSMutableData *data = [NSMutableData dataWithLength:ascii.length / 2];
    unsigned char *out = data.mutableBytes;
    for (NSUInteger i = 0; i < ascii.length; i++) {
        unsigned char c = p[i];
        int value;
        if (c >= '0' && c <= '9') value = c - '0';
        else if (c >= 'A' && c <= 'F') value = c - 'A' + 10;
        else if (c >= 'a' && c <= 'f') value = c - 'a' + 10;
        else return nil;
        if ((i & 1) == 0) out[i / 2] = value << 4;
        else out[i / 2] |= value;
    }
    return data;
}

+ (NSString*) bytesToHex:(NSData*)data {
    const unsigned char* bytes = [data bytes];
    NSMutableString *hex = [[NSMutableString alloc] init];
    for (int i = 0; i < [data length]; i++) {
        [hex appendFormat:@"%02X" , bytes[i]];
    }
    return hex;
}

+ (BOOL)isActiveNetworkVPN {
    NSDictionary *dict = CFBridgingRelease(CFNetworkCopySystemProxySettings());
    NSArray *keys = [dict[@"__SCOPED__"] allKeys];
    for (NSString *key in keys) {
        if ([key containsString:@"tap"] ||
            [key containsString:@"tun"] ||
            [key containsString:@"ppp"] ||
            [key containsString:@"ipsec"]) {
            return YES;
        }
    }
    return NO;
}

#if !TARGET_OS_TV
+ (void) launchUrl:(NSString*)urlString {
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:urlString] options:@{} completionHandler:nil];
}
#endif

+ (void) addHelpOptionToDialog:(UIAlertController*)dialog {
    // Accio PC (0.6.0-alpha): no button to Moonlight's English wiki; each message says what to do
}

+ (BOOL) parseAddressPortString:(NSString*)addressPort address:(NSRange*)address port:(NSRange*)port {
    if (![addressPort containsString:@":"]) {
        // If there's no port or IPv6 separator, the whole thing is an address
        *address = NSMakeRange(0, [addressPort length]);
        *port = NSMakeRange(NSNotFound, 0);
        return TRUE;
    }
    
    NSInteger locationOfOpeningBracket = [addressPort rangeOfString:@"["].location;
    NSInteger locationOfClosingBracket = [addressPort rangeOfString:@"]"].location;
    if (locationOfOpeningBracket != NSNotFound || locationOfClosingBracket != NSNotFound) {
        // If we have brackets, it's an IPv6 address
        if (locationOfOpeningBracket == NSNotFound || locationOfClosingBracket == NSNotFound ||
            locationOfClosingBracket < locationOfOpeningBracket) {
            // Invalid address format
            return FALSE;
        }
        
        // Cut at the brackets
        *address = NSMakeRange(locationOfOpeningBracket + 1, locationOfClosingBracket - locationOfOpeningBracket - 1);
    }
    else {
        // It's an IPv4 address, so just cut at the port separator
        *address = NSMakeRange(0, [addressPort rangeOfString:@":"].location);
    }
    
    NSUInteger remainingStringLocation = address->location + address->length;
    NSRange remainingStringRange = NSMakeRange(remainingStringLocation, [addressPort length] - remainingStringLocation);
    NSInteger locationOfPortSeparator = [addressPort rangeOfString:@":" options:0 range:remainingStringRange].location;
    if (locationOfPortSeparator != NSNotFound) {
        *port = NSMakeRange(locationOfPortSeparator + 1, [addressPort length] - locationOfPortSeparator - 1);
    }
    else {
        *port = NSMakeRange(NSNotFound, 0);
    }
    
    return TRUE;
}

+ (NSString*) addressPortStringToAddress:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange]) {
        return nil;
    }
    
    return [addressPort substringWithRange:addressRange];
}

+ (unsigned short) addressPortStringToPort:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange] || portRange.location == NSNotFound) {
        return 47989;
    }
    
    return [[addressPort substringWithRange:portRange] integerValue];
}

+ (NSString*) addressAndPortToAddressPortString:(NSString*)address port:(unsigned short)port {
    if ([address containsString:@":"]) {
        // IPv6 addresses require escaping
        return [NSString stringWithFormat:@"[%@]:%u", address, port];
    }
    else {
        return [NSString stringWithFormat:@"%@:%u", address, port];
    }
}

@end

@implementation NSString (NSStringWithTrim)

- (NSString *)trim {
    return [self stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@end

#pragma mark - Moonlight Bureau diagnostics (BureauDiag.h)

#import "BureauDiag.h"
#include <fcntl.h>
#include <netdb.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#include <errno.h>

static NSString *const BUREAU_DIAG_KEY = @"MoonlightBureauDiagnostic";
static const NSUInteger BUREAU_DIAG_MAX_EVENTS = 600;
static BOOL bureauDiagOn;
static NSTimeInterval bureauDiagStart;
static NSMutableArray *bureauDiagEvents;
static NSMutableDictionary *bureauDiagAnomalies;
static NSMutableDictionary *bureauDiagStats;
static NSDate *bureauDiagLaunchDate;
static NSDictionary *bureauDiagPrevious;
static BOOL bureauDiagKeyboardShown;

static NSString *BureauDiagDir(void) {
    NSURL *support = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *dir = [support.path stringByAppendingPathComponent:@"bureau-diag"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// Present while the app is in front: still there at the next launch = the app ended abruptly
static void BureauDiagSetRunningFlag(BOOL running) {
    NSString *flag = [BureauDiagDir() stringByAppendingPathComponent:@"en-cours"];
    if (running) {
        [[NSFileManager defaultManager] createFileAtPath:flag contents:nil attributes:nil];
    } else {
        [[NSFileManager defaultManager] removeItemAtPath:flag error:nil];
    }
}

NSDate *BureauDiagLaunchDate(void) {
    return bureauDiagLaunchDate;
}

NSDictionary *BureauDiagPrevious(void) {
    return bureauDiagPrevious;
}

static dispatch_queue_t BureauDiagQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("moonlight.bureau.diag", DISPATCH_QUEUE_SERIAL);
        bureauDiagEvents = [NSMutableArray array];
        bureauDiagAnomalies = [NSMutableDictionary dictionary];
        bureauDiagStats = [NSMutableDictionary dictionary];
    });
    return queue;
}

static long long BureauDiagNow(void) {
    return (long long)(([NSProcessInfo processInfo].systemUptime - bureauDiagStart) * 1000);
}

BOOL BureauDiagEnabled(void) {
    return bureauDiagOn;
}

double BureauDiagUptime(void) {
    return [NSProcessInfo processInfo].systemUptime - bureauDiagStart;
}

void BureauDiagReset(void) {
    dispatch_sync(BureauDiagQueue(), ^{
        [bureauDiagEvents removeAllObjects];
        [bureauDiagAnomalies removeAllObjects];
        [bureauDiagStats removeAllObjects];
    });
}

void BureauDiagSetEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:BUREAU_DIAG_KEY];
    BureauDiagReset();
    bureauDiagOn = enabled;
    BureauDiagEvent(@"diag", @{@"on": @(enabled)});
}

void BureauDiagEvent(NSString *code, NSDictionary *data) {
    if (!bureauDiagOn) {
        return;
    }
    long long t = BureauDiagNow();
    dispatch_async(BureauDiagQueue(), ^{
        [bureauDiagEvents addObject:(data.count > 0 ? @[@(t), code, data] : @[@(t), code])];
        if (bureauDiagEvents.count > BUREAU_DIAG_MAX_EVENTS) {
            [bureauDiagEvents removeObjectsInRange:NSMakeRange(0, bureauDiagEvents.count - BUREAU_DIAG_MAX_EVENTS)];
        }
    });
}

void BureauDiagAnomaly(NSString *code, NSString *detail) {
    if (!bureauDiagOn) {
        return;
    }
    long long t = BureauDiagNow();
    BureauDiagEvent(@"!", @{@"c": code});
    dispatch_async(BureauDiagQueue(), ^{
        NSDictionary *old = bureauDiagAnomalies[code];
        bureauDiagAnomalies[code] = @{@"n": @([old[@"n"] integerValue] + 1), @"d": detail ?: @"", @"t": @(t)};
    });
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauDiagAnomaly" object:nil userInfo:@{@"c": code}];
    });
}

void BureauDiagStat(NSString *code, double value) {
    if (!bureauDiagOn || isnan(value)) {
        return;
    }
    dispatch_async(BureauDiagQueue(), ^{
        NSArray *old = bureauDiagStats[code];
        double n = old ? [old[0] doubleValue] : 0;
        double mn = old ? MIN([old[1] doubleValue], value) : value;
        double mx = old ? MAX([old[2] doubleValue], value) : value;
        double avg = old ? ([old[3] doubleValue] * n + value) / (n + 1) : value;
        bureauDiagStats[code] = @[@(n + 1), @(round(mn * 10) / 10), @(round(mx * 10) / 10), @(round(avg * 10) / 10), @(round(value * 10) / 10)];
    });
}

void BureauDiagPersist(void) {
    if (!bureauDiagOn) {
        return;
    }
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    iso.formatOptions |= NSISO8601DateFormatWithFractionalSeconds;
    NSMutableDictionary *snap = [BureauDiagSnapshot() mutableCopy];
    snap[@"t0"] = [iso stringFromDate:bureauDiagLaunchDate ?: [NSDate date]];
    snap[@"saved"] = [iso stringFromDate:[NSDate date]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:snap options:0 error:nil];
    [data writeToFile:[BureauDiagDir() stringByAppendingPathComponent:@"precedent.json"] atomically:YES];
}

NSDictionary *BureauDiagSnapshot(void) {
    __block NSDictionary *snapshot;
    dispatch_sync(BureauDiagQueue(), ^{
        snapshot = @{@"ev": [bureauDiagEvents copy], @"an": [bureauDiagAnomalies copy], @"st": [bureauDiagStats copy]};
    });
    return snapshot;
}

void BureauDiagInstall(void) {
    bureauDiagStart = [NSProcessInfo processInfo].systemUptime;
    bureauDiagLaunchDate = [NSDate date];
    BureauDiagQueue();
    bureauDiagOn = [[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_DIAG_KEY];
    // Previous run: its journal, and whether it ended abruptly while in front
    NSString *dir = BureauDiagDir();
    BOOL crashed = [[NSFileManager defaultManager] fileExistsAtPath:[dir stringByAppendingPathComponent:@"en-cours"]];
    NSData *previous = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"precedent.json"]];
    NSDictionary *snap = previous != nil ? [NSJSONSerialization JSONObjectWithData:previous options:0 error:nil] : nil;
    if (crashed || [snap isKindOfClass:[NSDictionary class]]) {
        bureauDiagPrevious = @{@"crashed": @(crashed), @"snap": [snap isKindOfClass:[NSDictionary class]] ? snap : [NSNull null]};
    }
    BureauDiagSetRunningFlag(YES);
    BureauDiagEvent(@"launch", nil);
    if (crashed) {
        BureauDiagAnomaly(@"crash_prev", @"L'appli s'est fermée brutalement à la dernière utilisation (plantage ou arrêt forcé). Son journal est joint au rapport.");
    }
#if !TARGET_OS_TV
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    NSDictionary *names = @{
        UIApplicationDidBecomeActiveNotification: @"active",
        UIApplicationWillResignActiveNotification: @"inactive",
        UIApplicationDidEnterBackgroundNotification: @"bg",
        UIApplicationWillEnterForegroundNotification: @"fg",
    };
    for (NSString *name in names) {
        NSString *code = names[name];
        [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            BureauDiagEvent(code, nil);
        }];
    }
    [center addObserverForName:UIKeyboardDidShowNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!bureauDiagKeyboardShown) {
            bureauDiagKeyboardShown = YES;
            BureauDiagEvent(@"kb_show", nil);
        }
    }];
    [center addObserverForName:UIKeyboardDidHideNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (bureauDiagKeyboardShown) {
            bureauDiagKeyboardShown = NO;
            BureauDiagEvent(@"kb_hide", nil);
        }
    }];
    // Running flag and journal on disk follow the app in and out of the screen
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagSetRunningFlag(NO);
        BureauDiagPersist();
    }];
    [center addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagSetRunningFlag(NO);
        BureauDiagPersist();
    }];
    [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagSetRunningFlag(YES);
    }];
    [center addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagAnomaly(@"memory", @"iOS a signalé un manque de mémoire.");
    }];
    [center addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        NSProcessInfoThermalState state = [NSProcessInfo processInfo].thermalState;
        BureauDiagEvent(@"heat", @{@"s": @(state)});
        if (state >= NSProcessInfoThermalStateSerious) {
            BureauDiagAnomaly(@"heat", @"Téléphone très chaud : iOS peut réduire les performances (images perdues, saccades).");
        }
    }];
    [center addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagEvent(@"lowpower", @{@"on": @([NSProcessInfo processInfo].lowPowerModeEnabled)});
    }];
    [center addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagEvent(@"orient", @{@"o": @([UIDevice currentDevice].orientation)});
    }];

    // Main-thread freezes: every 0.5 s a background timer asks the main thread to answer
    static dispatch_source_t watch;
    watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(watch, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC / 2, NSEC_PER_SEC / 20);
    static int ticks = 0;
    dispatch_source_set_event_handler(watch, ^{
        if (!bureauDiagOn) {
            return;
        }
        if (++ticks % 60 == 0) {
            BureauDiagPersist();
        }
        NSTimeInterval sent = [NSProcessInfo processInfo].systemUptime;
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
                return;
            }
            double lag = ([NSProcessInfo processInfo].systemUptime - sent) * 1000;
            if (lag > 100) {
                BureauDiagStat(@"main_lag_ms", lag);
            }
            if (lag > 500) {
                BureauDiagAnomaly(@"freeze", [NSString stringWithFormat:@"Interface bloquée %.0f ms (le fil principal ne répondait plus).", lag]);
            }
        });
    });
    dispatch_resume(watch);
#endif
}

#import "CryptoManager.h"
#include <openssl/ssl.h>
#include <openssl/pem.h>

static int BureauConnect(NSString *address, unsigned short port, double timeoutSeconds) {
    struct addrinfo hints = {0};
    struct addrinfo *res = NULL;
    hints.ai_socktype = SOCK_STREAM;
    char portString[8];
    snprintf(portString, sizeof(portString), "%u", port);
    if (address.length == 0 || getaddrinfo(address.UTF8String, portString, &hints, &res) != 0 || res == NULL) {
        return -1;
    }
    int fd = socket(res->ai_family, res->ai_socktype, res->ai_protocol);
    if (fd < 0) {
        freeaddrinfo(res);
        return -1;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    int rc = connect(fd, res->ai_addr, res->ai_addrlen);
    freeaddrinfo(res);
    if (rc != 0 && errno != EINPROGRESS) {
        close(fd);
        return -1;
    }
    if (rc != 0) {
        fd_set writable;
        FD_ZERO(&writable);
        FD_SET(fd, &writable);
        struct timeval wait = { 3, 0 };
        int err = 0;
        socklen_t len = sizeof(err);
        if (select(fd + 1, NULL, &writable, NULL, &wait) <= 0 ||
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0 || err != 0) {
            close(fd);
            return -1;
        }
    }
    fcntl(fd, F_SETFL, flags);
    struct timeval timeout = { (long)timeoutSeconds, 0 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    return fd;
}

static int BureauVerifyPeer(X509_STORE_CTX *store, void *context) {
    NSData *expected = (__bridge NSData *)context;
    X509 *peer = X509_STORE_CTX_get0_cert(store);
    unsigned char *der = NULL;
    int length = peer ? i2d_X509(peer, &der) : 0;
    int ok = length > 0 && (NSUInteger)length == expected.length && memcmp(der, expected.bytes, length) == 0;
    OPENSSL_free(der);
    return ok;
}

// Select an identity without granting trust. Both handshakes still verify the pin.
static int BureauSelectIdentity(SSL *tls, NSData *fingerprint) {
    if (fingerprint.length != 32) return 0;
    const unsigned char *bytes = fingerprint.bytes;
    char name[72] = "accio.";
    for (NSUInteger i = 0; i < 32; i++) {
        if (i == 16) name[38] = '.';
        snprintf(name + 6 + 2 * i + (i >= 16), 3, "%02x", bytes[i]);
    }
    return SSL_set_tlsext_host_name(tls, name);
}

static NSData *BureauCertificateHash(NSData *certificate) {
    unsigned char hash[32];
    unsigned int length = 0;
    if (!certificate.length || EVP_Digest(certificate.bytes, certificate.length, hash, &length, EVP_sha256(), NULL) != 1 || length != 32) return nil;
    return [NSData dataWithBytes:hash length:32];
}

static int BureauVerifyFingerprint(X509_STORE_CTX *store, void *context) {
    NSData *expected = (__bridge NSData *)context;
    unsigned char hash[32];
    unsigned int length = 0;
    X509 *peer = X509_STORE_CTX_get0_cert(store);
    return peer && expected.length == 32 && X509_digest(peer, EVP_sha256(), hash, &length) == 1 &&
        length == 32 && CRYPTO_memcmp(hash, expected.bytes, 32) == 0;
}

// Called only after QUIC approval. The complete certificate is accepted by the QR/manual pin.
NSData *BureauNativeCertificate(NSString *address, unsigned short port, NSData *fingerprint) {
    if (fingerprint.length != 32) return nil;
    NSData *cert = [CryptoManager readCertFromFile], *keyData = [CryptoManager readKeyFromFile];
    if (!cert.length || !keyData.length) return nil;
    int fd = BureauConnect(address, port, 3);
    if (fd < 0) return nil;
    BIO *certBio = BIO_new_mem_buf(cert.bytes, (int)cert.length);
    BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
    X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *key = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    SSL *tls = NULL;
    NSData *result = nil;
    __attribute__((objc_precise_lifetime)) NSData *pin = fingerprint;
    if (ctx && client && key && SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION) &&
        SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, key) && SSL_CTX_check_private_key(ctx)) {
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyFingerprint, (__bridge void *)pin);
        tls = SSL_new(ctx);
    }
    if (tls && BureauSelectIdentity(tls, pin) && SSL_set_fd(tls, fd) && SSL_connect(tls) == 1) {
        X509 *peer = SSL_get1_peer_certificate(tls);
        unsigned char *der = NULL;
        int length = peer ? i2d_X509(peer, &der) : 0;
        if (length > 0) result = [NSData dataWithBytes:der length:(NSUInteger)length];
        OPENSSL_free(der); X509_free(peer);
    }
    SSL_free(tls); SSL_CTX_free(ctx); X509_free(client); EVP_PKEY_free(key);
    BIO_free(certBio); BIO_free(keyBio); close(fd);
    return result;
}

BOOL BureauCompanionReachable(NSString *address, unsigned short port, NSData *certificate) {
    return certificate.length && [BureauNativeCertificate(address, port, BureauCertificateHash(certificate)) isEqual:certificate];
}

NSData *BureauHelperExchange(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, BOOL textReply, double timeoutSeconds) {
    if (!serverCert.length || !payload.length || payload.length > 4 * 1024 * 1024 + 32) return nil;
    NSData *clientData = [CryptoManager readCertFromFile];
    NSData *keyData = [CryptoManager readKeyFromFile];
    if (!clientData.length || !keyData.length) return nil;
    int fd = BureauConnect(address, port, timeoutSeconds);
    if (fd < 0) return nil;
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    BIO *certBio = BIO_new_mem_buf(clientData.bytes, (int)clientData.length);
    BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
    X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *key = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    SSL *tls = NULL;
    NSData *result = nil;
    // Keep the pinned NSData alive for the complete SSL handshake.
    __attribute__((objc_precise_lifetime)) NSData *pin = serverCert;
    if (ctx && client && key && SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION) &&
        SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, key) && SSL_CTX_check_private_key(ctx)) {
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyPeer, (__bridge void *)pin);
        tls = SSL_new(ctx);
    }
    if (tls && BureauSelectIdentity(tls, BureauCertificateHash(pin)) && SSL_set_fd(tls, fd) && SSL_connect(tls) == 1 &&
        SSL_write(tls, payload.bytes, (int)payload.length) == (int)payload.length) {
        char line[48];
        size_t used = 0;
        while (used + 1 < sizeof(line) && SSL_read(tls, line + used, 1) == 1) {
            if (line[used] != '\n') { used++; continue; }
            line[used] = 0;
            if (!textReply) {
                result = [NSData dataWithBytes:line length:used];
            } else {
                unsigned long length;
                char extra;
                if (sscanf(line, "MBTEXT %lu%c", &length, &extra) == 1 && length <= 4 * 1024 * 1024) {
                    NSMutableData *body = [NSMutableData dataWithLength:length];
                    size_t got = 0;
                    while (got < length) {
                        int n = SSL_read(tls, (uint8_t *)body.mutableBytes + got, (int)(length - got));
                        if (n <= 0) break;
                        got += n;
                    }
                    if (got == length) result = body;
                }
            }
            break;
        }
    }
    SSL_free(tls);
    SSL_CTX_free(ctx);
    X509_free(client);
    EVP_PKEY_free(key);
    BIO_free(certBio);
    BIO_free(keyBio);
    close(fd);
    return result;
}

NSString *BureauHelperRequest(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, double timeoutSeconds) {
    NSData *reply = BureauHelperExchange(address, port, serverCert, payload, NO, timeoutSeconds);
    return reply ? [[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding] : nil;
}

#import "BureauCanal.h"

NSData *BureauNativePin(NSDictionary *transport) {
    if (![transport isKindOfClass:NSDictionary.class]) return nil;
    NSString *hex = transport[@"empreinte"];
    if (![hex isKindOfClass:NSString.class] || hex.length != 64) return nil;
    uint8_t bytes[32] = {0};
    for (NSUInteger i = 0; i < 64; i++) {
        unichar c = [hex characterAtIndex:i];
        unsigned value;
        if (c >= '0' && c <= '9') value = c - '0';
        else if (c >= 'a' && c <= 'f') value = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') value = c - 'A' + 10;
        else return nil;
        bytes[i / 2] = (uint8_t)((bytes[i / 2] << 4) | value);
    }
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

unsigned short BureauNativePort(NSDictionary *transport) {
    if (![transport isKindOfClass:NSDictionary.class] || ![transport[@"moteur"] isEqual:@"natif"]) return 0;
    NSNumber *version = transport[@"protocole"], *port = transport[@"port"];
    if (![version isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID() ||
        ![version isEqual:@1]) return 0;
    if (![port isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)port) == CFBooleanGetTypeID() ||
        port.doubleValue != port.unsignedShortValue) return 0;
    return port.unsignedShortValue;
}

static NSTimeInterval BureauCanalNow(void) { return NSProcessInfo.processInfo.systemUptime; }
static const NSUInteger BureauCanalLimit = 64 * 1024;

static BOOL BureauCanalWrite(SSL *tls, NSData *data) {
    NSUInteger sent = 0;
    while (sent < data.length) {
        int n = SSL_write(tls, (const uint8_t *)data.bytes + sent, (int)(data.length - sent));
        if (n <= 0) return NO;
        sent += (NSUInteger)n;
    }
    return YES;
}

static NSData *BureauCanalJSON(NSDictionary *message) {
    if (![NSJSONSerialization isValidJSONObject:message]) return nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    if (!json || json.length >= BureauCanalLimit) return nil;
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    return line;
}

// One worker owns SSL and closes its socket. Cancellation only shuts the socket down.
@interface BureauCanalWorker : NSObject
@property (nonatomic, readonly, copy) NSDictionary *definition;
@property (nonatomic, copy) void (^receive)(NSDictionary *);
- (instancetype)initWithDefinition:(NSDictionary *)definition;
- (void)run;
- (void)stop;
- (BOOL)isLive;
- (NSString *)activeAddress;
- (NSDictionary *)waitForState:(NSTimeInterval)timeout;
- (BOOL)enqueue:(NSDictionary *)message;
- (NSDictionary *)request:(NSDictionary *)message timeout:(NSTimeInterval)timeout;
@end

@implementation BureauCanalWorker {
    NSCondition *_lock;
    NSMutableArray<NSDictionary *> *_pending;
    BOOL _stopped;
    int _fd;
    int _wake[2];
    NSTimeInterval _lastSeen;
    NSString *_connectedAddress;
    NSDictionary *_state;
    NSMutableDictionary<NSNumber *, id> *_responses;
}
- (instancetype)initWithDefinition:(NSDictionary *)definition {
    if ((self = [super init])) {
        _wake[0] = _wake[1] = -1;
        if (pipe(_wake) != 0) return nil;
        if (_wake[0] >= FD_SETSIZE || fcntl(_wake[0], F_SETFL, O_NONBLOCK) < 0 ||
            fcntl(_wake[1], F_SETFL, O_NONBLOCK) < 0) return nil;
        _definition = [definition copy];
        _lock = [[NSCondition alloc] init];
        _pending = [NSMutableArray array];
        _responses = [NSMutableDictionary dictionary];
        _fd = -1;
    }
    return self;
}
- (void)dealloc {
    if (_wake[0] >= 0) close(_wake[0]);
    if (_wake[1] >= 0) close(_wake[1]);
}
- (void)stop {
    [_lock lock];
    _stopped = YES;
    _lastSeen = 0;
    _state = nil;
    [_pending removeAllObjects];
    [_responses removeAllObjects];
    if (_fd >= 0) shutdown(_fd, SHUT_RDWR);
    [_lock broadcast];
    [_lock unlock];
}
- (BOOL)isStopped {
    [_lock lock]; BOOL stopped = _stopped; [_lock unlock]; return stopped;
}
- (BOOL)isLive {
    [_lock lock];
    BOOL live = !_stopped && _lastSeen > 0 && BureauCanalNow() - _lastSeen < 12;
    [_lock unlock];
    return live;
}
- (NSString *)activeAddress {
    [_lock lock];
    NSString *address = !_stopped && _lastSeen > 0 && BureauCanalNow() - _lastSeen < 12 ? _connectedAddress : nil;
    [_lock unlock];
    return address;
}
- (BOOL)enqueue:(NSDictionary *)message {
    if (!BureauCanalJSON(message)) return NO;
    [_lock lock];
    BOOL accepted = !_stopped && _pending.count < 64;
    if (accepted) {
        [_pending addObject:@{@"message":[message copy], @"until":@(BureauCanalNow() + 30)}];
        // A full nonblocking pipe is already readable; one wake drains every queued command.
        (void)write(_wake[1], ".", 1);
    }
    [_lock unlock];
    return accepted;
}
- (NSDictionary *)waitForState:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0, timeout)];
    [_lock lock];
    while (!_stopped && (!_state || BureauCanalNow() - _lastSeen >= 12) && deadline.timeIntervalSinceNow > 0) {
        [_lock waitUntilDate:deadline];
    }
    NSDictionary *state = !_stopped && _state && _lastSeen > 0 && BureauCanalNow() - _lastSeen < 12 ? _state : nil;
    [_lock unlock];
    return state;
}
- (NSDictionary *)request:(NSDictionary *)message timeout:(NSTimeInterval)timeout {
    if (!BureauCanalJSON(message) || ![message[@"id"] isKindOfClass:NSNumber.class]) return nil;
    NSNumber *identifier = message[@"id"];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0, timeout)];
    [_lock lock];
    if (_stopped || !_state || _lastSeen <= 0 || BureauCanalNow() - _lastSeen >= 12 ||
        _pending.count >= 64 || _responses.count >= 16) { [_lock unlock]; return nil; }
    _responses[identifier] = NSNull.null;
    [_pending addObject:@{@"message":[message copy], @"until":@(BureauCanalNow() + MAX(0, timeout)), @"reply":@YES}];
    (void)write(_wake[1], ".", 1);
    while (!_stopped && _responses[identifier] == NSNull.null && deadline.timeIntervalSinceNow > 0) {
        [_lock waitUntilDate:deadline];
    }
    id response = _responses[identifier];
    [_responses removeObjectForKey:identifier];
    NSIndexSet *unsent = [_pending indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry, NSUInteger index, BOOL *stop) {
        (void)index; (void)stop;
        return [entry[@"message"][@"id"] isEqual:identifier];
    }];
    [_pending removeObjectsAtIndexes:unsent];
    [_lock unlock];
    return [response isKindOfClass:NSDictionary.class] ? response : nil;
}
- (void)deliver:(NSDictionary *)message {
    id identifier = message[@"id"];
    [_lock lock];
    if ([identifier isKindOfClass:NSNumber.class] && _responses[identifier]) {
        _responses[identifier] = message;
        [_lock broadcast];
    }
    [_lock unlock];
    self.receive(message);
}
- (BOOL)sendPending:(SSL *)tls capabilities:(NSArray *)capabilities {
    [_lock lock];
    NSArray *pending = [_pending copy];
    [_pending removeAllObjects];
    [_lock unlock];
    BOOL connected = YES;
    for (NSDictionary *entry in pending) {
        NSDictionary *message = entry[@"message"];
        if ([entry[@"reply"] boolValue]) {
            [_lock lock]; BOOL waiting = _responses[message[@"id"]] != nil; [_lock unlock];
            if (!waiting) continue;
        }
        NSString *error = nil;
        if (!connected) error = @"canal_ferme";
        if ([entry[@"until"] doubleValue] < BureauCanalNow()) error = @"delai_depasse";
        if ([message[@"type"] isEqual:@"ecran.choix"] && ![capabilities containsObject:@"ecran_modes"])
            error = @"capacite_absente";
        if (error) {
            [self deliver:@{@"type":@"erreur", @"id":message[@"id"] ?: @0, @"erreur":error}];
        } else if (!BureauCanalWrite(tls, BureauCanalJSON(message))) {
            // A partially sent mutation is never replayed on another connection.
            [self deliver:@{@"type":@"erreur", @"id":message[@"id"] ?: @0, @"erreur":@"canal_ferme"}];
            connected = NO;
        }
    }
    return connected;
}
- (BOOL)exchange:(SSL *)tls socket:(int)fd {
    NSArray *offered = @[@"etat", @"ecran_modes", @"evenements_session"];
    NSMutableData *hello = [[@"ACCIO1\n" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [hello appendData:BureauCanalJSON(@{@"type":@"bonjour", @"protocole":@1, @"protocole_min":@1,
        @"appli":NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"", @"capacites":offered})];
    if (!BureauCanalWrite(tls, hello)) return NO;
    NSArray *capabilities = nil;
    NSMutableData *buffer = [NSMutableData data];
    NSTimeInterval seen = BureauCanalNow(), ping = seen, partialSince = 0;
    while (![self isStopped]) {
      @autoreleasepool {
        NSTimeInterval now = BureauCanalNow();
        if (now - seen >= 12 || (partialSince && now - partialSince >= 10)) return NO;
        if (capabilities) {
            if (![self sendPending:tls capabilities:capabilities]) return NO;
            if (now - ping >= 5) {
                if (!BureauCanalWrite(tls, BureauCanalJSON(@{@"type":@"ping"}))) return NO;
                ping = now;
            }
        }
        if (!SSL_pending(tls)) {
            fd_set readable;
            FD_ZERO(&readable); FD_SET(fd, &readable); FD_SET(_wake[0], &readable);
            NSTimeInterval deadline = MIN(seen + 12, capabilities ? ping + 5 : seen + 12);
            if (partialSince) deadline = MIN(deadline, partialSince + 10);
            NSTimeInterval delay = MAX(0, deadline - now);
            struct timeval wait = {(long)delay, (int)((delay - (long)delay) * 1000000)};
            int ready = select(MAX(fd, _wake[0]) + 1, &readable, NULL, NULL, &wait);
            if (ready < 0 && errno == EINTR) continue;
            if (ready < 0) return NO;
            if (!ready) continue;
            if (FD_ISSET(_wake[0], &readable)) {
                char wake[64];
                while (read(_wake[0], wake, sizeof(wake)) > 0) {}
                if (!FD_ISSET(fd, &readable)) continue;
            }
        }
        uint8_t chunk[4096];
        int n = SSL_read(tls, chunk, sizeof(chunk));
        if (n <= 0) return NO;
        if (!buffer.length) partialSince = BureauCanalNow();
        [buffer appendBytes:chunk length:(NSUInteger)n];
        while (buffer.length) {
            const uint8_t *end = memchr(buffer.bytes, '\n', buffer.length);
            if (!end) break;
            NSUInteger count = (NSUInteger)(end - (const uint8_t *)buffer.bytes);
            if (count >= BureauCanalLimit) return NO;
            NSData *line = [buffer subdataWithRange:NSMakeRange(0, count)];
            [buffer replaceBytesInRange:NSMakeRange(0, count + 1) withBytes:NULL length:0];
            NSDictionary *message = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
            if (![message isKindOfClass:NSDictionary.class] || ![message[@"type"] isKindOfClass:NSString.class]) return NO;
            NSString *type = message[@"type"];
            if (!capabilities) {
                if ([type isEqual:@"mise_a_jour"] || [type isEqual:@"erreur"]) { self.receive(message); return NO; }
                id version = message[@"protocole"];
                if (![type isEqual:@"bonjour"] || ![version isKindOfClass:NSNumber.class] ||
                    CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID() || ![version isEqual:@1]) return NO;
                NSArray *agreed = message[@"capacites"];
                if (![agreed isKindOfClass:NSArray.class]) return NO;
                for (id capability in agreed) if (![offered containsObject:capability]) return NO;
                if ([NSSet setWithArray:agreed].count != agreed.count) return NO;
                capabilities = agreed;
            } else if ([type isEqual:@"bonjour"]) return NO;
            if ([type isEqual:@"pc.etat"] && ![capabilities containsObject:@"etat"]) return NO;
            if ([type isEqual:@"ecran.modes"] && ![capabilities containsObject:@"ecran_modes"]) return NO;
            seen = BureauCanalNow();
            [_lock lock];
            _lastSeen = seen;
            if ([type isEqual:@"pc.etat"]) _state = message;
            [_lock broadcast];
            [_lock unlock];
            if (![type isEqual:@"pong"]) [self deliver:message];
            partialSince = buffer.length ? seen : 0;
        }
        if (buffer.length >= BureauCanalLimit) return NO;
      }
    }
    return YES;
}
- (void)run {
    NSTimeInterval backoff = 1;
    while (![self isStopped]) {
        @autoreleasepool {
            for (NSString *addressPort in _definition[@"addresses"]) {
                if ([self isStopped]) break;
                unsigned short base = [Utils addressPortStringToPort:addressPort];
                if (base < 4) continue;
                int fd = BureauConnect([Utils addressPortStringToAddress:addressPort], base - 3, 3);
                if (fd < 0) continue;
                if (fd >= FD_SETSIZE) { close(fd); continue; }
                [_lock lock];
                if (_stopped) { [_lock unlock]; close(fd); break; }
                _fd = fd;
                [_lock unlock];
                __attribute__((objc_precise_lifetime)) NSData *pin = _definition[@"cert"];
                NSData *cert = [CryptoManager readCertFromFile], *keyData = [CryptoManager readKeyFromFile];
                BIO *certBio = BIO_new_mem_buf(cert.bytes, (int)cert.length);
                BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
                X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
                EVP_PKEY *key = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
                SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
                SSL *tls = NULL;
                if (ctx && client && key && pin.length && SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION) &&
                    SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, key) && SSL_CTX_check_private_key(ctx)) {
                    SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
                    SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyPeer, (__bridge void *)pin);
                    tls = SSL_new(ctx);
                }
                NSTimeInterval start = BureauCanalNow();
                if (tls && BureauSelectIdentity(tls, BureauCertificateHash(pin)) && SSL_set_fd(tls, fd) && SSL_connect(tls) == 1) {
                    [_lock lock]; _connectedAddress = addressPort; [_lock unlock];
                    [self exchange:tls socket:fd];
                }
                SSL_free(tls); SSL_CTX_free(ctx); X509_free(client); EVP_PKEY_free(key);
                BIO_free(certBio); BIO_free(keyBio);
                [_lock lock];
                _fd = -1; _lastSeen = 0; _connectedAddress = nil; _state = nil;
                [_responses removeAllObjects];
                [_lock broadcast];
                close(fd);
                [_lock unlock];
                if (BureauCanalNow() - start > 12) backoff = 1;
            }
        }
        [_lock lock];
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:backoff];
        while (!_stopped && until.timeIntervalSinceNow > 0) [_lock waitUntilDate:until];
        [_lock unlock];
        backoff = MIN(30, backoff * 2);
    }
}
@end

@implementation BureauCanal {
    NSMutableDictionary<NSString *, BureauCanalWorker *> *_workers;
    NSInteger _nextID;
}
+ (instancetype)shared {
    static BureauCanal *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[self alloc] init]; shared->_workers = [NSMutableDictionary dictionary]; });
    return shared;
}
- (void)watch:(NSDictionary<NSString *, NSDictionary *> *)pcs {
    @synchronized (self) {
        for (NSString *key in [_workers.allKeys copy]) {
            if (![_workers[key].definition isEqual:pcs[key]]) { [_workers[key] stop]; [_workers removeObjectForKey:key]; }
        }
        for (NSString *key in pcs) {
            if (_workers[key]) continue;
            NSDictionary *definition = pcs[key];
            if (![definition[@"cert"] isKindOfClass:NSData.class] || ![definition[@"cert"] length] ||
                ![definition[@"addresses"] isKindOfClass:NSArray.class]) continue;
            BOOL valid = YES;
            for (id address in definition[@"addresses"]) if (![address isKindOfClass:NSString.class]) valid = NO;
            if (!valid) continue;
            BureauCanalWorker *worker = [[BureauCanalWorker alloc] initWithDefinition:definition];
            if (!worker) continue;
            __weak BureauCanalWorker *weakWorker = worker;
            worker.receive = ^(NSDictionary *message) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    @synchronized (self) {
                        BureauCanalWorker *current = weakWorker;
                        if (!current || self->_workers[key] != current) return;
                    }
                    if (self.onMessage) self.onMessage(key, message);
                });
            };
            _workers[key] = worker;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [worker run]; });
        }
    }
}
- (void)stopAll { [self watch:@{}]; }
- (BOOL)isLive:(NSString *)key { @synchronized (self) { return [_workers[key] isLive]; } }
- (NSString *)activeAddress:(NSString *)key { @synchronized (self) { return [_workers[key] activeAddress]; } }
- (NSDictionary *)waitForState:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout {
    if (!key.length || !certificate.length) return nil;
    BureauCanalWorker *worker;
    @synchronized (self) {
        worker = _workers[key];
        if (![worker.definition[@"cert"] isEqual:certificate]) return nil;
    }
    NSDictionary *state = [worker waitForState:timeout];
    @synchronized (self) {
        return _workers[key] == worker ? state : nil;
    }
}
- (NSDictionary *)request:(NSDictionary *)message to:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout {
    if (!key.length || !certificate.length) return nil;
    BureauCanalWorker *worker;
    NSMutableDictionary *numbered = [message mutableCopy];
    @synchronized (self) {
        worker = _workers[key];
        if (![worker.definition[@"cert"] isEqual:certificate]) return nil;
        numbered[@"id"] = @(++_nextID);
    }
    NSDictionary *response = [worker request:numbered timeout:timeout];
    @synchronized (self) { return _workers[key] == worker ? response : nil; }
}
- (NSInteger)send:(NSDictionary *)message to:(NSString *)key {
    @synchronized (self) {
        NSMutableDictionary *numbered = [message mutableCopy];
        numbered[@"id"] = @(++_nextID);
        return [_workers[key] enqueue:numbered] ? _nextID : 0;
    }
}
@end
