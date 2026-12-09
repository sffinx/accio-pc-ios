//
//  AppDelegate.m
//  Moonlight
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

@synthesize managedObjectContext = _managedObjectContext;
@synthesize managedObjectModel = _managedObjectModel;
@synthesize persistentStoreCoordinator = _persistentStoreCoordinator;

static NSOperationQueue* mainQueue;

static NSString* DB_NAME = @"Limelight_iOS.sqlite";

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    BureauDiagInstall();
    // Accio PC: one accent colour (OKLCH hue 158, light/dark) for the whole interface
    self.window.tintColor = BureauAccent();
    [UISwitch appearance].onTintColor = BureauAccent();
    // Moonlight Bureau: Tailscale inside the app. The node "iphone-moonlight-bureau" relays the
    // ports of the PC's phone instance (Sunshine Tel, 48984-49010) from 127.0.0.1 to the PC
    // "pc-maison". Its login is kept in Application Support/tailscale.
    NSURL *support = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *tsDir = [support URLByAppendingPathComponent:@"tailscale" isDirectory:YES];
    NSError *stateError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtURL:tsDir withIntermediateDirectories:YES attributes:nil error:&stateError] ||
        ![tsDir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:&stateError]) {
        Log(LOG_E, @"Protection de l’état Tailscale impossible (%ld).", (long)stateError.code);
    } else {
        MBTailscaleStart((char *)tsDir.fileSystemRepresentation, (char *)"iphone-moonlight-bureau", (char *)"pc-maison", 48984, 49010);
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
    // Moonlight Bureau: app swiped away from the app switcher. iOS sends this to an app that is
    // running in the background (ours keeps running with background audio), not to a suspended
    // one. Option "Fermer la session sur le PC": ask the PC to close it (a few seconds at most).
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauQuitOnKill"]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MoonlightBureauWillTerminate" object:nil];
    }
    // Saves changes in the application's managed object context before the application terminates.
    [self saveContext];
}

- (void)saveContext
{
    NSManagedObjectContext *managedObjectContext = [self managedObjectContext];
    if (managedObjectContext != nil) {
        [managedObjectContext performBlock:^{
            if (![managedObjectContext hasChanges]) {
                return;
            }
            NSError *error = nil;
            if (![managedObjectContext save:&error]) {
                Log(LOG_E, @"Critical database error: %@, %@", error, [error userInfo]);
            }
            
        }];
    }
}

#pragma mark - Core Data stack

// Returns the managed object context for the application.
// If the context doesn't already exist, it is created and bound to the persistent store coordinator for the application.
- (NSManagedObjectContext *)managedObjectContext
{
    if (_managedObjectContext != nil) {
        return _managedObjectContext;
    }
    
    NSPersistentStoreCoordinator *coordinator = [self persistentStoreCoordinator];
    if (coordinator != nil) {
        _managedObjectContext = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSPrivateQueueConcurrencyType];
        [_managedObjectContext setPersistentStoreCoordinator:coordinator];
    }
    return _managedObjectContext;
}

// Returns the managed object model for the application.
// If the model doesn't already exist, it is created from the application's model.
- (NSManagedObjectModel *)managedObjectModel
{
    if (_managedObjectModel != nil) {
        return _managedObjectModel;
    }
    _managedObjectModel = [NSManagedObjectModel mergedModelFromBundles:nil];
    return _managedObjectModel;
}

// Returns the persistent store coordinator for the application.
// If the coordinator doesn't already exist, it is created and the application's store added to it.
- (NSPersistentStoreCoordinator *)persistentStoreCoordinator
{
    if (_persistentStoreCoordinator != nil) {
        return _persistentStoreCoordinator;
    }
    
    NSError *error = nil;
    _persistentStoreCoordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:[self managedObjectModel]];
    NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
                             [NSNumber numberWithBool:YES], NSMigratePersistentStoresAutomaticallyOption,
                             [NSNumber numberWithBool:YES], NSInferMappingModelAutomaticallyOption, nil];
    NSString* storeType;
    
    storeType = NSSQLiteStoreType;
    
    // We must ensure the persistent store is ready to opened
    [self preparePersistentStore];
    
    if (![_persistentStoreCoordinator addPersistentStoreWithType:storeType configuration:nil URL:[self getStoreURL] options:options error:&error]) {
        // Log the error
        Log(LOG_E, @"Critical database error: %@, %@", error, [error userInfo]);
        
        // Drop the database
        [self dropDatabase];
        
        // Try again
        return [self persistentStoreCoordinator];
    }
    
    return _persistentStoreCoordinator;
}

#pragma mark - Application's Documents directory

// Returns the URL to the application's Documents directory.
- (NSURL *)applicationDocumentsDirectory
{
    return [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
}

- (void) dropDatabase
{
    // Delete the file on disk
    [[NSFileManager defaultManager] removeItemAtURL:[self getStoreURL] error:nil];
    
}

- (void) preparePersistentStore
{
}

- (NSURL*) getStoreURL {
    return [[self applicationDocumentsDirectory] URLByAppendingPathComponent:DB_NAME];
}

@end
