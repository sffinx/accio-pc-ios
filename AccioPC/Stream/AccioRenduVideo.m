#include "../Compatibility/InstallationIdentity.h"
#import "../Stream/StreamInput.h"
#import "AccioRenduVideo.h"
#import "AccioPresentationVideo.h"
#import "AccioMesuresVideo.h"
#import "AccioConnexion.h"
#import "AccioAV1.h"
#import "../Utility/BureauDiag.h"
#import "AccioVueFlux.h"

#include <stdatomic.h>
#include <time.h>
@import VideoToolbox;
@import UIKit;

// Les unités H.264/HEVC arrivent en Annex B ; CoreMedia attend des longueurs sur quatre octets.
enum { AccioCodeDebut = 3, AccioTailleLongueur = 4 };

@implementation AccioRenduVideo {
    AccioVueFlux *_vue;
    id<AccioSessionDelegue> _delegue;
    float _proportions;
    AccioPresentationVideo *_presentation;
    dispatch_queue_t _fileVideo;
    int _format;
    int _imagesParSeconde;
    NSMutableArray<NSData *> *_parametres;
    CMVideoFormatDescriptionRef _description;
    VTDecompressionSessionRef _decodeur;
    NSData *_maitrise;
    NSData *_lumiere;
    atomic_bool _enArrierePlan;
    atomic_bool _reprise;
    atomic_bool _arret;
    atomic_int _erreurDecodeur;
    dispatch_semaphore_t _placesDecodeur;
    atomic_bool _sortieObservee;
    atomic_ullong _generation;
    PunktfunkConnection *_nativeConnection;
    atomic_int _nativeStatus;
    atomic_bool _nativeHdr;
    atomic_bool _nativeShown;
    PunktfunkHostTiming _nativeTiming[64];
    unsigned _nativeTimingCount;
    unsigned _nativeTimingNext;
    BOOL _attendreCle;
    BOOL _cleAttendue;
    bool _mesurerDecode;
    NSString *_causeCle;
    CFTimeInterval _derniereDemandeCle;
    CFTimeInterval _reception;
    AccioEtatFile _etatFile;
    double _ageAuRetraitMs;
    uint64_t _ptsNs;
    uint64_t _dernierPtsNs;
    uint64_t _numeroRecu;
    uint64_t _ordreDecode;
    uint32_t _flagsRecus, _indiceReseau;
    CFTimeInterval _mesuresNativesDepuis;
    uint64_t _derniereFenetreNative;
    uint32_t _dernierDebitNatif, _derniereCauseNative;
}

static __weak AccioRenduVideo *AccioRenduActif;

+ (UIImage *)imageAffichee {
    AccioRenduVideo *rendu = AccioRenduActif;
    return rendu ? [rendu->_presentation imageAffichee] : nil;
}

- (instancetype)initAvecVue:(AccioVueFlux *)vue delegue:(id<AccioSessionDelegue>)delegue
                 proportions:(float)proportions {
    self = [super init];
    if (self) {
        _vue = vue;
        _delegue = delegue;
        _proportions = proportions;
        _parametres = [NSMutableArray array];
        _fileVideo = dispatch_queue_create("fr.accio.video", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        // La synchronisation écran est automatique. Seuls des pixels déjà décodés
        // peuvent être remplacés ; aucune référence comprimée n'est gardée en réserve.
        atomic_init(&_arret, true);
        atomic_init(&_enArrierePlan, false);
        atomic_init(&_reprise, false);
        atomic_init(&_erreurDecodeur, noErr);
        _placesDecodeur = dispatch_semaphore_create(2);
        atomic_init(&_sortieObservee, false);
        atomic_init(&_generation, 0);
        atomic_init(&_nativeStatus, PUNKTFUNK_STATUS_OK);
        atomic_init(&_nativeHdr, false);
        atomic_init(&_nativeShown, false);
    }
    return self;
}

- (void)dealloc {
    NSAssert(_decodeur == NULL, @"Décodeur encore actif à la destruction");
    [self oublierDescription];
}

- (void)oublierDescription {
    if (_description) CFRelease(_description);
    _description = NULL;
}

// File vidéo seulement. La connexion reste vivante jusqu'à la fin des callbacks VT.
// Aucun callback ne synchronise vers main : le propriétaire peut attendre ici hors main.
- (void)fermerDecodeur {
    uint64_t generation = atomic_fetch_add(&_generation, 1) + 1;
    [_presentation changerGeneration:generation];
    if (_decodeur) {
        VTDecompressionSessionWaitForAsynchronousFrames(_decodeur);
        VTDecompressionSessionInvalidate(_decodeur);
        CFRelease(_decodeur);
        _decodeur = NULL;
    }
}

- (void)reinitialiserDecodeur {
    [self fermerDecodeur];
    [self oublierDescription];
    [_parametres removeAllObjects];
    _attendreCle = YES;
    _cleAttendue = NO;
    _derniereDemandeCle = 0;
    punktfunk_connection_recovery_reset(_nativeConnection);
}

- (void)bureauVerifierImageComplete:(int)octets {
    if (!_description) return;
    CMVideoDimensions d = CMVideoFormatDescriptionGetDimensions(_description);
    double pixels = (double)d.width * d.height;
    if (pixels < 1) return;
    BureauDiagStat(@"key_kb", octets / 1024.0);
    BureauDiagStat(@"key_bpp", octets * 8.0 / pixels);
    // La taille seule ne démontre ni netteté ni erreur de l'encodeur.
}

- (void)preparerFormat:(int)format imagesParSeconde:(int)imagesParSeconde {
    _format = format;
    _imagesParSeconde = imagesParSeconde;
}

- (void)demarrer {
    NSAssert(NSThread.isMainThread, @"Démarrage vidéo hors du fil principal");
    AccioRenduActif = self;
    NSError *erreur = nil;
    _presentation = [[AccioPresentationVideo alloc] initAvecVue:_vue proportions:_proportions
        imagesParSeconde:_imagesParSeconde erreur:&erreur];
    if (!_presentation) {
        BureauDiagAnomaly(@"presenter_failed", erreur.localizedDescription ?: @"Affichage indisponible.");
        atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_UNSUPPORTED);
        return;
    }
    __weak AccioRenduVideo *faible = self;
    _presentation.premiereImage = ^{
        AccioRenduVideo *rendu = faible;
        if (rendu && !atomic_load(&rendu->_arret)) {
            // Le son de fond reste indépendant du masque à lever à chaque retour.
            atomic_store(&rendu->_nativeShown, true);
            [rendu->_delegue premiereImage];
        }
    };
    _presentation.echec = ^(NSError *echec) {
        AccioRenduVideo *rendu = faible;
        if (rendu && !atomic_load(&rendu->_arret)) {
            BureauDiagAnomaly(@"presenter_failed", echec.localizedDescription);
            atomic_store(&rendu->_nativeStatus, PUNKTFUNK_STATUS_IO);
        }
    };
    atomic_store(&_arret, false);
    BOOL enFond = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
    atomic_store(&_enArrierePlan, enFond);
    [_presentation changerGeneration:atomic_load(&_generation)];
    [_presentation demarrer];
    // La négociation peut finir après la notification d'entrée en arrière-plan.
    // Lire l'état courant évite de lancer le décodage et Metal dans ce cas.
    if (enFond) [_presentation suspendre:YES];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(bureauRevientPremierPlan)
                                               name:AccioKeyVideoReset object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(bureauEntreArrierePlan)
                                               name:UIApplicationDidEnterBackgroundNotification object:nil];
    dispatch_async(_fileVideo, ^{ [self pomperVideo]; });
}

- (void)bureauEntreArrierePlan {
    atomic_store(&_enArrierePlan, true);
    [_presentation suspendre:YES];
}

- (void)bureauRevientPremierPlan {
    if (!atomic_load(&_enArrierePlan)) return;
    // Le contrôleur a armé le masque. Débloquer la file vidéo en dernier, pour
    // qu’aucune ancienne image ne soit soumise entre le retour et la demande de clé.
    [_presentation suspendre:NO];
    atomic_store(&_reprise, true);
    atomic_store(&_enArrierePlan, false);
}

// Appelé par le propriétaire de la connexion HORS main, avant fermeture du transport.
- (void)arreter {
    NSAssert(!NSThread.isMainThread, @"Attente vidéo sur le fil principal");
    atomic_store(&_arret, true);
    dispatch_sync(_fileVideo, ^{ [self fermerDecodeur]; });
    dispatch_sync(dispatch_get_main_queue(), ^{
        [self->_presentation arreter];
        [NSNotificationCenter.defaultCenter removeObserver:self];
        if (AccioRenduActif == self) AccioRenduActif = nil;
    });
}

- (void)bureauApplyNativeVideoGeometry {
    if (!_nativeConnection || !_description) return;
    CGSize size = CMVideoFormatDescriptionGetPresentationDimensions(_description, YES, YES);
    if (!isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0) return;
    _proportions = (float)(size.width / size.height);
    // Une mise à jour par changement de description ; ni attente de main ni bloc par image.
    void (^appliquer)(void) = ^{
        if (atomic_load(&self->_arret)) return;
        if (!CGSizeEqualToSize(size, self->_vue.bureauVideoSize)) {
            BureauDiagEvent(@"native_video_size", @{@"w": @(size.width), @"h": @(size.height)});
            [self->_vue bureauSetVideoSize:size];
        }
    };
    if (NSThread.isMainThread) appliquer();
    else dispatch_async(dispatch_get_main_queue(), appliquer);
}

- (void)setNativeConnection:(PunktfunkConnection *)connection {
    NSAssert(NSThread.isMainThread && atomic_load(&_arret), @"Raccordement vidéo pendant son activité");
    _nativeConnection = connection;
    atomic_store(&_nativeShown, false);
    atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_OK);
    atomic_store(&_nativeHdr, false);
    _nativeTimingCount = _nativeTimingNext = 0;
    _attendreCle = YES;
}

- (PunktfunkStatus)nativeStatus { return (PunktfunkStatus)atomic_load(&_nativeStatus); }
- (BOOL)nativeHdr { return atomic_load(&_nativeHdr); }
- (BOOL)nativePictureShown { return atomic_load(&_nativeShown); }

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

- (void)updateNativeHdr {
    uint8_t transfer = 0;
    punktfunk_connection_color_info(_nativeConnection, NULL, &transfer, NULL, NULL, NULL);
    BOOL hdr = transfer == 16 || transfer == 18;
    if (hdr != atomic_exchange(&_nativeHdr, hdr)) {
        if (!hdr) { _maitrise = nil; _lumiere = nil; }
        BureauDiagEvent(@"video_hdr", @{@"actif": @(hdr), @"transfert": @(transfer)});
    }
    PunktfunkHdrMeta metadata;
    while (punktfunk_connection_next_hdr_meta(_nativeConnection, &metadata, 0) == PUNKTFUNK_STATUS_OK) {
        if (!hdr) continue;
        uint8_t mastering[24], light[4];
        AccioPunktfunkHdrBytes(&metadata, mastering, light);
        _maitrise = metadata.display_primaries_x[0] && metadata.max_display_mastering_luminance
            ? [NSData dataWithBytes:mastering length:sizeof(mastering)] : nil;
        _lumiere = metadata.max_cll && metadata.max_fall ? [NSData dataWithBytes:light length:sizeof(light)] : nil;
        // Métadonnées de présentation : elles n'invalident pas les références, aucun IDR nécessaire.
    }
}

- (void)noterRetrait:(const PunktfunkFrame *)frame {
    CFTimeInterval maintenant = CACurrentMediaTime();
    _reception = maintenant;
    // Rapprocher les deux lectures d'horloge avant l'appel natif pour
    // ne pas compter sa durée à la fois dans la file et le décodage.
    double age = NAN;
    struct timespec reel;
    if (frame->received_ns && clock_gettime(CLOCK_REALTIME, &reel) == 0) {
        uint64_t now = (uint64_t)reel.tv_sec * 1000000000 + (uint64_t)reel.tv_nsec;
        // Deux horloges civiles du CLIENT. Un ajustement négatif reste inconnu.
        if (now >= frame->received_ns) age = (now - frame->received_ns) / 1000000.0;
    }
    // L'âge en file se mesure sur le téléphone. Aucun rapprochement des
    // horloges civiles du PC et de l’appareil n’est nécessaire.
    uint32_t pending = 0;
    PunktfunkStatus etat = punktfunk_connection_pending_video_frames(_nativeConnection, &pending);
    _ageAuRetraitMs = age;
    _etatFile = AccioEtatAuRetrait(etat == PUNKTFUNK_STATUS_OK, pending, age,
                                   1000.0 / MAX(1, _imagesParSeconde));
    [_presentation noterReception:maintenant octets:frame->len attenteMs:age
        reassemblageNs:frame->received_ns attente:pending
        ptsEgaux:_numeroRecu && frame->pts_ns == _dernierPtsNs
        ptsRecule:_numeroRecu && frame->pts_ns < _dernierPtsNs];
    _dernierPtsNs = frame->pts_ns;
}

// Une lecture non destructive, hors main, au plus quatre fois par seconde.
// L'âge et l'identifiant de fenêtre restent explicites : un blocage de la file
// peut sauter une fenêtre native, et plusieurs lectures peuvent lire la même.
- (void)mettreAJourDiagnosticNatif {
    CFTimeInterval maintenant = CACurrentMediaTime();
    if (maintenant - _mesuresNativesDepuis < .25) return;
    _mesuresNativesDepuis = maintenant;
    PunktfunkVideoDiagnosticV1 d = {0};
    PunktfunkStatus status = punktfunk_connection_video_diagnostic_v1(_nativeConnection, &d);
    if (status != PUNKTFUNK_STATUS_OK || d.version != 1 || d.struct_size != sizeof(d)) {
        [_presentation noterDiagnosticNatif:@{@"native_status": @(status), @"native_valid": @0}];
        return;
    }
    BOOL window = (d.valid & PUNKTFUNK_VIDEO_DIAG_WINDOW) != 0;
    id inconnu = NSNull.null;
    uint32_t charge = 0, rtt = 0;
    BOOL chargeValide = punktfunk_connection_shard_payload(_nativeConnection, &charge) == PUNKTFUNK_STATUS_OK;
    BOOL rttValide = punktfunk_connection_rtt_us(_nativeConnection, &rtt) == PUNKTFUNK_STATUS_OK;
    NSDictionary *m = @{
        @"native_shard_payload": chargeValide ? @(charge) : inconnu,
        @"native_rtt_us": rttValide && rtt ? @(rtt) : inconnu,
        @"native_status": @(status), @"native_version": @(d.version), @"native_valid": @(d.valid),
        @"native_sample_ms": @(d.sampled_elapsed_ms),
        @"native_start_kbps": d.start_kbps ? @(d.start_kbps) : inconnu,
        @"native_ack_kbps": d.current_kbps ? @(d.current_kbps) : inconnu,
        @"native_ceiling_kbps": window ? @(d.ceiling_kbps) : inconnu,
        @"native_operator_kbps": (d.valid & PUNKTFUNK_VIDEO_DIAG_OPERATOR_CAP) ? @(d.operator_cap_kbps) : inconnu,
        @"native_window_ms": window ? @(d.window_t_ms) : inconnu,
        @"native_window_age_ms": window ? @(d.window_age_ms) : inconnu,
        @"native_window_dt_ms": window ? @(d.window_duration_ms) : inconnu,
        @"native_discarded": window ? @(d.window_discarded) : inconnu,
        @"native_reason": window && d.reason ? @(d.reason) : inconnu,
        @"native_last_cut": window ? @(d.last_cut) : inconnu,
        @"native_window_kbps": window ? @(d.window_rate_kbps) : inconnu,
        @"native_request_kbps": (d.valid & PUNKTFUNK_VIDEO_DIAG_REQUEST) ? @(d.request_kbps) : inconnu,
        @"native_actual_kbps": window ? @(d.actual_kbps) : inconnu,
        @"native_loss_ppm": window ? @(d.loss_ppm) : inconnu,
        @"native_dropped": window ? @(d.window_dropped) : inconnu,
        @"native_socket_drops": window ? @(d.socket_drops) : inconnu,
        @"native_recovery_kf": window ? @(d.recovery_kf) : inconnu,
        @"native_starved_kf": window ? @(d.starved_kf) : inconnu,
        @"native_flushed": window ? @(d.flushed) : inconnu,
        @"native_backlog": window ? @(d.backlog) : inconnu,
        @"native_decode_us": (d.valid & PUNKTFUNK_VIDEO_DIAG_DECODE) ? @(d.decode_us) : inconnu,
        @"native_encode_us": (d.valid & PUNKTFUNK_VIDEO_DIAG_ENCODE) ? @(d.encode_us) : inconnu,
        @"native_owd_us": (d.valid & PUNKTFUNK_VIDEO_DIAG_OWD) ? @(d.owd_us) : inconnu,
        @"native_link_kbps": @(d.link_kbps), @"native_link_source": @(d.link_source),
        @"native_probe_active": @(d.probe_active), @"native_probe_done": @(d.probe_done),
        @"native_probe_ramp": @(d.probe_ramp), @"native_probe_kbps": @(d.probe_target_kbps),
        @"native_probe_ms": @(d.probe_duration_ms), @"native_recovery_hold": @(d.recovery_hold),
        @"native_decode_reporting": @(d.decode_reporting), @"native_pending": @(d.pending_video)
    };
    [_presentation noterDiagnosticNatif:m];
    if (d.current_kbps != _dernierDebitNatif || (window &&
        (d.reason != _derniereCauseNative ||
         ((d.valid & PUNKTFUNK_VIDEO_DIAG_REQUEST) && d.window_t_ms != _derniereFenetreNative)))) {
        BureauDiagEvent(@"video_rate", @{@"ack_kbps": m[@"native_ack_kbps"],
            @"request_kbps": m[@"native_request_kbps"], @"reason": m[@"native_reason"],
            @"last_cut": m[@"native_last_cut"], @"window_ms": m[@"native_window_ms"],
            @"age_ms": m[@"native_window_age_ms"]});
    }
    _dernierDebitNatif = d.current_kbps;
    if (window) { _derniereCauseNative = d.reason; _derniereFenetreNative = d.window_t_ms; }
}

- (void)pomperVideo {
    punktfunk_connection_recovery_reset(_nativeConnection);
    punktfunk_connection_wants_decode_latency(_nativeConnection, &_mesurerDecode);
    // VideoToolbox exige des références présentes dans son décodeur. Cette voie
    // ne réécrit pas les références, elle accepte les ancres RFI et les IDR.
    AuAdmission *admission = punktfunk_au_admission_new();
    PunktfunkStatus capacite = punktfunk_connection_set_wave_heals(_nativeConnection, false);
    if (capacite != PUNKTFUNK_STATUS_OK) atomic_store(&_nativeStatus, capacite);
    while (!atomic_load(&_arret) && [self nativeStatus] == PUNKTFUNK_STATUS_OK) {
        @autoreleasepool {
            OSStatus erreur = atomic_exchange(&_erreurDecodeur, noErr);
            BOOL reprise = !atomic_load(&_enArrierePlan) && atomic_exchange(&_reprise, false);
            if (atomic_load(&_enArrierePlan) && _decodeur) [self reinitialiserDecodeur];
            if (reprise || erreur != noErr) {
                [self reinitialiserDecodeur];
                BureauDiagEvent(@"vreset", @{@"reprise": @(reprise), @"status": @(erreur),
                    @"bg": @(atomic_load(&_enArrierePlan))});
                if (reprise) {
                    // Les références de l'ancien décodeur ne peuvent plus servir.
                    punktfunk_au_admission_free(admission);
                    admission = punktfunk_au_admission_new();
                }
                if (!atomic_load(&_enArrierePlan)) [self demanderCle:reprise ? @"retour" : @"decodeur"];
            }
            [self mettreAJourDiagnosticNatif];
            PunktfunkFrame frame = {0};
            PunktfunkStatus status = punktfunk_connection_next_au(_nativeConnection, &frame, 50);
            if (status == PUNKTFUNK_STATUS_NO_FRAME) continue;
            if (status != PUNKTFUNK_STATUS_OK) { atomic_store(&_nativeStatus, status); break; }
            uint32_t hostUs = [self nativeHostTime:frame.pts_ns];
            AccioCompterReception(&frame, hostUs);
            if (atomic_load(&_arret)) break;
            if (atomic_load(&_enArrierePlan) || atomic_load(&_reprise) || atomic_load(&_erreurDecodeur)) continue;
            [self noterRetrait:&frame];
            ++_numeroRecu;
            _ptsNs = frame.pts_ns;
            _flagsRecus = frame.flags;
            _indiceReseau = frame.frame_index;
            uint64_t pertes = 0;
            if (punktfunk_connection_frames_dropped(_nativeConnection, &pertes) == PUNKTFUNK_STATUS_OK) {
                AccioCompterPertesReseau(pertes);
            }
            bool admise = true;
            uint32_t gap = 0;
            status = punktfunk_connection_recovery_on_frame(_nativeConnection, frame.frame_index, true,
                _ordreDecode, &admise, &gap);
            if (status != PUNKTFUNK_STATUS_OK) { atomic_store(&_nativeStatus, status); break; }
            if (gap) BureauDiagEvent(@"video_gap", @{@"n": @(gap), @"index": @(frame.frame_index)});
            if (!admise) { BureauDiagStat(@"au_reordered", 1); continue; }
            uint8_t codec = 0;
            if (punktfunk_connection_codec(_nativeConnection, &codec) != PUNKTFUNK_STATUS_OK) {
                atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_BAD_PACKET); break;
            }
            uint8_t attendu = (_format & ACCIO_FORMATS_H264) ? PUNKTFUNK_CODEC_H264 :
                ((_format & ACCIO_FORMATS_HEVC) ? PUNKTFUNK_CODEC_HEVC : PUNKTFUNK_CODEC_AV1);
            BOOL identique = codec == attendu;
            if (frame.flags & PUNKTFUNK_FRAME_NEW_FORMAT) {
                uint8_t profondeur = 0, chroma = 0;
                if (punktfunk_connection_color_info(_nativeConnection, NULL, NULL, NULL, NULL,
                        &profondeur) != PUNKTFUNK_STATUS_OK ||
                    punktfunk_connection_chroma_format(_nativeConnection, &chroma) != PUNKTFUNK_STATUS_OK) {
                    atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_BAD_PACKET); break;
                }
                BOOL complet = (_format & (ACCIO_FORMAT_H264_444 | ACCIO_FORMAT_HEVC_444 |
                    ACCIO_FORMAT_HEVC_10_444 | ACCIO_FORMAT_AV1_444 | ACCIO_FORMAT_AV1_10_444)) != 0;
                identique = identique && profondeur == ((_format & ACCIO_FORMATS_10_BITS) ? 10 : 8) &&
                    chroma == (complet ? 3 : 1);
                BureauDiagEvent(@"video_format", @{@"codec": @(codec), @"depth": @(profondeur),
                    @"chroma": @(chroma), @"accepted": @(identique)});
            }
            if (!identique) {
                // reformat n'est pas proposé par ce client. Un format différent doit
                // être renégocié, jamais décodé avec l'ancienne profondeur ou chroma.
                BureauDiagAnomaly(@"video_format_changed", @"Le format vidéo a changé pendant la session. Une nouvelle connexion est nécessaire.");
                atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_UNSUPPORTED); break;
            }
            if (_attendreCle && !(frame.flags & PUNKTFUNK_FLAG_SOF)) {
                [self demanderCle:@"sans_reference"];
                continue;
            }
            bool retenir = false, demander = false;
            status = punktfunk_au_admission_note(admission, frame.frame_index, gap, frame.flags,
                true, PUNKTFUNK_CONCEALED_NONE, &retenir, &demander);
            if (status != PUNKTFUNK_STATUS_OK) { atomic_store(&_nativeStatus, status); break; }
            if (demander) [self demanderCle:@"reference"];
            if (retenir) {
                [_presentation noterReferenceManquante];
                continue;
            }
            [self updateNativeHdr];
            if (AccioSoumettreImage(self, &frame, codec, frame.pts_ns / 1000, hostUs) == ACCIO_IMAGE_CLE_DEMANDEE) {
                _attendreCle = YES;
                [self demanderCle:_causeCle ?: @"unite"];
            }
            _causeCle = nil;
        }
    }
    punktfunk_au_admission_free(admission);
}

// Le cœur natif borne les demandes après recovery_on_frame ; avant son premier rapport,
// cette borne locale protège aussi le démarrage et le retour d'arrière-plan.
- (void)demanderCle:(NSString *)cause {
    CFTimeInterval maintenant = CACurrentMediaTime();
    if (_cleAttendue && maintenant - _derniereDemandeCle < 0.5) return;
    BureauDiagEvent(_cleAttendue ? @"key_retry" : @"key_ask", @{@"r": cause});
    _cleAttendue = YES;
    _derniereDemandeCle = maintenant;
    if (!_nativeConnection) return;
    // Le flux a continué en arrière-plan sans décodage. La demande locale
    // réinitialise la séquence attendue, sans déclarer ces images perdues.
    PunktfunkStatus status = [cause isEqualToString:@"retour"]
        ? punktfunk_connection_recovery_resume(_nativeConnection)
        : punktfunk_connection_request_keyframe(_nativeConnection);
    if (status != PUNKTFUNK_STATUS_OK) {
        atomic_store(&_nativeStatus, status);
        BureauDiagEvent(@"key_error", @{@"r": cause, @"status": @(status)});
    }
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
    [18] = &kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG,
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
                    presentation:(CMTime)presentation {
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
        for (size_t i = 0; etat == noErr && i + AccioCodeDebut <= longueur; i++) {
            if (donnees[i] || donnees[i + 1] || donnees[i + 2] != 1) continue;
            if (debut != SIZE_MAX) etat = [self ajouterUnite:image bloc:bloc debut:debut + AccioCodeDebut fin:i];
            debut = i;
        }
        if (etat == noErr && debut != SIZE_MAX) {
            etat = [self ajouterUnite:image bloc:bloc debut:debut + AccioCodeDebut fin:longueur];
        }
        if (etat == noErr && debut == SIZE_MAX) etat = kCMBlockBufferBadLengthParameterErr;
    } else {
        image = (CMBlockBufferRef)CFRetain(bloc);
    }
    if (etat == noErr) {
        CMSampleTimingInfo temps = {kCMTimeInvalid, presentation, kCMTimeInvalid};
        etat = CMSampleBufferCreateReady(kCFAllocatorDefault, image, _description, 1, 1, &temps, 0, NULL,
                                         &echantillon);
    }
    if (etat != noErr) AccioTrace(AccioErreur, @"Image vidéo non préparée : %d", (int)etat);
    if (image) CFRelease(image);
    CFRelease(bloc);
    return etat == noErr ? echantillon : NULL;
}

// One unit [debut, fin) of the data block, after its length on 4 bytes (big endian).
// Une unité invalide refuse toute l’image : aucune référence partiellement copiée.
- (OSStatus)ajouterUnite:(CMBlockBufferRef)image bloc:(CMBlockBufferRef)bloc debut:(size_t)debut fin:(size_t)fin {
    // Retirer le zéro du préfixe quatre octets de l’unité suivante.
    char *pointeur = NULL;
    size_t disponible = 0;
    if (fin <= debut || fin - debut > UINT32_MAX) return kCMBlockBufferBadLengthParameterErr;
    OSStatus lecture = CMBlockBufferGetDataPointer(bloc, debut, &disponible, NULL, &pointeur);
    if (lecture != noErr || disponible < fin - debut) return kCMBlockBufferBadLengthParameterErr;
    const uint8_t *base = (const uint8_t *)pointeur;
    while (fin > debut && base[fin - debut - 1] == 0) --fin;
    if (fin <= debut) return kCMBlockBufferBadLengthParameterErr;
    uint32_t taille = (uint32_t)(fin - debut);
    uint8_t longueur[AccioTailleLongueur] = {taille >> 24, taille >> 16, taille >> 8, taille};
    size_t position = CMBlockBufferGetDataLength(image);
    OSStatus etat = CMBlockBufferAppendMemoryBlock(image, NULL, AccioTailleLongueur, kCFAllocatorDefault,
                                                   NULL, 0, AccioTailleLongueur, 0);
    if (etat == noErr) etat = CMBlockBufferReplaceDataBytes(longueur, image, position, AccioTailleLongueur);
    if (etat == noErr) etat = CMBlockBufferAppendBufferReference(image, bloc, debut, taille, 0);
    return etat;
}


// Le matériel doit accepter le FORMAT RÉEL, pas seulement la petite image de la sonde.
// Aucune substitution vers un décodeur logiciel qui pourrait saturer CPU et batterie.
- (BOOL)ouvrirDecodeur {
    BOOL complet = (_format & (ACCIO_FORMAT_H264_444 | ACCIO_FORMAT_HEVC_444 |
        ACCIO_FORMAT_HEVC_10_444 | ACCIO_FORMAT_AV1_444 | ACCIO_FORMAT_AV1_10_444)) != 0;
    BOOL dix = (_format & ACCIO_FORMATS_10_BITS) != 0;
    CFPropertyListRef plage = CMFormatDescriptionGetExtension(_description,
        kCMFormatDescriptionExtension_FullRangeVideo);
    BOOL pleine = plage && CFEqual(plage, kCFBooleanTrue);
    // Garder profondeur, chroma et plage du flux : aucune réduction 444→420 ni
    // compression des niveaux full-range vers 16…235 avant la conversion GPU.
    OSType pixels;
    if (complet) pixels = dix
        ? (pleine ? kCVPixelFormatType_444YpCbCr10BiPlanarFullRange : kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange)
        : (pleine ? kCVPixelFormatType_444YpCbCr8BiPlanarFullRange : kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange);
    else pixels = dix
        ? (pleine ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        : (pleine ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    NSDictionary *specification = @{(__bridge NSString *)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES};
    NSDictionary *sortie = @{
        (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(pixels),
        (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}
    };
    OSStatus status = VTDecompressionSessionCreate(kCFAllocatorDefault, _description,
        (__bridge CFDictionaryRef)specification, (__bridge CFDictionaryRef)sortie, NULL, &_decodeur);
    if (status != noErr || !_decodeur) {
        BureauDiagAnomaly(@"decoder_unavailable", [NSString stringWithFormat:
            @"Le décodeur matériel refuse le format négocié (code %d). Aucun décodage logiciel de remplacement.", (int)status]);
        atomic_store(&_nativeStatus, PUNKTFUNK_STATUS_UNSUPPORTED);
        return NO;
    }
    CFTypeRef materiel = NULL;
    OSStatus preuve = VTSessionCopyProperty(_decodeur, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                           kCFAllocatorDefault, &materiel);
    BOOL utiliseMateriel = materiel && CFEqual(materiel, kCFBooleanTrue);
    if (materiel) CFRelease(materiel);
    // RequireHardware est le contrat de création ; CopyProperty confirme ce que le système expose.
    OSStatus tempsReel = VTSessionSetProperty(_decodeur, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
    atomic_store(&_sortieObservee, false);
    CMVideoDimensions taille = CMVideoFormatDescriptionGetDimensions(_description);
    BureauDiagEvent(@"video_decoder", @{@"hardware_required": @YES,
        @"hardware_reported": preuve == noErr ? @(utiliseMateriel) : (id)NSNull.null,
        @"hardware_status": @(preuve), @"realtime_status": @(tempsReel), @"pixel_format": @(pixels),
        @"w": @(taille.width), @"h": @(taille.height), @"format": @(_format), @"full_range": @(pleine),
        @"inflight_limit": @2, @"generation": @(atomic_load(&_generation)), @"vt_clock": @"decode_order"});
    return YES;
}

// Appel uniquement sur la file vidéo. Le même délai que next_au laisse la
// suspension et l’arrêt interrompre une attente, sans modifier la cadence.
- (BOOL)prendrePlaceDecodeur {
    if (dispatch_semaphore_wait(_placesDecodeur, DISPATCH_TIME_NOW) != 0) {
        CFTimeInterval debut = CACurrentMediaTime();
        do {
            if (atomic_load(&_arret) || atomic_load(&_enArrierePlan) || atomic_load(&_reprise)) return NO;
        } while (dispatch_semaphore_wait(_placesDecodeur,
                    dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC)) != 0);
        [_presentation noterAttenteDecodeur:(CACurrentMediaTime() - debut) * 1000];
    }
    if (atomic_load(&_arret) || atomic_load(&_enArrierePlan) || atomic_load(&_reprise) ||
        atomic_load(&_erreurDecodeur)) {
        dispatch_semaphore_signal(_placesDecodeur);
        return NO;
    }
    return YES;
}

- (int)soumettre:(unsigned char *)donnees longueur:(int)longueur type:(int)type
           image:(const AccioVideoFrame *)image {
    BOOL complete = image->frameType == ACCIO_IMAGE_CLE;
    if (type != ACCIO_DONNEES_IMAGE) {
        if (complete && longueur > 3) {
            int codeDebut = donnees[2] == 1 ? 3 : 4;
            if (longueur <= codeDebut) return ACCIO_IMAGE_CLE_DEMANDEE;
            [_parametres addObject:[NSData dataWithBytes:donnees + codeDebut length:(NSUInteger)(longueur - codeDebut)]];
        }
        return ACCIO_IMAGE_ACCEPTEE;
    }
    if (complete) {
        CMVideoFormatDescriptionRef description = NULL;
        if (_format & ACCIO_FORMATS_AV1) description = [self descriptionAV1:donnees longueur:(size_t)longueur];
        else if (_format & (ACCIO_FORMATS_H264 | ACCIO_FORMATS_HEVC)) description = [self descriptionParametres];
        if (!description) {
            free(donnees);
            _causeCle = @"parametres";
            return ACCIO_IMAGE_CLE_DEMANDEE;
        }
        if (!_description || !CMFormatDescriptionEqual(_description, description)) {
            [self fermerDecodeur];
            [self oublierDescription];
            _description = description;
            [self bureauApplyNativeVideoGeometry];
        } else {
            CFRelease(description);
        }
        [self bureauVerifierImageComplete:longueur];
    }
    if (!_description || (!complete && _attendreCle)) {
        free(donnees);
        _causeCle = @"sans_description";
        return ACCIO_IMAGE_CLE_DEMANDEE;
    }
    if (!_decodeur && ![self ouvrirDecodeur]) {
        free(donnees);
        return ACCIO_IMAGE_CLE_DEMANDEE;
    }
    // CoreMedia exige un PTS unique dans un flux. L'horloge de soumission VT
    // est donc l'ordre local à la cadence nominale ; elle ne cadence pas Metal.
    // Le PTS source brut reste intact dans _ptsNs pour la récupération, la
    // corrélation hôte et les traces, même s'il est égal au précédent ou recule.
    CMTime tempsDecodeur = CMTimeMake((int64_t)(_ordreDecode + 1), MAX(1, _imagesParSeconde));
    CMSampleBufferRef echantillon = [self echantillon:donnees longueur:(size_t)longueur presentation:tempsDecodeur];
    if (!echantillon) {
        _causeCle = @"echantillon";
        return ACCIO_IMAGE_CLE_DEMANDEE;
    }
    // Deux décodages au plus. Une seule place suffit pour repartir : la vidange
    // de toutes les sorties VT est réservée à la fermeture du décodeur.
    if (![self prendrePlaceDecodeur]) {
        CFRelease(echantillon);
        return ACCIO_IMAGE_ACCEPTEE;
    }
    uint64_t generation = atomic_load(&_generation);
    uint64_t numero = _numeroRecu;
    uint64_t ptsNs = _ptsNs;
    uint64_t ordre = ++_ordreDecode;
    uint32_t flags = _flagsRecus;
    uint32_t indiceReseau = _indiceReseau;
    CFTimeInterval reception = _reception;
    AccioEtatFile file = _etatFile;
    double ageMs = _ageAuRetraitMs;
    NSData *maitrise = _maitrise, *lumiere = _lumiere;
    OSStatus status = VTDecompressionSessionDecodeFrameWithOutputHandler(_decodeur, echantillon,
        kVTDecodeFrame_EnableAsynchronousDecompression, NULL,
        ^(OSStatus etat, VTDecodeInfoFlags infos, CVImageBufferRef pixels, CMTime pts, CMTime duree) {
            (void)pts; (void)duree;
            BOOL obsolete = atomic_load(&self->_arret) || atomic_load(&self->_enArrierePlan) ||
                atomic_load(&self->_reprise) || generation != atomic_load(&self->_generation);
            BOOL reinitialiser = etat == kVTVideoDecoderBadDataErr || etat == kVTInvalidSessionErr ||
                etat == kVTVideoDecoderMalfunctionErr;
            if (!obsolete && reinitialiser) atomic_store(&self->_erreurDecodeur, etat);
            dispatch_semaphore_signal(self->_placesDecodeur);
            if (obsolete) return;
            CFTimeInterval maintenant = CACurrentMediaTime();
            if (self->_mesurerDecode) {
                double us = (maintenant - reception) * 1000000.0;
                if (us >= 0 && isfinite(us)) punktfunk_connection_report_decode_us(self->_nativeConnection,
                    (uint32_t)MIN(us, (double)UINT32_MAX));
            }
            if (etat == noErr && !pixels && (infos & kVTDecodeInfo_FrameDropped)) {
                [self->_presentation noterAbandonDecodage];
                return; // surcharge : ne pas ajouter un IDR à la charge existante
            }
            if (etat != noErr || !pixels) {
                [self->_presentation noterErreurDecodage];
                BureauDiagEvent(@"video_decode_error", @{@"status": @(etat), @"flags": @(infos), @"n": @(numero),
                    @"index": @(indiceReseau), @"frame_flags": @(flags), @"generation": @(generation)});
                // Un rejet de référence peut rendre toute la chaîne suivante indécodable.
                // La file vidéo recrée la session et redemande une seule image autonome.
                if (!reinitialiser) punktfunk_connection_recovery_on_no_output(self->_nativeConnection);
                return;
            }
            if (!atomic_exchange(&self->_sortieObservee, true)) {
                id transfert = CFBridgingRelease(CVBufferCopyAttachment(pixels,
                    kCVImageBufferTransferFunctionKey, NULL));
                id primaires = CFBridgingRelease(CVBufferCopyAttachment(pixels,
                    kCVImageBufferColorPrimariesKey, NULL));
                id matrice = CFBridgingRelease(CVBufferCopyAttachment(pixels,
                    kCVImageBufferYCbCrMatrixKey, NULL));
                BureauDiagEvent(@"video_pixels", @{@"pixel_format": @(CVPixelBufferGetPixelFormatType(pixels)),
                    @"w": @(CVPixelBufferGetWidth(pixels)), @"h": @(CVPixelBufferGetHeight(pixels)),
                    @"transfer": [transfert isKindOfClass:NSString.class] ? transfert : (id)NSNull.null,
                    @"primaries": [primaires isKindOfClass:NSString.class] ? primaires : (id)NSNull.null,
                    @"matrix": [matrice isKindOfClass:NSString.class] ? matrice : (id)NSNull.null,
                    @"generation": @(generation)});
            }
            [self->_presentation noterDecodage:maintenant reception:reception];
            bool garder = false;
            PunktfunkStatus recup = punktfunk_connection_recovery_on_decoded(self->_nativeConnection,
                flags, false, PUNKTFUNK_ANCHOR_EVIDENCE_UNAVAILABLE, ordre, &garder, NULL);
            if (recup != PUNKTFUNK_STATUS_OK) {
                atomic_store(&self->_nativeStatus, recup);
                return;
            }
            if (garder) {
                [self->_presentation noterAttenteRecuperation];
                return; // décode la chaîne, conserve la dernière image saine à l'écran
            }
            if (maitrise && !CVBufferHasAttachment(pixels, kCVImageBufferMasteringDisplayColorVolumeKey)) {
                CVBufferSetAttachment(pixels, kCVImageBufferMasteringDisplayColorVolumeKey,
                    (__bridge CFDataRef)maitrise, kCVAttachmentMode_ShouldPropagate);
            }
            if (lumiere && !CVBufferHasAttachment(pixels, kCVImageBufferContentLightLevelInfoKey)) {
                CVBufferSetAttachment(pixels, kCVImageBufferContentLightLevelInfoKey,
                    (__bridge CFDataRef)lumiere, kCVAttachmentMode_ShouldPropagate);
            }
            [self->_presentation presenterPixels:pixels numero:numero pts:ptsNs reception:reception
                                       decodage:maintenant generation:generation file:file ageMs:ageMs];
        });
    CFRelease(echantillon);
    if (status != noErr) {
        // Apple garantit que le handler n'est pas appelé si DecodeFrame refuse l'AU.
        dispatch_semaphore_signal(_placesDecodeur);
        [_presentation noterErreurDecodage];
        BureauDiagEvent(@"video_decode_refused", @{@"status": @(status), @"n": @(numero)});
        if (status == kVTVideoDecoderBadDataErr || status == kVTInvalidSessionErr ||
            status == kVTVideoDecoderMalfunctionErr) {
            atomic_store(&_erreurDecodeur, status);
            return ACCIO_IMAGE_ACCEPTEE; // La réinitialisation sur la file vidéo possède la demande.
        }
        _causeCle = @"decodage";
        return ACCIO_IMAGE_CLE_DEMANDEE;
    }
    if (complete) {
        _attendreCle = NO;
        _cleAttendue = NO;
        BureauDiagEvent(@"key_received", @{@"n": @(numero), @"generation": @(generation)});
    }
    return ACCIO_IMAGE_ACCEPTEE;
}

@end
