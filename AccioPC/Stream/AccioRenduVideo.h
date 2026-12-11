// Accio PC : décodage matériel hors main puis présentation Metal synchronisée à l'écran.
@import AVFoundation;
@import UIKit;

#import "AccioSessionDelegue.h"

#include "StreamTypes.h"
#include "../../libs/acciopunktfunk/include/accio_punktfunk.h"

@class AccioVueFlux;

// Format description of the AV1 picture whose temporal unit carries a sequence header, as the
// session builds it (also used by the probe of the iPhone's decoder). NULL when unreadable;
// release it otherwise. lumiere and maitrise: HDR metadata, or nil.
CMVideoFormatDescriptionRef AccioCreerDescriptionAV1(const uint8_t *donnees, size_t longueur,
                                                     NSData *lumiere, NSData *maitrise);

@interface AccioRenduVideo : NSObject

// Main thread: the PC picture on screen now (nil without session or before its first picture)
+ (UIImage *)imageAffichee;

// proportions: width / height requested from the PC, until the bitstream gives its own.
- (instancetype)initAvecVue:(AccioVueFlux *)vue delegue:(id<AccioSessionDelegue>)delegue
                 proportions:(float)proportions;
// Main thread, before demarrer: ACCIO_FORMAT_* chosen by the PC and its picture rate.
- (void)preparerFormat:(int)format imagesParSeconde:(int)imagesParSeconde;
- (void)demarrer;
// Propriétaire de la connexion, hors main : attend les callbacks avant fermeture du transport.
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
