//
//  VideoDecoderRenderer.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/18/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import AVFoundation;

#import "ConnectionCallbacks.h"

#include "Limelight.h"
#if !TARGET_OS_TV
#include "../../libs/acciopunktfunk/include/accio_punktfunk.h"
#endif

@interface VideoDecoderRenderer : NSObject

- (id)initWithView:(UIView*)view callbacks:(id<ConnectionCallbacks>)callbacks streamAspectRatio:(float)aspectRatio useFramePacing:(BOOL)useFramePacing;

- (void)setupWithVideoFormat:(int)videoFormat width:(int)videoWidth height:(int)videoHeight frameRate:(int)frameRate;
- (void)start;
- (void)stop;
#if TARGET_OS_TV
- (void)setHdrMode:(BOOL)enabled;
#else
// Main thread only. The session owner detaches after stop, before closing the transport.
- (void)setNativeConnection:(PunktfunkConnection *)connection;
// Thread-safe media state; only the session owner reports terminal errors.
- (PunktfunkStatus)nativeStatus;
- (BOOL)nativeHdr;
#endif

- (int)submitDecodeBuffer:(unsigned char *)data length:(int)length bufferType:(int)bufferType decodeUnit:(PDECODE_UNIT)du;

@end
