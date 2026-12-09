#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdatomic.h>

#define TARGET_OS_TV 0
typedef struct { int identifier; } PunktfunkConnection;
typedef struct { uint16_t active; } AccioPunktfunkPads;
enum { PUNKTFUNK_STATUS_OK = 0, PUNKTFUNK_STATUS_CLOSED = -10 };
#include "route-under-test.inc"

@interface StreamConfiguration : NSObject
@property uint16_t nativePort;
@property(copy) NSString *nativeRelayKey;
@property(copy) NSData *serverCert;
@property(copy) NSString *bureauScreenMode;
@property NSNumber *bureauScreenVersion;
@end
@implementation StreamConfiguration
@end
static NSDictionary *screenReply;
static unsigned screenRequests;
static void BureauDiagEvent(NSString *name, NSDictionary *fields) { (void)name; (void)fields; }
@interface BureauCanal : NSObject
+ (instancetype)shared;
- (NSDictionary *)request:(NSDictionary *)message to:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout;
@end
@implementation BureauCanal
+ (instancetype)shared { static BureauCanal *channel; if (!channel) channel = [BureauCanal new]; return channel; }
- (NSDictionary *)request:(NSDictionary *)message to:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout {
    assert([key isEqual:@"pc"] && certificate.length && timeout > 0);
    assert([message[@"type"] isEqual:@"ecran.choix"] && [message[@"version"] isEqual:@1]);
    screenRequests++;
    return screenReply;
}
@end
@interface Callbacks : NSObject
@property(copy) NSString *failure;
- (void)launchFailed:(NSString *)message;
@end
@implementation Callbacks
- (void)launchFailed:(NSString *)message { self.failure = message; }
@end
@interface StreamManager : NSOperation {
@public
    StreamConfiguration *_config;
    Callbacks *_callbacks;
    unsigned starts;
}
- (void)startConnection;
@end
@implementation StreamManager
#include "launch-under-test.inc"
- (void)startConnection { ++starts; }
@end

static NSLock *initLock;
@interface Connection : NSOperation {
@public
    atomic_bool _nativeStop;
    unsigned starts;
}
- (void)terminate;
- (void)runNativeConnection;
@end
@implementation Connection
#include "connection-under-test.inc"
- (void)runNativeConnection { ++starts; }
@end

static StreamManager *Manager(uint16_t port) {
    StreamManager *manager = [StreamManager new];
    manager->_config = [StreamConfiguration new];
    manager->_config.nativePort = port;
    manager->_config.nativeRelayKey = @"pc";
    manager->_config.serverCert = [@"pin" dataUsingEncoding:NSUTF8StringEncoding];
    manager->_config.bureauScreenMode = @"eteint";
    manager->_config.bureauScreenVersion = @1;
    manager->_callbacks = [Callbacks new];
    return manager;
}

int main(void) {
    @autoreleasepool {
        // No HTTP, RTSP or Li* symbol is available in this executable.
        screenReply = @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"eteint", @"version":@1};
        StreamManager *native = Manager(52998);
        [native main];
        assert(native->starts == 1 && native->_callbacks.failure == nil);
        StreamManager *old = Manager(0);
        [old main];
        assert(old->starts == 0 && old->_callbacks.failure.length > 0);
        StreamManager *cancelled = Manager(52998);
        [cancelled cancel];
        [cancelled main];
        assert(cancelled->starts == 0 && cancelled->_callbacks.failure == nil);
        assert(screenRequests == 1);
        for (NSString *mode in @[@"eteint", @"cote", @"meme", @"telquel"]) {
            StreamManager *chosen = Manager(52998);
            chosen->_config.bureauScreenMode = mode;
            screenReply = @{@"type":@"ecran.choix", @"choix":mode, @"mode":mode, @"version":@1};
            [chosen main];
            assert(chosen->starts == 1 && !chosen->_callbacks.failure);
        }
        for (NSDictionary *rejected in @[@{}, @{@"type":@"erreur"},
            @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"telquel", @"version":@1},
            @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"eteint", @"version":@2},
            @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"eteint", @"version":@1, @"ignore":@YES}]) {
            screenReply = rejected;
            StreamManager *refused = Manager(52998);
            [refused main];
            assert(refused->starts == 0 && refused->_callbacks.failure.length);
        }
        screenReply = nil;
        StreamManager *timeout = Manager(52998);
        [timeout main];
        assert(timeout->starts == 0 && timeout->_callbacks.failure.length);

        initLock = [NSLock new];
        Connection *connection = [Connection new];
        atomic_init(&connection->_nativeStop, false);
        [connection main];
        assert(connection->starts == 1);
        [connection terminate];
        [connection terminate];
        assert(atomic_load(&connection->_nativeStop));

        __block unsigned calls = 0;
        PunktfunkConnection handle = {42};
        PunktfunkConnection *expected = &handle;
        int (^input)(PunktfunkConnection *) = ^int(PunktfunkConnection *c) {
            assert(c == expected);
            ++calls;
            return 7;
        };
        assert(RouteInput(input) == PUNKTFUNK_STATUS_CLOSED && calls == 0);
        SelectInput(&handle);
        assert(RouteInput(input) == 7 && calls == 1);

        // A consumer holding the handle must finish before detach returns.
        dispatch_semaphore_t entered = dispatch_semaphore_create(0);
        dispatch_semaphore_t release = dispatch_semaphore_create(0);
        dispatch_semaphore_t detached = dispatch_semaphore_create(0);
        dispatch_group_t work = dispatch_group_create();
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        dispatch_group_async(work, queue, ^{
            assert(RouteInput(^int(PunktfunkConnection *c) {
                assert(c->identifier == 42);
                dispatch_semaphore_signal(entered);
                assert(dispatch_semaphore_wait(release, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) == 0);
                return 0;
            }) == 0);
        });
        assert(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) == 0);
        dispatch_group_async(work, queue, ^{
            SelectInput(NULL);
            dispatch_semaphore_signal(detached);
        });
        assert(dispatch_semaphore_wait(detached, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC)) != 0);
        dispatch_semaphore_signal(release);
        assert(dispatch_group_wait(work, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) == 0);
        assert(RouteInput(input) == PUNKTFUNK_STATUS_CLOSED && calls == 1);
        puts("Lancement natif, annulation et retrait concurrent des entrées : validés.");
    }
    return 0;
}
