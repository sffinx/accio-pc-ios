#import "AccioHost.h"

@implementation AccioHost

- (instancetype)init {
    if ((self = [super init])) {
        _appList = [NSMutableSet set];
        _currentGame = @"0";
        _state = StateUnknown;
    }
    return self;
}

- (NSComparisonResult)comparerNom:(AccioHost *)autre {
    return [self.name caseInsensitiveCompare:autre.name];
}

- (BOOL)usesNativeTransport {
    if (!self.uuid.length || !self.serverCert.length) return NO;
    NSData *identity = [[NSUserDefaults standardUserDefaults]
        dataForKey:[@"AccioNativeIdentity." stringByAppendingString:self.uuid]];
    return [identity isEqualToData:self.serverCert];
}

// Deux copies d'un même PC (même uuid) sont égales.
- (NSUInteger)hash {
    return self.uuid.hash;
}

- (BOOL)isEqual:(id)autre {
    if (autre == self) return YES;
    return [autre isKindOfClass:AccioHost.class] && [self.uuid isEqualToString:((AccioHost *)autre).uuid];
}

@end
