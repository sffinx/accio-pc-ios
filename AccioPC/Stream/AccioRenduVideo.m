#include "../Compatibility/InstallationIdentity.h"
#import "../Stream/StreamInput.h"
#import "AccioRenduVideo.h"
#import <IOSurface/IOSurfaceRef.h>
#import "AccioConnexion.h"
#import "AccioAV1.h"
#import "../Utility/BureauDiag.h"
#import "AccioVueFlux.h"

#include <stdatomic.h>
@import UIKit;
@import CoreImage;

// H.264 and HEVC arrive in Annex B (00 00 01 before each unit); the decoder wants each unit
// preceded by its length on 4 bytes instead.
enum { AccioCodeDebut = 3, AccioTailleLongueur = 4 };

@implementation AccioRenduVideo {
    AccioVueFlux *_vue;
    id<AccioSessionDelegue> _delegue;
    float _proportions;
    BOOL _imageReguliere;
    AVSampleBufferDisplayLayer *_couche;
    CADisplayLink *_horloge;
    int _format;
    int _imagesParSeconde;
    NSMutableArray<NSData *> *_parametres;   // SPS, PPS and VPS of the coming full picture
    CMVideoFormatDescriptionRef _description;
    NSData *_maitrise;                        // HDR mastering display colour volume
    NSData *_lumiere;                         // HDR content light level
    // Accio PC: back from the background, the picture restarts from a fresh layer
    BOOL bureauResetPending;
    // In the background iOS pauses the decoder on purpose: no anomaly to report then
    atomic_bool _enArrierePlan;
    PunktfunkConnection *_nativeConnection;
    uint64_t _nativePtsOrigin;
    uint64_t _dernierePts;
    BOOL _nativeHasShownPts;
    BOOL _nativeHasPts;
    atomic_int _nativeStatus;
    atomic_bool _nativeHdr;
    atomic_bool _nativeShown;
    PunktfunkHostTiming _nativeTiming[64];
    unsigned _nativeTimingCount;
    unsigned _nativeTimingNext;
    // Accio PC: watch over the picture on screen (main thread)
    NSUInteger _enfilees;            // pictures handed to the decoder
    NSUInteger _enfileesAuChangement;
    uint32_t _surfaceVue;            // picture on screen (its IOSurface)
    CFTimeInterval _surfaceDepuis;
    CFTimeInterval _surfaceVerifieeA;
    BOOL _cleAttendue;               // a full picture was asked for; its cause is noted once
    NSString *_causeCle;             // why the last picture asked for one
    // Rhythm of the pictures actually shown (main thread)
    uint32_t _rythmeSurface;
    CFTimeInterval _rythmeChangement;
    CFTimeInterval _rythmeDebut;
    NSUInteger _rythmeEnfilees;
    unsigned _rythmeAffichees;
    unsigned _rythmeAccrocs;
    double _rythmeEcartMax;
}

// The renderer on screen, for the capture of a report (secousse)
static __weak AccioRenduVideo *AccioRenduActif;

+ (UIImage *)imageAffichee {
    AccioRenduVideo *rendu = AccioRenduActif;
    if (rendu == nil) return nil;
    AVSampleBufferDisplayLayer *couche = rendu->_couche;
    if (couche == nil || couche.hidden) return nil;
    CVPixelBufferRef pixels = NULL;
    if (@available(iOS 17.4, *)) {
        pixels = [couche.sampleBufferRenderer copyDisplayedPixelBuffer];
    }
    if (pixels == NULL) return nil;
    CIImage *image = [CIImage imageWithCVPixelBuffer:pixels];
    CVPixelBufferRelease(pixels);
    CGImageRef cg = [[CIContext contextWithOptions:nil] createCGImage:image fromRect:image.extent];
    if (cg == NULL) return nil;
    UIImage *resultat = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return resultat;
}

- (instancetype)initAvecVue:(AccioVueFlux *)vue delegue:(id<AccioSessionDelegue>)delegue
                 proportions:(float)proportions imageReguliere:(BOOL)imageReguliere {
    self = [super init];
    if (self) {
        _vue = vue;
        _delegue = delegue;
        _proportions = proportions;
        _imageReguliere = imageReguliere;
        _parametres = [NSMutableArray array];
        [self nouvelleCouche];
    }
    return self;
}

- (void)dealloc {
    [self oublierDescription];
}

- (void)oublierDescription {
    if (_description) CFRelease(_description);
    _description = NULL;
}

// A fresh layer, hidden until the next full picture so the loading screen stays visible.
// Its size keeps the PC's proportions itself: the aspect gravity would follow the pixel aspect
// written in the bitstream, and the touch positions computed by AccioVueFlux would drift.
- (void)nouvelleCouche {
    AVSampleBufferDisplayLayer *couche = [AVSampleBufferDisplayLayer new];
    couche.backgroundColor = UIColor.blackColor.CGColor;
    CGRect cadre = _vue.bounds;
    CGSize taille = cadre.size;
    if (taille.width > taille.height * _proportions) {
        taille.width = taille.height * _proportions;
    } else {
        taille.height = taille.width / _proportions;
    }
    couche.bounds = (CGRect){CGPointZero, taille};
    couche.position = CGPointMake(CGRectGetMidX(cadre), CGRectGetMidY(cadre));
    couche.videoGravity = AVLayerVideoGravityResize;
    couche.hidden = YES;
    if (_couche) {
        [_vue.layer replaceSublayer:_couche with:couche];
    } else {
        [_vue.layer addSublayer:couche];
    }
    _couche = couche;
    [self oublierDescription];
    // The view fits its layers to the picture area (edges, zoom): a layer made again on the way
    // back from the background kept the plain fit above and spilled over the bottom of the screen.
    if (NSThread.isMainThread) {
        [_vue setNeedsLayout];
        [_vue layoutIfNeeded];
    }
}

// A full picture under 0.2 bit per pixel shows blurred until the next ones refine it (12/2026:
// 52 Ko for 2442 × 1230, the encoder kept it to the size of one ordinary picture)
- (void)bureauVerifierImageComplete:(int)octets {
    if (!_description) return;
    CMVideoDimensions d = CMVideoFormatDescriptionGetDimensions(_description);
    double pixels = (double)d.width * d.height;
    if (pixels < 1) return;
    double bpp = octets * 8.0 / pixels;
    // Une image complète légère est voulue : le PC la garde petite pour ne pas saccader, puis
    // l'affine en moins d'une seconde. Mesurée seulement, ce n'est pas une erreur.
    BureauDiagStat(@"key_kb", octets / 1024.0);
    BureauDiagStat(@"key_bpp", bpp);
}

- (void)preparerFormat:(int)format imagesParSeconde:(int)imagesParSeconde {
    _format = format;
    _imagesParSeconde = imagesParSeconde;
}

- (void)demarrer {
    AccioRenduActif = self;
    float rythme = _imagesParSeconde;
    _horloge = [CADisplayLink displayLinkWithTarget:self selector:@selector(afficher:)];
    _horloge.preferredFrameRateRange = CAFrameRateRangeMake(rythme, rythme, rythme);
    [_horloge addToRunLoop:NSRunLoop.mainRunLoop forMode:NSDefaultRunLoopMode];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(bureauRequestVideoReset)
                                               name:AccioKeyVideoReset object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(bureauEntreArrierePlan)
                                               name:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(bureauRevientPremierPlan)
                                               name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (void)bureauEntreArrierePlan {
    atomic_store(&_enArrierePlan, true);
}

- (void)bureauRevientPremierPlan {
    atomic_store(&_enArrierePlan, false);
}

- (void)arreter {
    [_horloge invalidate];
    _horloge = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self name:AccioKeyVideoReset object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (void)bureauApplyNativeVideoGeometry {
    if (!_nativeConnection || !_description) return;
    // A mirrored desktop may keep its own mode instead of the requested phone mode.
    // Use the bitstream's presentation size, including clean aperture and pixel aspect.
    CGSize size = CMVideoFormatDescriptionGetPresentationDimensions(_description, YES, YES);
    if (!isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0) return;
    _proportions = (float)(size.width / size.height);
    if (!CGSizeEqualToSize(size, _vue.bureauVideoSize)) {
        BureauDiagEvent(@"native_video_size", @{@"w": @(size.width), @"h": @(size.height)});
        [_vue bureauSetVideoSize:size];
    }
}

- (void)bureauRequestVideoReset {
    bureauResetPending = YES;
}

- (void)setNativeConnection:(PunktfunkConnection *)connection {
    NSAssert([NSThread isMainThread], @"Raccordement vidéo hors du fil principal");
    _nativeConnection = connection;
    _nativeHasPts = NO;
    _nativeHasShownPts = NO;
    atomic_store(&_nativeShown, NO);
    atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_OK);
    atomic_store(&_nativeHdr, false);
    _nativeTimingCount = _nativeTimingNext = 0;
}

- (PunktfunkStatus)nativeStatus { return (PunktfunkStatus)atomic_load(&_nativeStatus); }
- (BOOL)nativeHdr { return atomic_load(&_nativeHdr); }

// Match the capture stamp exactly; an absent timing never becomes a made-up latency.
- (uint32_t)nativeHostTime:(uint64_t)pts {
    PunktfunkHostTiming timing;
    for (unsigned i = 0; i < 64; ++i) {
        if (punktfunk_connection_next_host_timing(_nativeConnection, &timing, 0) != PUNKTFUNK_STATUS_OK) break;
        _nativeTiming[_nativeTimingNext] = timing;
        _nativeTimingNext = (_nativeTimingNext + 1) % 64;
        if (_nativeTimingCount < 64) ++_nativeTimingCount;
    }
    for (unsigned i = 0; i < _nativeTimingCount; ++i) {
        if (_nativeTiming[i].pts_ns == pts) return _nativeTiming[i].host_us;
    }
    return 0;
}

- (BOOL)nativePictureShown {
    return atomic_load(&_nativeShown);
}

- (void)updateNativeHdr {
    uint8_t transfer = 0;
    punktfunk_connection_color_info(_nativeConnection, NULL, &transfer, NULL, NULL, NULL);
    BOOL hdr = transfer == 16 || transfer == 18;
    if (hdr != atomic_load(&_nativeHdr)) {
        atomic_store(&_nativeHdr, hdr);
        if (!hdr) {
            _maitrise = nil;
            _lumiere = nil;
        }
        AccioTrace(AccioInfo, @"HDR %@", hdr ? @"actif" : @"inactif");
    }
    PunktfunkHdrMeta metadata;
    while (punktfunk_connection_next_hdr_meta(_nativeConnection, &metadata, 0) == PUNKTFUNK_STATUS_OK) {
        if (!hdr) continue;
        uint8_t mastering[24], light[4];
        AccioPunktfunkHdrBytes(&metadata, mastering, light);
        NSData *mdcv = metadata.display_primaries_x[0] && metadata.max_display_mastering_luminance
            ? [NSData dataWithBytes:mastering length:sizeof(mastering)] : nil;
        NSData *cll = metadata.max_cll && metadata.max_fall
            ? [NSData dataWithBytes:light length:sizeof(light)] : nil;
        BOOL changed = !((mdcv == _maitrise || [mdcv isEqualToData:_maitrise]) &&
                         (cll == _lumiere || [cll isEqualToData:_lumiere]));
        _maitrise = mdcv;
        _lumiere = cll;
        if (changed) punktfunk_connection_request_keyframe(_nativeConnection);
    }
}

- (BOOL)submitNextVideoFrame {
    if (_nativeConnection) {
        if ([self nativeStatus] != PUNKTFUNK_STATUS_OK) return NO;
        PunktfunkFrame frame = {0};
        PunktfunkStatus status = punktfunk_connection_next_au(_nativeConnection, &frame, 0);
        if (status == PUNKTFUNK_STATUS_NO_FRAME) return NO;
        if (status != PUNKTFUNK_STATUS_OK) {
            atomic_store(&_nativeStatus, status);
            return NO;
        }
        uint8_t codec = 0;
        if (punktfunk_connection_codec(_nativeConnection, &codec) != PUNKTFUNK_STATUS_OK) {
            atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_BAD_PACKET);
            return NO;
        }
        if (!_nativeHasPts) {
            _nativePtsOrigin = frame.pts_ns;
            _nativeHasPts = YES;
        }
        uint64_t pts = frame.pts_ns >= _nativePtsOrigin ? (frame.pts_ns - _nativePtsOrigin) / 1000 : 0;
        // Toujours croissant : la couche n'affiche pas une image horodatée comme la précédente, ou
        // avant. Un PC peut en envoyer (affinage d'une image immobile calé sur un écran plus lent
        // que le flux, horloge qui recule) : l'image restait figée tant que le temps ne repassait
        // pas devant.
        if (_nativeHasShownPts && pts <= _dernierePts) {
            BureauDiagStat(@"pts_fix_us", (double)(_dernierePts - pts));
            pts = _dernierePts + 1;
        }
        _dernierePts = pts;
        _nativeHasShownPts = YES;
        [self updateNativeHdr];
        uint64_t pertes = 0;
        if (punktfunk_connection_frames_dropped(_nativeConnection, &pertes) == PUNKTFUNK_STATUS_OK) {
            AccioCompterPertesReseau(pertes);
        }
        if (AccioSoumettreImage(self, &frame, codec, pts, [self nativeHostTime:frame.pts_ns]) == ACCIO_IMAGE_CLE_DEMANDEE) {
            [self demanderCle:_causeCle ?: @"unite"];
        }
        _causeCle = nil;
        return YES;
    }
    return NO;
}

- (uint32_t)pendingVideoFrames {
    if (_nativeConnection) {
        uint32_t count = 0;
        punktfunk_connection_pending_video_frames(_nativeConnection, &count);
        return count;
    }
    return 0;
}

// Every waiting picture goes to the decoder at each refresh. With regular pictures, one stays
// in reserve against network jitter, at the cost of one picture of delay; not when the screen
// refreshes slower than the PC sends (low power mode, accessibility, heat).
- (void)afficher:(CADisplayLink *)horloge {
    while ([self submitNextVideoFrame]) {
        if (!_imageReguliere) continue;
        double rafraichissement = 1 / (horloge.targetTimestamp - horloge.timestamp);
        if (rafraichissement >= _imagesParSeconde * 0.9f && [self pendingVideoFrames] == 1) break;
    }
    [self surveillerAffichage];
    [self mesurerRythme:horloge];
}

// Accio PC: what the eye sees. Each refresh reads which picture is on screen; a new one ends a
// gap. A gap over 1.5 refresh periods while pictures kept going to the decoder is a hitch the
// pointer shows. Each second with moving pictures gives the pictures shown, the hitches and the
// longest gap (disp_fps, disp_hitch, disp_gap_ms).
- (void)mesurerRythme:(CADisplayLink *)horloge {
    if (@available(iOS 17.4, *)) {
        if (atomic_load(&_enArrierePlan) || _couche.hidden) {
            _rythmeDebut = 0;
            return;
        }
        CFTimeInterval maintenant = horloge.timestamp;
        if (!_rythmeDebut) {
            _rythmeDebut = maintenant;
            _rythmeChangement = maintenant;
            _rythmeEnfilees = _enfilees;
            _rythmeAffichees = _rythmeAccrocs = 0;
            _rythmeEcartMax = 0;
        }
        CVPixelBufferRef pixels = [_couche.sampleBufferRenderer copyDisplayedPixelBuffer];
        IOSurfaceRef surface = pixels ? CVPixelBufferGetIOSurface(pixels) : NULL;
        uint32_t vue = surface ? IOSurfaceGetID(surface) : 0;
        if (pixels) CVPixelBufferRelease(pixels);
        if (vue && vue != _rythmeSurface) {
            double ecart = maintenant - _rythmeChangement;
            double periode = horloge.targetTimestamp - horloge.timestamp;
            if (_rythmeSurface && _enfilees != _rythmeEnfilees) {
                _rythmeAffichees++;
                if (ecart > periode * 1.5 && ecart < 1) {
                    _rythmeAccrocs++;
                    _rythmeEcartMax = MAX(_rythmeEcartMax, ecart);
                }
            }
            _rythmeSurface = vue;
            _rythmeChangement = maintenant;
        }
        if (maintenant - _rythmeDebut >= 1) {
            if (_rythmeAffichees >= 10) {
                BureauDiagStat(@"disp_fps", _rythmeAffichees / (maintenant - _rythmeDebut));
                BureauDiagStat(@"disp_hitch", _rythmeAccrocs);
                if (_rythmeAccrocs) BureauDiagStat(@"disp_gap_ms", _rythmeEcartMax * 1000);
            }
            _rythmeDebut = maintenant;
            _rythmeEnfilees = _enfilees;
            _rythmeAffichees = _rythmeAccrocs = 0;
            _rythmeEcartMax = 0;
        }
    }
}

// Accio PC: the whole picture froze while the PC's pictures kept arriving, 60 a second with none
// lost, until a new connection (12/2026, never seen before the native engine). The display
// layer decodes itself; when its decoder stops showing what it is given, asking for a full
// picture is not enough. Every 0.5 s the picture on screen is read back: unchanged for 2 s
// while 60 pictures went to the decoder, the layer (and its decoder) is made again and a full
// picture asked for, without leaving the session. The cause goes in the diagnostic.
- (void)surveillerAffichage {
    if (atomic_load(&_enArrierePlan) || _couche.hidden || !_nativeConnection) {
        _surfaceDepuis = 0;
        return;
    }
    CFTimeInterval maintenant = CACurrentMediaTime();
    if (maintenant - _surfaceVerifieeA < 0.5) return;
    _surfaceVerifieeA = maintenant;
    if (@available(iOS 17.4, *)) {
        CVPixelBufferRef pixels = [_couche.sampleBufferRenderer copyDisplayedPixelBuffer];
        IOSurfaceRef surface = pixels ? CVPixelBufferGetIOSurface(pixels) : NULL;
        uint32_t vue = surface ? IOSurfaceGetID(surface) : 0;
        if (pixels) CVPixelBufferRelease(pixels);
        if (vue != _surfaceVue || !_surfaceDepuis) {
            _surfaceVue = vue;
            _surfaceDepuis = maintenant;
            _enfileesAuChangement = _enfilees;
            return;
        }
        NSUInteger donnees = _enfilees - _enfileesAuChangement;
        // Un flux continu (20 images/s au moins) qui ne s'affiche plus. Un bureau immobile envoie
        // peu d'images : rien à réparer.
        if (maintenant - _surfaceDepuis < 2 || donnees < 60 || donnees < 20 * (maintenant - _surfaceDepuis)) return;
        NSError *erreur = _couche.error;
        BureauDiagAnomaly(@"picture_stuck", [NSString stringWithFormat:
            @"Image figée %.1f s alors que %lu images sont parties au décodeur : couche %@ (état %ld, prête %d, reprise %d%@). Réparée sans déconnexion.",
            maintenant - _surfaceDepuis, (unsigned long)donnees, vue ? @"sans nouvelle image" : @"vide",
            (long)_couche.status, _couche.readyForMoreMediaData, _couche.requiresFlushToResumeDecoding,
            erreur ? [NSString stringWithFormat:@", %@ %ld", erreur.domain, (long)erreur.code] : @""]);
        _surfaceDepuis = 0;
        [self nouvelleCouche];
        [self demanderCle:@"figee"];
    }
}

// A full picture, its cause noted once until it arrives.
- (void)demanderCle:(NSString *)cause {
    if (!_cleAttendue) {
        _cleAttendue = YES;
        BureauDiagEvent(@"key_ask", @{@"r": cause});
    }
    if (_nativeConnection) punktfunk_connection_request_keyframe(_nativeConnection);
}

- (CMVideoFormatDescriptionRef)descriptionParametres {
    NSUInteger nombre = _parametres.count;
    const uint8_t *pointeurs[MAX(nombre, 1)];
    size_t tailles[MAX(nombre, 1)];
    for (NSUInteger i = 0; i < nombre; i++) {
        pointeurs[i] = _parametres[i].bytes;
        tailles[i] = _parametres[i].length;
    }
    CMVideoFormatDescriptionRef description = NULL;
    OSStatus etat;
    if (_format & ACCIO_FORMATS_H264) {
        etat = CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault, nombre, pointeurs,
            tailles, AccioTailleLongueur, &description);
    } else {
        NSMutableDictionary *extensions = [NSMutableDictionary dictionary];
        extensions[(__bridge NSString *)kCMFormatDescriptionExtension_ContentLightLevelInfo] = _lumiere;
        extensions[(__bridge NSString *)kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = _maitrise;
        etat = CMVideoFormatDescriptionCreateFromHEVCParameterSets(kCFAllocatorDefault, nombre, pointeurs,
            tailles, AccioTailleLongueur, (__bridge CFDictionaryRef)extensions, &description);
    }
    [_parametres removeAllObjects];   // only now: the pointers above live in these objects
    if (etat != noErr) {
        AccioTrace(AccioErreur, @"Paramètres vidéo refusés : %d", (int)etat);
        return NULL;
    }
    return description;
}

static NSString *AccioCle(CFStringRef cle) { return (__bridge NSString *)cle; }

// Colour codes of the AV1 specification (6.4.2) known to the decoder.
static CFStringRef AccioValeur(uint8_t code, const CFStringRef *const *table, size_t taille) {
    return code < taille && table[code] ? *table[code] : NULL;
}

static const CFStringRef *const AccioPrimaires[] = {
    [1] = &kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
    [6] = &kCMFormatDescriptionColorPrimaries_SMPTE_C,
    [9] = &kCMFormatDescriptionColorPrimaries_ITU_R_2020,
};
static const CFStringRef *const AccioTransferts[] = {
    [1] = &kCMFormatDescriptionTransferFunction_ITU_R_709_2,
    [6] = &kCMFormatDescriptionTransferFunction_ITU_R_709_2,
    [7] = &kCMFormatDescriptionTransferFunction_SMPTE_240M_1995,
    [8] = &kCMFormatDescriptionTransferFunction_Linear,
    [14] = &kCMFormatDescriptionTransferFunction_ITU_R_2020,
    [15] = &kCMFormatDescriptionTransferFunction_ITU_R_2020,
    [16] = &kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
    [17] = &kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG,
};
static const CFStringRef *const AccioMatrices[] = {
    [1] = &kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
    [6] = &kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4,
    [7] = &kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995,
    [9] = &kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
};
static const CFStringRef *const AccioChromas[] = {
    [1] = &kCMFormatDescriptionChromaLocation_Left,
    [2] = &kCMFormatDescriptionChromaLocation_TopLeft,
};
#define AccioNombre(table) (sizeof(table) / sizeof((table)[0]))

// AV1 has no parameter sets: the description comes from the sequence header of the picture.
- (CMVideoFormatDescriptionRef)descriptionAV1:(const uint8_t *)donnees longueur:(size_t)longueur {
    return AccioCreerDescriptionAV1(donnees, longueur, _lumiere, _maitrise);
}

CMVideoFormatDescriptionRef AccioCreerDescriptionAV1(const uint8_t *donnees, size_t longueur,
                                                     NSData *lumiere, NSData *maitrise) {
    NSMutableData *boite = [NSMutableData dataWithLength:longueur + 4];
    AccioSequenceAV1 s;
    size_t taille = AccioLireAV1(donnees, longueur, &s, boite.mutableBytes, boite.length);
    if (!taille) {
        AccioTrace(AccioErreur, @"AV1 : en-tête de séquence absent ou illisible");
        return NULL;
    }
    boite.length = taille;
    NSMutableDictionary *extensions = [NSMutableDictionary dictionary];
    extensions[AccioCle(kCMFormatDescriptionExtension_FormatName)] = @"av01";
    extensions[AccioCle(kCMFormatDescriptionExtension_Depth)] = @24;   // YCbCr without alpha
    struct { CFStringRef cle; uint8_t code; const CFStringRef *const *table; size_t taille; } couleurs[] = {
        {kCMFormatDescriptionExtension_ColorPrimaries, s.primaires, AccioPrimaires, AccioNombre(AccioPrimaires)},
        {kCMFormatDescriptionExtension_TransferFunction, s.transfert, AccioTransferts, AccioNombre(AccioTransferts)},
        {kCMFormatDescriptionExtension_YCbCrMatrix, s.matrice, AccioMatrices, AccioNombre(AccioMatrices)},
        {kCMFormatDescriptionExtension_ChromaLocationTopField, s.positionChroma, AccioChromas, AccioNombre(AccioChromas)},
    };
    for (size_t i = 0; i < AccioNombre(couleurs); i++) {
        CFStringRef valeur = AccioValeur(couleurs[i].code, couleurs[i].table, couleurs[i].taille);
        if (valeur) {
            extensions[AccioCle(couleurs[i].cle)] = (__bridge NSString *)valeur;
        } else {
            AccioTrace(AccioAlerte, @"AV1 : %@ %d non pris en charge", AccioCle(couleurs[i].cle), couleurs[i].code);
        }
    }
    extensions[AccioCle(kCMFormatDescriptionExtension_FullRangeVideo)] = @(s.pleineGamme);
    extensions[AccioCle(kCMFormatDescriptionExtension_FieldCount)] = @1;   // progressive
    extensions[AccioCle(kCMFormatDescriptionExtension_ContentLightLevelInfo)] = lumiere;
    extensions[AccioCle(kCMFormatDescriptionExtension_MasteringDisplayColorVolume)] = maitrise;
    extensions[AccioCle(kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)] = @{@"av1C": boite};
    extensions[@"BitsPerComponent"] = @(s.profondeur);
    CMVideoFormatDescriptionRef description = NULL;
    OSStatus etat = CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_AV1,
        (int32_t)s.largeur, (int32_t)s.hauteur, (__bridge CFDictionaryRef)extensions, &description);
    if (etat != noErr) {
        AccioTrace(AccioErreur, @"AV1 : description refusée : %d", (int)etat);
        return NULL;
    }
    return description;
}

// The whole picture, ready for the decoder. Takes ownership of donnees in every case.
- (CMSampleBufferRef)echantillon:(unsigned char *)donnees longueur:(size_t)longueur
                    presentation:(uint64_t)presentationUs {
    CMBlockBufferRef bloc = NULL, image = NULL;
    CMSampleBufferRef echantillon = NULL;
    if (_format & ACCIO_FORMATS_AV1) {
        // The av1C sample format: no temporal delimiter, every OBU with its size.
        unsigned char *obus = malloc(longueur + ACCIO_AV1_MARGE);
        size_t taille = obus ? AccioEchantillonAV1(donnees, longueur, obus, longueur + ACCIO_AV1_MARGE) : 0;
        free(donnees);
        if (!taille) {
            free(obus);
            AccioTrace(AccioErreur, @"AV1 : image illisible");
            return NULL;
        }
        donnees = obus;
        longueur = taille;
    }
    OSStatus etat = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, donnees, longueur,
        kCFAllocatorMalloc, NULL, 0, longueur, 0, &bloc);
    if (etat != noErr) {
        free(donnees);
        AccioTrace(AccioErreur, @"Image vidéo non allouée : %d", (int)etat);
        return NULL;
    }
    if (_format & (ACCIO_FORMATS_H264 | ACCIO_FORMATS_HEVC)) {
        etat = CMBlockBufferCreateEmpty(kCFAllocatorDefault, 0, 0, &image);
        size_t debut = SIZE_MAX;
        for (size_t i = 0; etat == noErr && i + AccioCodeDebut < longueur; i++) {
            if (donnees[i] || donnees[i + 1] || donnees[i + 2] != 1) continue;
            if (debut != SIZE_MAX) [self ajouterUnite:image bloc:bloc debut:debut + AccioCodeDebut fin:i];
            debut = i;
        }
        if (etat == noErr && debut != SIZE_MAX) {
            [self ajouterUnite:image bloc:bloc debut:debut + AccioCodeDebut fin:longueur];
        }
    } else {
        image = (CMBlockBufferRef)CFRetain(bloc);
    }
    if (etat == noErr) {
        CMSampleTimingInfo temps = {kCMTimeInvalid, CMTimeMake((int64_t)presentationUs, 1000000), kCMTimeInvalid};
        etat = CMSampleBufferCreateReady(kCFAllocatorDefault, image, _description, 1, 1, &temps, 0, NULL,
                                         &echantillon);
    }
    if (etat == noErr) {
        // Affichée dès qu'elle est décodée, sans attendre son heure : la couche ne garde qu'une image
        // par heure d'affichage. Deux images du PC rapprochées (ou à la même heure) étaient donc
        // jetées sauf la dernière, et l'œil voyait des accrocs ou une image figée.
        CFArrayRef attaches = CMSampleBufferGetSampleAttachmentsArray(echantillon, YES);
        if (attaches && CFArrayGetCount(attaches) > 0) {
            CFMutableDictionaryRef attache = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attaches, 0);
            CFDictionarySetValue(attache, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
        }
    }
    if (etat != noErr) AccioTrace(AccioErreur, @"Image vidéo non préparée : %d", (int)etat);
    if (image) CFRelease(image);
    CFRelease(bloc);
    return etat == noErr ? echantillon : NULL;
}

// One unit [debut, fin) of the data block, after its length on 4 bytes (big endian).
// A unit that cannot be added is skipped; the decoder reports the damage on its own.
- (void)ajouterUnite:(CMBlockBufferRef)image bloc:(CMBlockBufferRef)bloc debut:(size_t)debut fin:(size_t)fin {
    uint32_t taille = (uint32_t)(fin - debut);
    uint8_t longueur[AccioTailleLongueur] = {taille >> 24, taille >> 16, taille >> 8, taille};
    size_t position = CMBlockBufferGetDataLength(image);
    OSStatus etat = CMBlockBufferAppendMemoryBlock(image, NULL, AccioTailleLongueur, kCFAllocatorDefault,
                                                   NULL, 0, AccioTailleLongueur, 0);
    if (etat == noErr) etat = CMBlockBufferReplaceDataBytes(longueur, image, position, AccioTailleLongueur);
    if (etat == noErr) etat = CMBlockBufferAppendBufferReference(image, bloc, debut, taille, 0);
    if (etat != noErr) AccioTrace(AccioErreur, @"Unité vidéo ignorée : %d", (int)etat);
}

- (int)soumettre:(unsigned char *)donnees longueur:(int)longueur type:(int)type
           image:(const AccioVideoFrame *)image {
    BOOL complete = image->frameType == ACCIO_IMAGE_CLE;
    if (type != ACCIO_DONNEES_IMAGE) {
        // Parameter sets matter only before a full picture, which then rebuilds the description.
        if (complete && longueur > 3) {
            int codeDebut = donnees[2] == 1 ? 3 : 4;
            [_parametres addObject:[NSData dataWithBytes:donnees + codeDebut length:longueur - codeDebut]];
        }
        return ACCIO_IMAGE_ACCEPTEE;
    }
    // Accio PC: while the app was in the background iOS paused the decoder. It then
    // ignores new frames until flushed (requiresFlushToResumeDecoding), and the frames missed
    // meanwhile break the chain of partial updates: only the parts of the PC screen that
    // changed were redrawn, windows looked wrong until the app was restarted. A fresh layer
    // and a full picture (IDR) fix both. The reset comes before the description is built: the
    // full picture asked on the way back starts the fresh layer itself instead of being thrown
    // away for another one (a second round trip, seen as a black screen of 1 to 3 s).
    BOOL bureauFlushNeeded = _couche.requiresFlushToResumeDecoding;
    if (bureauResetPending || bureauFlushNeeded) {
        AccioTrace(AccioInfo, @"Accio PC: video restarted (back from the background: %d, flush needed: %d)", bureauResetPending, bureauFlushNeeded);
        BureauDiagEvent(@"vreset", @{@"bg": @(bureauResetPending), @"flush": @(bureauFlushNeeded), @"key": @(complete)});
        if (bureauFlushNeeded && !bureauResetPending && !atomic_load(&_enArrierePlan)) {
            BureauDiagAnomaly(@"decoder_flush", @"iOS a mis le décodeur vidéo en pause en pleine session (couche vidéo recréée).");
        }
        bureauResetPending = NO;
        [self nouvelleCouche];
        if (!complete) {
            free(donnees);
            _causeCle = bureauFlushNeeded ? @"reprise" : @"retour";
            return ACCIO_IMAGE_CLE_DEMANDEE;
        }
    }
    if (complete) {
        // The parameter sets came before; the whole picture is in this one buffer.
        [self oublierDescription];
        if (_format & ACCIO_FORMATS_AV1) {
            _description = [self descriptionAV1:donnees longueur:(size_t)longueur];
        } else if (_format & (ACCIO_FORMATS_H264 | ACCIO_FORMATS_HEVC)) {
            _description = [self descriptionParametres];
        } else {
            abort();
        }
    }
    if (!_description) {
        // Nothing can be decoded before the next full picture.
        free(donnees);
        _causeCle = complete ? @"parametres" : @"sans_description";
        return ACCIO_IMAGE_CLE_DEMANDEE;
    }
    if (complete) {
        [self bureauVerifierImageComplete:longueur];
    }
    if (complete) [self bureauApplyNativeVideoGeometry];
    if (_couche.status == AVQueuedSampleBufferRenderingStatusFailed) {
        // The decoder stopped: a fresh layer (main thread here) and a full picture restart it.
        AccioTrace(AccioErreur, @"Display layer rendering failed: %@", _couche.error);
        BureauDiagAnomaly(@"decoder_failed", [NSString stringWithFormat:@"Décodage vidéo en échec : %@", _couche.error.localizedDescription ?: @"?"]);
        [self nouvelleCouche];
        free(donnees);
        _causeCle = @"decodeur";
        return ACCIO_IMAGE_CLE_DEMANDEE;
    }
    CMSampleBufferRef echantillon = [self echantillon:donnees longueur:(size_t)longueur
                                         presentation:image->presentationTimeUs];
    if (!echantillon) {
        _causeCle = @"echantillon";
        return ACCIO_IMAGE_CLE_DEMANDEE;
    }
    [_couche enqueueSampleBuffer:echantillon];
    CFRelease(echantillon);
    _enfilees++;
    if (complete) {
        _cleAttendue = NO;
        _couche.hidden = NO;
        atomic_store(&_nativeShown, YES);
        [_delegue premiereImage];
    }
    return ACCIO_IMAGE_ACCEPTEE;
}

@end
