// Accio PC: a session starts once the companion has confirmed the screen mode, then runs on
// its own connection operation.
#import "AccioSession.h"
#import "AccioConnexion.h"
#import "AccioRenduVideo.h"
#import "AccioIdentite.h"
#import "AccioOutils.h"
#import "AccioVueFlux.h"
#import "../Utility/BureauCanal.h"
#import "../Utility/BureauDiag.h"

#include "StreamTypes.h"
#include <math.h>

@implementation AccioSession {
    AccioParametresSession *_config;
    AccioVueFlux *_vue;
    id<AccioSessionDelegue> _delegue;
    AccioConnexion *_connexion;
}

- (instancetype)initAvecParametres:(AccioParametresSession *)parametres vue:(AccioVueFlux *)vue
                           delegue:(id<AccioSessionDelegue>)delegue {
    self = [super init];
    if (self) {
        _config = parametres;
        _vue = vue;
        _delegue = delegue;
    }
    return self;
}

- (void)main {
    if (self.cancelled) return;
    if (!_config.nativePort) {
        [_delegue sessionRefusee:@"Mets à jour le compagnon sur ce PC pour ouvrir une session."];
        return;
    }
    NSDictionary *choice = [[BureauCanal shared] request:@{@"type":@"ecran.choix",
        @"mode":_config.bureauScreenMode ?: @"eteint", @"version":_config.bureauScreenVersion ?: @0}
        to:_config.nativeRelayKey certificate:_config.certificat timeout:3];
    if (self.cancelled) return;
    if (![choice[@"type"] isEqual:@"ecran.choix"] || [choice[@"ignore"] isEqual:@YES] ||
        ![choice[@"choix"] isEqual:_config.bureauScreenMode] || ![choice[@"mode"] isEqual:_config.bureauScreenMode] ||
        ![choice[@"version"] isEqual:_config.bureauScreenVersion]) {
        BureauDiagEvent(@"screen_refused", @{@"requested":_config.bureauScreenMode ?: @"", @"applied":choice[@"mode"] ?: @""});
        [_delegue sessionRefusee:choice ? @"Le mode d’écran choisi est indisponible. Vérifie « Écran du PC »."
                                       : @"Le PC n’a pas confirmé le mode d’écran. Réessaie."];
        return;
    }
    BureauDiagEvent(@"screen_confirmed", @{@"mode":_config.bureauScreenMode});
    [self startConnection];
}

// The renderer puts its layer in the stream view, hence the main thread.
- (void)startConnection {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.cancelled) return;
        AccioParametresSession *parametres = self->_config;
        AccioRenduVideo *rendu = [[AccioRenduVideo alloc] initAvecVue:self->_vue delegue:self->_delegue
            proportions:(float)parametres.largeur / (float)parametres.hauteur
            imageReguliere:parametres.imageReguliere];
        self->_connexion = [[AccioConnexion alloc] initAvecParametres:parametres rendu:rendu
                                                              delegue:self->_delegue];
        [[NSOperationQueue new] addOperation:self->_connexion];
    });
}

- (void)arreter {
    [self cancel];
    [_connexion arreter];
}

- (NSDictionary*) bureauDiagStats {
    AccioFenetreVideo stats;
    if (!_connexion || ![_connexion fenetreVideo:&stats]) {
        return nil;
    }
    float interval = stats.fin - stats.debut;
    if (interval <= 0) {
        return nil;
    }
    NSMutableDictionary* d = [NSMutableDictionary dictionary];
    d[@"fps"] = @(round(stats.images / interval * 10) / 10);
    d[@"rx_fps"] = @(round(stats.recues / interval * 10) / 10);
    d[@"drop_pct"] = @(stats.images > 0 ? round(1000.0 * stats.perdues / stats.images) / 10 : 0);
    double rtt, variance;
    if ([_connexion getRttMillis:&rtt variance:&variance]) {
        d[@"rtt"] = @(rtt);
        if (isfinite(variance)) d[@"rtt_var"] = @(variance);
    }
    if (stats.mesurees != 0) {
        d[@"host_ms"] = @(round((float)stats.traitementPC / stats.mesurees) / 10);
    }
    d[@"codec"] = [_connexion nomCodec] ?: @"";
    unsigned sent, failed, touches;
    int lastError;
    AccioInputCounts(&sent, &failed, &lastError, &touches);
    d[@"in_sent"] = @(sent);
    d[@"in_fail"] = @(failed);
    d[@"in_err"] = @(lastError);
    d[@"touches"] = @(touches);
    return d;
}

// Accio PC: the PC draws the cursor in the picture. A position sent now shows after the
// network round trip (there and back), the PC's capture and encoding (measured by the PC for each
// picture), about one and a half pictures of waiting (the PC captures and the phone displays once
// per picture) and the decoding (about 3 ms). Capped at 300 ms.
- (double) bureauPictureDelay {
    double rtt, variance;
    if (!_connexion || ![_connexion getRttMillis:&rtt variance:&variance]) {
        return 0;
    }
    double ms = rtt;
    AccioFenetreVideo stats;
    if ([_connexion fenetreVideo:&stats] && stats.mesurees != 0) {
        ms += (double)stats.traitementPC / stats.mesurees / 10.0;
    }
    ms += 1.5 * 1000.0 / MAX(_config.imagesParSeconde, 30) + 3;
    return MIN(ms, 300) / 1000.0;
}

@end
