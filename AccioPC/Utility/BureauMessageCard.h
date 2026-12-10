//
//  BureauMessageCard.h
//  Accio PC
//
//  The Accio card: the message of the app when something failed or a step is to follow. An iOS
//  sheet fitted to its content (Liquid Glass on iOS 26, floating), with the hearth of the PC in its
//  state (or a symbol when the subject is not a PC), what happened, the cause and what to do, then
//  glass buttons: the useful action in emerald. A swipe down does what the cancel button does.
//  Definitive actions (remove, sign out) and text entry stay iOS alerts; information that asks
//  for nothing stays a short message (check mark, capsule).
//  Header only (not in the Xcode project): import it by relative path. Implemented once, in
//  AccioAccueil.m.
//

#import <UIKit/UIKit.h>
#import "BureauPalette.h"

typedef NS_ENUM(NSInteger, BureauMessageActionStyle) {
    BureauMessagePrimary = 0,   // the useful action: prominent glass, emerald
    BureauMessagePlain,         // another action: glass
    BureauMessageDestructive,   // definitive: glass, red title
    BureauMessageCancel,        // closes: glass, always last; a swipe down runs it too
};

@interface BureauMessageCard : UIViewController
+ (instancetype)cardWithTitle:(NSString *)title message:(NSString *)message;
@property (nonatomic) BureauFlameState hearth;            // icon: the hearth of the PC (default: offline ember)
@property (nonatomic, copy) NSString *symbol;             // or an SF Symbol in emerald, when the subject is not a PC
@property (nonatomic, copy) NSString *code;               // big code to type elsewhere (pairing)
@property (nonatomic, copy) NSString *waiting;            // line with the waiting flame ("En attente du PC…")
// Rows in a box: @[label] or @[label, value] or @[label, value, tone] with tone @"ok" (emerald)
// or @"bad" (red of the fire). With rowsHeader (2 titles), each row is @[label, value, value].
@property (nonatomic, copy) NSArray<NSArray<NSString *> *> *rows;
@property (nonatomic, copy) NSArray<NSString *> *rowsHeader;
@property (nonatomic, copy) NSString *note;               // small line at the end
@property (nonatomic, strong) UIView *accessory;          // a view of its own under the title (report: capture and note)
@property (nonatomic) BOOL hideIcon;                      // no hearth nor symbol: the title leads
@property (nonatomic) BOOL alwaysDark;                    // over the session (dark whatever the phone)
@property (nonatomic) BOOL modal;                         // no swipe down (closed by the app)
- (void)addButton:(NSString *)title style:(BureauMessageActionStyle)style handler:(void (^)(void))handler;
@end
