#include "Compatibility/InstallationIdentity.h"
//
//  AppDelegate.m
//  Accio PC
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "AppDelegate.h"
#import "Stream/TailscaleBridge.h"
#import "MainFrameViewController.h"
#import "Utility/BureauDiag.h"
#import "Utility/BureauPalette.h"

@implementation AppDelegate

static NSOperationQueue* mainQueue;

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    BureauDiagInstall();
    // Accio PC: one accent colour (OKLCH hue 158, light/dark) for the whole interface
    self.window.tintColor = BureauAccent();
    [UISwitch appearance].onTintColor = BureauAccent();
    // Réseau privé intégré : une route native par PC associé.
    // L’identité existante reste dans Application Support/tailscale.
    NSURL *support = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *tsDir = [support URLByAppendingPathComponent:@"tailscale" isDirectory:YES];
    NSError *stateError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtURL:tsDir withIntermediateDirectories:YES attributes:nil error:&stateError] ||
        ![tsDir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:&stateError]) {
        AccioTrace(AccioErreur, @"Protection de l’état Tailscale impossible (%ld).", (long)stateError.code);
    } else {
        MBTailscaleStart((char *)tsDir.fileSystemRepresentation, (char *)"accio-pc-ios", (char *)"", 0, 0);
    }
    [MainFrameViewController bureauStartNetworkWatch];
    UIApplicationShortcutItem* shortcut = [launchOptions valueForKey:UIApplicationLaunchOptionsShortcutItemKey];
    if (shortcut != nil && [shortcut.type isEqualToString:@"BureauQuit"]) {
        [MainFrameViewController bureauCancelResume];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [MainFrameViewController bureauQuitSessionFromShortcut];
        });
        return NO;
    }
    if (shortcut != nil) {
        // Static "Bureau du PC" action (Info.plist) has no UUID: last PC used
        _pcUuidToLoad = (NSString*)[shortcut.userInfo objectForKey:@"UUID"] ?: @"*";
        // Apple: returning NO when launched from a quick action keeps UIKit from also
        // calling performActionForShortcutItem for the same action
        return NO;
    }
    return YES;
}

- (void)application:(UIApplication *)application performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL succeeded))completionHandler {
    if ([shortcutItem.type isEqualToString:@"BureauQuit"]) {
        [MainFrameViewController bureauCancelResume];
        [MainFrameViewController bureauQuitSessionFromShortcut];
        completionHandler(YES);
        return;
    }
    _pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"] ?: @"*";
    _shortcutCompletionHandler = completionHandler;
}

- (void)applicationWillResignActive:(UIApplication *)application
{
    // Sent when the application is about to move from active to inactive state. This can occur for certain types of temporary interruptions (such as an incoming phone call or SMS message) or when the user quits the application and it begins the transition to the background state.
    // Use this method to pause ongoing tasks, disable timers, and throttle down OpenGL ES frame rates. Games should use this method to pause the game.
}

- (void)applicationDidEnterBackground:(UIApplication *)application
{
    // Use this method to release shared resources, save user data, invalidate timers, and store enough application state information to restore your application to its current state in case it is terminated later.
    // If your application supports background execution, this method is called instead of applicationWillTerminate: when the user quits.
}

- (void)applicationWillEnterForeground:(UIApplication *)application
{
    // Called as part of the transition from the background to the inactive state; here you can undo many of the changes made on entering the background.
}

- (void)applicationDidBecomeActive:(UIApplication *)application
{
    // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.
}

- (void)applicationWillTerminate:(UIApplication *)application
{
    // Accio PC: app swiped away from the app switcher. iOS sends this to an app that is
    // running in the background (ours keeps running with background audio), not to a suspended
    // one. Option "Fermer la session sur le PC": ask the PC to close it (a few seconds at most).
    if ([[NSUserDefaults standardUserDefaults] boolForKey:AccioKeyQuitOnKill]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyWillTerminate object:nil];
    }
}

@end
