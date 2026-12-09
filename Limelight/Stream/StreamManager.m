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
    return self;
}

- (void)main {
    if (self.cancelled) return;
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
