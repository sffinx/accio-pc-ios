//
//  StreamManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamManager.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Utils.h"

#import "StreamView.h"
#import "ServerInfoResponse.h"
#import "HttpResponse.h"
#import "HttpRequest.h"
#import "IdManager.h"
#import "../Utility/BureauCanal.h"
#import "../Utility/BureauDiag.h"

#include <Limelight.h>
#include <math.h>
#include <errno.h>

// Accio PC: what failed, then the PC's code (its own text is English; it stays in the log)
#if TARGET_OS_TV
static NSString *BureauLaunchError(NSString *what, HttpResponse *resp) {
    if (resp.statusCode < 0 || resp.statusCode == EHOSTDOWN) {
        return [NSString stringWithFormat:@"Le PC ne répond pas. (code %ld)", (long)resp.statusCode];
    }
    if (resp.statusCode == 401) {
        return @"Cet iPhone n'est plus appairé au PC. Appaire-le de nouveau.";
    }
    return [NSString stringWithFormat:@"%@ (code %ld)", what, (long)resp.statusCode];
}
#endif

@implementation StreamManager {
    StreamConfiguration* _config;

    UIView* _renderView;
    id<ConnectionCallbacks> _callbacks;
    Connection* _connection;
}

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callbacks {
    self = [super init];
    _config = config;
    _renderView = view;
    _callbacks = callbacks;
#if TARGET_OS_TV
    _config.riKey = [Utils randomBytes:16];
    _config.riKeyId = arc4random();
#endif
    return self;
}

- (void)main {
    if (self.cancelled) return;
#if !TARGET_OS_TV
    if (!_config.nativePort) {
        [_callbacks launchFailed:@"Mets à jour le compagnon sur ce PC pour ouvrir une session."];
        return;
    }
    NSDictionary *choice = [[BureauCanal shared] request:@{@"type":@"ecran.choix",
        @"mode":_config.bureauScreenMode ?: @"eteint", @"version":_config.bureauScreenVersion ?: @0}
        to:_config.nativeRelayKey certificate:_config.serverCert timeout:3];
    if (self.cancelled) return;
    if (![choice[@"type"] isEqual:@"ecran.choix"] || [choice[@"ignore"] isEqual:@YES] ||
        ![choice[@"choix"] isEqual:_config.bureauScreenMode] || ![choice[@"mode"] isEqual:_config.bureauScreenMode] ||
        ![choice[@"version"] isEqual:_config.bureauScreenVersion]) {
        BureauDiagEvent(@"screen_refused", @{@"requested":_config.bureauScreenMode ?: @"", @"applied":choice[@"mode"] ?: @""});
        [_callbacks launchFailed:choice ? @"Le mode d’écran choisi est indisponible. Vérifie « Écran du PC »."
                                       : @"Le PC n’a pas confirmé le mode d’écran. Réessaie."];
        return;
    }
    BureauDiagEvent(@"screen_confirmed", @{@"mode":_config.bureauScreenMode});
    [self startConnection];
#else
    [CryptoManager generateKeyPairUsingSSL];
    
    HttpManager* hMan = [[HttpManager alloc] initWithAddress:_config.host httpsPort:_config.httpsPort
                                                     serverCert:_config.serverCert];
    
    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                       fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
    NSString* pairStatus = [serverInfoResp getStringTag:@"PairStatus"];
    NSString* appversion = [serverInfoResp getStringTag:@"appversion"];
    NSString* gfeVersion = [serverInfoResp getStringTag:@"GfeVersion"];
    NSString* serverState = [serverInfoResp getStringTag:@"state"];
    if (![serverInfoResp isStatusOk]) {
        Log(LOG_E, @"Failed serverinfo: %ld %@", (long)serverInfoResp.statusCode, serverInfoResp.statusMessage);
        [_callbacks launchFailed:BureauLaunchError(@"Le PC a refusé la connexion.", serverInfoResp)];
        return;
    }
    else if (pairStatus == NULL || appversion == NULL || serverState == NULL) {
        [_callbacks launchFailed:@"Le PC ne répond pas."];
        return;
    }
    
    if (![pairStatus isEqualToString:@"1"]) {
        // Not paired
        [_callbacks launchFailed:@"Cet iPhone n'est plus appairé au PC. Appaire-le de nouveau."];
        return;
    }
    
    // Only perform this check on GFE (as indicated by MJOLNIR in state value)
    if ((_config.width > 4096 || _config.height > 4096) && [serverState containsString:@"MJOLNIR"]) {
        // Pascal added support for 8K HEVC encoding support. Maxwell 2 could encode HEVC but only up to 4K.
        // We can't directly identify Pascal, but we can look for HEVC Main10 which was added in the same generation.
        NSString* codecSupport = [serverInfoResp getStringTag:@"ServerCodecModeSupport"];
        if (codecSupport == nil || !([codecSupport intValue] & 0x200)) {
            [_callbacks launchFailed:@"La carte graphique du PC ne diffuse pas au-delà de la 4K."];
            return;
        }
    }
    
    // Populate the config's version fields from serverinfo
    _config.appVersion = appversion;
    _config.gfeVersion = gfeVersion;
    
    // resumeApp and launchApp handle calling launchFailed
    NSString* sessionUrl;
    if ([serverState hasSuffix:@"_SERVER_BUSY"]) {
        // App already running, resume it
        if (![self resumeApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    } else {
        // Start app
        if (![self launchApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    }
    
    // Populate RTSP session URL from launch/resume response
    _config.rtspSessionUrl = sessionUrl;
    [self startConnection];
#endif
}

- (void)startConnection {
    // Initializing the renderer must be done on the main thread
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.cancelled) return;
        VideoDecoderRenderer* renderer = [[VideoDecoderRenderer alloc] initWithView:self->_renderView callbacks:self->_callbacks streamAspectRatio:(float)self->_config.width / (float)self->_config.height useFramePacing:self->_config.useFramePacing];
        self->_connection = [[Connection alloc] initWithConfig:self->_config renderer:renderer connectionCallbacks:self->_callbacks];
        NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
        [opQueue addOperation:self->_connection];
    });
}

- (void) stopStream
{
    [self cancel];
    [_connection terminate];
}

#if TARGET_OS_TV
- (BOOL) launchApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* launchResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:launchResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"launch" config:_config]]];
    NSString *gameSession = [launchResp getStringTag:@"gamesession"];
    if (![launchResp isStatusOk]) {
        [_callbacks launchFailed:BureauLaunchError(@"Le PC n'a pas ouvert la session.", launchResp)];
        Log(LOG_E, @"Failed Launch Response: %@", launchResp.statusMessage);
        return FALSE;
    } else if (gameSession == NULL || [gameSession isEqualToString:@"0"]) {
        [_callbacks launchFailed:@"Le PC n'a pas pu lancer l'appli."];
        Log(LOG_E, @"Failed to parse game session");
        return FALSE;
    }
    
    *sessionUrl = [launchResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (BOOL) resumeApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* resumeResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resumeResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"resume" config:_config]]];
    NSString* resume = [resumeResp getStringTag:@"resume"];
    if (![resumeResp isStatusOk]) {
        [_callbacks launchFailed:BureauLaunchError(@"Le PC n'a pas repris la session.", resumeResp)];
        Log(LOG_E, @"Failed Resume Response: %@", resumeResp.statusMessage);
        return FALSE;
    } else if (resume == NULL || [resume isEqualToString:@"0"]) {
        [_callbacks launchFailed:@"Le PC n'a pas pu reprendre la session."];
        Log(LOG_E, @"Failed to parse resume response");
        return FALSE;
    }
    
    *sessionUrl = [resumeResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

// Moonlight Bureau diagnostic: figures of the last second (frame rate, received, lost, latency)
#endif
- (NSDictionary*) bureauDiagStats {
    video_stats_t stats;
    if (!_connection || ![_connection getVideoStats:&stats]) {
        return nil;
    }
    float interval = stats.endTime - stats.startTime;
    if (interval <= 0) {
        return nil;
    }
    NSMutableDictionary* d = [NSMutableDictionary dictionary];
    d[@"fps"] = @(round(stats.totalFrames / interval * 10) / 10);
    d[@"rx_fps"] = @(round(stats.receivedFrames / interval * 10) / 10);
    d[@"drop_pct"] = @(stats.totalFrames > 0 ? round(1000.0 * stats.networkDroppedFrames / stats.totalFrames) / 10 : 0);
    double rtt, variance;
    if ([_connection getRttMillis:&rtt variance:&variance]) {
        d[@"rtt"] = @(rtt);
        if (isfinite(variance)) d[@"rtt_var"] = @(variance);
    }
    if (stats.framesWithHostProcessingLatency != 0) {
        d[@"host_ms"] = @(round((float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency) / 10);
    }
    d[@"codec"] = [_connection getActiveCodecName] ?: @"";
    return d;
}

// Moonlight Bureau: the PC draws the cursor in the picture. A position sent now shows after the
// network round trip (there and back), the PC's capture and encoding (measured by the PC for each
// picture), about one and a half pictures of waiting (the PC captures and the phone displays once
// per picture) and the decoding (about 3 ms). Capped at 300 ms.
- (double) bureauPictureDelay {
    double rtt, variance;
    if (!_connection || ![_connection getRttMillis:&rtt variance:&variance]) {
        return 0;
    }
    double ms = rtt;
    video_stats_t stats;
    if ([_connection getVideoStats:&stats] && stats.framesWithHostProcessingLatency != 0) {
        ms += (double)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.0;
    }
    ms += 1.5 * 1000.0 / MAX(_config.frameRate, 30) + 3;
    return MIN(ms, 300) / 1000.0;
}

- (NSString*) getStatsOverlayText {
    video_stats_t stats;
    
    if (!_connection) {
        return nil;
    }
    
    if (![_connection getVideoStats:&stats]) {
        return nil;
    }
    
    double rtt, variance;
    NSString* latencyString;
    if ([_connection getRttMillis:&rtt variance:&variance]) {
        latencyString = isfinite(variance) ?
            [NSString stringWithFormat:@"%u ms (variance: %u ms)", (uint32_t)rtt, (uint32_t)variance] :
            [NSString stringWithFormat:@"%u ms (variance: N/A)", (uint32_t)rtt];
    }
    else {
        latencyString = @"N/A";
    }
    
    NSString* hostProcessingString;
    if (stats.framesWithHostProcessingLatency != 0) {
        hostProcessingString = [NSString stringWithFormat:@"\nHost processing latency min/max/avg: %.1f/%.1f/%.1f ms",
                                stats.minHostProcessingLatency / 10.f,
                                stats.maxHostProcessingLatency / 10.f,
                                (float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f];
    }
    else {
        hostProcessingString = @"";
    }
    
    float interval = stats.endTime - stats.startTime;
    return [NSString stringWithFormat:@"Video stream: %dx%d %.2f FPS (Codec: %@)\nFrames dropped by your network connection: %.2f%%\nAverage network latency: %@%@",
            _config.width,
            _config.height,
            stats.totalFrames / interval,
            [_connection getActiveCodecName],
            stats.networkDroppedFrames / interval,
            latencyString,
            hostProcessingString];
}

@end
