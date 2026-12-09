// Accio PC — recherche Bonjour des PC qui annoncent le moteur Punktfunk sur le réseau local.

#import <Foundation/Foundation.h>

@interface AccioVoisinage : NSObject

// À appeler depuis le fil principal : les relances passent par sa boucle.
- (void)demarrer;
- (void)arreter;
- (void)oublier;
- (NSArray<NSArray *> *)bureauNativeCodeCandidates;

@end
