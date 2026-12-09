// Accio PC — chaque annonce résolue donne les adresses où proposer l'association par code.

#import "AccioVoisinage.h"
#import "BureauNativeDiscovery.h"

static NSString *const AccioServicePunktfunk = @"_punktfunk._udp";

static NSString *AccioCleAnnonce(NSNetService *annonce) {
    return [annonce.domain stringByAppendingString:annonce.name];
}

@interface AccioVoisinage () <NSNetServiceBrowserDelegate, NSNetServiceDelegate>
@end

@implementation AccioVoisinage {
    NSNetServiceBrowser *_navigateur;
    NSMutableArray<NSNetService *> *_annonces;
    NSMutableDictionary<NSString *, NSArray<NSArray *> *> *_candidats;
    BOOL _actif;
    BOOL _relanceEnAttente;
}

- (instancetype)init {
    if ((self = [super init])) {
        _navigateur = [[NSNetServiceBrowser alloc] init];
        _navigateur.delegate = self;
        _annonces = [NSMutableArray array];
        _candidats = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)demarrer {
    if (_actif) return;
    AccioTrace(AccioInfo, @"Recherche Bonjour démarrée");
    _actif = YES;
    if (_relanceEnAttente) return;
    _relanceEnAttente = YES;
    [self relancer];
}

// Bonjour espace ses requêtes et ne reprend pas seul après un Wi-Fi coupé : tant que
// la recherche est active, elle repart de zéro toutes les 5 s.
- (void)relancer {
    if (!_actif) {
        _relanceEnAttente = NO;
        return;
    }
    [_navigateur stop];
    [_navigateur searchForServicesOfType:AccioServicePunktfunk inDomain:@""];
    [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:NO block:^(NSTimer *minuteur) {
        [self relancer];
    }];
}

- (void)arreter {
    if (!_actif) return;
    AccioTrace(AccioInfo, @"Recherche Bonjour arrêtée");
    _actif = NO;
    [_navigateur stop];
}

- (void)oublier {
    [_annonces removeAllObjects];
    @synchronized (_candidats) {
        [_candidats removeAllObjects];
    }
}

- (NSArray<NSArray *> *)bureauNativeCodeCandidates {
    NSMutableArray *tous = [NSMutableArray array];
    @synchronized (_candidats) {
        for (NSArray *liste in _candidats.allValues) [tous addObjectsFromArray:liste];
    }
    return tous;
}

- (void)resoudre:(NSNetService *)annonce {
    annonce.delegate = self;
    [annonce resolveWithTimeout:5];
}

#pragma mark - NSNetServiceBrowserDelegate

- (void)netServiceBrowser:(NSNetServiceBrowser *)navigateur didFindService:(NSNetService *)annonce moreComing:(BOOL)suite {
    if (![_annonces containsObject:annonce]) {
        AccioTrace(AccioInfo, @"PC annoncé : %@", annonce.name);
        [_annonces addObject:annonce];
    }
    [self resoudre:annonce];
}

- (void)netServiceBrowser:(NSNetServiceBrowser *)navigateur didRemoveService:(NSNetService *)annonce moreComing:(BOOL)suite {
    AccioTrace(AccioInfo, @"PC retiré : %@", annonce.name);
    [_annonces removeObject:annonce];
    @synchronized (_candidats) {
        [_candidats removeObjectForKey:AccioCleAnnonce(annonce)];
    }
}

- (void)netServiceBrowser:(NSNetServiceBrowser *)navigateur didNotSearch:(NSDictionary<NSString *, NSNumber *> *)erreur {
    AccioTrace(AccioAlerte, @"Recherche Bonjour refusée : %@", erreur);
}

#pragma mark - NSNetServiceDelegate

- (void)netServiceDidResolveAddress:(NSNetService *)annonce {
    NSString *type = annonce.type;
    if ([type hasSuffix:@"."]) type = [type substringToIndex:type.length - 1];
    if (![type isEqualToString:AccioServicePunktfunk]) return;
    NSData *enregistrement = annonce.TXTRecordData;
    NSDictionary *champs = enregistrement.length ? [NSNetService dictionaryFromTXTRecordData:enregistrement] : @{};
    NSArray *candidats = BureauNativeCodeCandidates(annonce.addresses, annonce.port, champs[@"proto"]);
    @synchronized (_candidats) {
        _candidats[AccioCleAnnonce(annonce)] = candidats;
    }
}

- (void)netService:(NSNetService *)annonce didNotResolve:(NSDictionary<NSString *, NSNumber *> *)erreur {
    AccioTrace(AccioAlerte, @"Adresse de %@ introuvable : %@", annonce.name, erreur);
    [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:NO block:^(NSTimer *minuteur) {
        if (self->_actif && annonce.hostName == nil) [self resoudre:annonce];
    }];
}

@end
