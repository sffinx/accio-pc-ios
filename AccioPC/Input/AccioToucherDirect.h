// Accio PC — mode « Toucher l'écran » : le pointeur va sous le doigt.

#import <UIKit/UIKit.h>

@class AccioVueFlux;

NS_ASSUME_NONNULL_BEGIN

@interface AccioToucherDirect : UIResponder

- (instancetype)initAvecVue:(AccioVueFlux *)vue;

@end

NS_ASSUME_NONNULL_END
