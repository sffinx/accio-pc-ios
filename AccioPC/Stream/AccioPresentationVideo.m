#import "AccioPresentationVideo.h"
#import "AccioVueFlux.h"
#import "AccioMesuresVideo.h"
#import "../Utility/BureauDiag.h"
@import CoreImage;
@import Metal;
@import QuartzCore;

// Ces pixels restent possédés jusqu'à la fin du travail GPU et du callback de présentation.
// Le pool de VideoToolbox ne peut donc pas réutiliser une surface encore en vol.
@interface AccioPixelsVideo : NSObject {
@public
    CVPixelBufferRef pixels;
    uint64_t numero, pts, generation;
    CFTimeInterval reception, decodage, disponible, soumission;
    BOOL creneauRepris;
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

@interface AccioPresentationVideo () <CAMetalDisplayLinkDelegate>
- (void)reprendreCreneau:(uint64_t)jeton;
- (void)dessinerImage:(AccioPixelsVideo *)image miseAJour:(CAMetalDisplayLinkUpdate *)update
              periode:(CFTimeInterval)periode reprise:(BOOL)reprise;
@end

@implementation AccioPresentationVideo {
    __weak AccioVueFlux *_vue;
    CAMetalLayer *_couche;
    CAMetalDisplayLink *_horloge;
    // Uniquement le drawable inutilisé du rappel courant. Aucune file de pixels en plus.
    CAMetalDisplayLinkUpdate *_creneau;
    uint64_t _jetonCreneau;
    CFTimeInterval _limiteCreneau, _coutSoumissionMax, _coutSoumissionPrecedent;
    uint64_t _reprisesSoumises, _reprisesAffichees, _reprisesTardives, _reprisesAbandonnees;
    NSTimer *_mesures;
    CIContext *_contexte;
    id<MTLCommandQueue> _commandes;
    CGColorSpaceRef _couleursSDR, _couleursHDR;
    int _imagesParSeconde;
    NSLock *_verrou;
    AccioPixelsVideo *_attente, *_affichee;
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
    _contexte = [CIContext contextWithMTLCommandQueue:_commandes options:@{
        kCIContextCacheIntermediates:@NO, kCIContextUseSoftwareRenderer:@NO,
        kCIContextName:@"AccioVideo"
    }];
    _couleursSDR = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    _couleursHDR = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearITUR_2020);
    if (!appareil || !_commandes || !_contexte || !_couleursSDR || !_couleursHDR) {
        if (erreur) *erreur = AccioErreurPresentation(1, @"L'affichage vidéo n'est pas disponible.", nil);
        return nil;
    }
    _vue = vue;
    _imagesParSeconde = MAX(1, imagesParSeconde);
    _verrou = [NSLock new];
    _couche = [CAMetalLayer layer];
    _couche.name = @"AccioVideo";
    _couche.device = appareil;
    _couche.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _couche.colorspace = _couleursSDR;
    _couche.framebufferOnly = NO; // Core Image encode ses conversions sur le GPU.
    _couche.maximumDrawableCount = 2;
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
    if (_couleursSDR) CGColorSpaceRelease(_couleursSDR);
    if (_couleursHDR) CGColorSpaceRelease(_couleursHDR);
}

- (void)ajusterEcran {
    UIScreen *ecran = _vue.window.screen ?: UIScreen.mainScreen;
    double maximum = MAX(1, ecran.maximumFramesPerSecond);
    double frequence = AccioCadenceAffichage(_imagesParSeconde, maximum, 0);
    double preferee = AccioCadenceAffichage(_imagesParSeconde, maximum, _vue.curseurLocalActif);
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
    _horloge = [[CAMetalDisplayLink alloc] initWithMetalLayer:_couche];
    _horloge.delegate = self;
    _horloge.preferredFrameLatency = 1;
    [self ajusterEcran];
    [_horloge addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    __weak AccioPresentationVideo *faible = self;
    _mesures = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [faible publierMesures];
    }];
    [NSRunLoop.mainRunLoop addTimer:_mesures forMode:NSRunLoopCommonModes];
    BureauDiagEvent(@"renderer", @{@"path":@"vt_metal_ci", @"clock":@"CAMetalDisplayLink", @"metric":@"presentedTime", @"schema":@2});
}

- (void)arreter {
    NSAssert(NSThread.isMainThread, @"La présentation s'arrête sur le fil principal.");
    [self publierMesures];
    [_verrou lock];
    _active = NO;
    _creneau = nil;
    _attente = nil;
    _affichee = nil;
    [_verrou unlock];
    [_horloge invalidate];
    _horloge.delegate = nil;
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
    if (suspendre) [self publierMesures];
    [_verrou lock];
    _suspendue = suspendre;
    _creneau = nil;
    if (suspendre) _generation = UINT64_MAX; // Les callbacks GPU précédents ne peuvent lever le masque.
    _derniereReception = 0;
    _dernierReassemblageNs = 0;
    _premiereConfirmee = NO;
    _attente = nil;
    _dernierAffichage = _dernierDecodage = _decodageContinuDepuis = 0;
    _derniereAdmission = _admissibleDepuisAffichage = 0;
    _derniereCible = _periodeFenetre = 0;
    _debutFenetre = _origineReception = CACurrentMediaTime();
    [self reinitialiserMesures];
    _imageBloquee = NO;
    [_verrou unlock];
    _horloge.paused = suspendre;
    _mesures.fireDate = suspendre ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:1];
}

- (void)changerGeneration:(uint64_t)generation {
    [_verrou lock];
    if (!_suspendue) _generation = generation;
    _creneau = nil;
    if (_attente) ++_abandonFile;
    _attente = nil;
    _dernierNumero = 0;
    _decodageContinuDepuis = _dernierDecodage = 0;
    _derniereAdmission = _admissibleDepuisAffichage = 0;
    _erreurSignalee = NO;
    [_verrou unlock];
}

- (void)noterReception:(CFTimeInterval)maintenant octets:(size_t)octets attenteMs:(double)age
       reassemblageNs:(uint64_t)reassemblage
               attente:(uint32_t)pending ptsEgaux:(BOOL)egal ptsRecule:(BOOL)recule {
    [_verrou lock];
    if (_active && !_suspendue) {
        ++_recues;
        _octets += octets;
        double ecart = AccioIntervalleReassemblageMs(_dernierReassemblageNs, reassemblage);
        _dernierReassemblageNs = reassemblage;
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

- (void)presenterPixels:(CVPixelBufferRef)pixels numero:(uint64_t)numero pts:(uint64_t)pts
             reception:(CFTimeInterval)reception decodage:(CFTimeInterval)decodage
            generation:(uint64_t)generation {
    if (!pixels) return;
    AccioPixelsVideo *image = [AccioPixelsVideo new];
    image->pixels = CVPixelBufferRetain(pixels);
    image->numero = numero;
    image->pts = pts;
    image->reception = reception;
    image->decodage = decodage;
    image->generation = generation;
    uint64_t jeton = 0;
    [_verrou lock];
    if (_active && !_suspendue && generation == _generation) {
        ++_entrees;
        if (numero < _dernierNumero) {
            ++_abandonFile; // Un callback tardif ne peut remplacer des pixels plus récents.
        } else {
            CFTimeInterval disponible = CACurrentMediaTime();
            if (!_attente && _creneau && disponible < _limiteCreneau) jeton = _jetonCreneau;
            image->disponible = _attente ? _attente->disponible : disponible;
            if (_attente) ++_abandonFile;
            _attente = image;
            _dernierNumero = numero;
            _derniereAdmission = disponible;
            if (!_admissibleDepuisAffichage) _admissibleDepuisAffichage = disponible;
        }
    }
    [_verrou unlock];
    if (jeton) {
        // Ne pas retenir une image obsolète dans le bloc. La plus récente gagne.
        __weak AccioPresentationVideo *faible = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [faible reprendreCreneau:jeton]; });
    }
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
- (BOOL)configurerCouleurs:(AccioPixelsVideo *)image {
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

// Sur le fil principal, reprendre au plus une fois un créneau qui serait perdu.
// Un rappel suivant, une suspension ou un changement de décodeur l'annule.
- (void)reprendreCreneau:(uint64_t)jeton {
    [_verrou lock];
    if (!_creneau || !_attente || !_active || _suspendue || _erreurSignalee ||
        !AccioCreneauValide(jeton, _jetonCreneau, CACurrentMediaTime(), _limiteCreneau)) {
        [_verrou unlock];
        return;
    }
    CAMetalDisplayLinkUpdate *update = _creneau;
    _creneau = nil;
    AccioPixelsVideo *image = _attente;
    _attente = nil;
    double periode = MAX(1.0 / _imagesParSeconde, _periodeEcran);
    [_verrou unlock];
    [self dessinerImage:image miseAJour:update periode:periode reprise:YES];
}

- (void)metalDisplayLink:(CAMetalDisplayLink *)link needsUpdate:(CAMetalDisplayLinkUpdate *)update {
    (void)link;
    [self ajusterEcran];
    [_verrou lock];
    _creneau = nil;
    if (!_active || _suspendue || _erreurSignalee) { [_verrou unlock]; return; }
    ++_rappelsEcran;
    CFTimeInterval intervalle = update.targetPresentationTimestamp - _derniereCible;
    if (_derniereCible > 0 && intervalle > 0 && intervalle < 1) {
        // Cadence de la cible reçue, pas fréquence physique garantie de la dalle.
        // Conserver une ancienne période minimale traiterait un passage 120→60 Hz
        // décidé par le système comme une série de fausses échéances manquées.
        _periodeEcran = _periodeFenetre = intervalle;
    }
    _derniereCible = update.targetPresentationTimestamp;
    // Utiliser directement la surface fournie pour ce créneau. Une acquisition
    // séparée peut durer plus d’une période et bloquer le créneau suivant.
    double periode = MAX(1.0 / _imagesParSeconde, _periodeEcran);
    // Garder les pixels dans la même place tant que la vue n’est pas à l’écran.
    // Une alerte système ne doit pas entretenir des soumissions GPU invisibles.
    if (!_premiereConfirmee && _attente && (!_vue.window ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive)) {
        [_verrou unlock];
        return;
    }
    AccioPixelsVideo *image = _attente;
    _attente = nil;
    if (!image && _premiereConfirmee) {
        double maintenant = CACurrentMediaTime();
        _limiteCreneau = AccioLimiteCreneau(maintenant, update.targetTimestamp,
            MAX(_coutSoumissionMax, _coutSoumissionPrecedent));
        if (_limiteCreneau > 0) {
            _creneau = update;
            uint64_t jeton = ++_jetonCreneau;
            int64_t delai = (int64_t)((_limiteCreneau - maintenant) * NSEC_PER_SEC);
            __weak AccioPresentationVideo *faible = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delai), dispatch_get_main_queue(), ^{
                AccioPresentationVideo *fort = faible;
                if (!fort) return;
                [fort->_verrou lock];
                if (fort->_jetonCreneau == jeton) fort->_creneau = nil;
                [fort->_verrou unlock];
            });
        }
    }
    [_verrou unlock];
    if (image) [self dessinerImage:image miseAJour:update periode:periode reprise:NO];
}

- (void)dessinerImage:(AccioPixelsVideo *)image miseAJour:(CAMetalDisplayLinkUpdate *)update
              periode:(CFTimeInterval)periode reprise:(BOOL)reprise {
    if (![self configurerCouleurs:image]) { [self remettreEnAttente:image]; return; }
    CFTimeInterval debut = CACurrentMediaTime();
    id<CAMetalDrawable> drawable = update.drawable;
    id<MTLCommandBuffer> commande = [_commandes commandBuffer];
    if (!drawable || !commande) {
        [self signalerEchec:AccioErreurPresentation(4, @"Une image n'a pas pu être préparée.", nil)
                 generation:image->generation];
        return;
    }
    CIImage *contenu = [CIImage imageWithCVPixelBuffer:image->pixels];
    CGRect propre = CGRectIntersection(contenu.extent, CVImageBufferGetCleanRect(image->pixels));
    if (CGRectIsEmpty(propre) || CGRectIsInfinite(propre)) propre = contenu.extent;
    if (CGRectIsEmpty(propre) || CGRectIsInfinite(propre)) {
        [self signalerEchec:AccioErreurPresentation(5, @"Les dimensions de l'image sont invalides.", nil)
                 generation:image->generation];
        return;
    }
    contenu = [[contenu imageByCroppingToRect:propre] imageByApplyingTransform:
        CGAffineTransformMakeTranslation(-propre.origin.x, -propre.origin.y)];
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
        return;
    }
    CFTimeInterval coutCPU = CACurrentMediaTime() - debut;
    CFTimeInterval echeance = update.targetTimestamp;
    CFTimeInterval cible = update.targetPresentationTimestamp;
    __weak AccioPresentationVideo *faible = self;
    [drawable addPresentedHandler:^(id<MTLDrawable> affiche) {
        [faible presentationConfirmee:image a:affiche.presentedTime cible:cible
            echeance:echeance marge:coutCPU periode:periode];
    }];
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
            }
            [fort->_verrou unlock];
        }
    }];
    // Core Image et la présentation partagent le même command buffer : aucune attente CPU.
    image->creneauRepris = reprise;
    image->soumission = CACurrentMediaTime();
    [commande presentDrawable:drawable];
    [commande commit];
    CFTimeInterval finCPU = CACurrentMediaTime();
    _coutSoumissionMax = MAX(_coutSoumissionMax, finCPU - debut);
    if (reprise) ++_reprisesSoumises;
    if (echeance > 0 && finCPU > echeance) {
        ++_soumissionsTardives;
        if (reprise) ++_reprisesTardives;
    }
}

- (void)presentationConfirmee:(AccioPixelsVideo *)image a:(CFTimeInterval)instant
                        cible:(CFTimeInterval)cible echeance:(CFTimeInterval)echeance
                        marge:(double)marge periode:(double)periode {
    [_verrou lock];
    if (!_active || _suspendue || image->generation != _generation) { [_verrou unlock]; return; }
    if (!isfinite(instant) || instant <= 0) {
        ++_abandonAffichage;
        if (image->creneauRepris) ++_reprisesAbandonnees;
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
    if (image->creneauRepris) ++_reprisesAffichees;
    if (image->decodage > 0) AccioMesurerDuree(&_avantSoumission, (image->soumission - image->decodage) * 1000);
    AccioMesurerDuree(&_apresSoumission, (instant - image->soumission) * 1000);
    BOOL premiere = !_premiereConfirmee;
    AccioMesurePresentation mesure = AccioEvaluerPresentation(instant, _dernierAffichage,
        cible, echeance, image->disponible, periode, marge);
    double ecart = mesure.ecart;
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
    if (image->reception > 0) AccioMesurerDuree(&_dureeTotale, (instant - image->reception) * 1000);
    CFTimeInterval origine = _debutSession;
    double origineJournal = _debutSessionJournalMs;
    BOOL atypique = accroc || (image->reception > 0 && instant - image->reception > 2 * periode);
    [_verrou unlock];
    if (atypique) BureauDiagVideoFrame(@{
        @"n":@(image->numero), @"pts_ns":@(image->pts), @"generation":@(image->generation),
        @"session_start_ms":@(origineJournal),
        @"pull_ms":image->reception > 0 ? @((image->reception - origine) * 1000) : (id)NSNull.null,
        @"dec_ms":image->decodage > 0 ? @((image->decodage - origine) * 1000) : (id)NSNull.null,
        @"submit_ms":@((image->soumission - origine) * 1000),
        @"present_ms":@((instant - origine) * 1000), @"target_ms":@((cible - origine) * 1000),
        @"deadline_ms":@((echeance - origine) * 1000), @"gap_ms":@(MAX(0, ecart * 1000)),
        @"ready_ms":@((image->disponible - origine) * 1000), @"margin_ms":@(marge * 1000),
        @"target_miss":@(mesure.cibleManquee), @"eligible_gap":@(mesure.creneauManque)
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
    CFTimeInterval maintenant = CACurrentMediaTime();
    UIScreen *ecran = _vue.window.screen ?: UIScreen.mainScreen;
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
    BOOL bloque = !_imageBloquee && _decodageContinuDepuis > 0 && reference > 0 &&
        maintenant - reference >= 2 && _dernierDecodage - _decodageContinuDepuis >= 2 &&
        maintenant - _dernierDecodage < MAX(.25, 4 * periode);
    if (bloque) _imageBloquee = YES;
    NSMutableDictionary *mesures = [@{
        @"display_refresh_target":@NO,
        @"drawable_w":@(_couche.drawableSize.width), @"drawable_h":@(_couche.drawableSize.height),
        @"submit_late":@(_soumissionsTardives), @"vt_error":@(_erreursVT),
        @"slot_submit":@(_reprisesSoumises), @"slot_disp":@(_reprisesAffichees),
        @"slot_late":@(_reprisesTardives), @"slot_drop":@(_reprisesAbandonnees),
        @"missing_ref_hold":@(_referencesManquantes), @"rx_video_kbps":@(_octets * .008 / dt),
        @"rx_gap_ms_max":_ecartReception > 0 ? @(_ecartReception * 1000) : (id)NSNull.null,
        @"rx_gap_end_ms":AccioValeurMesuree(_finEcartMs),
        @"rx_gap_age_ms":AccioValeurMesuree(_ageApresEcartMs),
        @"reassembly_gap_ms_max":AccioValeurMesuree(_ecartReassemblageMs),
        @"first_present_requeued":@(_reprisesPresentation),
        @"rx_silence_ms":@((maintenant - (_derniereReception > 0 ? _derniereReception : _origineReception)) * 1000),
        @"dt":@(dt), @"rx":@(_recues), @"dec":@(_decodees), @"pres_in":@(_entrees),
        @"disp":@(_presentees), @"queue_drop":@(_abandonFile), @"vt_drop":@(_abandonVT),
        @"disp_drop":@(_abandonAffichage), @"recovery_hold":@(_retenues),
        @"rx_fps":@(_recues / dt), @"dec_fps":@(_decodees / dt), @"disp_fps":@(_presentees / dt),
        @"tick_hz":@(_rappelsEcran / dt), @"screen_max_hz":@(ecran.maximumFramesPerSecond),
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
    AccioAjouterDistribution(mesures, @"dec_to_submit_ms", _avantSoumission);
    AccioAjouterDistribution(mesures, @"submit_to_disp_ms", _apresSoumission);
    AccioAjouterDistribution(mesures, @"decode_ms", _dureeDecodage);
    AccioAjouterDistribution(mesures, @"dec_to_disp_ms", _dureeAffichage);
    AccioAjouterDistribution(mesures, @"pull_to_disp_ms", _dureeTotale);
    AccioAjouterDistribution(mesures, @"gpu_ms", _dureeGPU);
    AccioAjouterDistribution(mesures, @"au_age_ms", _ageAU);
    AccioAjouterDistribution(mesures, @"vt_wait_ms", _attenteDecodeur);
    [mesures addEntriesFromDictionary:_diagnosticNatif ?: @{}];
    mesures[@"native_age_ms"] = _dernierDiagnosticNatif > 0 ?
        @((maintenant - _dernierDiagnosticNatif) * 1000) : (id)NSNull.null;
    _debutFenetre = maintenant;
    [self reinitialiserMesures];
    [_verrou unlock];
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
    _abandonFile = _abandonVT = _abandonAffichage = _retenues = _rappelsEcran = _accrocs = 0;
    _ciblesValides = _ciblesManquees = _creneauxManques = _ptsEgaux = _ptsRecule = 0;
    _attenteAUMax = 0;
    _octets = _soumissionsTardives = _erreursVT = _referencesManquantes = 0;
    _ecartReception = 0;
    _ecartReassemblageMs = _finEcartMs = _ageApresEcartMs = NAN;
    _reprisesPresentation = 0;
    _coutSoumissionPrecedent = _coutSoumissionMax;
    _coutSoumissionMax = 0;
    _reprisesSoumises = _reprisesAffichees = _reprisesTardives = _reprisesAbandonnees = 0;
    _ecartMaximum = _retardMaximum = 0;
    _periodeFenetre = 0;
    _dureeDecodage = _dureeAffichage = _dureeTotale = _dureeGPU = (AccioDistributionVideo){0};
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
