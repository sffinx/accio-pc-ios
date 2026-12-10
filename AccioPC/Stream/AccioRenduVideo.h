// Accio PC: decodes and shows the PC's pictures in a sample buffer layer of the stream view.
@import AVFoundation;
@import UIKit;

#import "AccioSessionDelegue.h"

#include "StreamTypes.h"
#include "../../libs/acciopunktfunk/include/accio_punktfunk.h"

@class AccioVueFlux;

@interface AccioRenduVideo : NSObject

// Main thread: the PC picture on screen now (nil without session or before its first picture)
+ (UIImage *)imageAffichee;

// proportions: width / height requested from the PC, until the bitstream gives its own.
- (instancetype)initAvecVue:(AccioVueFlux *)vue delegue:(id<AccioSessionDelegue>)delegue
                 proportions:(float)proportions imageReguliere:(BOOL)imageReguliere;
// Main thread, before demarrer: ACCIO_FORMAT_* chosen by the PC and its picture rate.
- (void)preparerFormat:(int)format imagesParSeconde:(int)imagesParSeconde;
- (void)demarrer;
- (void)arreter;
// Main thread only. The session owner detaches after stop, before closing the transport.
- (void)setNativeConnection:(PunktfunkConnection *)connection;
// Thread-safe media state; only the session owner reports terminal errors.
- (PunktfunkStatus)nativeStatus;
- (BOOL)nativeHdr;
// Thread-safe: a full picture of this connection has gone to the screen. The sound waits for it.
- (BOOL)nativePictureShown;

// One part of a picture. The picture data (ACCIO_DONNEES_IMAGE) comes from malloc and is always
// released here; parameter sets (SPS, PPS, VPS) are only read. Returns ACCIO_IMAGE_ACCEPTEE or ACCIO_IMAGE_CLE_DEMANDEE.
- (int)soumettre:(unsigned char *)donnees longueur:(int)longueur type:(int)type
           image:(const AccioVideoFrame *)image;

@end
