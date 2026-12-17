// Accio PC: the native session runs on its own operation; the pictures are counted here per
// second for the diagnostic and the cursor delay.
#import "AccioConnexion.h"
#import "StreamInput.h"
#import "AccioOutils.h"
#import "AccioSon.h"
#import "AccioPresentationVideo.h"
#import "../Utility/BureauDiag.h"
#import "../Utility/BureauCanal.h"
#import "TailscaleBridge.h"

#include "StreamTypes.h"
#include "AccioIdentiteSession.h"
#include <os/lock.h>
#include <stdatomic.h>
#include <limits.h>
#include <math.h>

static atomic_bool bureauAudioMuted;
static _Atomic unsigned long long bureauReceivedBytes;

void BureauSetAudioMuted(bool muted) {
    atomic_store(&bureauAudioMuted, muted);
}

unsigned long long BureauTakeReceivedBytes(void) {
    return atomic_exchange(&bureauReceivedBytes, 0);
}

static PunktfunkConnection *nativeInput;
static AccioPunktfunkPads nativePads;
static unsigned nativePointerReports;
static int nativePointerStatus;

static NSLock *InputLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

// Detaching waits for the current input call before the session frees its handle.
static void SelectInput(PunktfunkConnection *connection) {
    [InputLock() lock];
    nativeInput = connection;
    nativePointerReports = 0;
    nativePointerStatus = PUNKTFUNK_STATUS_OK;
    memset(&nativePads, 0, sizeof(nativePads));
    [InputLock() unlock];
}

// Diagnostic: inputs handed to the connection, those it refused, and the last refusal
static atomic_uint inputSent, inputFailed;
static atomic_int inputLastError;
static atomic_uint touchesSeen;

void AccioInputCounts(unsigned *sent, unsigned *failed, int *lastError, unsigned *touches) {
    *sent = atomic_load(&inputSent);
    *failed = atomic_load(&inputFailed);
    *lastError = atomic_load(&inputLastError);
    *touches = atomic_load(&touchesSeen);
}

void AccioInputTouchSeen(void) {
    atomic_fetch_add(&touchesSeen, 1);
}

static int RouteInput(int (^native)(PunktfunkConnection *)) {
    BOOL principale = NSThread.isMainThread;
    if (principale) BureauDiagEtape(BureauEntree);
    [InputLock() lock];
    int result = nativeInput ? native(nativeInput) : PUNKTFUNK_STATUS_CLOSED;
    [InputLock() unlock];
    if (principale) BureauDiagEtape(BureauHorsRendu);
    if (result == PUNKTFUNK_STATUS_OK) {
        atomic_fetch_add(&inputSent, 1);
    } else {
        atomic_fetch_add(&inputFailed, 1);
        atomic_store(&inputLastError, result);
    }
    return result;
}

// Le statut de lecture indique seulement que le flux est fermé. Le motif du moteur
// reste disponible sur cette connexion jusqu’à sa libération.
static PunktfunkStatus StatutFinSession(PunktfunkConnection *connection, PunktfunkStatus status, BOOL ouverte) {
    if (!ouverte || status != PUNKTFUNK_STATUS_CLOSED) return status;
    uint8_t motif = PUNKTFUNK_END_REASON_NONE;
    PunktfunkStatus lecture = punktfunk_connection_end_reason(connection, &motif);
    BureauDiagEvent(@"stream_close", @{@"status": @(status), @"reason": @(motif), @"read": @(lecture)});
    if (lecture == PUNKTFUNK_STATUS_OK && motif == PUNKTFUNK_END_REASON_HOST_ENDED) {
        return PUNKTFUNK_STATUS_OK;
    }
    return status;
}

int AccioSendMouseMoveEvent(short dx, short dy) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkMouseMove(c, dx, dy); });
}
int AccioSendMousePositionEvent(short x, short y, short width, short height) {
    return RouteInput(^int(PunktfunkConnection *c) {
        int status = AccioPunktfunkMousePosition(c, x, y, width, height);
        // First pointer send and status changes only, bounded per connection.
        // No coordinates, keystrokes or clipboard contents enter the diagnostic.
        if (nativePointerReports < 4 && (!nativePointerReports || status != nativePointerStatus)) {
            BureauDiagEvent(@"pointer_native", @{@"status": @(status), @"width": @(width), @"height": @(height)});
            ++nativePointerReports;
        }
        nativePointerStatus = status;
        return status;
    });
}
int AccioSendMouseButtonEvent(char action, int button) {
    return RouteInput(^int(PunktfunkConnection *c) {
        if (button < 1 || button > 5) return PUNKTFUNK_STATUS_INVALID_ARG;
        return AccioPunktfunkMouseButton(c, (uint8_t)action, (uint8_t)button);
    });
}
int AccioSendHighResScrollEvent(short amount) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, amount, false); });
}
int AccioSendHighResHScrollEvent(short amount) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, amount, true); });
}
int AccioSendScrollEvent(signed char clicks) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, (short)(clicks * 120), false); });
}
int AccioSendHScrollEvent(signed char clicks) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, (short)(clicks * 120), true); });
}
int AccioSendShortcut(uint8_t key, uint8_t modifiers) {
    return RouteInput(^int(PunktfunkConnection *c) {
        return AccioPunktfunkShortcut(c, key, modifiers);
    });
}
int AccioSendKeyboardEvent2(short key, char action, char modifiers, char flags) {
    return RouteInput(^int(PunktfunkConnection *c) {
        return AccioPunktfunkKeyboard(c, (uint16_t)key, (uint8_t)action, (uint8_t)modifiers, (uint8_t)flags);
    });
}
int AccioSendKeyboardEvent(short key, char action, char modifiers) {
    return AccioSendKeyboardEvent2(key, action, modifiers, 0);
}
int AccioSendUtf8TextEvent(const char *text, unsigned int length) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkText(c, text, length); });
}
void AccioRequestIdrFrame(void) {
    RouteInput(^int(PunktfunkConnection *c) { return punktfunk_connection_request_keyframe(c); });
}
int AccioSendMultiControllerEvent(short number, short mask, int buttons,
    unsigned char lt, unsigned char rt, short lx, short ly, short rx, short ry) {
    return RouteInput(^int(PunktfunkConnection *c) {
        if (number < 0 || number >= 16) return PUNKTFUNK_STATUS_INVALID_ARG;
        return AccioPunktfunkPadState(c, &nativePads, (uint8_t)number, (uint16_t)mask,
            (uint32_t)buttons, lt, rt, lx, ly, rx, ry);
    });
}
int AccioSendControllerArrivalEvent(uint8_t number, uint16_t mask, uint8_t type,
    uint32_t buttons, uint16_t capabilities) {
    return RouteInput(^int(PunktfunkConnection *c) {
        return AccioPunktfunkPadArrival(c, &nativePads, number, mask);
    });
}

// These paths had no active transport in the native client. Keep their explicit
// unsupported result until conversion and device tests are completed.
int AccioSendControllerMotionEvent(uint8_t pad, uint8_t type, float x, float y, float z) {
    return ACCIO_NON_PRIS_EN_CHARGE;
}
int AccioSendControllerBatteryEvent(uint8_t pad, uint8_t state, uint8_t percent) {
    return ACCIO_NON_PRIS_EN_CHARGE;
}
int AccioSendControllerTouchEvent(uint8_t pad, uint8_t event, uint32_t finger, float x, float y, float pressure) {
    return ACCIO_NON_PRIS_EN_CHARGE;
}
uint32_t AccioGetHostFeatureFlags(void) { return 0; }
int AccioSendPenEvent(uint8_t event, uint8_t tool, uint8_t buttons, float x, float y,
    float pressure, float major, float minor, uint16_t rotation, uint8_t tilt) {
    return ACCIO_NON_PRIS_EN_CHARGE;
}

// The window in progress becomes the published one after a full second.
// Lost: pictures the network did not deliver (the core's unrecoverable drops). A number
// skipped on the phone (app in the background, decoder behind) is no network loss.
static os_unfair_lock verrouImages = OS_UNFAIR_LOCK_INIT;
static AccioFenetreVideo fenetreEnCours, fenetreFinie;
static BOOL imagesCommencees;
static uint64_t pertesReseauVues;
static BOOL pertesReseauConnues;

// Ferme des secondes entières même sans nouvelle AU. Une longue inactivité produit
// une fenêtre vide, jamais la dernière cadence active répétée dans le diagnostic.
static void AccioCloreFenetre(CFTimeInterval maintenant) {
    if (!imagesCommencees) {
        fenetreEnCours.debut = maintenant;
        imagesCommencees = YES;
        return;
    }
    double secondes = floor(maintenant - fenetreEnCours.debut);
    if (secondes < 1) return;
    CFTimeInterval fin = fenetreEnCours.debut + secondes;
    fenetreFinie = secondes == 1 ? fenetreEnCours : (AccioFenetreVideo){.debut = fin - 1};
    fenetreFinie.fin = fin;
    fenetreEnCours = (AccioFenetreVideo){.debut = fin};
}

static void AccioRepartirImages(void) {
    os_unfair_lock_lock(&verrouImages);
    imagesCommencees = NO;
    pertesReseauConnues = NO;
    fenetreEnCours = fenetreFinie = (AccioFenetreVideo){0};
    AccioCloreFenetre(CACurrentMediaTime());
    os_unfair_lock_unlock(&verrouImages);
}

void AccioCompterPertesReseau(uint64_t total) {
    os_unfair_lock_lock(&verrouImages);
    AccioCloreFenetre(CACurrentMediaTime());
    if (pertesReseauConnues && total > pertesReseauVues) {
        int nouvelles = (int)MIN(total - pertesReseauVues, (uint64_t)INT_MAX / 2);
        fenetreEnCours.perdues += nouvelles;
        fenetreEnCours.images += nouvelles;
    }
    pertesReseauVues = total;
    pertesReseauConnues = YES;
    os_unfair_lock_unlock(&verrouImages);
}

void AccioCompterReception(const PunktfunkFrame *frame, uint32_t hostUs) {
    if (!frame) return;
    atomic_fetch_add(&bureauReceivedBytes, (unsigned long long)frame->len);
    uint16_t traitementPC = (uint16_t)MIN(UINT16_MAX, hostUs / 100);
    CFTimeInterval maintenant = CACurrentMediaTime();
    os_unfair_lock_lock(&verrouImages);
    AccioCloreFenetre(maintenant);
    if (traitementPC) {
        fenetreEnCours.mesurees++;
        fenetreEnCours.traitementPC += traitementPC;
    }
    fenetreEnCours.recues++;
    fenetreEnCours.images++;
    os_unfair_lock_unlock(&verrouImages);
}

int AccioSoumettreImage(AccioRenduVideo *rendu, const PunktfunkFrame *frame, uint8_t codec,
                        uint64_t presentationUs, uint32_t hostUs) {
    if (!frame || frame->len > INT_MAX) return ACCIO_IMAGE_CLE_DEMANDEE;
    size_t cursor = 0, length = 0, pictureLength = 0;
    const uint8_t *part = NULL;
    enum AccioVideoPart type;
    PunktfunkStatus status;
    while ((status = AccioPunktfunkNextVideoPart(frame, codec, &cursor, &part, &length, &type)) == PUNKTFUNK_STATUS_OK) {
        if (type == ACCIO_VIDEO_PICTURE) pictureLength += length;
    }
    if (status != PUNKTFUNK_STATUS_NO_FRAME || !pictureLength) return ACCIO_IMAGE_CLE_DEMANDEE;
    unsigned char *picture = malloc(pictureLength);
    if (!picture) return ACCIO_IMAGE_CLE_DEMANDEE;
    AccioVideoFrame unit = {0};
    unit.frameNumber = (int)(frame->frame_index + 1);
    unit.frameType = (frame->flags & PUNKTFUNK_FLAG_SOF) ? ACCIO_IMAGE_CLE : ACCIO_IMAGE_DIFFERENCE;
    unit.fullLength = (int)frame->len;
    unit.presentationTimeUs = presentationUs;
    unit.receiveTimeUs = frame->received_ns / 1000;
    unit.enqueueTimeUs = unit.receiveTimeUs;
    unit.frameHostProcessingLatency = (uint16_t)MIN(UINT16_MAX, hostUs / 100);
    cursor = 0;
    size_t written = 0;
    while (AccioPunktfunkNextVideoPart(frame, codec, &cursor, &part, &length, &type) == PUNKTFUNK_STATUS_OK) {
        if (type == ACCIO_VIDEO_PICTURE) {
            memcpy(picture + written, part, length);
            written += length;
        } else {
            int result = [rendu soumettre:(unsigned char *)part longueur:(int)length
                                     type:(int)type image:&unit];
            if (result != ACCIO_IMAGE_ACCEPTEE) { free(picture); return result; }
        }
    }
    return [rendu soumettre:picture longueur:(int)pictureLength
                       type:ACCIO_DONNEES_IMAGE image:&unit];
}

@implementation AccioConnexion {
    AccioParametresSession *_nativeConfig;
    atomic_bool _nativeStop;
    AccioRenduVideo *_rendu;
    id<AccioSessionDelegue> _delegue;
    atomic_int _format;
}

// One session at a time: the next one waits until the previous transport is closed.
+ (NSLock *)verrou {
    static NSLock *verrou;
    static dispatch_once_t une;
    dispatch_once(&une, ^{ verrou = [NSLock new]; });
    return verrou;
}

- (instancetype)initAvecParametres:(AccioParametresSession *)parametres rendu:(AccioRenduVideo *)rendu
                           delegue:(id<AccioSessionDelegue>)delegue {
    self = [super init];
    if (self) {
        _nativeConfig = parametres;
        _rendu = rendu;
        _delegue = delegue;
        atomic_init(&_nativeStop, false);
        atomic_init(&_format, 0);
    }
    return self;
}

- (void)main {
    NSLock *verrou = [AccioConnexion verrou];
    [verrou lock];
    [self runNativeConnection];
    [verrou unlock];
}

- (void)arreter {
    atomic_store(&_nativeStop, true);
}

- (BOOL)fenetreVideo:(AccioFenetreVideo *)fenetre {
    os_unfair_lock_lock(&verrouImages);
    AccioCloreFenetre(CACurrentMediaTime());
    BOOL complete = fenetreFinie.fin != 0;
    if (complete) *fenetre = fenetreFinie;
    os_unfair_lock_unlock(&verrouImages);
    return complete;
}

// Shown in the diagnostic: codec, 4:4:4 sampling, then SDR or HDR for 10 bits.
- (NSString *)nomCodec {
    int format = atomic_load(&_format);
    NSString *nom;
    if (format & ACCIO_FORMATS_H264) {
        nom = @"H.264";
    } else if (format & ACCIO_FORMATS_HEVC) {
        nom = (format & ACCIO_FORMATS_10_BITS) ? @"HEVC Main 10" : @"HEVC";
    } else if (format & ACCIO_FORMATS_AV1) {
        nom = (format & ACCIO_FORMATS_10_BITS) ? @"AV1 10-bit" : @"AV1";
    } else {
        return @"UNKNOWN";
    }
    if (format & ACCIO_FORMATS_10_BITS) nom = [nom stringByAppendingString:_rendu.nativeHdr ? @" HDR" : @" SDR"];
    BOOL complet = 0 != (format & (ACCIO_FORMAT_H264_444 | ACCIO_FORMAT_HEVC_444 | ACCIO_FORMAT_HEVC_10_444 |
                                  ACCIO_FORMAT_AV1_444 | ACCIO_FORMAT_AV1_10_444));
    return complet ? [nom stringByAppendingString:@" (4:4:4)"] : nom;
}

- (BOOL)getRttMillis:(double *)rtt variance:(double *)variance {
    [InputLock() lock];
    BOOL available = nativeInput && AccioPunktfunkRttMillis(nativeInput, rtt);
    [InputLock() unlock];
    if (available) *variance = NAN;
    return available;
}

// Rendu préparé et démarré sur le fil principal. Dans sa propre méthode : un bloc écrit dans
// runNativeConnection vivrait jusqu'à la fin de sa portée, et ses « goto cleanup » ne pourraient
// plus le sauter.
- (void)demarrerRendu:(AccioRenduVideo *)rendu format:(int)format imagesParSeconde:(int)rate
            connexion:(PunktfunkConnection *)connection {
    dispatch_sync(dispatch_get_main_queue(), ^{
        [rendu preparerFormat:format imagesParSeconde:rate];
        AccioRepartirImages();
        atomic_store(&self->_format, format);
        [rendu setNativeConnection:connection];
        [rendu demarrer];
    });
}

// This operation owns the transport until every media consumer has stopped.
// Forme et dernière position du pointeur, sans attendre : la boucle repasse toutes les 10 ms au plus.
- (void)relayerCurseur:(PunktfunkConnection *)connection largeur:(uint32_t)largeur hauteur:(uint32_t)hauteur {
    PunktfunkCursorShape forme = {0};
    if (punktfunk_connection_next_cursor_shape(connection, &forme, 0) == PUNKTFUNK_STATUS_OK &&
        forme.w && forme.h && forme.rgba && forme.len >= (size_t)forme.w * forme.h * 4) {
        NSData *pixels = [NSData dataWithBytes:forme.rgba length:(size_t)forme.w * forme.h * 4];
        CGDataProviderRef source = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
        CGColorSpaceRef couleurs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGImageRef image = CGImageCreate(forme.w, forme.h, 8, 32, (size_t)forme.w * 4, couleurs,
            kCGBitmapByteOrderDefault | (CGBitmapInfo)kCGImageAlphaLast, source, NULL, false,
            kCGRenderingIntentDefault);
        CGColorSpaceRelease(couleurs);
        CGDataProviderRelease(source);
        if (image) {
            [_delegue curseurForme:[UIImage imageWithCGImage:image]
                            taille:CGSizeMake((double)forme.w / largeur, (double)forme.h / hauteur)
                        pointChaud:CGPointMake((double)forme.hot_x / forme.w, (double)forme.hot_y / forme.h)];
            CGImageRelease(image);
        }
    }
    PunktfunkCursorState etat = {0};
    BOOL recu = NO;
    while (punktfunk_connection_next_cursor_state(connection, &etat, 0) == PUNKTFUNK_STATUS_OK) recu = YES;
    if (recu) {
        // Bit 0 : visible. Bit 1 : un jeu a pris le pointeur, il ne se montre pas.
        [_delegue curseurVisible:(etat.flags & 3) == 1
                        position:CGPointMake((etat.x + 0.5) / largeur, (etat.y + 0.5) / hauteur)];
    }
}

- (void)runNativeConnection {
    SelectInput(NULL);
    PunktfunkStatus status = PUNKTFUNK_STATUS_INVALID_ARG;
    AccioParametresSession *config = _nativeConfig;
    AccioRenduVideo *rendu = _rendu;
    NSString *host = [AccioAdresse hote:config.hote];
    if (!host.length || config.nativeServerPin.length != 32 || !config.nativeClientCertificate.length ||
        !config.nativeClientKey.length || config.largeur < 2 || config.hauteur < 2 ||
        config.imagesParSeconde < 1 || config.debit < 1) {
        [_delegue etape:@"réglages" finie:status];
        [_delegue sessionFermee:status];
        return;
    }
    PunktfunkConnectOpts options = {0};
    options.struct_size = sizeof(options);
    options.host = host.UTF8String;
    options.port = config.nativePort;
    if ([host isEqual:@"127.0.0.1"]) {
        [_delegue etapeCommencee:@"relais"];
        options.port = MBTailscaleNativeMediaPort(config.nativeRelayKey.UTF8String,
            [AccioAdresse port:config.hote], config.nativePort);
        [_delegue etape:@"relais" finie:options.port ? PUNKTFUNK_STATUS_OK : PUNKTFUNK_STATUS_INVALID_ARG];
        if (!options.port) {
            [_delegue sessionFermee:PUNKTFUNK_STATUS_INVALID_ARG];
            return;
        }
    }
    options.pin_sha256 = config.nativeServerPin.bytes;
    options.client_cert_pem = config.nativeClientCertificate.UTF8String;
    options.client_key_pem = config.nativeClientKey.UTF8String;
    // ML-DSA-87 identity offered on every connect. The PC's pin is dialed only once its engine
    // holds this app's key (channel proof); confirmed, the classical pin is no longer a fallback.
    if (config.nativePqCertificate.length && config.nativePqKey.length) {
        options.pq_cert_pem = config.nativePqCertificate.UTF8String;
        options.pq_key_pem = config.nativePqKey.UTF8String;
        if (config.nativePqPin.length == 32) {
            options.pq_pin_sha256 = config.nativePqPin.bytes;
            options.pq_pin_confirmed = config.nativePqConfirmed ? 1 : 0;
        }
    }
    options.width = config.largeur;
    options.height = config.hauteur;
    options.refresh_hz = config.imagesParSeconde;
    // Le plafond borne le régulateur automatique et ses sondes, sans figer le débit
    // lorsque le réseau ou le décodeur ne peuvent plus soutenir la qualité demandée.
    options.bitrate_kbps = 0;
    punktfunk_set_bitrate_ceiling_kbps((uint32_t)config.debit);
    options.timeout_ms = 15000;
    options.audio_channels = ACCIO_SON_CANAUX(config.audio);
    options.gamepad = PUNKTFUNK_GAMEPAD_XBOX360;
    options.video_caps = PUNKTFUNK_VIDEO_CAP_HOST_TIMING;
    // Pointeur envoyé à part et dessiné ici, comme Chrome Remote Desktop : il suit le doigt sans
    // attendre l'image. Un PC qui ne sait pas l'envoyer le laisse dans l'image.
    options.client_caps |= PUNKTFUNK_CLIENT_CAP_CURSOR;
    int formats = config.formatsVideo;
    if (formats & ACCIO_FORMATS_H264) options.video_codecs |= PUNKTFUNK_CODEC_H264;
    if (formats & ACCIO_FORMATS_HEVC) options.video_codecs |= PUNKTFUNK_CODEC_HEVC;
    if (formats & ACCIO_FORMATS_AV1) options.video_codecs |= PUNKTFUNK_CODEC_AV1;
    // AV1 d'abord, sauf quand la couleur complète est proposée : à ce débit, le HEVC 4:4:4 garde
    // le texte plus net que l'AV1, que l'iPhone ne décode qu'en 4:2:0. Le PC qui n'encode pas
    // l'AV1 retombe sur le HEVC.
    BOOL av1 = (options.video_codecs & PUNKTFUNK_CODEC_AV1) && !(formats & ACCIO_FORMAT_HEVC_444);
    options.preferred_codec = av1 ? PUNKTFUNK_CODEC_AV1 :
        ((options.video_codecs & PUNKTFUNK_CODEC_HEVC) ? PUNKTFUNK_CODEC_HEVC : PUNKTFUNK_CODEC_H264);
    if (formats & ACCIO_FORMATS_10_BITS) {
        options.video_caps |= PUNKTFUNK_VIDEO_CAP_10BIT;
        if ([AccioPresentationVideo hdrDisponible]) options.video_caps |= PUNKTFUNK_VIDEO_CAP_HDR;
    }
    if (formats & ACCIO_FORMAT_HEVC_444) options.video_caps |= PUNKTFUNK_VIDEO_CAP_444;
    BureauDiagEvent(@"video_offer", @{@"relay": @([host isEqual:@"127.0.0.1"]), @"w": @(options.width), @"h": @(options.height),
        @"fps": @(options.refresh_hz), @"codecs": @(options.video_codecs),
        @"caps": @(options.video_caps), @"ceiling_kbps": @(config.debit),
        @"hdr_tonemap": @([AccioPresentationVideo hdrDisponible])});
    if (atomic_load(&_nativeStop)) return;
    [_delegue etapeCommencee:@"connexion"];
    uint8_t observedHostPin[32] = {0};
    PunktfunkConnection *connection = AccioPunktfunkOpenObserved(&options, observedHostPin, &status);
    if (!connection) {
        if (!atomic_load(&_nativeStop)) {
            [_delegue etape:@"connexion" finie:status];
            [_delegue sessionFermee:status];
        }
        return;
    }
    [_delegue etape:@"connexion" finie:PUNKTFUNK_STATUS_OK];

    BOOL videoStarted = NO;
    AccioSon *son = nil;
    // Étape en cours jusqu'à l'ouverture de la session ; un échec la note dans cleanup.
    NSString *etape = @"identité";
    [_delegue etapeCommencee:etape];
    {
        // The session's ML-DSA-87 host must be the one proved on the channel: anything else
        // closes it (never a silent downgrade). What the engine now holds is noted for the next one.
        uint8_t pqState = PUNKTFUNK_PQ_PIN_NONE, pqHost[32] = {0};
        if (punktfunk_connection_pq_pin(connection, &pqState, pqHost) == PUNKTFUNK_STATUS_OK &&
            pqState != PUNKTFUNK_PQ_PIN_NONE) {
            NSData *proved = BureauHostPQPin(config.certificat);
            if (proved.length == 32 && memcmp(proved.bytes, pqHost, 32) != 0) {
                BureauDiagEvent(@"pq_session_autre_identite", nil);
                status = PUNKTFUNK_STATUS_CRYPTO;
                goto cleanup;
            }
            BureauHostPQNoteHeld(config.certificat, pqState == PUNKTFUNK_PQ_PIN_CONFIRMED ? 2 : 1);
            BureauDiagEvent(@"pq_session", @{@"s": @(pqState)});
            // Dialed on a pending pin and still pending: the engine's one-time classical retry
            // during the rollover. Allowed by its design, never once confirmed, and recorded.
            if (options.pq_pin_sha256 && pqState == PUNKTFUNK_PQ_PIN_PENDING) {
                BureauDiagEvent(@"pq_session_repli", nil);
            }
        } else if (options.pq_pin_sha256) {
            // Punktfunk reports pin changes, not the current identity. After confirmation,
            // no change is normal; still require the authenticated certificate to match.
            if (!AccioSessionIdentiteConfirmee(options.pq_pin_confirmed,
                                                options.pq_pin_sha256, observedHostPin)) {
                BureauDiagEvent(@"pq_session_absente", nil);
                status = PUNKTFUNK_STATUS_CRYPTO;
                goto cleanup;
            }
            BureauDiagEvent(@"pq_session", @{@"s": @(PUNKTFUNK_PQ_PIN_CONFIRMED)});
        }
    }
    [_delegue etape:etape finie:PUNKTFUNK_STATUS_OK];
    etape = @"format";
    [_delegue etapeCommencee:etape];
    uint8_t codec = 0, depth = 0, chroma = 0, channels = 0;
    uint32_t width = 0, height = 0, rate = 0, sampleRate = 0;
    uint16_t frameUs = 0;
    int format = 0;
    if (punktfunk_connection_codec(connection, &codec) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_color_info(connection, NULL, NULL, NULL, NULL, &depth) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_chroma_format(connection, &chroma) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_mode(connection, &width, &height, &rate) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_audio_channels(connection, &channels) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_audio_sample_rate(connection, &sampleRate) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_audio_frame_us(connection, &frameUs) != PUNKTFUNK_STATUS_OK) {
        status = PUNKTFUNK_STATUS_BAD_PACKET;
        goto cleanup;
    }
    if (chroma == 3 && codec == PUNKTFUNK_CODEC_HEVC && depth == 8) {
        format = ACCIO_FORMAT_HEVC_444;
    } else if (chroma == 1) {
        if (codec == PUNKTFUNK_CODEC_H264 && depth == 8) format = ACCIO_FORMAT_H264;
        if (codec == PUNKTFUNK_CODEC_HEVC) format = depth == 10 ? ACCIO_FORMAT_HEVC_10 : ACCIO_FORMAT_HEVC;
        if (codec == PUNKTFUNK_CODEC_AV1) format = depth == 10 ? ACCIO_FORMAT_AV1_10 : ACCIO_FORMAT_AV1;
    }
    if (!format || !(formats & format) || !width || width > INT_MAX || !height || height > INT_MAX ||
        !rate || rate > INT_MAX || (channels != 2 && channels != 6 && channels != 8) ||
        !sampleRate || sampleRate > INT_MAX || !frameUs || (depth != 8 && depth != 10)) {
        status = PUNKTFUNK_STATUS_UNSUPPORTED;
        goto cleanup;
    }
    {
        uint32_t initialKbps = 0;
        PunktfunkStatus bitrateStatus = punktfunk_connection_bitrate(connection, &initialKbps);
        BureauDiagEvent(@"video_negotiated", @{@"codec": @(codec), @"depth": @(depth),
            @"chroma": @(chroma), @"w": @(width), @"h": @(height), @"fps": @(rate),
            @"initial_kbps": bitrateStatus == PUNKTFUNK_STATUS_OK ? @(initialKbps) : NSNull.null,
            @"ceiling_kbps": @(config.debit), @"presentation": @"metal"});
    }
    [_delegue etape:etape finie:PUNKTFUNK_STATUS_OK];
    etape = @"son";
    [_delegue etapeCommencee:etape];
    son = [[AccioSon alloc] initAvecFrequence:sampleRate canaux:channels
        imagesParTampon:(uint32_t)MAX(1, MIN(UINT16_MAX, (uint64_t)sampleRate * frameUs / 1000000))];
    if (!son) {
        status = PUNKTFUNK_STATUS_IO;
        goto cleanup;
    }
    [_delegue etape:etape finie:PUNKTFUNK_STATUS_OK];
    etape = nil;
    if (atomic_load(&_nativeStop)) goto cleanup;
    [self demarrerRendu:rendu format:format imagesParSeconde:(int)rate connexion:connection];
    videoStarted = YES;
    SelectInput(connection);
    punktfunk_connection_set_cursor_render(connection, true);
    [_delegue sessionOuverte];
    BOOL sonOuvert = NO;
    while (!atomic_load(&_nativeStop)) {
        @autoreleasepool {
            status = [rendu nativeStatus];
            if (status != PUNKTFUNK_STATUS_OK) break;
            // Same callbacks and amplitudes as the current controller implementation.
            // The native policy expires remote leases and emits the corresponding stop.
            for (unsigned i = 0; i < 32; ++i) {
                uint16_t pad = 0, low = 0, high = 0, left = 0, right = 0;
                uint32_t backstop = 0;
                status = punktfunk_connection_next_rumble_cmd2(connection, &pad, &low, &high,
                    &left, &right, &backstop, 0);
                if (status == PUNKTFUNK_STATUS_NO_FRAME) { status = PUNKTFUNK_STATUS_OK; break; }
                if (status != PUNKTFUNK_STATUS_OK) break;
                if (pad >= 16) { status = PUNKTFUNK_STATUS_BAD_PACKET; break; }
                [_delegue vibrationManette:pad basse:low haute:high];
                [_delegue vibrationGachettes:pad gauche:left droite:right];
            }
            if (status != PUNKTFUNK_STATUS_OK) break;
            [self relayerCurseur:connection largeur:width hauteur:height];
            PunktfunkAudioPcm pcm = {0};
            status = punktfunk_connection_next_audio_pcm(connection, &pcm, 10);
            if (status == PUNKTFUNK_STATUS_NO_FRAME) continue;
            if (status != PUNKTFUNK_STATUS_OK) break;
            atomic_fetch_add(&bureauReceivedBytes, pcm.encoded_bytes);
            uint32_t pendingMs = 0;
            punktfunk_connection_pending_audio_ms(connection, &pendingMs);
            // No sound before the picture: what plays while the PC prepares its screen (its
            // device sounds) would come first and be cut when the picture arrives.
            if (atomic_load(&bureauAudioMuted) || ![rendu nativePictureShown]) {
                if (sonOuvert) [son vider];
                sonOuvert = NO;
                continue;
            }
            sonOuvert = YES;
            uint64_t bytes = (uint64_t)pcm.frame_count * pcm.channels * sizeof(float);
            if (!pcm.samples || pcm.channels != channels || !bytes || bytes > UINT32_MAX) {
                status = PUNKTFUNK_STATUS_BAD_PACKET;
                break;
            }
            // Le retard du transport ne mesure pas celui de la sortie audio. Garder les
            // blocs contigus et libérer aussitôt cette boucle partagée avec le curseur.
            if (!atomic_load(&_nativeStop) && ![son ajouter:pcm.samples images:pcm.frame_count attenteMs:pendingMs]) {
                status = PUNKTFUNK_STATUS_IO;
                break;
            }
        }
    }
cleanup:
    if (etape && !atomic_load(&_nativeStop)) [_delegue etape:etape finie:status];
    SelectInput(NULL);
    if (videoStarted) for (uint16_t pad = 0; pad < 16; ++pad) {
        [_delegue vibrationManette:pad basse:0 haute:0];
        [_delegue vibrationGachettes:pad gauche:0 droite:0];
    }
    // Le motif est publié par le transport avant sa fermeture. La fin normale
    // peut animer le retour sans attendre le drainage du son ni la libération QUIC.
    BOOL finConfirmee = !atomic_load(&_nativeStop) && status == PUNKTFUNK_STATUS_CLOSED &&
        StatutFinSession(connection, status, videoStarted) == PUNKTFUNK_STATUS_OK;
    if (finConfirmee) [_delegue sessionFermee:PUNKTFUNK_STATUS_OK];
    if (videoStarted) {
        // Arrêt et attente des callbacks VT hors main, avant libération du transport.
        [rendu arreter];
        dispatch_sync(dispatch_get_main_queue(), ^{ [rendu setNativeConnection:NULL]; });
    }
    [son fermer];
    // Transport loss keeps the PC session available, as with the existing engine.
    // An explicit disconnect uses the companion's authenticated quit command.
    AccioPunktfunkClose(connection, false);
    if (!finConfirmee && !atomic_load(&_nativeStop)) [_delegue sessionFermee:status];
}

@end
