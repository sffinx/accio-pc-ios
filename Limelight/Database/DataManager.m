//
//  DataManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/28/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "DataManager.h"
#import "TemporaryApp.h"
#import "TemporarySettings.h"

@implementation DataManager {
    NSManagedObjectContext *_managedObjectContext;
    AppDelegate *_appDelegate;
}

- (id) init {
    self = [super init];
    
    // HACK: Avoid calling [UIApplication delegate] off the UI thread to keep
    // Main Thread Checker happy.
    if ([NSThread isMainThread]) {
        _appDelegate = (AppDelegate *)[[UIApplication sharedApplication] delegate];
    }
    else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            self->_appDelegate = (AppDelegate *)[[UIApplication sharedApplication] delegate];
        });
    }
    
    _managedObjectContext = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
    [_managedObjectContext setParentContext:[_appDelegate managedObjectContext]];
    
    return self;
}

- (void) updateUniqueId:(NSString*)uniqueId {
    [_managedObjectContext performBlockAndWait:^{
        [self retrieveSettings].uniqueId = uniqueId;
        [self saveData];
    }];
}

- (NSString*) getUniqueId {
    __block NSString *uid;
    
    [_managedObjectContext performBlockAndWait:^{
        uid = [self retrieveSettings].uniqueId;
    }];

    return uid;
}

- (void) saveSettingsWithBitrate:(NSInteger)bitrate
                       framerate:(NSInteger)framerate
                          height:(NSInteger)height
                           width:(NSInteger)width
                     audioConfig:(NSInteger)audioConfig
                onscreenControls:(NSInteger)onscreenControls
                   optimizeGames:(BOOL)optimizeGames
                 multiController:(BOOL)multiController
                 swapABXYButtons:(BOOL)swapABXYButtons
                       audioOnPC:(BOOL)audioOnPC
                  preferredCodec:(uint32_t)preferredCodec
                  useFramePacing:(BOOL)useFramePacing
                       enableHdr:(BOOL)enableHdr
                  btMouseSupport:(BOOL)btMouseSupport
               absoluteTouchMode:(BOOL)absoluteTouchMode
                    statsOverlay:(BOOL)statsOverlay {
    
    [_managedObjectContext performBlockAndWait:^{
        Settings* settingsToSave = [self retrieveSettings];
        settingsToSave.framerate = [NSNumber numberWithInteger:framerate];
        settingsToSave.bitrate = [NSNumber numberWithInteger:bitrate];
        settingsToSave.height = [NSNumber numberWithInteger:height];
        settingsToSave.width = [NSNumber numberWithInteger:width];
        settingsToSave.audioConfig = [NSNumber numberWithInteger:audioConfig];
        settingsToSave.onscreenControls = [NSNumber numberWithInteger:onscreenControls];
        settingsToSave.optimizeGames = optimizeGames;
        settingsToSave.multiController = multiController;
        settingsToSave.swapABXYButtons = swapABXYButtons;
        settingsToSave.playAudioOnPC = audioOnPC;
        settingsToSave.preferredCodec = preferredCodec;
        settingsToSave.useFramePacing = useFramePacing;
        settingsToSave.enableHdr = enableHdr;
        settingsToSave.btMouseSupport = btMouseSupport;
        settingsToSave.absoluteTouchMode = absoluteTouchMode;
        settingsToSave.statsOverlay = statsOverlay;
        
        [self saveData];
    }];
}

- (void) updateHost:(TemporaryHost *)host {
    [_managedObjectContext performBlockAndWait:^{
        // Add a new persistent managed object if one doesn't exist
        Host* parent = [self getHostForTemporaryHost:host withHostRecords:[self fetchRecords:@"Host"]];
        if (parent == nil) {
            NSEntityDescription* entity = [NSEntityDescription entityForName:@"Host" inManagedObjectContext:self->_managedObjectContext];
            parent = [[Host alloc] initWithEntity:entity insertIntoManagedObjectContext:self->_managedObjectContext];
        }
        
        // Push changes from the temp host to the persistent one
        [host propagateChangesToParent:parent];
        
        [self saveData];
    }];
}

- (void) updateAppsForExistingHost:(TemporaryHost *)host {
    [_managedObjectContext performBlockAndWait:^{
        Host* parent = [self getHostForTemporaryHost:host withHostRecords:[self fetchRecords:@"Host"]];
        if (parent == nil) {
            // The host must exist to be updated
            return;
        }
        
        NSMutableSet *applist = [[NSMutableSet alloc] init];
        NSArray *appRecords = [self fetchRecords:@"App"];
        for (TemporaryApp* app in host.appList) {
            // Add a new persistent managed object if one doesn't exist
            App* parentApp = [self getAppForTemporaryApp:app withAppRecords:appRecords];
            if (parentApp == nil) {
                NSEntityDescription* entity = [NSEntityDescription entityForName:@"App" inManagedObjectContext:self->_managedObjectContext];
                parentApp = [[App alloc] initWithEntity:entity insertIntoManagedObjectContext:self->_managedObjectContext];
            }
            
            [app propagateChangesToParent:parentApp withHost:parent];
            
            [applist addObject:parentApp];
        }
        
        parent.appList = applist;
        
        [self saveData];
    }];
}

#pragma mark - Moonlight Bureau default profile

static NSString* const BUREAU_PROFILE_KEY = @"MoonlightBureauProfileV1";

// Safe-area size of this screen in landscape, in physical pixels (same rule as the
// "Safe Area" resolution in Settings): long side minus the notch / Dynamic Island insets.
+ (CGSize) bureauSafeAreaSize {
    // Landscape safe area of this screen, in physical pixels: long side minus the Dynamic Island
    // insets on both sides, short side minus the home indicator (21 pt on Face ID iPhones in
    // landscape). Before build 62 the home indicator was ignored: the bottom of the PC (taskbar)
    // went under it.
    UIScreen* screen = [UIScreen mainScreen];
    CGFloat scale = screen.scale;
    CGFloat longSide = MAX(screen.bounds.size.width, screen.bounds.size.height) * scale;
    CGFloat shortSide = MIN(screen.bounds.size.width, screen.bounds.size.height) * scale;
    UIWindow* window = UIApplication.sharedApplication.windows.firstObject;
    UIEdgeInsets insets = window.safeAreaInsets;
    BOOL landscape = window.bounds.size.width > window.bounds.size.height;
    CGFloat side = landscape ? MAX(insets.left, insets.right) : insets.top;
    // Same value in both orientations (portrait reports 34 pt, landscape 20 pt on iOS 27):
    // otherwise the size depended on how the phone was held, and the settings showed a
    // "custom" resolution
    CGFloat bottom = insets.bottom > 0 ? (landscape ? insets.bottom : 20) : 0;
    CGFloat width = floor((longSide - 2 * side * scale) / 2) * 2;
    CGFloat height = floor((shortSide - bottom * scale) / 2) * 2;
    return CGSizeMake(width, height);
}

// Whole screen in landscape, in physical pixels (2796x1290 on an iPhone 15 Pro Max): the picture
// fills the screen, under the Dynamic Island and the rounded corners, instead of the safe area
// with black bars on both sides.
+ (CGSize) bureauFullScreenSize {
    UIScreen* screen = [UIScreen mainScreen];
    CGFloat scale = screen.scale;
    CGFloat longSide = MAX(screen.bounds.size.width, screen.bounds.size.height) * scale;
    CGFloat shortSide = MIN(screen.bounds.size.width, screen.bounds.size.height) * scale;
    return CGSizeMake(floor(longSide / 2) * 2, floor(shortSide / 2) * 2);
}

- (void) applyBureauProfile {
    CGSize size = [DataManager bureauSafeAreaSize];
    NSInteger framerate = [UIScreen mainScreen].maximumFramesPerSecond > 62 ? 120 : 60;
    [self saveSettingsWithBitrate:30000           // 30 Mb/s (lower it on cellular)
                        framerate:framerate
                           height:(NSInteger)size.height
                            width:(NSInteger)size.width
                      audioConfig:2               // stereo
                 onscreenControls:0               // OnScreenControlsLevelOff
                    optimizeGames:YES             // lets the host virtual display match the phone
                  multiController:NO
                  swapABXYButtons:NO
                        audioOnPC:NO
                   preferredCodec:CODEC_PREF_HEVC
                   useFramePacing:YES             // smoothest video
                        enableHdr:NO
                   btMouseSupport:NO
                absoluteTouchMode:NO              // touchpad
                     statsOverlay:NO];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:BUREAU_PROFILE_KEY];
}

// Applied once (fresh install or first launch of this version); later changes are kept.
- (void) applyBureauProfileIfNeeded {
    if (![[NSUserDefaults standardUserDefaults] boolForKey:BUREAU_PROFILE_KEY]) {
        [self applyBureauProfile];
    }
    // Once (build 58): back to "visible edges". The whole screen of builds 55-57 hid the PC's
    // edges under the Dynamic Island and the rounded corners; it stays one tap away.
    // Once (build 64): 2442x1226 of build 62-63 (portrait guess of the home indicator) becomes
    // the real landscape value
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauVisibleEdgesV4"]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauVisibleEdgesV4"];
        TemporarySettings* cur = [self getSettings];
        CGSize safe = [DataManager bureauSafeAreaSize];
        if ([cur.width intValue] == (int)safe.width && [cur.height intValue] != (int)safe.height &&
            abs([cur.height intValue] - (int)safe.height) <= 8) {
            [self bureauSaveResolution:safe];
        }
    }
    // Once (build 62): "visible edges" also keeps clear of the home indicator
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauVisibleEdgesV3"]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauVisibleEdgesV3"];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauVisibleEdgesV2"];
        TemporarySettings* cur = [self getSettings];
        CGSize safe = [DataManager bureauSafeAreaSize];
        CGSize full = [DataManager bureauFullScreenSize];
        if ([cur.width intValue] == (int)safe.width && [cur.height intValue] == (int)full.height && safe.height < full.height) {
            [self bureauSaveResolution:safe];
        }
    }
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"MoonlightBureauVisibleEdgesV2"]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MoonlightBureauVisibleEdgesV2"];
        if ([DataManager bureauImageIsFullScreen]) {
            [self bureauSaveResolution:[DataManager bureauSafeAreaSize]];
        }
    }
}

// Changes only the resolution, every other setting kept
- (void) bureauSaveResolution:(CGSize)size {
    TemporarySettings* cur = [self getSettings];
    [self saveSettingsWithBitrate:[cur.bitrate integerValue]
                        framerate:[cur.framerate integerValue]
                           height:(NSInteger)size.height
                            width:(NSInteger)size.width
                      audioConfig:[cur.audioConfig integerValue]
                 onscreenControls:[cur.onscreenControls integerValue]
                    optimizeGames:cur.optimizeGames
                  multiController:cur.multiController
                  swapABXYButtons:cur.swapABXYButtons
                        audioOnPC:cur.playAudioOnPC
                   preferredCodec:cur.preferredCodec
                   useFramePacing:cur.useFramePacing
                        enableHdr:cur.enableHdr
                   btMouseSupport:cur.btMouseSupport
                absoluteTouchMode:cur.absoluteTouchMode
                     statsOverlay:cur.statsOverlay];
}

// Whole screen (picture under the Dynamic Island and the corners) or visible edges (safe area,
// narrow black bands on the sides)
+ (BOOL) bureauImageIsFullScreen {
    TemporarySettings* cur = [[[DataManager alloc] init] getSettings];
    CGSize full = [DataManager bureauFullScreenSize];
    return [cur.width intValue] == (int)full.width && [cur.height intValue] == (int)full.height;
}

+ (void) bureauSetImageFullScreen:(BOOL)fullScreen {
    [[[DataManager alloc] init] bureauSaveResolution:(fullScreen ? [DataManager bureauFullScreenSize] : [DataManager bureauSafeAreaSize])];
}

- (TemporarySettings*) getSettings {
    __block TemporarySettings *tempSettings;
    
    [_managedObjectContext performBlockAndWait:^{
        tempSettings = [[TemporarySettings alloc] initFromSettings:[self retrieveSettings]];
    }];
    
    return tempSettings;
}

- (Settings*) retrieveSettings {
    NSArray* fetchedRecords = [self fetchRecords:@"Settings"];
    if (fetchedRecords.count == 0) {
        // create a new settings object with the default values
        NSEntityDescription* entity = [NSEntityDescription entityForName:@"Settings" inManagedObjectContext:_managedObjectContext];
        Settings* settings = [[Settings alloc] initWithEntity:entity insertIntoManagedObjectContext:_managedObjectContext];
        
        return settings;
    } else {
        // we should only ever have 1 settings object stored
        return [fetchedRecords objectAtIndex:0];
    }
}

- (void) removeApp:(TemporaryApp*)app {
    [_managedObjectContext performBlockAndWait:^{
        App* managedApp = [self getAppForTemporaryApp:app withAppRecords:[self fetchRecords:@"App"]];
        if (managedApp != nil) {
            [self->_managedObjectContext deleteObject:managedApp];
            [self saveData];
        }
    }];
}

- (void) removeHost:(TemporaryHost*)host {
    [_managedObjectContext performBlockAndWait:^{
        Host* managedHost = [self getHostForTemporaryHost:host withHostRecords:[self fetchRecords:@"Host"]];
        if (managedHost != nil) {
            [self->_managedObjectContext deleteObject:managedHost];
            [self saveData];
        }
    }];
}

- (void) saveData {
    NSError* error;
    if ([_managedObjectContext hasChanges] && ![_managedObjectContext save:&error]) {
        Log(LOG_E, @"Unable to save hosts to database: %@", error);
    }

    [_appDelegate saveContext];
}

- (NSArray*) getHosts {
    __block NSMutableArray *tempHosts = [[NSMutableArray alloc] init];
    
    [_managedObjectContext performBlockAndWait:^{
        NSArray *hosts = [self fetchRecords:@"Host"];
        
        for (Host* host in hosts) {
            [tempHosts addObject:[[TemporaryHost alloc] initFromHost:host]];
        }
    }];
    
    return tempHosts;
}

// Only call from within performBlockAndWait!!!
- (Host*) getHostForTemporaryHost:(TemporaryHost*)tempHost withHostRecords:(NSArray*)hosts {
    for (Host* host in hosts) {
        if ([tempHost.uuid isEqualToString:host.uuid]) {
            return host;
        }
    }
    
    return nil;
}

// Only call from within performBlockAndWait!!!
- (App*) getAppForTemporaryApp:(TemporaryApp*)tempApp withAppRecords:(NSArray*)apps {
    for (App* app in apps) {
        if ([app.id isEqualToString:tempApp.id] &&
            [app.host.uuid isEqualToString:tempApp.host.uuid]) {
            return app;
        }
    }
    
    return nil;
}

- (NSArray*) fetchRecords:(NSString*)entityName {
    NSArray* fetchedRecords;
    
    NSFetchRequest* fetchRequest = [[NSFetchRequest alloc] init];
    NSEntityDescription* entity = [NSEntityDescription entityForName:entityName inManagedObjectContext:_managedObjectContext];
    [fetchRequest setEntity:entity];
    
    NSError* error;
    fetchedRecords = [_managedObjectContext executeFetchRequest:fetchRequest error:&error];
    //TODO: handle errors
    
    return fetchedRecords;
}

@end

