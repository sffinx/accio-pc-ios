//
//  StreamConfiguration.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@interface StreamConfiguration : NSObject

@property NSString* host;
@property unsigned short httpsPort;
@property NSString* appVersion;
@property NSString* gfeVersion;
@property NSString* appID;
@property NSString* appName;
@property NSString* rtspSessionUrl;
@property int serverCodecModeSupport;
@property int width;
@property int height;
@property int frameRate;
@property int bitRate;
@property int riKeyId;
@property NSData* riKey;
@property int gamepadMask;
@property BOOL optimizeGameSettings;
@property BOOL playAudioOnPC;
@property BOOL swapABXYButtons;
@property int audioConfiguration;
@property int supportedVideoFormats;
@property BOOL multiController;
@property BOOL useFramePacing;
@property NSData* serverCert;
// Accio PC: every known address of the PC ("ip:port", HTTP port), for its clipboard helper
@property NSArray<NSString *>* bureauAddresses;

// Set together only after the authenticated companion selected the native transport.
@property unsigned short nativePort;
@property(copy) NSString *nativeRelayKey;
@property NSData *nativeServerPin;
@property NSString *nativeClientCertificate;
@property NSString *nativeClientKey;
@property(copy) NSString *bureauScreenMode;
@property NSNumber *bureauScreenVersion;

@end
