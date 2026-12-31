#import <UIKit/UIKit.h>
#import "VesperHorizonProfiles.h"
#import <crt_externs.h>
#import <os/proc.h>
#import <mach/mach.h>
#import <stdio.h>
#import <stdlib.h>
#import "VesperHorizon.h"
#ifdef VESPER_HORIZON
#import "VesperHorizonControls.h"
#endif

#ifdef VESPER_HORIZON
// ios/horizon/vesper-horizon/lib.rs
extern int vesper_horizon_main(void);
extern void vesper_horizon_resume(void);
extern void vesper_horizon_focused(bool focused);
#endif

static BOOL started, ended, paused;
static NSArray<UIWindow *> *gameWindows; // hidden while the game is paused (Quit Game)
static int endCode;
NSString *const VesperHorizonEndedNotification = @"VesperHorizonEnded";
NSString *const VesperHorizonWillStartNotification = @"VesperHorizonWillStart";
NSString *const VesperHorizonPausedNotification = @"VesperHorizonPaused";

static NSString *HorizonDir(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [docs stringByAppendingPathComponent:@"Horizon"];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *sub in @[@"resources", @"game", @"logs"]) {
        [fm createDirectoryAtPath:[dir stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSString *readme = [dir stringByAppendingPathComponent:@"README.txt"];
    if (![fm fileExistsAtPath:readme]) {
        NSString *text =
            @"Horizon (Minecraft: Java Edition in Rust) for Vesper\n\n"
            @"resources: Java Edition's prepared resources. Get them in Vesper: Java > Get from computer, with Vesper on your "
            @"computer showing Settings > iPhone > Send to iPhone. Or copy the contents of %APPDATA%\\Vesper\\rust\\prepared\\<build> "
            @"(the folder with horizon-resources.json) here by hand.\n"
            @"game: your worlds (saves), options.txt and packs.\n"
            @"logs: Horizon's logs; send vesper-horizon.log and latest.log with a bug report.\n";
        [text writeToFile:readme atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    return dir;
}

// The Minecraft version the resources in `dir` were made from: nil when there are none, "" when they don't say.
static NSString *ResourcesVersion(NSString *dir) {
    NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"horizon-resources.json"]];
    if (!data) return nil;
    id info = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    id version = [info isKindOfClass:NSDictionary.class] ? info[@"minecraft"] : nil;
    return [version isKindOfClass:NSString.class] ? version : @"";
}

// The game stops at once on resources made for another Minecraft version.
static BOOL Fits(NSString *dir) {
    NSString *version = ResourcesVersion(dir);
    return version && (!version.length || [version isEqualToString:VESPER_HORIZON_GAME]);
}

// Resources copied into Files > Vesper > Horizon > resources win; otherwise the ones packed into this
// app on the player's own computer (tools/pack-java-resources.py), read in place from the bundle.
static NSString *ResourcesDir(NSString *dir) {
    NSString *own = [dir stringByAppendingPathComponent:@"resources"];
    if (Fits(own)) return own;
    NSString *packed = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"HorizonResources"];
    if (Fits(packed)) return packed;
    return nil;
}

static BOOL ResourcesReady(NSString *dir) {
    return ResourcesDir(dir) != nil;
}

unsigned long long VesperFolderSize(NSString *path) {
    unsigned long long total = 0;
    NSDirectoryEnumerator *e = [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:path]
        includingPropertiesForKeys:@[NSURLFileSizeKey, NSURLIsRegularFileKey] options:0 errorHandler:nil];
    for (NSURL *url in e) {
        NSNumber *regular, *size;
        [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
        if (!regular.boolValue) continue;
        [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        total += size.unsignedLongLongValue;
    }
    return total;
}

NSDictionary *VesperHorizonResources(void) {
    NSString *own = [HorizonDir() stringByAppendingPathComponent:@"resources"];
    NSString *version = ResourcesVersion(own);
    return version ? @{@"version": version, @"size": @(VesperFolderSize(own))} : nil;
}

BOOL VesperHorizonHasPackedResources(void) {
    NSString *packed = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"HorizonResources"];
    return [NSFileManager.defaultManager fileExistsAtPath:[packed stringByAppendingPathComponent:@"horizon-resources.json"]];
}

NSString *VesperHorizonDeleteResources(void) {
    if (started) return @"The game has them open. Close Vesper, open it again, then delete them.";
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *own = [HorizonDir() stringByAppendingPathComponent:@"resources"];
    NSError *error;
    if ([fm fileExistsAtPath:own] && ![fm removeItemAtPath:own error:&error]) return error.localizedDescription;
    [fm createDirectoryAtPath:own withIntermediateDirectories:YES attributes:nil error:nil];
    return nil;
}

// ---------- settings for this device ----------

// The device's memory in GB: what decides how far the game can draw without iOS ending it (an A12
// iPad has 3 GB, recent iPhones 8).
static double MemoryGB(void) { return NSProcessInfo.processInfo.physicalMemory / 1073741824.0; }

// The game's options for this device, as options.txt lines (Horizon's names and formats). The
// graphics preset is "custom": these are the values, not Fast or Fancy's own distances.
static NSDictionary<NSString *, NSString *> *TunedOptions(void) {
    double gb = MemoryGB();
    NSMutableDictionary *o = [@{@"graphicsPreset": @"\"custom\"", @"maxFps": @"60", @"enableVsync": @"true",
                                @"menuBackgroundBlurriness": @"2"} mutableCopy];
    if (gb < 3.6) { // 3 GB and less: A12 iPads, iPhone XR/XS
        [o addEntriesFromDictionary:@{@"renderDistance": @"6", @"simulationDistance": @"5", @"renderClouds": @"\"false\"",
            @"particles": @"2", @"entityShadows": @"false", @"biomeBlendRadius": @"0", @"mipmapLevels": @"0",
            @"entityDistanceScaling": @"0.75", @"ao": @"false", @"cutoutLeaves": @"false", @"weatherRadius": @"3",
            @"cloudRange": @"32", @"prioritizeChunkUpdates": @"0", @"menuBackgroundBlurriness": @"0"}];
    } else if (gb < 6.5) { // 4 to 6 GB
        [o addEntriesFromDictionary:@{@"renderDistance": @"8", @"simulationDistance": @"6", @"renderClouds": @"\"fast\"",
            @"particles": @"1", @"entityShadows": @"false", @"biomeBlendRadius": @"1", @"mipmapLevels": @"2",
            @"entityDistanceScaling": @"0.75", @"ao": @"true", @"weatherRadius": @"5", @"cloudRange": @"32"}];
    } else { // 8 GB and more
        [o addEntriesFromDictionary:@{@"renderDistance": @"12", @"simulationDistance": @"8", @"renderClouds": @"\"fast\"",
            @"particles": @"0", @"entityShadows": @"true", @"biomeBlendRadius": @"2", @"mipmapLevels": @"4",
            @"entityDistanceScaling": @"1.0", @"ao": @"true", @"weatherRadius": @"10", @"cloudRange": @"64"}];
    }
    return o;
}

// Writes the tuned options into gameDir/options.txt: a new file (stamped with the data version
// Horizon f1bb66f writes, so it isn't "upgraded"), or, with `force`, over those keys of an
// existing one, keeping everything else (keys, sounds, packs). Returns an error or nil.
static NSString *TuneOptions(NSString *gameDir, BOOL force) {
    NSString *path = [gameDir stringByAppendingPathComponent:@"options.txt"];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (text && !force) return nil;
    NSMutableDictionary *want = [TunedOptions() mutableCopy];
    NSMutableArray *lines = [NSMutableArray array];
    if (!text) [lines addObject:@"version:5023"];
    for (NSString *line in [text ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (!line.length) continue;
        NSRange colon = [line rangeOfString:@":"];
        NSString *key = colon.location == NSNotFound ? nil : [line substringToIndex:colon.location];
        if (key && want[key]) {
            [lines addObject:[NSString stringWithFormat:@"%@:%@", key, want[key]]];
            [want removeObjectForKey:key];
        } else {
            [lines addObject:line];
        }
    }
    for (NSString *key in [want.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [lines addObject:[NSString stringWithFormat:@"%@:%@", key, want[key]]];
    }
    [NSFileManager.defaultManager createDirectoryAtPath:gameDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *err;
    NSString *out = [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    if (![out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]) return err.localizedDescription;
    return nil;
}

NSString *VesperHorizonTuneSettings(void) {
    if (started && !ended) return @"The game is open. Change its settings in its Options.";
    NSString *error = TuneOptions(VesperHorizonGameDir(), YES);
    if (error) return error;
    double gb = MemoryGB();
    return [NSString stringWithFormat:@"ok:%@", gb < 3.6 ? @"low" : gb < 6.5 ? @"medium" : @"high"];
}

NSDictionary *VesperHorizonStatus(void) {
    NSString *dir = HorizonDir();
#ifdef VESPER_HORIZON
    BOOL available = YES;
#else
    BOOL available = NO;
#endif
    BOOL ready = ResourcesReady(dir);
    NSString *old = ready ? nil : ResourcesVersion([dir stringByAppendingPathComponent:@"resources"]);
    return @{@"available": @(available), @"ready": @(ready), @"folder": dir,
             @"old": old ?: @"", @"game": VESPER_HORIZON_GAME,
             @"running": @(started && !ended && !paused), @"paused": @(paused && !ended),
             @"ended": @(ended), @"code": @(endCode)};
}

BOOL VesperHorizonIsPaused(void) {
    return paused && !ended;
}

#ifdef VESPER_HORIZON
// Memory in use and memory iOS still allows this app, in MB, for the log: when iOS ends the app
// for using too much, nothing else is written, so these lines are the only trace.
static void LogMemory(const char *when) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    unsigned long long used = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) == KERN_SUCCESS ? info.phys_footprint : 0;
    fprintf(stderr, "Vesper: memory %s: %llu MB used, %zu MB left (device %llu MB)\n", when, used >> 20,
            os_proc_available_memory() >> 20, NSProcessInfo.processInfo.physicalMemory >> 20);
}

static void WatchMemory(void) {
    LogMemory("at start");
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        LogMemory("iOS warned it is low");
    }];
    // On a thread of its own: the game loads on the main thread, which then runs no timers.
    // Every 0.5 s for the first 30 s, then every 5 s for two minutes more.
    [NSThread detachNewThreadWithBlock:^{
        for (int i = 0; i < 60; i++) { usleep(500000); LogMemory("loading"); }
        for (int i = 0; i < 24; i++) { sleep(5); LogMemory("playing"); }
    }];
}

static void VesperHorizonEnded(int code);
static NSArray<UIWindow *> *HideGame(void);

static void StartHorizon(NSArray<NSString *> *args, NSString *logs) {
    // Horizon's own output (startup errors, panics) goes to a file the player can find in Files.
    NSString *log = [logs stringByAppendingPathComponent:@"vesper-horizon.log"];
    if (freopen(log.fileSystemRepresentation, "w", stderr)) setvbuf(stderr, NULL, _IONBF, 0);
    if (freopen(log.fileSystemRepresentation, "a", stdout)) setvbuf(stdout, NULL, _IOLBF, 0);
    fprintf(stderr, "Vesper: starting Horizon:");
    for (NSString *a in args) fprintf(stderr, " %s", a.UTF8String);
    fprintf(stderr, "\n");
    WatchMemory();

    // The same as desktop Vesper: no "I'm playing" ping, no Horizon cosmetics, no Discord.
    setenv("HORIZON_TELEMETRY_URL", "off", 1);
    setenv("HORIZON_NO_HEARTBEAT", "1", 1);
    setenv("HORIZON_COSMETICS", "0", 1);
    setenv("HORIZON_NO_DISCORD", "1", 1);
    setenv("HORIZON_HOME", logs.fileSystemRepresentation, 1);
    // iOS draws with Metal only. Horizon asks for Metal on macOS alone (Vulkan, then OpenGL,
    // elsewhere: neither exists on iOS, so no window ever appeared); WGPU_BACKEND makes it use
    // the backend named (device.rs backend_order and Backends::with_env). Metal is built in.
    setenv("WGPU_BACKEND", "metal", 1);
    // On 4 GB and less, the allocator hands freed memory back to iOS at once rather than keeping
    // it for a while: iOS ends an app by what it holds, not by what it uses.
    if (MemoryGB() < 4.5) setenv("MIMALLOC_PURGE_DELAY", "0", 1);

    // Horizon reads its command line as the process's (Rust's std asks _NSGetArgv).
    int argc = (int)args.count;
    char **argv = calloc((size_t)argc + 1, sizeof(char *));
    for (int i = 0; i < argc; i++) argv[i] = strdup(args[i].fileSystemRepresentation);
    *_NSGetArgv() = argv;
    *_NSGetArgc() = argc;

    UIApplication.sharedApplication.idleTimerDisabled = YES;
    [VesperHorizonControls attachWhenReady]; // its timer fires inside the game's run loop
    [NSNotificationCenter.defaultCenter postNotificationName:VesperHorizonWillStartNotification object:nil];
    int code = vesper_horizon_main(); // runs the main run loop while the game plays
    VesperHorizonEnded(code);
}

static void VesperHorizonEnded(int code) {
    if (ended) return;
    fprintf(stderr, "Vesper: Horizon ended (%d)\n", code);
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    ended = YES;
    endCode = code;
    // The game's windows stay up after it ends: hide them so Vesper's page shows again.
    gameWindows = HideGame();
    [NSNotificationCenter.defaultCenter postNotificationName:VesperHorizonEndedNotification object:nil userInfo:@{@"code": @(code)}];
}

// Hides the game's windows and shows Vesper's; returns the windows hidden.
static NSArray<UIWindow *> *HideGame(void) {
    NSMutableArray<UIWindow *> *hidden = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if ([window.rootViewController isKindOfClass:NSClassFromString(@"VesperHomeViewController")]) [window makeKeyAndVisible];
            else if (!window.hidden) { window.hidden = YES; [hidden addObject:window]; }
        }
    }
    return hidden;
}

// The game ended on an error (winit, prepare.py). Called on the game's stack: the page is told
// once the main run loop runs on the main stack again, from the main queue.
void vesper_horizon_quit(void) {
    // A run loop timer, not the main queue: a main queue block can't wait on the main queue.
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:NO block:^(NSTimer *t) { VesperHorizonEnded(1); }];
}

// The game's Open Pack Folder: its folder is in Vesper's documents, which Files shows.
void vesper_horizon_open_folder(const char *path) {
    NSString *p = @(path);
    // A run loop timer, as above.
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:NO block:^(NSTimer *t) {
        NSString *encoded = [p stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
        NSURL *url = encoded ? [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:encoded]] : nil;
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }];
}

// Quit Game on the title screen (winit-vesper.rs): the game stays there, Vesper's page comes
// back. Called on the game's stack, as above.
void vesper_horizon_paused(void) {
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:NO block:^(NSTimer *t) {
        paused = YES;
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        gameWindows = HideGame();
        fprintf(stderr, "Vesper: back to Vesper, the game waits on its title screen\n");
        [NSNotificationCenter.defaultCenter postNotificationName:VesperHorizonPausedNotification object:nil];
    }];
}

// Play after Quit Game: the game's windows again, and the game takes the main run loop back.
static void ResumeHorizon(void) {
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:NO block:^(NSTimer *timer) {
        if (!paused || ended) return;
        paused = NO;
        UIApplication.sharedApplication.idleTimerDisabled = YES;
        [NSNotificationCenter.defaultCenter postNotificationName:VesperHorizonWillStartNotification object:nil];
        for (UIWindow *window in gameWindows) window.hidden = NO;
        [gameWindows.lastObject makeKeyAndVisible];
        gameWindows = nil;
        vesper_horizon_resume();
        // Once the game runs again (a timer in its run loop): it has the focus back.
        [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:NO block:^(NSTimer *t) { vesper_horizon_focused(true); }];
    }];
}
#endif

static NSString *Tail(NSString *path, NSUInteger bytes) {
    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!h) return nil;
    unsigned long long size = [h seekToEndOfFile];
    [h seekToFileOffset:size > bytes ? size - bytes : 0];
    NSData *d = [h readDataToEndOfFile];
    [h closeFile];
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
    return size > bytes ? [@"…" stringByAppendingString:s ?: @""] : s;
}

NSString *VesperHorizonLogTail(void) {
    NSString *dir = HorizonDir();
    NSMutableString *out = [NSMutableString string];
    NSArray *logs = @[@"logs/vesper-horizon.log", @"logs/logs/latest.log", @"game/logs/latest.log", @"logs/latest.log"];
    for (NSString *rel in logs) {
        NSString *t = Tail([dir stringByAppendingPathComponent:rel], 6000);
        if (t.length) [out appendFormat:@"== %@\n%@\n\n", rel, t];
    }
    return out.length ? out : @"No logs yet. Press Play first.";
}

NSString *VesperHorizonPlay(NSDictionary *opts) {
#ifndef VESPER_HORIZON
    return @"This build of Vesper has no Horizon.";
#else
    if (ended) return @"The game has closed. To play again, tap Close Vesper, then open Vesper from your Home Screen.";
    if (paused) { ResumeHorizon(); return nil; }
    if (started) return @"Horizon is already running.";
    NSString *dir = HorizonDir();
    if (!ResourcesReady(dir)) return @"Set up Java Edition for Minecraft " VESPER_HORIZON_GAME @" first.";
    // A profile's first start: settings that fit this device instead of the game's (desktop) ones.
    TuneOptions(VesperHorizonGameDir(), NO);

    NSString *logs = [dir stringByAppendingPathComponent:@"logs"];
    NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObjects:
        NSBundle.mainBundle.executablePath,
        @"--resources", ResourcesDir(dir),
        @"--game-dir", VesperHorizonGameDir(), // the profile in use (VesperHorizonProfiles)
        @"--home", logs,
        nil];
    // No --world: the game opens on its title screen (Singleplayer, Multiplayer, Options), as on
    // desktop Vesper. Render distance, game mode and the rest are the game's own settings.
    // Set by VesperHomeViewController only (never from the page): the signed-in account, a
    // one-time file that Horizon reads and deletes. Without it Horizon plays offline.
    NSString *session = [opts[@"session_file"] isKindOfClass:NSString.class] ? opts[@"session_file"] : nil;
    if (session.length) [args addObjectsFromArray:@[@"--session-file", session]];

    started = YES;
    // From a run loop timer, not a GCD block: the game runs the main run loop inside this call,
    // and the main queue would not drain inside one of its own blocks.
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:NO block:^(NSTimer *timer) {
        StartHorizon(args, logs);
    }];
    return nil;
#endif
}
