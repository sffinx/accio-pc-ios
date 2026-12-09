#import "AccioApp.h"
#import "AccioHost.h"

@implementation AccioApp

- (NSComparisonResult)comparerNom:(AccioApp *)autre {
    return [self.name caseInsensitiveCompare:autre.name];
}

// Une appli est identifiée par son PC et son id. L'ordre des ensembles d'applis en dépend :
// la formule reste celle des versions précédentes.
- (NSUInteger)hash {
    return self.host.uuid.hash * 31 + (NSUInteger)self.id.intValue;
}

- (BOOL)isEqual:(id)autre {
    if (autre == self) return YES;
    if (![autre isKindOfClass:AccioApp.class]) return NO;
    AccioApp *app = autre;
    return [self.host.uuid isEqualToString:app.host.uuid] && [self.id isEqualToString:app.id];
}

@end
