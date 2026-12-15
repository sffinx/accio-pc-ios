#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdatomic.h>
#import "../../AccioPC/Utility/BureauDiag.h"

#define TARGET_OS_TV 0
typedef struct { int identifier; } PunktfunkConnection;
typedef struct { uint16_t active; } AccioPunktfunkPads;
enum { PUNKTFUNK_STATUS_OK = 0, PUNKTFUNK_STATUS_CLOSED = -10 };
static BureauEtape etape;
void BureauDiagEtape(BureauEtape valeur) { assert(NSThread.isMainThread); etape = valeur; }
#include "route-under-test.inc"

@interface AccioParametresSession : NSObject
@property uint16_t nativePort;
@property int largeur;
@property int hauteur;
@property(copy) NSString *nativeRelayKey;
@property(copy) NSData *certificat;
@property(copy) NSString *bureauScreenMode;
@property NSNumber *bureauScreenVersion;
@end
@implementation AccioParametresSession
@end
static NSDictionary *screenReply;
static unsigned screenRequests;
void BureauDiagEvent(NSString *name, NSDictionary *fields) { (void)name; (void)fields; }
@interface BureauCanal : NSObject
+ (instancetype)shared;
- (NSDictionary *)request:(NSDictionary *)message to:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout;
@end
@implementation BureauCanal
+ (instancetype)shared { static BureauCanal *channel; if (!channel) channel = [BureauCanal new]; return channel; }
- (NSDictionary *)request:(NSDictionary *)message to:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout {
    assert([key isEqual:@"pc"] && certificate.length && timeout > 0);
    assert([message[@"type"] isEqual:@"ecran.choix"] && [message[@"version"] isEqual:@1]);
    assert(([message[@"taille"] isEqual:@[@2160, @3840]]));
    screenRequests++;
    return screenReply;
}
@end
@interface Callbacks : NSObject
@property(copy) NSString *failure;
- (void)sessionRefusee:(NSString *)message;
@end
@implementation Callbacks
- (void)sessionRefusee:(NSString *)message { self.failure = message; }
@end
@interface AccioSession : NSOperation {
@public
    AccioParametresSession *_config;
    Callbacks *_delegue;
    unsigned starts;
}
- (void)startConnection;
@end
@implementation AccioSession
#include "launch-under-test.inc"
- (void)startConnection { ++starts; }
@end

@interface AccioConnexion : NSOperation {
@public
    atomic_bool _nativeStop;
    unsigned starts;
}
+ (NSLock *)verrou;
- (void)runNativeConnection;
@end
@implementation AccioConnexion
+ (NSLock *)verrou { static NSLock *verrou; if (!verrou) verrou = [NSLock new]; return verrou; }
#include "connection-under-test.inc"
- (void)runNativeConnection { ++starts; }
@end

static AccioSession *Manager(uint16_t port) {
    AccioSession *manager = [AccioSession new];
    manager->_config = [AccioParametresSession new];
    manager->_config.nativePort = port;
    manager->_config.largeur = 2160;
    manager->_config.hauteur = 3840;
    manager->_config.nativeRelayKey = @"pc";
    manager->_config.certificat = [@"pin" dataUsingEncoding:NSUTF8StringEncoding];
    manager->_config.bureauScreenMode = @"eteint";
    manager->_config.bureauScreenVersion = @1;
    manager->_delegue = [Callbacks new];
    return manager;
}

int main(void) {
    @autoreleasepool {
        // No HTTP, RTSP or Li* symbol is available in this executable.
        screenReply = @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"eteint", @"version":@1};
        AccioSession *native = Manager(52998);
        [native main];
        assert(native->starts == 1 && native->_delegue.failure == nil);
        AccioSession *old = Manager(0);
        [old main];
        assert(old->starts == 0 && old->_delegue.failure.length > 0);
        AccioSession *cancelled = Manager(52998);
        [cancelled cancel];
        [cancelled main];
        assert(cancelled->starts == 0 && cancelled->_delegue.failure == nil);
        assert(screenRequests == 1);
        assert(native->_config.largeur == 2160 && native->_config.hauteur == 3840);
        for (id taille in @[@[@3840, @3840], @[@1080, @1921], @[@0, @1080], @[@YES, @1080],
                           @[@1080.1, @1920], @[@1080], @[@"1080", @1920], NSNull.null, @"1080p"]) {
            screenReply = @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"eteint",
                @"version":@1, @"taille":taille};
            AccioSession *bad = Manager(52998);
            [bad main];
            assert(!bad->starts && bad->_delegue.failure.length);
            assert(bad->_config.largeur == 2160 && bad->_config.hauteur == 3840);
        }
        for (NSString *mode in @[@"eteint", @"cote", @"meme", @"telquel"]) {
            AccioSession *chosen = Manager(52998);
            chosen->_config.bureauScreenMode = mode;
            screenReply = @{@"type":@"ecran.choix", @"choix":mode, @"mode":mode, @"version":@1,
                @"taille":@[@1080, @1920]};
            [chosen main];
            assert(chosen->starts == 1 && !chosen->_delegue.failure);
            assert(chosen->_config.largeur == 1080 && chosen->_config.hauteur == 1920);
        }
        for (NSDictionary *rejected in @[@{}, @{@"type":@"erreur"},
            @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"telquel", @"version":@1},
            @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"eteint", @"version":@2},
            @{@"type":@"ecran.choix", @"choix":@"eteint", @"mode":@"eteint", @"version":@1, @"ignore":@YES}]) {
            screenReply = rejected;
            AccioSession *refused = Manager(52998);
            [refused main];
            assert(refused->starts == 0 && refused->_delegue.failure.length);
        }
        screenReply = nil;
        AccioSession *timeout = Manager(52998);
        [timeout main];
        assert(timeout->starts == 0 && timeout->_delegue.failure.length);

        AccioConnexion *connection = [AccioConnexion new];
        atomic_init(&connection->_nativeStop, false);
        [connection main];
        assert(connection->starts == 1);
        assert([[AccioConnexion verrou] tryLock]);
        [[AccioConnexion verrou] unlock];
        [connection arreter];
        [connection arreter];
        assert(atomic_load(&connection->_nativeStop));

        __block unsigned calls = 0;
        PunktfunkConnection handle = {42};
        PunktfunkConnection *expected = &handle;
        int (^input)(PunktfunkConnection *) = ^int(PunktfunkConnection *c) {
            assert(etape == BureauEntree);
            assert(c == expected);
            ++calls;
            return 7;
        };
        assert(RouteInput(input) == PUNKTFUNK_STATUS_CLOSED && calls == 0);
        SelectInput(&handle);
        assert(RouteInput(input) == 7 && calls == 1);
        assert(etape == BureauHorsRendu);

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
