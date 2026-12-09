// Accio PC — suivi des PC enregistrés : une sonde par PC, plus la recherche Bonjour.

#import <Foundation/Foundation.h>

@class AccioHost;

@protocol AccioDecouverteDelegue <NSObject>
- (void)pcsTrouves:(NSArray<AccioHost *> *)pcs;
@end

@interface AccioDecouverte : NSObject

- (instancetype)initAvecPCs:(NSArray<AccioHost *> *)pcs delegue:(id<AccioDecouverteDelegue>)delegue;
- (void)demarrer;
- (void)arreter;
- (void)oublierVoisinage;
- (void)suspendre:(AccioHost *)host;
- (void)reprendre:(AccioHost *)host;
- (void)retirer:(AccioHost *)host;
- (NSArray<NSArray *> *)bureauNativeCodeCandidates;

@end
