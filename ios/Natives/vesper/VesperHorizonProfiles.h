#import <Foundation/Foundation.h>
#import "VesperBridge.h"

// Java Edition profiles: separate game folders, each with its own worlds, options, mods and packs,
// like desktop Vesper's instances. The first one, "Default", is Files › Vesper › Horizon › game;
// the others are Horizon › profiles › <id>. Which is in use and their names are kept in
// Library/Application Support/Vesper/profiles.json.

/// The game folder of the profile in use (created if missing). Everything that reads or writes
/// the game's files (the game itself, the mod library, the controls) goes through this.
NSString *VesperHorizonGameDir(void);
/// The profile in use's id ("default" for the first one).
NSString *VesperHorizonProfileId(void);

@interface VesperHorizonProfiles : NSObject
/// {current, profiles: [{id, name, worlds, mods}]}
+ (NSDictionary *)list;
/// Makes a profile (its options.txt copied from the one in use, so controls and settings carry
/// over) and switches to it. Replies with the list.
+ (void)create:(NSString *)name reply:(VesperReply)reply;
+ (void)select:(NSString *)profileId reply:(VesperReply)reply;
+ (void)rename:(NSString *)profileId name:(NSString *)name reply:(VesperReply)reply;
/// Deletes a profile's folder, worlds included. The Default one is reset instead: its folder emptied, so it starts
/// again with no worlds, options, mods or packs. The page asks first.
+ (void)remove:(NSString *)profileId reply:(VesperReply)reply;
@end
