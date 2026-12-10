//
//  BureauAssociation.h
//  Accio PC
//
//  Association with a PC that runs Accio PC (companion, design doc 4): its QR code, or the code
//  of 12 characters shown beside it when the camera cannot read it, gives the app what it needs
//  to pair without typing anything on the PC. The secret never travels: the app draws a key from
//  it (libs/acciocode, Argon2id), sends the engine request under the name drawn from that key,
//  and proves on the hybrid channel that it saw the QR code; the PC approves the request only
//  then, and proves it too. The app checks the PC's certificate against the fingerprint before
//  any other step (association v3, companion docs/collage.md).
//  Header only (not in the Xcode project): import it by relative path. Implemented once, in
//  AccioAccueil.m. The manual code exchange is the Rust library libs/acciocode.
//

#import <UIKit/UIKit.h>

@interface BureauAssociation : NSObject
@property (nonatomic, copy) NSString *secret;       // 16 characters of base 32, never sent
@property (nonatomic, copy) NSData *fingerprint;    // SHA-256 of the PC's certificate: 16 first bytes (QR) or 32
@property (nonatomic, copy) NSString *address;      // IPv4 of the PC on the local network
@property (nonatomic) unsigned short port;          // HTTP port of the PC's streaming engine
@property (nonatomic, copy) NSString *name;         // name of the PC (manual code only)
@property (nonatomic) BOOL manual;                  // from the manual code
@property (nonatomic) BOOL native;                  // always: QR v3 or authenticated manual box
// "ip:port" for the HTTP requests
@property (nonatomic, readonly) NSString *addressPort;

// Content of a QR code: an association, or nil with *newer = YES when it is an Accio PC code of a
// later format (the app must be updated), NO when it is something else
+ (instancetype)associationFromQRCode:(NSString *)text newer:(BOOL *)newer;
// An Accio PC code of a format this app no longer reads (the PC's companion must be updated)
+ (BOOL)isOlderQRCode:(NSString *)text;
// What the PC's box holds after the manual code (JSON), the PC being at `address`; nil if unreadable
+ (instancetype)associationFromBox:(NSData *)box address:(NSString *)address;
@end

// Full-screen camera that reads the PC's QR code, with « Saisir le code », « Saisir une
// adresse » and « J'ai changé de téléphone » under it. Presented in a navigation controller.
@interface BureauScannerViewController : UIViewController
@property (nonatomic, copy) void (^onAssociation)(BureauAssociation *association);
@property (nonatomic, copy) void (^onManualCode)(void);
@property (nonatomic, copy) void (^onAddress)(void);
@property (nonatomic, copy) void (^onRecover)(void);
@end
