// Une appli publiée par un PC (le bureau, pour Accio PC).

#import <Foundation/Foundation.h>

@class AccioHost;

@interface AccioApp : NSObject
@property (nonatomic, strong) NSString *id;
@property (nonatomic, strong) NSString *name;
@property (nonatomic) BOOL hdrSupported;
@property (nonatomic) BOOL hidden;
@property (nonatomic, strong) AccioHost *host;

- (NSComparisonResult)comparerNom:(AccioApp *)autre;
@end
