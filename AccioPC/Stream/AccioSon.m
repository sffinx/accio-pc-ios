#import "AccioSon.h"
#import "AccioFluxSon.h"
#import "../Utility/BureauDiag.h"

@import AudioToolbox;
@import AVFoundation;
#import <UIKit/UIKit.h>
#include <os/lock.h>

typedef struct {
    os_unfair_lock verrou;
    AccioFluxSon flux;
    OSStatus erreur;
} AccioAnneau;

static void AccioRemplirTampon(void *contexte, AudioQueueRef file, AudioQueueBufferRef tampon) {
    AccioAnneau *a = contexte;
    os_unfair_lock_lock(&a->verrou);
    uint32_t images = tampon->mAudioDataBytesCapacity / (a->flux.canaux * sizeof(float));
    AccioLireSon(&a->flux, tampon->mAudioData, images);
    os_unfair_lock_unlock(&a->verrou);
    tampon->mAudioDataByteSize = tampon->mAudioDataBytesCapacity;
    OSStatus etat = AudioQueueEnqueueBuffer(file, tampon, 0, NULL);
    if (etat != noErr) {
        os_unfair_lock_lock(&a->verrou);
        a->erreur = etat;
        os_unfair_lock_unlock(&a->verrou);
    }
}

// Same channel order as the PC sends: L R C LFE, then the surrounds.
static AudioChannelLayoutTag AccioDisposition(uint8_t canaux) {
    switch (canaux) {
        case 1: return kAudioChannelLayoutTag_Mono;
        case 2: return kAudioChannelLayoutTag_Stereo;
        case 6: return kAudioChannelLayoutTag_MPEG_5_1_A;
        case 8: return kAudioChannelLayoutTag_MPEG_7_1_C;
        default: return 0;
    }
}

@implementation AccioSon {
    AudioQueueRef _file;
    AccioAnneau *_anneau;
    BOOL _sessionActive;
    BOOL _interrompue;
    double _dernierBloc, _dernierRapport, _intervalleMax;
    uint32_t _attenteMax;
    NSArray<id<NSObject>> *_observateurs;
}

- (instancetype)initAvecFrequence:(uint32_t)frequence canaux:(uint8_t)canaux
                  imagesParTampon:(uint32_t)imagesParTampon {
    self = [super init];
    if (!self || !frequence || !AccioDisposition(canaux) || !imagesParTampon ||
        imagesParTampon > UINT16_MAX) return nil;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSError *erreur = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayback
                  withOptions:AVAudioSessionCategoryOptionMixWithOthers error:&erreur] ||
        ![session setActive:YES error:&erreur]) {
        AccioTrace(AccioErreur, @"Session audio refusée : %@", erreur);
        return nil;
    }
    _sessionActive = YES;
    // The PC's rate as the device's own, when the route allows it: no resampling then.
    [session setPreferredSampleRate:frequence error:nil];

    size_t octetsParImage = canaux * sizeof(float);
    _anneau = calloc(1, sizeof *_anneau);
    if (_anneau) {
        _anneau->verrou = OS_UNFAIR_LOCK_INIT;
        AccioFluxSon *flux = &_anneau->flux;
        flux->capacite = AccioCapaciteSon(frequence, imagesParTampon);
        flux->canaux = canaux;
        flux->frequence = frequence;
        flux->bloc = imagesParTampon;
        flux->pcm = calloc(flux->capacite, octetsParImage);
        AccioViderSon(flux);
    }
    if (!_anneau || !_anneau->flux.pcm) {
        [self fermer];
        return nil;
    }
    AudioStreamBasicDescription format = {
        .mSampleRate = frequence,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
        .mBytesPerPacket = (UInt32)octetsParImage,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = (UInt32)octetsParImage,
        .mChannelsPerFrame = canaux,
        .mBitsPerChannel = 32,
    };
    OSStatus etat = AudioQueueNewOutput(&format, AccioRemplirTampon, _anneau, NULL, NULL, 0, &_file);
    AudioChannelLayout disposition = {.mChannelLayoutTag = AccioDisposition(canaux)};
    if (etat == noErr && disposition.mChannelLayoutTag) {
        etat = AudioQueueSetProperty(_file, kAudioQueueProperty_ChannelLayout, &disposition, sizeof disposition);
    }
    // At least 15 ms queued in the system, and never fewer than two buffers.
    double ms = imagesParTampon * 1000.0 / frequence;
    unsigned tampons = ms < 15 ? 2 * (unsigned)ceil(15 / ms) : 2;
    for (unsigned i = 0; etat == noErr && i < tampons; i++) {
        AudioQueueBufferRef tampon = NULL;
        etat = AudioQueueAllocateBuffer(_file, (UInt32)(imagesParTampon * octetsParImage), &tampon);
        if (etat != noErr) break;
        memset(tampon->mAudioData, 0, tampon->mAudioDataBytesCapacity);
        tampon->mAudioDataByteSize = tampon->mAudioDataBytesCapacity;
        etat = AudioQueueEnqueueBuffer(_file, tampon, 0, NULL);
    }
    if (etat == noErr) etat = AudioQueueStart(_file, NULL);
    if (etat != noErr) {
        AccioTrace(AccioErreur, @"File audio refusée : %d", (int)etat);
        [self fermer];
        return nil;
    }
    BureauDiagEvent(@"audio_output", @{@"hz":@(frequence), @"channels":@(canaux),
        @"frames":@(imagesParTampon), @"buffers":@(tampons), @"device_hz":@(session.sampleRate),
        @"io_ms":@(session.IOBufferDuration * 1000), @"output_ms":@(session.outputLatency * 1000)});
    [self suivreInterruptions];
    return self;
}

- (void)suivreInterruptions {
    __weak AccioSon *faible = self;
    NSNotificationCenter *centre = NSNotificationCenter.defaultCenter;
    id appel = [centre addObserverForName:AVAudioSessionInterruptionNotification
                                   object:AVAudioSession.sharedInstance queue:nil
                               usingBlock:^(NSNotification *note) {
        NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
        [faible interrompre:type.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan];
    }];
    // The end of an interruption is not always announced: coming back to the app resumes too.
    void (^retour)(NSNotification *) = ^(NSNotification *note) { [faible interrompre:NO]; };
    id actif = [centre addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                    queue:nil usingBlock:retour];
    id premierPlan = [centre addObserverForName:UIApplicationWillEnterForegroundNotification object:nil
                                          queue:nil usingBlock:retour];
    _observateurs = @[appel, actif, premierPlan];
}

- (void)interrompre:(BOOL)debut {
    @synchronized (self) {
        if (!_file) return;
        if (debut) {
            _interrompue = YES;
            AudioQueuePause(_file);
            [self vider];
        } else if (_interrompue && AudioQueueStart(_file, NULL) == noErr) {
            _interrompue = NO;
        }
    }
}

- (void)vider {
    AccioAnneau *a = _anneau;
    if (!a) return;
    os_unfair_lock_lock(&a->verrou);
    AccioViderSon(&a->flux);
    os_unfair_lock_unlock(&a->verrou);
}

- (BOOL)ajouter:(const float *)echantillons images:(uint32_t)images attenteMs:(uint32_t)attente {
    AccioAnneau *a = _anneau;
    if (!a || !echantillons || !images) return NO;
    double maintenant = BureauDiagUptime();
    if (_dernierBloc > 0) _intervalleMax = MAX(_intervalleMax, maintenant - _dernierBloc);
    _dernierBloc = maintenant;
    _attenteMax = MAX(_attenteMax, attente);
    BOOL publier = maintenant - _dernierRapport >= 1;
    os_unfair_lock_lock(&a->verrou);
    AccioFluxSon *flux = &a->flux;
    AccioEcrireSon(flux, echantillons, images);
    OSStatus erreur = a->erreur;
    AccioMesuresSon mesures = flux->mesures;
    if (publier) flux->mesures = (AccioMesuresSon){0};
    os_unfair_lock_unlock(&a->verrou);
    if (erreur != noErr) {
        BureauDiagEvent(@"audio_queue_error", @{@"status":@(erreur)});
        return NO;
    }
    // Aucune allocation ni écriture de journal dans le callback AudioQueue.
    if (publier) {
        double ms = 1000.0 / flux->frequence;
        BureauDiagEvent(@"audio_window", @{@"gap_ms":@(_intervalleMax * 1000),
            @"native_ms_max":@(_attenteMax), @"ring_ms_max":@(mesures.pic * ms),
            @"pcm_ms":@(mesures.lues * ms), @"empty_ms":@(mesures.muettes * ms),
            @"trim_ms":@(mesures.ecourtees * ms), @"drains":@(mesures.ruptures)});
        _intervalleMax = 0;
        _attenteMax = 0;
        _dernierRapport = maintenant;
    }
    return YES;
}

- (void)fermer {
    for (id observateur in _observateurs) [NSNotificationCenter.defaultCenter removeObserver:observateur];
    _observateurs = nil;
    @synchronized (self) {
        if (_file) {
            // Synchronous: no buffer callback runs once these return.
            AudioQueueStop(_file, true);
            AudioQueueDispose(_file, true);
            _file = NULL;
        }
    }
    if (_anneau) {
        free(_anneau->flux.pcm);
        free(_anneau);
        _anneau = NULL;
    }
    if (_sessionActive) {
        [AVAudioSession.sharedInstance setActive:NO error:nil];
        _sessionActive = NO;
    }
}

- (void)dealloc {
    [self fermer];
}

@end
