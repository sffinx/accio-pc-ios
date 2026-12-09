// Accio PC — manettes et souris branchées sur l'iPhone ou l'iPad, transmises au PC.

#import <Foundation/Foundation.h>
#import "AccioParametresSession.h"

NS_ASSUME_NONNULL_BEGIN

@protocol AccioManettesDelegue <NSObject>
- (void)manettesChangees;
- (void)sourisChangee;
// Start + Select + LB + RB tenus ensemble.
- (void)sortieDemandee;
@end

@interface AccioManettes : NSObject

- (instancetype)initAvecConfig:(AccioParametresSession *)config delegue:(id<AccioManettesDelegue>)delegue;
- (void)connexionEtablie;
- (void)arreter;

// Ordres du PC, reçus hors du fil principal.
- (void)vibrer:(uint16_t)numero basse:(uint16_t)basse haute:(uint16_t)haute;
- (void)vibrerGachettes:(uint16_t)numero gauche:(uint16_t)gauche droite:(uint16_t)droite;

- (NSUInteger)nombre;

@end

NS_ASSUME_NONNULL_END
