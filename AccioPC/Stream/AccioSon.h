// Accio PC: plays the PC's sound through an Audio Queue of the system.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AccioSon : NSObject
// Interleaved 32-bit float samples. imagesParTampon is the length of one system buffer, in
// samples per channel. Nil when the audio session or the queue refuses the format.
- (nullable instancetype)initAvecFrequence:(uint32_t)frequence canaux:(uint8_t)canaux
                           imagesParTampon:(uint32_t)imagesParTampon;
// Consomme immédiatement les blocs décodés, y compris les rafales tardives.
- (BOOL)ajouter:(const float *)echantillons images:(uint32_t)images attenteMs:(uint32_t)attente;
- (void)vider;
// Stops at once and releases the audio session. Required before the last reference goes.
- (void)fermer;
@end

NS_ASSUME_NONNULL_END
