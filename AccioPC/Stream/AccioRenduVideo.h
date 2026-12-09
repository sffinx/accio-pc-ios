// Accio PC: decodes and shows the PC's pictures in a sample buffer layer of the stream view.
@import AVFoundation;

#import "AccioSessionDelegue.h"

#include "StreamTypes.h"
#include "../../libs/acciopunktfunk/include/accio_punktfunk.h"

@class AccioVueFlux;

@interface AccioRenduVideo : NSObject

// proportions: width / height requested from the PC, until the bitstream gives its own.
- (instancetype)initAvecVue:(AccioVueFlux *)vue delegue:(id<AccioSessionDelegue>)delegue
                 proportions:(float)proportions imageReguliere:(BOOL)imageReguliere;
// Main thread, before demarrer: VIDEO_FORMAT_* chosen by the PC and its picture rate.
- (void)preparerFormat:(int)format imagesParSeconde:(int)imagesParSeconde;
- (void)demarrer;
- (void)arreter;
// Main thread only. The session owner detaches after stop, before closing the transport.
- (void)setNativeConnection:(PunktfunkConnection *)connection;
// Thread-safe media state; only the session owner reports terminal errors.
- (PunktfunkStatus)nativeStatus;
- (BOOL)nativeHdr;

// One part of a picture. The picture data (BUFFER_TYPE_PICDATA) comes from malloc and is always
// released here; parameter sets (SPS, PPS, VPS) are only read. Returns DR_OK or DR_NEED_IDR.
- (int)soumettre:(unsigned char *)donnees longueur:(int)longueur type:(int)type
           image:(const AccioVideoFrame *)image;

@end
