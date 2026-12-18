#import "AccioPresentationVideo.h"
#import "AccioVueFlux.h"
#import "AccioMesuresVideo.h"
#import "../Utility/BureauDiag.h"
#import <TargetConditionals.h>
@import CoreImage;
@import CoreVideo;
@import Metal;
@import QuartzCore;

typedef enum { AccioAuRappel, AccioEntreRappels, AccioRepriseRafale } AccioDepartRendu;

// Ces pixels restent possédés jusqu'à la fin du travail GPU et du callback de présentation.
// Le pool de VideoToolbox ne peut donc pas réutiliser une surface encore en vol.
@interface AccioPixelsVideo : NSObject {
@public
    CVPixelBufferRef pixels;
    uint64_t numero, pts, generation;
    BOOL reportee;
    AccioEtatFile file;
    AccioDepartRendu depart;
    double ageAuRetraitMs;
    CFTimeInterval reception, decodage, disponible, soumission;
}
@end
@implementation AccioPixelsVideo
- (void)dealloc { if (pixels) CVPixelBufferRelease(pixels); }
@end

static NSError *AccioErreurPresentation(NSInteger code, NSString *message, NSError *cause) {
    NSMutableDictionary *infos = [@{NSLocalizedDescriptionKey:message} mutableCopy];
    if (cause) infos[NSUnderlyingErrorKey] = cause;
    return [NSError errorWithDomain:@"AccioPresentationVideo" code:code userInfo:infos];
}

static id AccioValeurMesuree(double valeur) {
    return isfinite(valeur) ? @(valeur) : (id)NSNull.null;
}

static void AccioAjouterDistribution(NSMutableDictionary *mesures, NSString *nom,
                                    AccioDistributionVideo distribution) {
    mesures[[nom stringByAppendingString:@"_n"]] = @(distribution.nombre);
    mesures[[nom stringByAppendingString:@"_p50"]] = AccioValeurMesuree(AccioPercentileDuree(&distribution, .50));
    mesures[[nom stringByAppendingString:@"_p95"]] = AccioValeurMesuree(AccioPercentileDuree(&distribution, .95));
    mesures[[nom stringByAppendingString:@"_p99"]] = AccioValeurMesuree(AccioPercentileDuree(&distribution, .99));
    mesures[[nom stringByAppendingString:@"_max"]] = distribution.nombre ? @(distribution.maximum) : (id)NSNull.null;
}

static BOOL AccioObjetsEgaux(id a, id b) { return a == b || [a isEqual:b]; }

@interface AccioPresentationVideo ()
@property(nonatomic, strong) UIUpdateLink *lienUIKit API_AVAILABLE(ios(18.0));
@end

@implementation AccioPresentationVideo {
    __weak AccioVueFlux *_vue;
    CAMetalLayer *_couche;
    CADisplayLink *_horloge;
    dispatch_queue_t _rendu;
    AccioTourSurface _tour;
    uint64_t _creneauxRendus, _reprisesDirectes;
    AccioDistributionVideo _attenteSurface;
    AccioDistributionVideo _dureeRendu;
    AccioDistributionVideo _preparation;
    AccioModePresentation _mode;
    uint64_t _infosUIKit, _immediatesPrevues;
    AccioCoutsRendu _coutsRendu;
    BOOL _rappelsDoubles;
    AccioDistributionVideo _depuisReassemblage, _attenteGPU;
    uint64_t _rafalesDemandees, _rafalesAffichees, _rafalesAbandonnees;
    uint64_t _demandesAnticipees, _affichagesAnticipes, _abandonsAnticipes;
    uint64_t _rappelsOccupes, _attentesLongues;
    NSTimer *_mesures;
    CIContext *_contexte;
    CVMetalTextureCacheRef _cacheTextures;
    NSNumber *_etatCache;
    id<MTLCommandQueue> _commandes;
    CGColorSpaceRef _couleursSDR, _couleursHDR;
    int _imagesParSeconde;
    NSLock *_verrou;
    AccioPixelsVideo *_attente, *_precedente, *_affichee;
    uint64_t _numeroChoisi, _reports, _reportsRemplaces;
    CFTimeInterval _cibleChoisie;
    CFTimeInterval _dernierRappelInvisible;
    uint64_t _rappelsInvisibles;
    uint64_t _generation, _dernierNumero;
    BOOL _active, _suspendue, _premiereConfirmee, _erreurSignalee, _imageBloquee;
    BOOL _sortieHDR;
    NSString *_transfert;
    NSData *_maitrise, *_lumiere;
    CFTimeInterval _debutSession, _debutFenetre, _dernierAffichage;
    double _debutSessionJournalMs;
    CFTimeInterval _dernierDecodage, _decodageContinuDepuis;
    CFTimeInterval _derniereAdmission, _admissibleDepuisAffichage;
    CFTimeInterval _derniereCible, _periodeEcran, _periodeFenetre, _origineReception, _derniereReception, _ecartReception;
    uint64_t _octets, _soumissionsTardives, _erreursVT, _referencesManquantes;
    uint64_t _dernierReassemblageNs, _reprisesPresentation;
    double _ecartReassemblageMs, _finEcartMs, _ageApresEcartMs;
    uint64_t _recues, _decodees, _entrees, _presentees;
    uint64_t _intervalles, _intervallesLongs;
    uint64_t _intervallesReseau, _retardsReseau;
    double _excesReseauMs;
    AccioDistributionVideo _avanceCible, _avanceAbandon;
    uint64_t _abandonFile, _abandonVT, _abandonAffichage, _retenues, _rappelsEcran, _accrocs;
    uint64_t _ciblesValides, _ciblesManquees, _creneauxManques, _ptsEgaux, _ptsRecule;
    uint32_t _attenteAUMax;
    double _ecartMaximum, _retardMaximum;
    AccioDistributionVideo _avantSoumission, _apresSoumission;
    AccioDistributionVideo _dureeDecodage, _dureeAffichage, _dureeTotale, _dureeGPU, _ageAU, _attenteDecodeur;
    NSDictionary *_diagnosticNatif;
    CFTimeInterval _dernierDiagnosticNatif;
}

+ (BOOL)hdrDisponible { return [CAEDRMetadata isAvailable]; }

- (instancetype)initAvecVue:(AccioVueFlux *)vue proportions:(float)proportions
           imagesParSeconde:(int)imagesParSeconde erreur:(NSError **)erreur {
    NSAssert(NSThread.isMainThread, @"La couche vidéo se crée sur le fil principal.");
    self = [super init];
    if (!self) return nil;
    id<MTLDevice> appareil = MTLCreateSystemDefaultDevice();
    if (!appareil) {
        if (erreur) *erreur = AccioErreurPresentation(1, @"L'affichage vidéo n'est pas disponible.", nil);
        return nil;
    }
    _commandes = [appareil newCommandQueue];
    if (!_commandes) {
        if (erreur) *erreur = AccioErreurPresentation(1, @"L'affichage vidéo n'est pas disponible.", nil);
        return nil;
    }
    NSMutableDictionary *options = [@{
        kCIContextCacheIntermediates:@NO, kCIContextUseSoftwareRenderer:@NO,
        kCIContextName:@"AccioVideo"
    } mutableCopy];
    // Réutiliser les vues Metal des surfaces du décodeur. Aucune image rendue
    // n'est mise en file. Sur les anciens systèmes Core Image gère seul ses textures.
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        CVReturn statut = CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, appareil, NULL, &_cacheTextures);
        _etatCache = @(statut);
        if (statut == kCVReturnSuccess && _cacheTextures)
            options[kCIContextCVMetalTextureCache] = (__bridge id)_cacheTextures;
    }
#endif
    _contexte = [CIContext contextWithMTLCommandQueue:_commandes options:options];
    _couleursSDR = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    _couleursHDR = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearITUR_2020);
    if (!appareil || !_commandes || !_contexte || !_couleursSDR || !_couleursHDR) {
        if (erreur) *erreur = AccioErreurPresentation(1, @"L'affichage vidéo n'est pas disponible.", nil);
        return nil;
    }
    _vue = vue;
    _imagesParSeconde = MAX(1, imagesParSeconde);
    _verrou = [NSLock new];
    _rendu = dispatch_queue_create("Accio.Video", dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    _couche = [CAMetalLayer layer];
    _couche.name = @"AccioVideo";
    _couche.device = appareil;
    _couche.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _couche.colorspace = _couleursSDR;
    _couche.framebufferOnly = NO; // Core Image encode ses conversions sur le GPU.
    // Surface affichée, bascule puis rendu en cours. Aucun préremplissage.
    _couche.maximumDrawableCount = 3;
    _couche.opaque = YES;
    _couche.backgroundColor = UIColor.blackColor.CGColor;
    CGSize taille = vue.bounds.size;
    if (isfinite(proportions) && proportions > 0) {
        if (taille.width > taille.height * proportions) taille.width = taille.height * proportions;
        else taille.height = taille.width / proportions;
    }
    _couche.bounds = (CGRect){CGPointZero, taille};
    _couche.position = CGPointMake(CGRectGetMidX(vue.bounds), CGRectGetMidY(vue.bounds));
    // Garder les contrôles et le message de connexion devant la vidéo.
    [vue.layer insertSublayer:_couche atIndex:0];
    [vue setNeedsLayout];
    [vue layoutIfNeeded];
    [self ajusterEcran];
    return self;
}

- (void)dealloc {
    [_horloge invalidate];
    [_mesures invalidate];
    if (_cacheTextures) CFRelease(_cacheTextures);
    if (_couleursSDR) CGColorSpaceRelease(_couleursSDR);
    if (_couleursHDR) CGColorSpaceRelease(_couleursHDR);
}

- (void)viderCacheTextures {
    if (!_cacheTextures) return;
    dispatch_async(_rendu, ^{
        CVMetalTextureCacheFlush(self->_cacheTextures, 0);
    });
}

- (void)ajusterEcran {
    UIScreen *ecran = _vue.window.screen ?: UIScreen.mainScreen;
    double maximum = MAX(1, ecran.maximumFramesPerSecond);
    double frequence = MIN(_imagesParSeconde, maximum);
    double preferee = AccioCadencePreferee(_imagesParSeconde, maximum, _vue.curseurLocalActif);
    if (_couche.contentsScale != ecran.scale) _couche.contentsScale = ecran.scale;
    CGSize taille = _couche.bounds.size, source = _vue.bureauVideoSize;
    CGSize pixels = CGSizeMake(AccioDimensionTexture(source.width, taille.width, ecran.scale),
                              AccioDimensionTexture(source.height, taille.height, ecran.scale));
    if (!CGSizeEqualToSize(_couche.drawableSize, pixels)) _couche.drawableSize = pixels;
    if (_horloge) {
        CAFrameRateRange plage = _horloge.preferredFrameRateRange;
        if (plage.minimum != frequence || plage.maximum != preferee || plage.preferred != preferee)
            _horloge.preferredFrameRateRange = CAFrameRateRangeMake(frequence, preferee, preferee);
    }
    [_verrou lock];
    if (_periodeEcran <= 0) _periodeEcran = 1.0 / frequence;
    _rappelsDoubles = preferee >= 2.0 * _imagesParSeconde;
    [_verrou unlock];
}

- (void)demarrer {
    NSAssert(NSThread.isMainThread, @"La présentation se démarre sur le fil principal.");
    [_verrou lock];
    if (_active) { [_verrou unlock]; return; }
    _active = YES;
    _suspendue = NO;
    [self reinitialiserMesures];
    _debutSession = _debutFenetre = _origineReception = CACurrentMediaTime();
    _debutSessionJournalMs = BureauDiagUptime() * 1000;
    [_verrou unlock];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(perdreActivite:)
        name:UIApplicationWillResignActiveNotification object:nil];
    _horloge = [CADisplayLink displayLinkWithTarget:self selector:@selector(rafraichir:)];
    [self ajusterEcran];
    [_horloge addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    __weak AccioPresentationVideo *faible = self;
    _mesures = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [faible publierMesures];
    }];
    [NSRunLoop.mainRunLoop addTimer:_mesures forMode:NSRunLoopCommonModes];
    BureauDiagEvent(@"renderer", @{@"path":@"vt_metal_ci", @"clock":@"CADisplayLink",
        @"texture_cache_status":_etatCache ?: (id)NSNull.null,
        @"metric":TARGET_OS_SIMULATOR ? @"unavailable_simulator" : @"presentedTime",
        @"schema":@3, @"drawable_count":@(_couche.maximumDrawableCount)});
}

// CADisplayLink garde seul la cadence. Ce lien passif n’ajoute ni boucle
// d’animation ni distribution d’événements. UIKit décide de la composition.
- (void)appliquerMode:(AccioModePresentation)mode {
    NSAssert(NSThread.isMainThread, @"La présentation UIKit se règle sur le fil principal.");
    if (@available(iOS 18.0, *)) {
        if (_mode == mode) return;
        if (mode == AccioPresentationImmediate) {
            AccioVueFlux *vue = _vue;
            if (!vue.window) return;
            UIUpdateLink *lien = [UIUpdateLink updateLinkForView:vue];
            lien.wantsImmediatePresentation = YES;
            lien.enabled = YES;
            self.lienUIKit = lien;
        } else {
            self.lienUIKit.enabled = NO;
            self.lienUIKit = nil;
        }
        _mode = mode;
    }
}

- (void)perdreActivite:(NSNotification *)notification {
    (void)notification;
    [self appliquerMode:AccioPresentationStandard];
    [_verrou lock];
    AccioAnnulerTour(&_tour);
    _coutsRendu = (AccioCoutsRendu){0};
    _dernierRappelInvisible = CACurrentMediaTime();
    _numeroChoisi = 0;
    [_verrou unlock];
    [self viderCacheTextures];
}

- (void)arreter {
    NSAssert(NSThread.isMainThread, @"La présentation s'arrête sur le fil principal.");
    [self publierMesures];
    [self appliquerMode:AccioPresentationStandard];
    [_verrou lock];
    _active = NO;
    AccioAnnulerTour(&_tour);
    _precedente = nil;
    _attente = nil;
    _affichee = nil;
    [_verrou unlock];
    [self viderCacheTextures];
    [_horloge invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationWillResignActiveNotification object:nil];
    _horloge = nil;
    [_mesures invalidate];
    _mesures = nil;
    [_couche removeFromSuperlayer];
}

- (void)suspendre:(BOOL)suspendre {
    NSAssert(NSThread.isMainThread, @"La suspension se fait sur le fil principal.");
    [_verrou lock];
    BOOL changement = _suspendue != suspendre;
    [_verrou unlock];
    if (!changement) return;
    if (suspendre) {
        [self publierMesures];
        [self appliquerMode:AccioPresentationStandard];
    }
    [_verrou lock];
    _suspendue = suspendre;
    AccioAnnulerTour(&_tour);
    _coutsRendu = (AccioCoutsRendu){0};
    if (suspendre) _generation = UINT64_MAX; // Les callbacks GPU précédents ne peuvent lever le masque.
    _derniereReception = 0;
    _dernierReassemblageNs = 0;
    _premiereConfirmee = NO;
    _precedente = nil;
    _numeroChoisi = 0;
    _cibleChoisie = 0;
    _attente = nil;
    _dernierAffichage = _dernierDecodage = _decodageContinuDepuis = 0;
    _derniereAdmission = _admissibleDepuisAffichage = 0;
    _derniereCible = _periodeFenetre = 0;
    _debutFenetre = _origineReception = CACurrentMediaTime();
    [self reinitialiserMesures];
    _imageBloquee = NO;
    [_verrou unlock];
    _horloge.paused = suspendre;
    if (suspendre) [self viderCacheTextures];
    _mesures.fireDate = suspendre ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:1];
}

- (void)changerGeneration:(uint64_t)generation {
    [_verrou lock];
    if (!_suspendue) _generation = generation;
    AccioAnnulerTour(&_tour);
    _coutsRendu = (AccioCoutsRendu){0};
    if (_attente) ++_abandonFile;
    if (_precedente) ++_abandonFile;
    _precedente = nil;
    _numeroChoisi = 0;
    _cibleChoisie = 0;
    _attente = nil;
    _dernierNumero = 0;
    _decodageContinuDepuis = _dernierDecodage = 0;
    _derniereAdmission = _admissibleDepuisAffichage = 0;
    _erreurSignalee = NO;
    [_verrou unlock];
    [self viderCacheTextures];
}

- (void)noterReception:(CFTimeInterval)maintenant octets:(size_t)octets attenteMs:(double)age
       reassemblageNs:(uint64_t)reassemblage
               attente:(uint32_t)pending ptsEgaux:(BOOL)egal ptsRecule:(BOOL)recule {
    BureauDiagReception();
    [_verrou lock];
    if (_active && !_suspendue) {
        ++_recues;
        _octets += octets;
        double ecart = AccioIntervalleReassemblageMs(_dernierReassemblageNs, reassemblage);
        _dernierReassemblageNs = reassemblage;
        if (isfinite(ecart)) {
            ++_intervallesReseau;
            double nominal = 1000.0 / _imagesParSeconde;
            if (ecart > 1.5 * nominal) {
                ++_retardsReseau;
                _excesReseauMs += ecart - nominal;
            }
        }
        if (isfinite(ecart) && (!isfinite(_ecartReassemblageMs) || ecart > _ecartReassemblageMs))
            _ecartReassemblageMs = ecart;
        if (_derniereReception > 0 && maintenant - _derniereReception > _ecartReception) {
            _ecartReception = maintenant - _derniereReception;
            _finEcartMs = (maintenant - _debutSession) * 1000;
            _ageApresEcartMs = age;
        }
        _derniereReception = maintenant;
        AccioMesurerDuree(&_ageAU, age);
        _attenteAUMax = MAX(_attenteAUMax, pending);
        _ptsEgaux += egal;
        _ptsRecule += recule;
    }
    [_verrou unlock];
}

- (void)noterDiagnosticNatif:(NSDictionary *)mesures {
    NSMutableDictionary *natif = [NSMutableDictionary dictionary];
    for (NSString *cle in mesures) {
        id valeur = mesures[cle];
        if ([cle hasPrefix:@"native_"] &&
            ([valeur isKindOfClass:NSNumber.class] || valeur == NSNull.null)) natif[cle] = valeur;
    }
    [_verrou lock];
    _diagnosticNatif = [natif copy];
    _dernierDiagnosticNatif = CACurrentMediaTime();
    [_verrou unlock];
}

- (void)noterDecodage:(CFTimeInterval)maintenant reception:(CFTimeInterval)reception {
    BureauDiagDecodage();
    [_verrou lock];
    if (_active && !_suspendue) {
        ++_decodees;
        if (!_decodageContinuDepuis || maintenant - _dernierDecodage > MAX(.25, 4.0 / _imagesParSeconde))
            _decodageContinuDepuis = maintenant;
        _dernierDecodage = maintenant;
        if (reception > 0) AccioMesurerDuree(&_dureeDecodage, (maintenant - reception) * 1000);
    }
    [_verrou unlock];
}

- (void)noterAbandonDecodage {
    [_verrou lock];
    if (_active && !_suspendue) ++_abandonVT;
    [_verrou unlock];
}

- (void)noterAttenteDecodeur:(double)millisecondes {
    [_verrou lock];
    if (_active && !_suspendue) AccioMesurerDuree(&_attenteDecodeur, millisecondes);
    [_verrou unlock];
}

- (void)noterErreurDecodage {
    [_verrou lock];
    if (_active && !_suspendue) ++_erreursVT;
    [_verrou unlock];
}

- (void)noterReferenceManquante {
    [_verrou lock];
    if (_active && !_suspendue) ++_referencesManquantes;
    [_verrou unlock];
}

- (void)noterAttenteRecuperation {
    [_verrou lock];
    if (_active && !_suspendue) ++_retenues;
    [_verrou unlock];
}

// Sous le verrou de présentation. Une seule réservation, y compris si le
// prochain rappel est arrivé pendant la soumission de l’image précédente.
- (AccioDepartRendu)reserverAttenteA:(CFTimeInterval)instant {
    if (!_attente || _erreurSignalee || _tour.libre <= 0) return AccioAuRappel;
    AccioEtatFile file = _attente->file;
    double cout = AccioBudgetRendu(_coutsRendu, file, _rappelsDoubles);
    if (!AccioArriveeEntreRappels(&_tour, instant, cout)) return AccioAuRappel;
    ++_demandesAnticipees;
    if (file != AccioFileRafale) return AccioEntreRappels;
    ++_rafalesDemandees;
    return AccioRepriseRafale;
}

- (void)presenterPixels:(CVPixelBufferRef)pixels numero:(uint64_t)numero pts:(uint64_t)pts
             reception:(CFTimeInterval)reception decodage:(CFTimeInterval)decodage
            generation:(uint64_t)generation file:(AccioEtatFile)file ageMs:(double)ageMs {
    if (!pixels) return;
    AccioPixelsVideo *image = [AccioPixelsVideo new];
    image->pixels = CVPixelBufferRetain(pixels);
    image->numero = numero;
    image->pts = pts;
    image->reception = reception;
    image->decodage = decodage;
    image->generation = generation;
    image->file = file;
    image->ageAuRetraitMs = ageMs;
    AccioDepartRendu depart = AccioAuRappel;
    [_verrou lock];
    if (_active && !_suspendue && generation == _generation) {
        ++_entrees;
        if (numero < _dernierNumero) {
            ++_abandonFile; // Un callback tardif ne peut remplacer des pixels plus récents.
        } else {
            CFTimeInterval disponible = CACurrentMediaTime();
            image->disponible = _attente ? _attente->disponible : disponible;
            // Une image reportée cède immédiatement sa place à toute nouvelle
            // arrivée. Ne jamais enchaîner des reports à débit soutenu.
            if (_precedente) {
                ++_abandonFile;
                _precedente = nil;
            }
            if (_attente) {
                if (_premiereConfirmee && !_attente->reportee &&
                    _attente->file == AccioFileDirecte && file == AccioFileDirecte) {
                    _precedente = _attente;
                } else {
                    if (_attente->reportee) ++_reportsRemplaces;
                    ++_abandonFile;
                }
            }
            _attente = image;
            _dernierNumero = numero;
            _derniereAdmission = disponible;
            if (!_admissibleDepuisAffichage) _admissibleDepuisAffichage = disponible;
            depart = [self reserverAttenteA:disponible];
        }
    }
    [_verrou unlock];
    if (depart != AccioAuRappel) [self lancerRendu:generation depart:depart];
}

- (void)signalerEchec:(NSError *)erreur generation:(uint64_t)generation {
    [_verrou lock];
    BOOL signaler = _active && !_erreurSignalee && generation == _generation;
    if (signaler) _erreurSignalee = YES;
    [_verrou unlock];
    if (!signaler) return;
    __weak AccioPresentationVideo *faible = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        AccioPresentationVideo *fort = faible;
        if (!fort) return;
        [fort->_verrou lock];
        BOOL active = fort->_active && generation == fort->_generation;
        [fort->_verrou unlock];
        if (active && fort.echec) fort.echec(erreur);
    });
}

// Le changement de format vaut pour la prochaine texture. Conserver les pixels jusque-là.
- (BOOL)couleursCompatibles:(AccioPixelsVideo *)image appliquer:(BOOL)appliquer {
    CFTypeRef transfert = CVBufferGetAttachment(image->pixels, kCVImageBufferTransferFunctionKey, NULL);
    NSString *nom = transfert && CFGetTypeID(transfert) == CFStringGetTypeID() ? (__bridge NSString *)transfert : nil;
    BOOL pq = [nom isEqualToString:(__bridge NSString *)kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ];
    BOOL hlg = [nom isEqualToString:(__bridge NSString *)kCVImageBufferTransferFunction_ITU_R_2100_HLG];
    BOOL hdr = pq || hlg; // Dix bits SDR ne sont pas du HDR.
    CFTypeRef m = CVBufferGetAttachment(image->pixels, kCVImageBufferMasteringDisplayColorVolumeKey, NULL);
    CFTypeRef l = CVBufferGetAttachment(image->pixels, kCVImageBufferContentLightLevelInfoKey, NULL);
    NSData *maitrise = m && CFGetTypeID(m) == CFDataGetTypeID() ? (__bridge NSData *)m : nil;
    NSData *lumiere = l && CFGetTypeID(l) == CFDataGetTypeID() ? (__bridge NSData *)l : nil;
    BOOL changement = hdr != _sortieHDR || (hdr && (!AccioObjetsEgaux(nom, _transfert) ||
        !AccioObjetsEgaux(maitrise, _maitrise) || !AccioObjetsEgaux(lumiere, _lumiere)));
    if (!changement) return YES;
    if (!appliquer) return NO;
    NSAssert(NSThread.isMainThread, @"Le format de la couche se règle sur le fil principal.");
    if (hdr && ![AccioPresentationVideo hdrDisponible]) {
        [self signalerEchec:AccioErreurPresentation(2, @"L'affichage HDR n'est pas disponible.", nil)
                 generation:image->generation];
        return NO;
    }
    if ((maitrise && maitrise.length != 24) || (lumiere && lumiere.length != 4)) {
        [self signalerEchec:AccioErreurPresentation(3, @"Les informations de couleur de l'image sont invalides.", nil)
                 generation:image->generation];
        return NO;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _couche.pixelFormat = hdr ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
    _couche.colorspace = hdr ? _couleursHDR : _couleursSDR;
    _couche.wantsExtendedDynamicRangeContent = hdr;
    // Convention de sortie de l'exemple vidéo EDR Apple : 1.0 = 100 nits.
    // Le tone mapper reçoit les SEI du flux, jamais un pic de mastering inventé.
    // La correspondance PQ/HLG et la luminance restent à vérifier sur mire physique.
    _couche.EDRMetadata = pq ? [CAEDRMetadata HDR10MetadataWithDisplayInfo:maitrise
        contentInfo:lumiere opticalOutputScale:100] : (hlg ? [CAEDRMetadata HLGMetadata] : nil);
    [CATransaction commit];
    _sortieHDR = hdr;
    _transfert = [nom copy];
    _maitrise = [maitrise copy];
    _lumiere = [lumiere copy];
    BureauDiagEvent(@"display_color", @{@"hdr":@(hdr), @"pq":@(pq), @"hlg":@(hlg),
        @"mdcv":@(maitrise.length), @"clli":@(lumiere.length)});
    return NO;
}

- (void)remettreEnAttente:(AccioPixelsVideo *)image {
    [_verrou lock];
    if (_active && !_suspendue && image->generation == _generation) {
        if (!_attente) _attente = image;
        else {
            _attente->disponible = MIN(_attente->disponible, image->disponible);
            ++_abandonFile;
        }
    }
    [_verrou unlock];
}

- (void)rafraichir:(CADisplayLink *)lien {
    BureauDiagEtape(BureauEcran);
    if (@available(iOS 18.0, *)) {
        UIUpdateInfo *info = [self.lienUIKit currentUpdateInfo];
        if (info) {
            ++_infosUIKit;
            if (info.immediatePresentationExpected) ++_immediatesPrevues;
        }
    }
    [self preparerRendu:lien.targetTimestamp];
    BureauDiagEtape(BureauHorsRendu);
}

- (void)preparerRendu:(CFTimeInterval)cible {
    BOOL visible = _vue.window && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    BureauDiagEtape(BureauSelection);
    [_verrou lock];
    _tour.libre = 0;
    if (!_active || _suspendue || _erreurSignalee) { [_verrou unlock]; return; }
    ++_rappelsEcran;
    CFTimeInterval intervalle = cible - _derniereCible;
    if (_derniereCible > 0 && intervalle > 0 && intervalle < 1) {
        // Cadence de la cible reçue, pas fréquence physique garantie de la dalle.
        // Conserver une ancienne période minimale traiterait un passage 120→60 Hz
        // décidé par le système comme une série de fausses échéances manquées.
        _periodeEcran = _periodeFenetre = intervalle;
    }
    _derniereCible = cible;
    if (!visible) {
        AccioAnnulerTour(&_tour);
        _coutsRendu = (AccioCoutsRendu){0};
        _dernierRappelInvisible = CACurrentMediaTime();
        ++_rappelsInvisibles;
        _numeroChoisi = 0;
        [_verrou unlock];
        return;
    }
    if (_tour.occupe) {
        ++_rappelsOccupes;
        AccioDemanderSurface(&_tour, cible);
        [_verrou unlock];
        return;
    }
    [_verrou unlock];
    // L'écran, les propriétés de la couche et les transitions HDR restent sur
    // le fil principal, uniquement entre deux travaux de rendu.
    [self ajusterEcran];
    // Ouvrir le créneau seulement après la mise à jour de la couche.
    // Le décodeur ne peut alors ni devancer cette mise à jour ni perdre
    // une image arrivée pendant celle-ci. Le premier rendu configure la couleur.
    [_verrou lock];
    AccioPixelsVideo *candidate = _attente;
    if (!candidate && _active && !_suspendue && !_erreurSignalee &&
        _premiereConfirmee && _numeroChoisi && cible > _tour.cible) {
        _tour.libre = cible;
    }
    [_verrou unlock];
    if (!candidate || ![self couleursCompatibles:candidate appliquer:YES]) return;
    uint64_t generation = candidate->generation;
    [_verrou lock];
    BOOL lancer = _active && !_suspendue && generation == _generation && !_erreurSignalee &&
        AccioDemanderSurface(&_tour, cible);
    [_verrou unlock];
    if (lancer) [self lancerRendu:generation depart:AccioAuRappel];
}

- (void)lancerRendu:(uint64_t)generation depart:(AccioDepartRendu)depart {
    CFTimeInterval demande = CACurrentMediaTime();
    dispatch_async(_rendu, ^{
        CFTimeInterval soumise;
        @autoreleasepool {
            soumise = [self rendreGeneration:generation demande:demande depart:depart];
        }
        AccioDepartRendu suite = AccioAuRappel;
        [self->_verrou lock];
        CFTimeInterval maintenant = CACurrentMediaTime();
        if (AccioCloreTour(&self->_tour, soumise, maintenant)) {
            ++self->_creneauxRendus;
            suite = [self reserverAttenteA:maintenant];
            if (suite != AccioAuRappel) ++self->_reprisesDirectes;
        }
        [self->_verrou unlock];
        if (suite != AccioAuRappel) [self lancerRendu:generation depart:suite];
    });
}

// Ni le décodeur ni le fil des gestes n'attendent Metal. La texture ne
// traverse aucune file. Choisir les pixels après l'attente, puis soumettre
// directement ici, sans second passage sur le fil principal.
- (CFTimeInterval)rendreGeneration:(uint64_t)generation demande:(CFTimeInterval)demande depart:(AccioDepartRendu)depart {
    [_verrou lock];
    BOOL valide = AccioSurfaceValide(_tour, generation, _generation);
    [_verrou unlock];
    if (!valide) return 0;
    id<CAMetalDrawable> drawable = [_couche nextDrawable];
    CFTimeInterval pret = CACurrentMediaTime();
    [_verrou lock];
    if (!AccioSurfaceValide(_tour, generation, _generation) || _erreurSignalee || !_attente) {
        [_verrou unlock];
        return 0;
    }
    AccioMesurerDuree(&_attenteSurface, (pret - demande) * 1000);
    if (pret - demande > _periodeEcran) ++_attentesLongues;
    if (!drawable) {
        [_verrou unlock];
        [self signalerEchec:AccioErreurPresentation(4, @"Aucune surface vidéo disponible.", nil)
                 generation:generation];
        return 0;
    }
    CFTimeInterval cible = _tour.cible;
    double periode = MAX(1.0 / _imagesParSeconde, _periodeEcran);
    AccioPixelsVideo *image = _attente;
    if (_precedente && AccioDeuxImagesFraiches(_numeroChoisi, _precedente->numero, image->numero,
            CACurrentMediaTime() - _precedente->decodage, cible - _cibleChoisie, 1.0 / _imagesParSeconde)) {
        image = _precedente;
        _attente->reportee = YES;
        _attente->disponible = _derniereAdmission;
        ++_reports;
    } else {
        if (_precedente) ++_abandonFile;
        _attente = nil;
    }
    _precedente = nil;
    if (image) {
        _numeroChoisi = image->numero;
        _cibleChoisie = cible;
    }
    [_verrou unlock];
    if (![self couleursCompatibles:image appliquer:NO]) { [self remettreEnAttente:image]; return 0; }
    image->depart = depart;
    CFTimeInterval debut = CACurrentMediaTime();
    id<MTLCommandBuffer> commande = [_commandes commandBuffer];
    if (!commande) {
        [self signalerEchec:AccioErreurPresentation(4, @"Une image n'a pas pu être préparée.", nil)
                 generation:image->generation];
        return 0;
    }
    CIImage *contenu = [CIImage imageWithCVPixelBuffer:image->pixels];
    CGRect propre = CGRectIntersection(contenu.extent, CVImageBufferGetCleanRect(image->pixels));
    if (CGRectIsEmpty(propre) || CGRectIsInfinite(propre)) propre = contenu.extent;
    if (CGRectIsEmpty(propre) || CGRectIsInfinite(propre)) {
        [self signalerEchec:AccioErreurPresentation(5, @"Les dimensions de l'image sont invalides.", nil)
                 generation:image->generation];
        return 0;
    }
    if (!CGRectEqualToRect(propre, contenu.extent))
        contenu = [contenu imageByCroppingToRect:propre];
    if (!CGPointEqualToPoint(propre.origin, CGPointZero))
        contenu = [contenu imageByApplyingTransform:CGAffineTransformMakeTranslation(-propre.origin.x, -propre.origin.y)];
    CGSize taille = CGSizeMake(drawable.texture.width, drawable.texture.height);
    if (!CGSizeEqualToSize(taille, propre.size)) {
        contenu = [contenu imageByApplyingTransform:CGAffineTransformMakeScale(
            taille.width / propre.size.width, taille.height / propre.size.height)];
    }
    CIRenderDestination *destination = [[CIRenderDestination alloc]
        initWithMTLTexture:drawable.texture commandBuffer:commande];
    destination.colorSpace = _sortieHDR ? _couleursHDR : _couleursSDR;
    destination.alphaMode = CIRenderDestinationAlphaNone;
    NSError *erreur = nil;
    CIRenderTask *tache = [_contexte startTaskToRender:contenu fromRect:(CGRect){CGPointZero, taille}
        toDestination:destination atPoint:CGPointZero error:&erreur];
    if (!tache) {
        [self signalerEchec:AccioErreurPresentation(6, @"La conversion de l'image a échoué.", erreur)
                 generation:image->generation];
        return 0;
    }
#if !TARGET_OS_SIMULATOR
    CFTimeInterval coutCPU = CACurrentMediaTime() - debut;
#endif
    // CADisplayLink ne fournit qu'une cible de rafraîchissement. Mesurer
    // séparément les retards de soumission et l'instant réellement affiché.
    CFTimeInterval echeance = cible;
    [_verrou lock];
    valide = AccioSurfaceValide(_tour, generation, _generation) && !_erreurSignalee;
    [_verrou unlock];
    if (!valide) { [self remettreEnAttente:image]; return 0; }
    __weak AccioPresentationVideo *faible = self;
#if !TARGET_OS_SIMULATOR
    // Le simulateur ne fournit pas l’instant d’affichage. La fin de la
    // commande GPU ne prouve pas qu’une image a été présentée à l’écran.
    [drawable addPresentedHandler:^(id<MTLDrawable> affiche) {
        [faible presentationConfirmee:image a:affiche.presentedTime cible:cible
            echeance:echeance marge:coutCPU periode:periode];
    }];
#endif
    [commande addCompletedHandler:^(id<MTLCommandBuffer> fin) {
        // La capture retient image->pixels jusqu'au dernier accès GPU, même après arreter.
        AccioPresentationVideo *fort = faible;
        if (!fort) return;
        if (fin.status == MTLCommandBufferStatusError) {
            [fort signalerEchec:AccioErreurPresentation(7, @"L'affichage de l'image a échoué.", fin.error)
                     generation:image->generation];
        } else {
            BOOL gpuMesure = fin.GPUStartTime > 0 && fin.GPUEndTime >= fin.GPUStartTime;
            double gpu = gpuMesure ? fin.GPUEndTime - fin.GPUStartTime : 0;
            [fort->_verrou lock];
            if (fort->_active && !fort->_suspendue && image->generation == fort->_generation) {
                if (gpuMesure) AccioMesurerDuree(&fort->_dureeGPU, gpu * 1000);
                if (gpuMesure && fin.GPUStartTime >= image->soumission)
                    AccioMesurerDuree(&fort->_attenteGPU, (fin.GPUStartTime - image->soumission) * 1000);
                // Même base de temps Mach. Inclure l'attente de texture, la
                // conversion et le GPU. Sans mesure fiable, attendre le rappel.
                double cout = gpuMesure && fin.GPUStartTime >= demande ? fin.GPUEndTime - demande : 0;
                if (demande >= fort->_dernierRappelInvisible) {
                    AccioNoterCout(&fort->_coutsRendu, cout);
                    if (cout > 0) AccioMesurerDuree(&fort->_dureeRendu, cout * 1000);
                    if (gpuMesure && fin.GPUStartTime >= debut)
                        AccioMesurerDuree(&fort->_preparation, (fin.GPUEndTime - debut) * 1000);
                }
            }
            [fort->_verrou unlock];
        }
    }];
    // Core Image et la présentation partagent le même command buffer : aucune attente CPU.
    image->soumission = CACurrentMediaTime();
    [commande presentDrawable:drawable];
    [commande commit];
    if (echeance > 0 && CACurrentMediaTime() > echeance) {
        [_verrou lock];
        if (AccioSurfaceValide(_tour, generation, _generation)) ++_soumissionsTardives;
        [_verrou unlock];
    }
    return cible;
}

- (void)presentationConfirmee:(AccioPixelsVideo *)image a:(CFTimeInterval)instant
                        cible:(CFTimeInterval)cible echeance:(CFTimeInterval)echeance
                        marge:(double)marge periode:(double)periode {
    [_verrou lock];
    if (!_active || _suspendue || image->generation != _generation) { [_verrou unlock]; return; }
    double avance = (cible - image->soumission) * 1000;
    if (!isfinite(instant) || instant <= 0) {
        AccioMesurerDuree(&_avanceAbandon, avance);
        ++_abandonAffichage;
        if (image->depart != AccioAuRappel) ++_abandonsAnticipes;
        if (image->depart == AccioRepriseRafale) ++_rafalesAbandonnees;
        // Metal peut écarter le premier drawable pendant le retour au premier plan.
        // Le prochain rappel reprend ces pixels seulement tant qu’ils sont les plus
        // récents. Aucun décodage, aucune demande de clé ni file supplémentaire.
        if (AccioReprendrePremiereImage(image->numero, _dernierNumero, _premiereConfirmee, _attente != nil)) {
            _attente = image;
            ++_reprisesPresentation;
        }
        [_verrou unlock];
        return;
    }
    ++_presentees;
    if (image->depart != AccioAuRappel) ++_affichagesAnticipes;
    if (image->depart == AccioRepriseRafale) ++_rafalesAffichees;
    AccioMesurerDuree(&_avanceCible, avance);
    BureauDiagAffichage();
    if (image->decodage > 0) AccioMesurerDuree(&_avantSoumission, (image->soumission - image->decodage) * 1000);
    AccioMesurerDuree(&_apresSoumission, (instant - image->soumission) * 1000);
    BOOL premiere = !_premiereConfirmee;
    AccioMesurePresentation mesure = AccioEvaluerPresentation(instant, _dernierAffichage,
        cible, echeance, image->disponible, periode, marge);
    double ecart = mesure.ecart;
    // Comptage brut, y compris les silences en amont. Garder séparément
    // les accrocs imputables à une image déjà prête pour une échéance.
    if (ecart > 0) {
        ++_intervalles;
        if (ecart > 1.5 * periode) ++_intervallesLongs;
    }
    BOOL accroc = mesure.accroc;
    _ciblesValides += mesure.valide;
    _ciblesManquees += mesure.cibleManquee;
    _creneauxManques += mesure.creneauManque;
    _retardMaximum = MAX(_retardMaximum, mesure.retard * 1000);
    if (accroc) ++_accrocs;
    if (ecart > 0) _ecartMaximum = MAX(_ecartMaximum, ecart * 1000);
    if (instant > _dernierAffichage) {
        _dernierAffichage = instant;
        _affichee = image;
        _admissibleDepuisAffichage = image->numero >= _dernierNumero ? 0 :
            (_attente ? _attente->disponible : _derniereAdmission);
    }
    if (CACurrentMediaTime() - instant < 2) _imageBloquee = NO;
    if (image->decodage > 0) AccioMesurerDuree(&_dureeAffichage, (instant - image->decodage) * 1000);
    if (image->reception > 0) {
        double depuisRetrait = (instant - image->reception) * 1000;
        AccioMesurerDuree(&_dureeTotale, depuisRetrait);
        if (depuisRetrait >= 0)
            AccioMesurerDuree(&_depuisReassemblage, image->ageAuRetraitMs + depuisRetrait);
    }
    CFTimeInterval origine = _debutSession;
    double origineJournal = _debutSessionJournalMs;
    BOOL atypique = accroc || (image->reception > 0 && instant - image->reception > 2 * periode);
    [_verrou unlock];
    if (atypique) BureauDiagVideoFrame((AccioTraceVideo){
        .numero = image->numero, .pts = image->pts, .generation = image->generation,
        .session = origineJournal, .recue = image->reception > 0, .decodee = image->decodage > 0,
        .retrait = (image->reception - origine) * 1000, .decodage = (image->decodage - origine) * 1000,
        .soumission = (image->soumission - origine) * 1000, .affichage = (instant - origine) * 1000,
        .cible = (cible - origine) * 1000, .echeance = (echeance - origine) * 1000,
        .ecart = MAX(0, ecart * 1000), .disponible = (image->disponible - origine) * 1000,
        .marge = marge * 1000, .cibleManquee = mesure.cibleManquee, .creneauManque = mesure.creneauManque
    });
    if (premiere) {
        __weak AccioPresentationVideo *faible = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            AccioPresentationVideo *fort = faible;
            if (!fort) return;
            [fort->_verrou lock];
            BOOL active = fort->_active && !fort->_suspendue && image->generation == fort->_generation &&
                !fort->_premiereConfirmee;
            // Une suspension ou une nouvelle génération peut annuler le block main.
            // Ne consommer le premier affichage qu'une fois le callback réellement livrable.
            if (active) fort->_premiereConfirmee = YES;
            [fort->_verrou unlock];
            if (active && fort.premiereImage) fort.premiereImage();
        });
    }
}

- (void)publierMesures {
    BureauDiagEtape(BureauMesures);
    [self releverMesures];
    BureauDiagEtape(BureauHorsRendu);
}

- (void)releverMesures {
    CFTimeInterval maintenant = CACurrentMediaTime();
    UIScreen *ecran = _vue.window.screen ?: UIScreen.mainScreen;
    NSInteger maximum = ecran.maximumFramesPerSecond;
    CGSize surface = _couche.drawableSize;
    float preferee = _horloge.preferredFrameRateRange.preferred;
    BOOL visible = _vue.window && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    BOOL disponible = NO;
    if (@available(iOS 18.0, *)) disponible = YES;
    [_verrou lock];
    double dt = maintenant - _debutFenetre;
    if (!_active || _suspendue || dt < .05) { [_verrou unlock]; return; }
    double periode = MAX(1.0 / _imagesParSeconde, _periodeEcran);
    BOOL stagnation = !_presentees && _admissibleDepuisAffichage > 0 &&
        maintenant - _admissibleDepuisAffichage > 2 * periode;
    BOOL hitchValide = _ciblesValides > 0 || stagnation;
    // Un bureau immobile n'est pas une file bloquée. Conserver l'écart brut, mais ne
    // prolonger un intervalle sans présentation que si du contenu admissible attend.
    double referenceEcart = _dernierAffichage > 0 ? _dernierAffichage : _admissibleDepuisAffichage;
    double ecartCourant = _admissibleDepuisAffichage > 0 && referenceEcart > 0 ?
        (maintenant - referenceEcart) * 1000 : 0;
    double ecart = MAX(_ecartMaximum, ecartCourant);
    // Une stagnation non terminée est signalée dans chaque fenêtre concernée, même si
    // aucun callback Metal ne revient ; elle ne peut pas produire un faux zéro rassurant.
    uint64_t accrocs = _accrocs + (stagnation ? 1 : 0);
    // Une vraie absence de présentation, malgré deux secondes de sorties VT continues.
    // L'alerte conserve les preuves ; elle ne vide ni couche ni décodeur.
    double reference = _dernierAffichage > 0 ? _dernierAffichage : _decodageContinuDepuis;
    if (!visible) _dernierRappelInvisible = maintenant;
    reference = MAX(reference, _dernierRappelInvisible);
    BOOL bloque = !_imageBloquee && AccioAbsenceAffichage(visible, maintenant, reference,
        _decodageContinuDepuis, _dernierDecodage, periode);
    if (bloque) _imageBloquee = YES;
    AccioModePresentation suivant = _mode;
    if (disponible && visible && !_rappelsInvisibles && !_erreurSignalee && preferee > 0)
        suivant = AccioModeSuivant(_mode, 1000.0 / preferee, &_dureeRendu, &_preparation,
                                   &_apresSoumission, _abandonAffichage);
    NSMutableDictionary *mesures = [@{
        @"display_refresh_target":@YES,
        @"immediate_mode":disponible ? @(_mode) : (id)NSNull.null,
        @"immediate_info_ticks":@(_infosUIKit), @"immediate_expected_ticks":@(_immediatesPrevues),
        @"submit_to_disp_ms_mean":_apresSoumission.nombre ?
            @(_apresSoumission.somme / _apresSoumission.nombre) : (id)NSNull.null,
        @"texture_cache":@(_cacheTextures != NULL),
        @"surface_busy":@(_rappelsOccupes), @"surface_over_period":@(_attentesLongues),
        @"tick_reopened":@(_creneauxRendus), @"tick_resumed":@(_reprisesDirectes),
        @"mid_tick_start":@(_demandesAnticipees), @"mid_tick_disp":@(_affichagesAnticipes),
        @"mid_tick_drop":@(_abandonsAnticipes),
        @"burst_start":@(_rafalesDemandees), @"burst_disp":@(_rafalesAffichees),
        @"burst_drop":@(_rafalesAbandonnees),
        @"pull_to_disp_ms_mean":_dureeTotale.nombre ?
            @(_dureeTotale.somme / _dureeTotale.nombre) : (id)NSNull.null,
        @"assembled_to_disp_ms_mean":_depuisReassemblage.nombre ?
            @(_depuisReassemblage.somme / _depuisReassemblage.nombre) : (id)NSNull.null,
        @"drawable_w":@(surface.width), @"drawable_h":@(surface.height),
        @"submit_late":@(_soumissionsTardives), @"vt_error":@(_erreursVT),
        @"missing_ref_hold":@(_referencesManquantes), @"rx_video_kbps":@(_octets * .008 / dt),
        @"rx_gap_ms_max":_ecartReception > 0 ? @(_ecartReception * 1000) : (id)NSNull.null,
        @"rx_gap_end_ms":AccioValeurMesuree(_finEcartMs),
        @"rx_gap_age_ms":AccioValeurMesuree(_ageApresEcartMs),
        @"reassembly_gap_ms_max":AccioValeurMesuree(_ecartReassemblageMs),
        @"reassembly_intervals":@(_intervallesReseau), @"reassembly_long_intervals":@(_retardsReseau),
        @"reassembly_excess_ms":@(_excesReseauMs),
        @"first_present_requeued":@(_reprisesPresentation),
        @"rx_silence_ms":@((maintenant - (_derniereReception > 0 ? _derniereReception : _origineReception)) * 1000),
        @"dt":@(dt), @"rx":@(_recues), @"dec":@(_decodees), @"pres_in":@(_entrees),
        @"disp":@(_presentees), @"queue_drop":@(_abandonFile), @"vt_drop":@(_abandonVT),
        @"carry":@(_reports), @"carry_replaced":@(_reportsRemplaces), @"visible":@(visible),
        @"inactive_ticks":@(_rappelsInvisibles),
        @"disp_intervals":@(_intervalles), @"disp_long_intervals":@(_intervallesLongs),
        @"tick_preferred_hz":@(preferee),
        @"disp_drop":@(_abandonAffichage), @"recovery_hold":@(_retenues),
        @"rx_fps":@(_recues / dt), @"dec_fps":@(_decodees / dt), @"disp_fps":@(_presentees / dt),
        @"tick_hz":@(_rappelsEcran / dt), @"screen_max_hz":@(maximum),
        @"target_hz":@(_imagesParSeconde), @"display_hz":AccioValeurMesuree(_periodeFenetre > 0 ? 1 / _periodeFenetre : NAN),
        @"hitch_valid":@(hitchValide), @"disp_hitch":hitchValide ? @(accrocs / dt) : (id)NSNull.null,
        @"disp_gap_ms":ecart > 0 ? @(ecart) : (id)NSNull.null, @"picture_stuck":@(_imageBloquee),
        @"target_miss":@(_ciblesManquees), @"eligible_gap":@(_creneauxManques),
        @"target_late_max_ms":hitchValide ? @(_retardMaximum) : (id)NSNull.null,
        @"ready_stall":@(stagnation), @"pending":@(_attente != nil),
        @"generation":@(_generation), @"hdr":@(_sortieHDR),
        @"session_start_ms":@(_debutSessionJournalMs),
        @"au_pending_max":@(_attenteAUMax), @"pts_equal":@(_ptsEgaux), @"pts_back":@(_ptsRecule)
    } mutableCopy];
    AccioAjouterDistribution(mesures, @"surface_wait_ms", _attenteSurface);
    AccioAjouterDistribution(mesures, @"render_wall_ms", _dureeRendu);
    AccioAjouterDistribution(mesures, @"prepare_ms", _preparation);
    AccioAjouterDistribution(mesures, @"dec_to_submit_ms", _avantSoumission);
    AccioAjouterDistribution(mesures, @"submit_to_disp_ms", _apresSoumission);
    AccioAjouterDistribution(mesures, @"shown_lead_ms", _avanceCible);
    AccioAjouterDistribution(mesures, @"dropped_lead_ms", _avanceAbandon);
    AccioAjouterDistribution(mesures, @"decode_ms", _dureeDecodage);
    AccioAjouterDistribution(mesures, @"dec_to_disp_ms", _dureeAffichage);
    AccioAjouterDistribution(mesures, @"pull_to_disp_ms", _dureeTotale);
    AccioAjouterDistribution(mesures, @"assembled_to_disp_ms", _depuisReassemblage);
    AccioAjouterDistribution(mesures, @"gpu_ms", _dureeGPU);
    AccioAjouterDistribution(mesures, @"gpu_queue_ms", _attenteGPU);
    AccioAjouterDistribution(mesures, @"au_age_ms", _ageAU);
    AccioAjouterDistribution(mesures, @"vt_wait_ms", _attenteDecodeur);
    [mesures addEntriesFromDictionary:_diagnosticNatif ?: @{}];
    mesures[@"native_age_ms"] = _dernierDiagnosticNatif > 0 ?
        @((maintenant - _dernierDiagnosticNatif) * 1000) : (id)NSNull.null;
    _debutFenetre = maintenant;
    [self reinitialiserMesures];
    [_verrou unlock];
    [self appliquerMode:suivant];
    BureauDiagVideoWindow(mesures);
    BureauDiagStat(@"rx_fps", [mesures[@"rx_fps"] doubleValue]);
    BureauDiagStat(@"dec_fps", [mesures[@"dec_fps"] doubleValue]);
    BureauDiagStat(@"disp_fps", [mesures[@"disp_fps"] doubleValue]);
    if (hitchValide) {
        BureauDiagStat(@"disp_hitch", accrocs / dt);
    }
    if (ecart > 0) BureauDiagStat(@"disp_gap_ms", ecart);
    if (bloque) BureauDiagAnomaly(@"picture_stuck", @"L'image n'a pas été présentée depuis deux secondes alors que son décodage continue.");
}

// Appel uniquement en tenant _verrou. Une fenêtre courte abandonnée à la suspension
// ne doit jamais être comptée dans la première seconde de reprise.
- (void)reinitialiserMesures {
    _recues = _decodees = _entrees = _presentees = 0;
    _intervalles = _intervallesLongs = 0;
    _intervallesReseau = _retardsReseau = 0;
    _excesReseauMs = 0;
    _reports = _reportsRemplaces = 0;
    _rappelsInvisibles = 0;
    _rappelsOccupes = _attentesLongues = 0;
    _creneauxRendus = _reprisesDirectes = 0;
    _attenteSurface = (AccioDistributionVideo){0};
    _dureeRendu = (AccioDistributionVideo){0};
    _preparation = (AccioDistributionVideo){0};
    _infosUIKit = _immediatesPrevues = 0;
    _depuisReassemblage = (AccioDistributionVideo){0};
    _rafalesDemandees = _rafalesAffichees = _rafalesAbandonnees = 0;
    _demandesAnticipees = _affichagesAnticipes = _abandonsAnticipes = 0;
    _avanceCible = _avanceAbandon = (AccioDistributionVideo){0};
    _abandonFile = _abandonVT = _abandonAffichage = _retenues = _rappelsEcran = _accrocs = 0;
    _ciblesValides = _ciblesManquees = _creneauxManques = _ptsEgaux = _ptsRecule = 0;
    _attenteAUMax = 0;
    _octets = _soumissionsTardives = _erreursVT = _referencesManquantes = 0;
    _ecartReception = 0;
    _ecartReassemblageMs = _finEcartMs = _ageApresEcartMs = NAN;
    _reprisesPresentation = 0;
    _ecartMaximum = _retardMaximum = 0;
    _periodeFenetre = 0;
    _dureeDecodage = _dureeAffichage = _dureeTotale = _dureeGPU = _attenteGPU = (AccioDistributionVideo){0};
    _avantSoumission = _apresSoumission = (AccioDistributionVideo){0};
    _ageAU = _attenteDecodeur = (AccioDistributionVideo){0};
}

- (UIImage *)imageAffichee {
    NSAssert(NSThread.isMainThread, @"La capture demandée se fait sur le fil principal.");
    [_verrou lock];
    AccioPixelsVideo *image = _affichee;
    [_verrou unlock];
    if (!image) return nil;
    // Lecture CPU UNIQUEMENT pour la capture diagnostique demandée. Le rapport est SDR.
    CIImage *contenu = [CIImage imageWithCVPixelBuffer:image->pixels
        options:@{kCIImageToneMapHDRtoSDR:@YES}];
    CGImageRef cg = [_contexte createCGImage:contenu fromRect:contenu.extent
        format:kCIFormatRGBA8 colorSpace:_couleursSDR];
    if (!cg) return nil;
    UIImage *resultat = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return resultat;
}

@end
