// Accio PC — mode « Pavé tactile » : le doigt déplace le pointeur comme sur un pavé de portable,
// un toucher clique, deux doigts font le clic droit, un doigt tenu commence un glisser.

#import <UIKit/UIKit.h>

@class AccioVueFlux;

NS_ASSUME_NONNULL_BEGIN

@interface AccioPaveTactile : UIResponder

- (instancetype)initAvecVue:(AccioVueFlux *)vue;

// Accio PC: places the PC cursor where the trackpad believes it is (center at first),
// so the first finger movement does not make it jump across the screen
- (void)bureauSyncCursor;
// Le PC a déplacé son pointeur (point de la vue) : le prochain mouvement part de là.
- (void)bureauPlacerCurseur:(CGPoint)point;

// YES while one finger drives the cursor: a second finger must not start the wheel or zoom
extern BOOL BureauTrackpadSingleFingerLock;

@end

NS_ASSUME_NONNULL_END
