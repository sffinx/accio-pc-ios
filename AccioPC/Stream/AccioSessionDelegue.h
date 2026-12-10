// Accio PC: what a running session reports to its screen.
#import <UIKit/UIKit.h>

@protocol AccioSessionDelegue <NSObject>
// Transport, picture and sound are ready; the controls reach the PC from now on.
- (void)sessionOuverte;
// The session ended without being asked to (PUNKTFUNK_STATUS_* code).
- (void)sessionFermee:(int)code;
// The PC or the companion refused to start; the message is shown as is.
- (void)sessionRefusee:(NSString *)message;
- (void)vibrationManette:(uint16_t)numero basse:(uint16_t)basse haute:(uint16_t)haute;
- (void)vibrationGachettes:(uint16_t)numero gauche:(uint16_t)gauche droite:(uint16_t)droite;
// Pointeur du PC envoyé à part (le PC ne le dessine plus dans l'image), depuis le fil de la
// connexion. Forme : taille et point chaud en fractions de l'image du PC. État : position du point
// chaud en fractions de l'image.
- (void)curseurForme:(UIImage *)forme taille:(CGSize)taille pointChaud:(CGPoint)pointChaud;
- (void)curseurVisible:(BOOL)visible position:(CGPoint)position;
// First full picture on screen (main thread).
- (void)premiereImage;
// Diagnostic seulement, depuis le fil de la connexion : étape commencée, puis finie avec son
// statut Punktfunk (0 : réussie).
- (void)etapeCommencee:(NSString *)etape;
- (void)etape:(NSString *)etape finie:(int)statut;
@end
