#import <Foundation/Foundation.h>

// Reads Bedrock content files (.mcpack, .mcaddon, .mcworld, .mctemplate, or a plain .zip of one):
// what it is, its name, version, icon, minimum game version, whether it is a Vibrant Visuals (PBR)
// pack, and whether it contains RenderDragon material.bin shaders, which stock iOS Minecraft cannot
// load. It also picks the extension Minecraft needs to import the file.
// Port of Vesper mobile's packs.rs.
@interface VesperPacks : NSObject

/// PackInfo: { file, path, size, modified, ext, kind, title, description, version, min_engine,
/// packs: [{name, kind, version}], vibrant, shader_bin, scripts, icon (data: URL or null), warnings }
+ (NSDictionary *)inspect:(NSString *)path;

/// The file name Minecraft needs (right extension), keeping the stem.
+ (NSString *)properName:(NSString *)file ext:(NSString *)ext;

/// Replaces path and control characters; nil if nothing is left.
+ (NSString *)safeFileName:(NSString *)name;

/// The files in a zip (nil if it isn't one that can be read), and one of them if it is at most `limit` bytes.
+ (NSArray<NSString *> *)zipNames:(NSString *)path;
+ (NSData *)zipRead:(NSString *)path name:(NSString *)name limit:(unsigned long long)limit;

/// JSON with comments and trailing commas, as Bedrock accepts it.
+ (id)lenientJSON:(NSString *)text;

@end
