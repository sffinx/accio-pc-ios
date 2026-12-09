// Accio PC — suit l'état d'un PC associé, toutes les 2 s, tant que l'opération vit.

#import <Foundation/Foundation.h>

@class AccioHost;

@interface AccioSonde : NSOperation

@property (nonatomic, readonly) AccioHost *host;

- (instancetype)initWithHost:(AccioHost *)host;
- (void)sonder;

@end
