// Accio PC: the received samples wait in a ring; each system buffer takes what is there and
// completes with silence, so a late packet never stops the queue.
#import "AccioSon.h"

@import AudioToolbox;
@import AVFoundation;
#import <UIKit/UIKit.h>
#include <os/lock.h>

typedef struct {
    os_unfair_lock verrou;
    uint8_t *octets;
    size_t capacite;
    size_t lecture;
    size_t remplis;
} AccioAnneau;

static void AccioRemplirTampon(void *contexte, AudioQueueRef file, AudioQueueBufferRef tampon) {
    AccioAnneau *a = contexte;
    uint8_t *sortie = tampon->mAudioData;
    size_t voulu = tampon->mAudioDataBytesCapacity;
    os_unfair_lock_lock(&a->verrou);
    size_t pris = MIN(voulu, a->remplis);
    size_t avantBord = MIN(pris, a->capacite - a->lecture);
    memcpy(sortie, a->octets + a->lecture, avantBord);
    memcpy(sortie + avantBord, a->octets, pris - avantBord);
    a->lecture = (a->lecture + pris) % a->capacite;
    a->remplis -= pris;
    os_unfair_lock_unlock(&a->verrou);
    memset(sortie + pris, 0, voulu - pris);   // 0.0f is all zero bits
    tampon->mAudioDataByteSize = (UInt32)voulu;
    AudioQueueEnqueueBuffer(file, tampon, 0, NULL);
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
    NSArray<id<NSObject>> *_observateurs;
}

- (instancetype)initAvecFrequence:(uint32_t)frequence canaux:(uint8_t)canaux
                  imagesParTampon:(uint32_t)imagesParTampon {
    self = [super init];
    if (!self || !frequence || !canaux || !imagesParTampon) return nil;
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
        _anneau->capacite = MAX((size_t)frequence, 4 * (size_t)imagesParTampon) * octetsParImage;
        _anneau->octets = malloc(_anneau->capacite);
    }
    if (!_anneau || !_anneau->octets) {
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
        } else if (_interrompue && AudioQueueStart(_file, NULL) == noErr) {
            _interrompue = NO;
        }
    }
}

- (BOOL)ajouter:(const float *)echantillons octets:(uint32_t)octets {
    AccioAnneau *a = _anneau;
    if (!a || !echantillons) return NO;
    const uint8_t *source = (const uint8_t *)echantillons;
    os_unfair_lock_lock(&a->verrou);
    BOOL place = octets <= a->capacite - a->remplis;
    if (place) {
        size_t ecriture = (a->lecture + a->remplis) % a->capacite;
        size_t avantBord = MIN((size_t)octets, a->capacite - ecriture);
        memcpy(a->octets + ecriture, source, avantBord);
        memcpy(a->octets, source + avantBord, octets - avantBord);
        a->remplis += octets;
    }
    os_unfair_lock_unlock(&a->verrou);
    return place;
}

- (size_t)octetsEnAttente {
    AccioAnneau *a = _anneau;
    if (!a) return 0;
    os_unfair_lock_lock(&a->verrou);
    size_t remplis = a->remplis;
    os_unfair_lock_unlock(&a->verrou);
    return remplis;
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
        free(_anneau->octets);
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
