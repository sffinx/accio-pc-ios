// Accio PC — les sondes tournent sur une file d'opérations ; un PC suspendu (pendant
// l'ouverture de ses applis, par exemple) n'en a aucune.

#import "AccioDecouverte.h"
#import "AccioHost.h"
#import "AccioIdentite.h"
#import "AccioSonde.h"
#import "AccioVoisinage.h"

@implementation AccioDecouverte {
    NSMutableArray<AccioHost *> *_pcs;
    NSMutableSet<AccioHost *> *_suspendus;
    NSOperationQueue *_sondes;
    AccioVoisinage *_voisinage;
    BOOL _actif;
}

- (instancetype)initAvecPCs:(NSArray<AccioHost *> *)pcs delegue:(id<AccioDecouverteDelegue>)delegue {
    if (!(self = [super init])) return nil;
    _pcs = [NSMutableArray array];
    _suspendus = [NSMutableSet set];
    for (AccioHost *pc in pcs) [self ajouter:pc];
    [delegue pcsTrouves:[_pcs copy]];
    _sondes = [[NSOperationQueue alloc] init];
    _voisinage = [[AccioVoisinage alloc] init];
    [AccioIdentite preparer];
    return self;
}

// Deux fiches du même PC (même uuid) : la première reste, avec les adresses connues de l'autre.
- (void)ajouter:(AccioHost *)pc {
    if (pc.uuid.length == 0) return;
    AccioHost *connu = nil;
    for (AccioHost *autre in _pcs) {
        if ([autre.uuid isEqualToString:pc.uuid]) {
            connu = autre;
            break;
        }
    }
    if (connu == nil) {
        [_pcs addObject:pc];
        return;
    }
    if (pc.address) connu.address = pc.address;
    if (pc.localAddress) connu.localAddress = pc.localAddress;
    if (pc.ipv6Address) connu.ipv6Address = pc.ipv6Address;
    if (pc.externalAddress) connu.externalAddress = pc.externalAddress;
    connu.activeAddress = pc.activeAddress;
    connu.state = pc.state;
}

- (void)lancerSonde:(AccioHost *)pc {
    [_sondes addOperation:[[AccioSonde alloc] initWithHost:pc]];
}

- (void)annulerSondesDe:(AccioHost *)pc {
    for (AccioSonde *sonde in _sondes.operations) {
        if (sonde.host == pc) [sonde cancel];
    }
}

- (void)demarrer {
    if (_actif) return;
    AccioTrace(AccioInfo, @"Découverte démarrée");
    _actif = YES;
    [_voisinage demarrer];
    @synchronized (_pcs) {
        for (AccioHost *pc in _pcs) {
            if (![_suspendus containsObject:pc]) [self lancerSonde:pc];
        }
    }
}

- (void)arreter {
    if (!_actif) return;
    AccioTrace(AccioInfo, @"Découverte arrêtée");
    _actif = NO;
    [_voisinage arreter];
    [_sondes cancelAllOperations];
}

- (void)oublierVoisinage {
    [_voisinage oublier];
}

- (void)suspendre:(AccioHost *)pc {
    @synchronized (_pcs) {
        [self annulerSondesDe:pc];
        [_suspendus addObject:pc];
    }
}

- (void)reprendre:(AccioHost *)pc {
    @synchronized (_pcs) {
        [_suspendus removeObject:pc];
        if (_actif) [self lancerSonde:pc];
    }
}

- (void)retirer:(AccioHost *)pc {
    @synchronized (_pcs) {
        [self annulerSondesDe:pc];
        [_pcs removeObject:pc];
        [_suspendus removeObject:pc];
    }
}

- (NSArray<NSArray *> *)bureauNativeCodeCandidates {
    return [_voisinage bureauNativeCodeCandidates];
}

@end
