//
//  BureauAssociation.h
//  Accio PC
//
//  Association with a PC that runs Accio PC (companion, design doc 4): its QR code, or the code
//  of 12 characters shown beside it when the camera cannot read it, gives the app what it needs
//  to pair without typing anything on the PC. The PC accepts only the pairing request that sends
//  the token as device name and types the pairing code itself; the app checks the PC's
//  certificate against the fingerprint before any other step.
//  Header only (not in the Xcode project): import it by relative path. Implemented once, in
//  MainFrameViewController.m. The manual code exchange is the Rust library libs/acciocode.
//

#import <UIKit/UIKit.h>

@interface BureauAssociation : NSObject
@property (nonatomic, copy) NSString *token;        // 16 characters, sent as device name
@property (nonatomic, copy) NSData *fingerprint;    // SHA-256 of the PC's certificate: 16 first bytes (QR) or 32
@property (nonatomic, copy) NSString *pin;          // 4 digits, typed by the PC itself
@property (nonatomic, copy) NSString *address;      // IPv4 of the PC on the local network
@property (nonatomic) unsigned short port;          // HTTP port of the PC's streaming engine
@property (nonatomic, copy) NSString *name;         // name of the PC (manual code only)
@property (nonatomic) BOOL manual;                  // from the manual code
@property (nonatomic) BOOL native;                  // explicit QR v2 or authenticated manual box
// "ip:port" for the HTTP requests
@property (nonatomic, readonly) NSString *addressPort;

// Content of a QR code: an association, or nil with *newer = YES when it is an Accio PC code of a
// later format (the app must be updated), NO when it is something else
+ (instancetype)associationFromQRCode:(NSString *)text newer:(BOOL *)newer;
// What the PC's box holds after the manual code (JSON), the PC being at `address`; nil if unreadable
+ (instancetype)associationFromBox:(NSData *)box address:(NSString *)address;
@end

// Full-screen camera that reads the PC's QR code, with « Saisir le code » and « Saisir une
// adresse » under it. Presented in a navigation controller.
@interface BureauScannerViewController : UIViewController
@property (nonatomic, copy) void (^onAssociation)(BureauAssociation *association);
@property (nonatomic, copy) void (^onManualCode)(void);
@property (nonatomic, copy) void (^onAddress)(void);
@end
