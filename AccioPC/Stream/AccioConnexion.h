// Accio PC: one native session with a PC, from the transport to the last stopped consumer.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import "AccioParametresSession.h"
#import "AccioRenduVideo.h"
#import "AccioSessionDelegue.h"

// One complete second of pictures (the one before the second in progress).
typedef struct {
    CFTimeInterval debut;
    CFTimeInterval fin;
    int images;            // received and lost
    int recues;
    int perdues;           // not delivered by the network
    int mesurees;          // pictures with a processing time measured by the PC
    int traitementPC;      // sum of these times, in 0.1 ms
} AccioFenetreVideo;

void BureauSetAudioMuted(bool muted);
unsigned long long BureauTakeReceivedBytes(void);
// Diagnostic, since the app opened: inputs sent to the PC, refused by the connection (last code),
// and fingers put down on the stream view
void AccioInputCounts(unsigned *sent, unsigned *failed, int *lastError, unsigned *touches);
void AccioInputTouchSeen(void);

// Total of pictures the network did not deliver, as the core counts it.
void AccioCompterPertesReseau(uint64_t total);
// Toute AU retirée du transport, même si son décodage échoue ensuite.
void AccioCompterReception(const PunktfunkFrame *frame, uint32_t hostUs);

// Splits one access unit into its parameter sets and picture for the renderer.
int AccioSoumettreImage(AccioRenduVideo *rendu, const PunktfunkFrame *frame, uint8_t codec,
                        uint64_t presentationUs, uint32_t hostUs);

@interface AccioConnexion : NSOperation
- (instancetype)initAvecParametres:(AccioParametresSession *)parametres rendu:(AccioRenduVideo *)rendu
                           delegue:(id<AccioSessionDelegue>)delegue;
// Any thread; the session stops without reporting sessionFermee.
- (void)arreter;
- (BOOL)fenetreVideo:(AccioFenetreVideo *)fenetre;
- (NSString *)nomCodec;
- (BOOL)getRttMillis:(double *)rtt variance:(double *)variance;
@end
