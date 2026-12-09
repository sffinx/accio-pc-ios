// Accio PC — le moteur intégré expose un seul bureau ; seul un canal de compagnon actif
// et épinglé autorise ce catalogue.

#import "AccioCatalogue.h"
#import "AccioApp.h"
#import "AccioHost.h"
#import "AccioRoutes.h"
#import "../Utility/BureauCanal.h"

@implementation AccioCatalogue

+ (instancetype)avecApps:(NSSet<AccioApp *> *)apps erreur:(NSString *)erreur {
    AccioCatalogue *catalogue = [[self alloc] init];
    catalogue->_apps = [apps copy];
    catalogue->_erreur = [erreur copy];
    return catalogue;
}

+ (AccioCatalogue *)duPC:(AccioHost *)host {
    if ([host usesNativeTransport]) {
        // The embedded native engine exposes one desktop. Only a live, pinned companion
        // channel authorizes this catalogue; a stored transport hint alone is insufficient.
        NSDictionary *state = host.pairState == PairStatePaired ? [[BureauCanal shared]
            waitForState:host.uuid certificate:host.serverCert timeout:3] : nil;
        NSDictionary *transport = state[@"diffusion"];
        NSData *pin = BureauNativePin(transport);
        unsigned short port = BureauNativePort(transport);
        NSString *address = [[BureauCanal shared] activeAddress:host.uuid];
        if (!pin || !port || !address.length) {
            return [self avecApps:nil erreur:@"Le PC est indisponible."];
        }
        // The channel may have reconnected before its UI callback, or this host may
        // have just been reloaded from disk. Restore only authenticated live metadata.
        host.nativeServerPin = pin;
        host.nativePort = port;
        host.activeAddress = address;
        [AccioRoutes bureauLearnNativeRouteForHost:host state:state];
        AccioApp *desktop = nil;
        for (AccioApp *app in host.appList) {
            if ([app.name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame ||
                [app.name caseInsensitiveCompare:@"Bureau"] == NSOrderedSame) {
                desktop = app;
                break;
            }
        }
        if (!desktop && host.appList.count == 1) desktop = host.appList.anyObject;
        if (!desktop) {
            desktop = [[AccioApp alloc] init];
            desktop.id = @"1";
            desktop.name = @"Bureau";
            desktop.host = host;
        }
        return [self avecApps:[NSSet setWithObject:desktop] erreur:nil];
    }
    return [self avecApps:nil erreur:@"Associe ce PC avec le compagnon Accio PC."];
}

@end
