// Accio PC — vibration continue dont l'intensité suit les ordres du PC. Le moteur
// Core Haptics peut s'arrêter seul (manette en veille) : on repart alors de zéro.

#import "AccioVibreur.h"
@import CoreHaptics;

@implementation AccioVibreur {
    NSInteger _numero;
    CHHapticEngine *_moteur;
    id<CHHapticPatternPlayer> _lecteur;
    BOOL _enCours;
}

+ (instancetype)pour:(GCController *)manette zone:(GCHapticsLocality)zone {
    if (manette.haptics == nil) {
        AccioTrace(AccioAlerte, @"Manette %ld : pas de vibration", (long)manette.playerIndex);
        return nil;
    }
    if (![manette.haptics.supportedLocalities containsObject:zone]) {
        AccioTrace(AccioAlerte, @"Manette %ld : pas de vibration « %@ »", (long)manette.playerIndex, zone);
        return nil;
    }
    AccioVibreur *vibreur = [[self alloc] init];
    return [vibreur demarrer:[manette.haptics createEngineWithLocality:zone] numero:manette.playerIndex] ? vibreur : nil;
}

- (BOOL)demarrer:(CHHapticEngine *)moteur numero:(NSInteger)numero {
    _numero = numero;
    _moteur = moteur;
    NSError *erreur = nil;
    [_moteur startAndReturnError:&erreur];
    if (erreur != nil) {
        AccioTrace(AccioAlerte, @"Manette %ld : moteur de vibration indisponible (%@)", (long)_numero, erreur);
        return NO;
    }
    __weak AccioVibreur *faible = self;
    _moteur.stoppedHandler = ^(CHHapticEngineStoppedReason raison) {
        AccioVibreur *moi = faible;
        if (moi == nil) return;
        AccioTrace(AccioAlerte, @"Manette %ld : vibration arrêtée (%ld)", (long)moi->_numero, (long)raison);
        moi->_lecteur = nil;
        moi->_moteur = nil;
        moi->_enCours = NO;
    };
    _moteur.resetHandler = ^{
        AccioVibreur *moi = faible;
        if (moi == nil) return;
        AccioTrace(AccioAlerte, @"Manette %ld : vibration réinitialisée", (long)moi->_numero);
        moi->_lecteur = nil;
        moi->_enCours = NO;
        [moi->_moteur startAndReturnError:nil];
    };
    return YES;
}

// Un seul événement continu et infini, d'intensité 1 : l'intensité réelle passe par
// le paramètre dynamique, qui la multiplie.
- (BOOL)preparerLecteur {
    NSError *erreur = nil;
    CHHapticEventParameter *pleine = [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:1.0f];
    CHHapticEvent *continu = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:@[pleine]
                                                         relativeTime:0 duration:GCHapticDurationInfinite];
    CHHapticPattern *motif = [[CHHapticPattern alloc] initWithEvents:@[continu] parameters:@[] error:&erreur];
    if (erreur != nil) {
        AccioTrace(AccioAlerte, @"Manette %ld : motif de vibration refusé (%@)", (long)_numero, erreur);
        return NO;
    }
    _lecteur = [_moteur createPlayerWithPattern:motif error:&erreur];
    if (erreur != nil) {
        AccioTrace(AccioAlerte, @"Manette %ld : lecteur de vibration refusé (%@)", (long)_numero, erreur);
        return NO;
    }
    return YES;
}

- (void)intensite:(unsigned short)amplitude {
    if (_moteur == nil) return;
    NSError *erreur = nil;
    if (amplitude == 0) {
        if (_enCours) {
            [_lecteur stopAtTime:0 error:&erreur];
            _enCours = NO;
        }
        return;
    }
    if (_lecteur == nil && ![self preparerLecteur]) return;
    CHHapticDynamicParameter *niveau = [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl
                                                                                     value:amplitude / 65535.0f relativeTime:0];
    [_lecteur sendParameters:@[niveau] atTime:CHHapticTimeImmediate error:&erreur];
    if (erreur != nil) {
        AccioTrace(AccioAlerte, @"Manette %ld : intensité refusée (%@)", (long)_numero, erreur);
        return;
    }
    if (_enCours) return;
    [_lecteur startAtTime:0 error:&erreur];
    if (erreur != nil) {
        _lecteur = nil;
        AccioTrace(AccioAlerte, @"Manette %ld : vibration non démarrée (%@)", (long)_numero, erreur);
        return;
    }
    _enCours = YES;
}

- (void)arreter {
    if (_lecteur != nil) {
        [_lecteur cancelAndReturnError:nil];
        _lecteur = nil;
    }
    if (_moteur != nil) {
        [_moteur stopWithCompletionHandler:nil];
        _moteur = nil;
    }
}

@end
