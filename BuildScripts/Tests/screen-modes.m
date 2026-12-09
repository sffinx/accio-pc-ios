#include "../../AccioPC/Compatibility/InstallationIdentity.h"
#import <Foundation/Foundation.h>
#include <assert.h>
#include "modes-under-test.inc"

int main(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSArray *keys = @[BUREAU_SCREEN_CHOICE_KEY, BUREAU_SCREEN_MODES_KEY, @"AccioScreenChoiceVersions"];
        for (NSString *key in keys) [defaults removeObjectForKey:key];
        NSString *pc = @"test-pc";
        assert(BureauScreenStoredChoice(pc) == BureauScreenModeOff);
        NSDictionary *mirrorOnly = @{@"version":@12, @"largeur":@2560, @"hauteur":@1440,
            @"modes":@{@"eteint":@"impossible", @"cote":@"impossible", @"meme":@"impossible", @"telquel":@"ok"}};
        assert(BureauScreenRememberModes(pc, mirrorOnly));
        assert(BureauScreenChoice(pc) == BureauScreenModeAsIs);
        assert(BureauScreenStoredChoice(pc) == BureauScreenModeOff);
        assert([BureauScreenAbilities(pc)[@"largeur"] isEqual:@2560]);
        assert(BureauScreenUnavailable(pc, BureauScreenModeOff) != nil);
        NSDictionary *virtual = @{@"version":@13, @"largeur":NSNull.null, @"hauteur":NSNull.null,
            @"modes":@{@"eteint":@"ok", @"cote":@"ok", @"meme":@"ok", @"telquel":@"ok"}};
        assert(BureauScreenRememberModes(pc, virtual));
        assert(!BureauScreenRememberModes(pc, mirrorOnly));
        assert(BureauScreenChoice(pc) == BureauScreenModeOff);
        assert(BureauScreenAbilities(pc)[@"largeur"] == nil);
        for (NSInteger mode = 0; mode < BureauScreenModeCount; mode++) {
            BureauScreenSetChoice(pc, (BureauScreenMode)mode);
            assert(BureauScreenChoice(pc) == mode);
            assert(BureauScreenStoredChoice(@"other-pc") == BureauScreenModeOff);
        }
        NSDictionary *invalid = @{@"version":@14, @"modes":@{@"eteint":@"inventé"}};
        assert(!BureauScreenRememberModes(pc, invalid));
        invalid = @{@"version":@YES, @"modes":@{}};
        assert(!BureauScreenRememberModes(pc, invalid));
        assert([BureauScreenAbilities(pc)[@"version"] isEqual:@13]);
        NSNumber *first = BureauScreenNextVersion(pc);
        NSNumber *second = BureauScreenNextVersion(pc);
        assert(second.unsignedLongLongValue > first.unsignedLongLongValue);
        [defaults setObject:@{pc:@(second.unsignedLongLongValue + 100000)} forKey:@"AccioScreenChoiceVersions"];
        assert(BureauScreenNextVersion(pc).unsignedLongLongValue > second.unsignedLongLongValue + 100000);
        for (NSString *key in keys) [defaults removeObjectForKey:key];
        puts("Modes écran : capacités, quatre choix, versions et indépendance des PC validés.");
    }
    return 0;
}
