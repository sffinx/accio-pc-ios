// Accio PC — un moteur de vibration d'une manette (poignée ou gâchette).

#import <Foundation/Foundation.h>
@import GameController;

NS_ASSUME_NONNULL_BEGIN

@interface AccioVibreur : NSObject

// nil si la manette n'a pas de vibration à cet endroit.
+ (nullable instancetype)pour:(GCController *)manette zone:(GCHapticsLocality)zone;

// 0 arrête ; 65535 = pleine intensité.
- (void)intensite:(unsigned short)amplitude;
- (void)arreter;

@end

NS_ASSUME_NONNULL_END
