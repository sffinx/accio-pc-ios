// Accio PC — liste des applis d'un PC.

#import <Foundation/Foundation.h>

@class AccioApp, AccioHost;

@interface AccioCatalogue : NSObject

// nil quand le PC n'a pas donné sa liste ; erreur dit alors pourquoi.
@property (nonatomic, readonly) NSSet<AccioApp *> *apps;
@property (nonatomic, readonly, copy) NSString *erreur;

// Attend jusqu'à 3 s l'état du compagnon : à appeler hors du fil principal.
+ (AccioCatalogue *)duPC:(AccioHost *)host;

@end
