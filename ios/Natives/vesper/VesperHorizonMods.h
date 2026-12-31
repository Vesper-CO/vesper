#import <Foundation/Foundation.h>
#import "VesperBridge.h"

// Horizon's mod library (playhorizon.dev/mods, github.com/horizon-rust/horizon-mods) for Java
// Edition on iPhone: the same library and checks as desktop Vesper (src-tauri/src/horizon_mods.rs).
//
// Installed here: content mods (.hmod, no code: the game reads them from game/horizon-mods),
// resource packs (.zip, game/resourcepacks) and Horizon shader packs (.hshader, or an
// OptiFine/Iris .zip, game/shaderpacks). Native mods are Rust source compiled into the game: the
// ones the iPhone build can carry are built in (ios/horizon/native_mods.py), and installing one
// switches it on; the others are listed but not installable.
//
// Iris shader packs also come from Modrinth (group "shaders"): from its file server, checked against the SHA-512 it
// lists. One is on at a time, switched here or in the game.
//
// The player's own files (import, or put into the folders with the Files app) are listed too, by what is in the
// folders: ids "file:<folder>/<file name>".
//
// Every download from the library: HTTPS from GitHub's or GitLab's release servers (or Horizon's mirror), a plain
// file name, the size and SHA-256 the library lists, not in its list of files taken down, and,
// for a project with a signing key, a minisign signature that verifies with that key.
@interface VesperHorizonMods : NSObject
/// args: query, group ("mods", "packs", "shaders" or "native"), sort ("relevance", "downloads", "stars",
/// "updated" or "name"), category, offset. Replies {hits, total, categories}.
+ (void)search:(NSDictionary *)args reply:(VesperReply)reply;
/// One project's details and its newest version for this game.
+ (void)project:(NSString *)projectId reply:(VesperReply)reply;
/// Downloads, checks and installs a project's newest version (replacing an older one).
+ (void)install:(NSString *)projectId reply:(VesperReply)reply;
/// Copies the player's own files in: resource packs, shader packs and .hmod mods, told apart by what is in them.
/// Replies {added: [{title, kind}], errors: [text]}. Call it off the main thread; it replies on the main thread.
+ (void)import:(NSArray<NSString *> *)paths reply:(VesperReply)reply;
/// The profile's folder of resource packs, made if it isn't there: where Files opens.
+ (NSString *)packsFolder;
/// What is installed: id, title, version, kind, icon, on (mods), update (a newer version).
+ (void)installed:(VesperReply)reply;
/// Switches an installed mod on or off (packs are picked in the game's own menu).
+ (void)toggle:(NSString *)projectId reply:(VesperReply)reply;
+ (void)remove:(NSString *)projectId reply:(VesperReply)reply;
/// Updates everything installed that has a newer version; replies with how many.
+ (void)updateAll:(VesperReply)reply;
/// Whether a mod is installed and switched on in the current profile (reads two small files).
+ (BOOL)isOn:(NSString *)projectId;
@end
