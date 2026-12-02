//
//  MainFrameViewController.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "DiscoveryManager.h"
#import "PairManager.h"
#import "StreamConfiguration.h"
#import "UIComputerView.h"
#import "UIAppView.h"
#import "AppAssetManager.h"
#import "SWRevealViewController.h"

@interface MainFrameViewController : UICollectionViewController <DiscoveryCallback, PairCallback, HostCallback, AppCallback, AppAssetCallback, NSURLConnectionDelegate, SWRevealViewControllerDelegate>

@property (weak, nonatomic) IBOutlet UIBarButtonItem *settingsButton;
#if !TARGET_OS_TV
@property (weak, nonatomic) IBOutlet UIBarButtonItem *upButton;
#endif

#if !TARGET_OS_TV
// Moonlight Bureau: reconnect when the app comes back from the background
+ (void)bureauRequestResume;
+ (void)bureauCancelResume;

// Data mode: on mobile data (or iOS Low Data Mode), 60 images/s and a lower bitrate ceiling
+ (void)bureauStartNetworkWatch;
+ (BOOL)bureauOnMobileData;
+ (NSInteger)bureauDataModeChoice;          // 0 auto, 1 on, -1 off
+ (void)bureauSetDataModeChoice:(NSInteger)choice;
+ (BOOL)bureauDataModeWanted;
+ (BOOL)bureauSessionInDataMode;
+ (int)bureauDataModeBitrate;

// Home-screen action "Déconnecter le PC", shown only while a session is open
+ (void)bureauUpdateQuitShortcut:(BOOL)sessionOpen;
+ (void)bureauQuitSessionFromShortcut;
// "Se déconnecter" in a session: closes the PC session, the app stays on the app list
+ (void)bureauCloseSessionOnPC;
// The stream reached the PC: its card is not shown off for a search that fails just after
+ (void)bureauNoteLastHostAlive;

// Diagnostic: full report (tests + checks + journal) sent to the PC and shareable
+ (void)bureauRunDiagnosticForHost:(TemporaryHost *)host extra:(NSDictionary *)extra;
+ (void)bureauRunDiagnosticForHost:(TemporaryHost *)host extra:(NSDictionary *)extra silent:(BOOL)silent reason:(NSString *)reason;
+ (void)bureauToggleDiagnosticMode;
// Image mode change: closes the PC session and starts a new one (new resolution)
+ (void)bureauRestartSessionForNewResolution;
// Remote access (Tailscale) window, also opened from the settings sheet
- (void)bureauShowTailscale;
// "Accès partout" on or off (a pause keeps the Tailscale login), and signing out of Tailscale
- (void)bureauSetRemoteOn:(BOOL)on;
- (void)bureauConfirmTailscaleLogout;
// "Accès partout" page: the state of Tailscale, signing in (inside the app), the PC reached
- (NSDictionary *)bureauTailscaleStatus;
- (BOOL)bureauSigningIn;
- (NSTimeInterval)bureauTailscaleRunningFor;
- (NSString *)bureauRelayPCName;
- (NSUInteger)bureauPairedCount;
// Paired PCs by name, as in "Mes PC" (settings, "Écran du PC")
+ (NSArray<TemporaryHost *> *)bureauPairedHosts;
- (void)bureauOpenFreshTailscaleLogin;
// "Prolonger": extends this iPhone's Tailscale login before it ends, without cutting a session
- (void)bureauRenewTailscale;
- (void)bureauSearchPCAgain;
// Accio PC: soft tap when the closing session lands in its row (chosen disconnection)
+ (void)bureauExpectLanding;
// Small confirmation with a check mark that draws itself
+ (void)bureauShowDone:(NSString *)text;
+ (UIView *)bureauShowBusy:(NSString *)text;
+ (void)bureauHideBusy:(UIView *)box;
+ (void)bureauHideBusy:(UIView *)box then:(void (^)(void))then;
#endif

@end
