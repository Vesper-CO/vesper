#import <Foundation/Foundation.h>

// Java Edition through Horizon (Minecraft: Java Edition rewritten in Rust), linked in as
// build/horizon/libvesper_horizon.a. No JIT and no Java: Horizon is native code.
//
// Its files live in Documents/Horizon, which the Files app shows under Vesper:
//   resources/  the game's resources, prepared from the player's own Minecraft on a computer
//               (desktop Vesper's Rust edition prepares them), copied over whole
//   game/       saves, options.txt, packs
//   logs/       Horizon's logs and crash reports, and vesper-horizon.log (its output)

// The Minecraft version of the Horizon this app is built with (ios/horizon/build.sh checks it against Horizon's own).
#define VESPER_HORIZON_GAME @"26.4.1"

// {available: built with Horizon, ready: resources for its Minecraft version found, folder: Documents/Horizon path,
// old: the version of resources made for another Minecraft version (the game can't use them), game: its version}
NSDictionary *VesperHorizonStatus(void);

// Starts the game on the main run loop shortly after it returns. Horizon's window covers
// Vesper's, on its title screen; the game runs until the app is closed. opts: session_file
// (path of the account's session JSON; offline without it).
// Returns an error message, or nil when the game is starting.
NSString *VesperHorizonPlay(NSDictionary *opts);

// Posted on the main thread when Horizon returns (it could not start, or the game ended):
// userInfo {code}. The game can't be started again in the same run of the app.
extern NSString *const VesperHorizonEndedNotification;
// Posted on the main thread just before the game takes over the main thread, and its stack.
// Nothing may run JavaScript (WebKit) from then until VesperHorizonEndedNotification: WebKit
// checks the stack it runs on and ends the app when it is the game's (an A12 iPad did).
extern NSString *const VesperHorizonWillStartNotification;
// Posted on the main thread after Quit Game: the game waits on its title screen, hidden, and
// VesperHorizonPlay brings it back (posting VesperHorizonWillStartNotification again).
extern NSString *const VesperHorizonPausedNotification;
BOOL VesperHorizonIsPaused(void);
// The resources in Files > Vesper > Horizon > resources (the version Horizon plays): {version, size} in bytes, or nil
// when there are none. Walks the folder: call it off the main thread.
NSDictionary *VesperHorizonResources(void);
// Whether the app carries resources of its own (packed on the player's computer), which can't be deleted.
BOOL VesperHorizonHasPackedResources(void);
// Deletes them (the game then needs resources again). Returns an error, or nil. Not once the game has started in this
// run of the app: it has them open.
NSString *VesperHorizonDeleteResources(void);
// The size in bytes of a folder and everything in it.
unsigned long long VesperFolderSize(NSString *path);

// Sets the profile in use's graphics options to what fits this device's memory (render and
// simulation distance, clouds, particles and the like), keeping its other options. Returns
// "ok:<tier>" (low, medium or high) or an error. A profile with no options.txt gets these on its
// first start anyway.
NSString *VesperHorizonTuneSettings(void);

// The end of vesper-horizon.log (Horizon's output) and of the game's latest.log, for a bug report.
NSString *VesperHorizonLogTail(void);
