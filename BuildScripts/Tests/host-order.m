#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#include <assert.h>

enum { BureauFlameOnline, BureauFlameSession };
enum { BureauReachEverywhere, BureauReachOtherPC };
enum { BureauCardButtonConnect, BureauCardButtonPair };
@interface TemporaryHost : NSObject
@property(copy) NSString *uuid;
@property BOOL paired;
@end
@implementation TemporaryHost
@end
@interface TemporaryApp : NSObject
@property(strong) TemporaryHost *host;
@end
@implementation TemporaryApp
@end
@interface BureauCardModel : NSObject
@property(strong) TemporaryHost *host;
@property int flame;
@property int reach;
@property int button;
@property BOOL statusOn;
@end
@implementation BureauCardModel
@end
static NSString *BureauHostKey(TemporaryHost *host) { return host.uuid; }
static BOOL BureauHostIsPaired(TemporaryHost *host) { return host.paired; }
@interface MainFrameViewController : NSObject {
@public
    NSString *_bureauSessionHeroKey;
}
- (void)prepareToStreamApp:(TemporaryApp *)app;
- (NSString *)bureauChooseHero:(NSDictionary<NSString *, BureauCardModel *> *)models hosts:(NSArray<TemporaryHost *> *)hosts;
@end
#include "host-order-under-test.inc"

int main(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSArray *settings = @[@"MoonlightBureauUsedAt", @"MoonlightBureauLastHost", @"MoonlightBureauPinned"];
        NSMutableDictionary *saved = [NSMutableDictionary dictionary];
        for (NSString *key in settings) {
            id value = [defaults objectForKey:key];
            if (value) saved[key] = value;
            [defaults removeObjectForKey:key];
        }
        @try {
            TemporaryHost *native = [TemporaryHost new], *historical = [TemporaryHost new];
            native.uuid = @"test-native"; native.paired = YES;
            historical.uuid = @"test-historical"; historical.paired = YES;
            BureauCardModel *local = [BureauCardModel new], *relay = [BureauCardModel new];
            local.host = native; local.statusOn = YES; local.reach = BureauReachOtherPC;
            relay.host = historical; relay.statusOn = YES; relay.reach = BureauReachEverywhere;
            NSDictionary *models = @{native.uuid:local, historical.uuid:relay};
            NSArray *hosts = @[historical, native]; // Names can put the old profile first.
            MainFrameViewController *list = [MainFrameViewController new];
            [defaults setObject:@{historical.uuid:@10, native.uuid:@20} forKey:settings[0]];
            [defaults setObject:native.uuid forKey:settings[1]];
            // Same two reachable PCs before and after the native session closes.
            local.flame = BureauFlameSession;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
            local.flame = BureauFlameOnline;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
            local.reach = BureauReachEverywhere;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
            // Explicit pinning and actually open sessions keep their existing priority.
            [defaults setObject:historical.uuid forKey:settings[2]];
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:historical.uuid]);
            local.flame = BureauFlameSession;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
            [defaults removeObjectForKey:settings[2]];
            local.flame = BureauFlameOnline;
            relay.flame = BureauFlameSession;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:historical.uuid]);
            relay.flame = BureauFlameOnline;
            // A genuinely offline PC still yields to a reachable one.
            local.statusOn = NO;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:historical.uuid]);
            relay.statusOn = NO;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
            assert([list bureauChooseHero:@{} hosts:@[]] == nil);
            // Opening a session is an explicit choice. Closing, rediscovery, an old
            // pin or an open session elsewhere must not replace that choice.
            TemporaryApp *app = [TemporaryApp new];
            app.host = native;
            [list prepareToStreamApp:app];
            for (int pinned = 0; pinned < 2; pinned++) {
                if (pinned) [defaults setObject:historical.uuid forKey:settings[2]];
                else [defaults removeObjectForKey:settings[2]];
                for (int otherSession = 0; otherSession < 2; otherSession++) {
                    relay.flame = otherSession ? BureauFlameSession : BureauFlameOnline;
                    for (int online = 0; online < 2; online++) {
                        local.statusOn = online; relay.statusOn = YES;
                        local.flame = BureauFlameSession;
                        assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
                        local.flame = BureauFlameOnline;
                        // Repeated discovery after closing, not just the first frame back.
                        for (int refresh = 0; refresh < 4; refresh++) {
                            assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
                        }
                    }
                }
            }
            // Choosing another session replaces the selection, with no native-only rule.
            app.host = historical;
            [list prepareToStreamApp:app];
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:historical.uuid]);
            app.host = native;
            [list prepareToStreamApp:app];
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:native.uuid]);
            // An explicit pin action releases the session choice; the saved pin survives.
            list->_bureauSessionHeroKey = nil;
            relay.flame = BureauFlameOnline;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:historical.uuid]);
            [list prepareToStreamApp:app];
            native.paired = NO;
            assert([[list bureauChooseHero:models hosts:hosts] isEqual:historical.uuid]);
            assert(list->_bureauSessionHeroKey == nil);
            native.paired = YES;
            [list prepareToStreamApp:app];
            assert([[list bureauChooseHero:@{historical.uuid:relay} hosts:@[historical]] isEqual:historical.uuid]);
            assert(list->_bureauSessionHeroKey == nil);
            puts("Ordre des PC : choix de session conservé après fermeture, épinglage, autre session, redécouverte et retrait vérifiés.");
        } @finally {
            for (NSString *key in settings) {
                if (saved[key]) [defaults setObject:saved[key] forKey:key];
                else [defaults removeObjectForKey:key];
            }
        }
    }
    return 0;
}
