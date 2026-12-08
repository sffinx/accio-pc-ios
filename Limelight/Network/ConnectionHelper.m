//
//  ConnectionHelper.m
//  Moonlight macOS
//
//  Created by Felix Kratz on 22.03.18.
//  Copyright © 2018 Felix Kratz. All rights reserved.
//

#import "ConnectionHelper.h"
#import "ServerInfoResponse.h"
#import "HttpManager.h"
#import "PairManager.h"
#import "DiscoveryManager.h"
#import "DiscoveryWorker.h"
#import "TemporaryApp.h"
#import "../Utility/BureauCanal.h"

@implementation ConnectionHelper

+(AppListResponse*) getAppListForHost:(TemporaryHost*)host {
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
            AppListResponse *response = [[AppListResponse alloc] init];
            response.statusCode = 503;
            response.statusMessage = @"Le PC est indisponible.";
            return response;
        }
        // The channel may have reconnected before its UI callback, or this host may
        // have just been reloaded from disk. Restore only authenticated live metadata.
        host.nativeServerPin = pin;
        host.nativePort = port;
        host.activeAddress = address;
        [DiscoveryWorker bureauLearnNativeRouteForHost:host state:state];
        TemporaryApp *desktop = nil;
        for (TemporaryApp *app in host.appList) {
            if ([app.name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame ||
                [app.name caseInsensitiveCompare:@"Bureau"] == NSOrderedSame) {
                desktop = app;
                break;
            }
        }
        if (!desktop && host.appList.count == 1) desktop = host.appList.anyObject;
        if (!desktop) {
            desktop = [[TemporaryApp alloc] init];
            desktop.id = @"1";
            desktop.name = @"Bureau";
            desktop.host = host;
        }
        return [[AppListResponse alloc] initWithAppList:[NSSet setWithObject:desktop]];
    }
    HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
    
    // Try up to 5 times to get the app list
    AppListResponse* appListResp = nil;
    for (int i = 0; i < 5; i++) {
        appListResp = [[AppListResponse alloc] init];
        [hMan executeRequestSynchronously:[HttpRequest requestForResponse:appListResp withUrlRequest:[hMan newAppListRequest]]];
        if (![appListResp isStatusOk] || [appListResp getAppList] == nil) {
            Log(LOG_W, @"Failed to get applist on try %d: %@", i, appListResp.statusMessage);
            
            // Wait for one second then retry
            [NSThread sleepForTimeInterval:1];
        }
        else {
            Log(LOG_I, @"App list successfully retreived - took %d tries", i);
            break;
        }
    }
    
    return appListResp;
}

@end

