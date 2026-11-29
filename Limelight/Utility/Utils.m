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
#if !TARGET_OS_TV
    // tvOS doesn't have a browser
    [dialog addAction:[UIAlertAction actionWithTitle:@"Aide (anglais)" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
    }]];
#endif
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
    if (tls && SSL_set_fd(tls, fd) && SSL_connect(tls) == 1 &&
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
