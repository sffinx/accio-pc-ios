//
//  PairManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "HttpManager.h"

@protocol PairCallback <NSObject>

- (void) startPairing:(NSString*)PIN;
- (void) pairSuccessful:(NSData*)serverCert;
- (void) pairFailed:(NSString*)message;
- (void) alreadyPaired;

@end

@interface PairManager : NSOperation
- (id) initWithManager:(HttpManager*)httpManager clientCert:(NSData*)clientCert callback:(id<PairCallback>)callback;
// Accio PC association (QR code or manual code of the PC), set before the operation starts:
// the code the PC types itself (instead of one shown to the user), the token sent as device name,
// and the SHA-256 of the PC's certificate, whole (32 bytes) or its first 16 bytes. The certificate
// the PC sends is checked against it before any other step: another PC is refused.
@property (nonatomic, copy) NSString *givenPIN;
@property (nonatomic, copy) NSString *deviceName;
@property (nonatomic, copy) NSData *expectedFingerprint;
@end
