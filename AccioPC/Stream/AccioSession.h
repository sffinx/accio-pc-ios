// Accio PC: one session with a PC, from the screen mode request to the end of the stream.
#import <Foundation/Foundation.h>

#import "AccioParametresSession.h"
#import "AccioSessionDelegue.h"

@class AccioVueFlux;

@interface AccioSession : NSOperation
- (instancetype)initAvecParametres:(AccioParametresSession *)parametres vue:(AccioVueFlux *)vue
                           delegue:(id<AccioSessionDelegue>)delegue;
// Any thread: stops the launch or the running session; sessionFermee is not reported.
- (void)arreter;
// Accio PC diagnostic
- (NSDictionary*) bureauDiagStats;
// Seconds between sending a cursor position and seeing it in the picture; 0 if not measured yet
- (double) bureauPictureDelay;
@end
