// Accio PC: plays the PC's sound through an Audio Queue of the system.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AccioSon : NSObject
// Interleaved 32-bit float samples. imagesParTampon is the length of one system buffer, in
// samples per channel. Nil when the audio session or the queue refuses the format.
- (nullable instancetype)initAvecFrequence:(uint32_t)frequence canaux:(uint8_t)canaux
                           imagesParTampon:(uint32_t)imagesParTampon;
// Played after what is already waiting; silence fills any gap. NO if it cannot be kept.
- (BOOL)ajouter:(const float *)echantillons octets:(uint32_t)octets;
// Bytes received and not yet handed to the system.
- (size_t)octetsEnAttente;
// Stops at once and releases the audio session. Required before the last reference goes.
- (void)fermer;
@end

NS_ASSUME_NONNULL_END
