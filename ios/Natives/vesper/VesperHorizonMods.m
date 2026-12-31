#import "VesperHorizonMods.h"
#import "VesperHorizon.h"
#import "VesperHorizonProfiles.h"
#import "VesperPacks.h"
#import <CommonCrypto/CommonDigest.h>

#ifdef VESPER_HORIZON
// ios/horizon/vesper-horizon/lib.rs
extern bool vesper_minisign_verify(const uint8_t *data, size_t len, const char *key, const char *signature);
#endif

// Library versions are made for one Minecraft version each.
static NSString *const kGame = VESPER_HORIZON_GAME;

// The library is on GitHub (its Pages site and releases); Horizon mirrors both on
// dl.playhorizon.dev, used when GitHub can't be reached. The mirror's index still lists GitHub
// addresses, so they are rewritten to the mirror's.
static NSString *const kIndexGitHub = @"https://horizon-rust.github.io/horizon-mods/index.json";
static NSString *const kIndexMirror = @"https://dl.playhorizon.dev/mods/pages/index.json";
static NSArray<NSArray<NSString *> *> *Mirrors(void) {
    return @[
        @[@"https://github.com/horizon-rust/horizon-mods/releases/download/", @"https://dl.playhorizon.dev/mods/releases/"],
        @[@"https://horizon-rust.github.io/horizon-mods/", @"https://dl.playhorizon.dev/mods/pages/"],
    ];
}
static const NSUInteger kMaxIndex = 16 << 20;
static const unsigned long long kMaxFile = 64 << 20;
static const NSTimeInterval kFresh = 600;
static const NSUInteger kPage = 20;

typedef NS_ENUM(NSInteger, VHMPlace) { VHMPlaceNone, VHMPlaceMod, VHMPlaceResource, VHMPlaceShader };

#pragma mark - small helpers

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static NSArray *Arr(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static NSDictionary *Dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : @{}; }
static unsigned long long Num(id v) { return [v respondsToSelector:@selector(unsignedLongLongValue)] ? [v unsignedLongLongValue] : 0; }

static void Main(void (^block)(void)) { dispatch_async(dispatch_get_main_queue(), block); }

static NSString *Documents(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}
// The game folder of the profile in use (VesperHorizonProfiles): mods and packs are per profile.
static NSString *GameDir(void) { return VesperHorizonGameDir(); }
static NSString *SupportDir(void) {
    NSString *d = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
        stringByAppendingPathComponent:@"Vesper"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static NSString *CachePath(void) {
    NSString *d = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [d stringByAppendingPathComponent:@"vesper-horizon-index.json"];
}

static NSString *Hex(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *s = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", digest[i]];
    return s;
}

static BOOL IsHex64(NSString *s) {
    if (s.length != 64) return NO;
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    return [s rangeOfCharacterFromSet:bad].location == NSNotFound;
}

/// A plain file name: no folders, nothing hidden, nothing odd.
static BOOL SafeName(NSString *name) {
    if (name.length == 0 || name.length > 200 || [name hasPrefix:@"."]) return NO;
    if ([name containsString:@"/"] || [name containsString:@"\\"] || [name containsString:@".."]) return NO;
    return [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

static NSString *Mirror(NSString *url) {
    for (NSArray<NSString *> *m in Mirrors()) {
        if ([url hasPrefix:m[0]]) return [m[1] stringByAppendingString:[url substringFromIndex:m[0].length]];
    }
    return url;
}

/// Files come from GitHub's or GitLab's release servers, as the library promises, or from
/// Horizon's mirror of its releases.
static BOOL TrustedURL(NSString *url) {
    BOOL release = ([url hasPrefix:@"https://github.com/"] && [url containsString:@"/releases/download/"])
        || ([url hasPrefix:@"https://gitlab.com/"] && [url containsString:@"/-/releases/"] && [url containsString:@"/downloads/"])
        || [url hasPrefix:@"https://dl.playhorizon.dev/mods/releases/"];
    return release && ![url containsString:@".."] && ![url containsString:@"?"] && ![url containsString:@"#"];
}

#pragma mark - the library

static NSArray<NSDictionary *> *gProjects;
static NSArray<NSDictionary *> *gRevoked;
static CFAbsoluteTime gLoadedAt;

// gProjects and gRevoked are read and written on the main thread only.
static BOOL Parse(NSData *data, BOOL fromMirror) {
    NSDictionary *index = Dict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
    NSArray *projects = Arr(index[@"projects"]);
    if (!projects.count) return NO;
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:projects.count];
    for (id raw in projects) {
        NSDictionary *p = Dict(raw);
        if (!Str(p[@"id"]).length || !Str(p[@"kind"]).length || !Str(p[@"name"]).length) continue;
        if (fromMirror) {
            NSMutableDictionary *m = [p mutableCopy];
            if (Str(p[@"icon"]).length) m[@"icon"] = Mirror(p[@"icon"]);
            NSMutableArray *versions = [NSMutableArray array];
            for (id v in Arr(p[@"versions"])) {
                NSMutableDictionary *mv = [Dict(v) mutableCopy];
                NSMutableDictionary *file = [Dict(mv[@"file"]) mutableCopy];
                if (Str(file[@"url"]).length) file[@"url"] = Mirror(file[@"url"]);
                mv[@"file"] = file;
                [versions addObject:mv];
            }
            m[@"versions"] = versions;
            p = m;
        }
        [out addObject:p];
    }
    NSMutableArray *revoked = [NSMutableArray array];
    for (id r in Arr(index[@"revoked"])) if (Str(Dict(r)[@"id"]).length) [revoked addObject:Dict(r)];
    gProjects = out;
    gRevoked = revoked;
    gLoadedAt = CFAbsoluteTimeGetCurrent();
    return YES;
}

static void Fetch(NSString *url, unsigned long long limit, void (^done)(NSData *data, NSString *error)) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.timeoutInterval = 60;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        NSInteger status = [resp isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        if (error || !data) return done(nil, error.localizedDescription ?: @"Download failed.");
        if (status < 200 || status >= 300) return done(nil, [NSString stringWithFormat:@"The server answered %ld.", (long)status]);
        if (data.length > limit) return done(nil, @"The download is larger than expected.");
        done(data, nil);
    }] resume];
}

/// The library, from memory when fresh, else from GitHub, else the mirror, else the last copy
/// saved. Call on the main thread; `done` runs on the main thread.
static void Library(void (^done)(NSString *error)) {
    if (gProjects && CFAbsoluteTimeGetCurrent() - gLoadedAt < kFresh) return done(nil);
    void (^use)(NSData *, BOOL, BOOL) = ^(NSData *data, BOOL mirror, BOOL save) {
        // On the main thread.
        if (!Parse(data, mirror)) return done(@"Horizon's mod library couldn't be read.");
        if (save) {
            [@{@"mirror": @(mirror), @"index": [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @""}
                writeToFile:CachePath() atomically:YES];
        }
        done(nil);
    };
    Fetch(kIndexGitHub, kMaxIndex, ^(NSData *data, NSString *error) {
        if (data) return Main(^{ use(data, NO, YES); });
        Fetch(kIndexMirror, kMaxIndex, ^(NSData *mdata, NSString *merror) {
            if (mdata) return Main(^{ use(mdata, YES, YES); });
            Main(^{
                NSDictionary *cached = [NSDictionary dictionaryWithContentsOfFile:CachePath()];
                NSData *text = [Str(cached[@"index"]) dataUsingEncoding:NSUTF8StringEncoding];
                if (text.length) return use(text, [cached[@"mirror"] boolValue], NO);
                done([NSString stringWithFormat:@"Couldn't reach Horizon's mod library: %@", error ?: merror ?: @"no answer"]);
            });
        });
    });
}

static NSDictionary<NSString *, NSDictionary *> *Builtin(void);

// Vesper's own mods (ios/horizon/vesper-mods), compiled into the game and made for touch screens: a
// project shaped like the library's, from the app's own list, so they need no network.
static NSDictionary *VesperProject(NSString *projectId) {
    NSDictionary *b = Builtin()[projectId ?: @""];
    if (![b[@"source"] isEqual:@"vesper"]) return nil;
    NSString *summary = [b[@"summary"] isKindOfClass:NSString.class] ? b[@"summary"] : @"";
    return @{@"id": projectId, @"kind": @"native-mod", @"name": b[@"name"] ?: projectId, @"summary": summary,
             @"description": summary, @"authors": @[@"Vesper"], @"icon": @"", @"license": b[@"license"] ?: @"",
             @"vesper": @YES, @"versions": @[@{@"version": b[@"version"] ?: @"", @"game": kGame}]};
}

static NSDictionary *Find(NSString *projectId) {
    for (NSDictionary *p in gProjects) if ([p[@"id"] isEqualToString:projectId]) return p;
    return VesperProject(projectId);
}

static BOOL Revoked(NSString *projectId, NSString *sha) {
    for (NSDictionary *r in gRevoked) {
        if (![r[@"id"] isEqualToString:projectId]) continue;
        NSString *h = Str(r[@"sha256"]);
        if (!h.length || [h caseInsensitiveCompare:sha] == NSOrderedSame) return YES;
    }
    return NO;
}

/// The newest version made for this game that was not taken down; a pack that names no game fits any.
static NSDictionary *Pick(NSDictionary *p) {
    BOOL any = ![p[@"kind"] isEqualToString:@"mod"] && ![p[@"kind"] isEqualToString:@"native-mod"];
    for (id raw in Arr(p[@"versions"])) {
        NSDictionary *v = Dict(raw);
        NSString *game = Str(v[@"game"]);
        if (([game isEqualToString:kGame] || (any && !game.length)) && !Revoked(p[@"id"], Str(Dict(v[@"file"])[@"sha256"]))) return v;
    }
    return nil;
}

/// A .hmod with code is not run by the game any more; only content (capability "registries") is.
static BOOL HasCode(NSDictionary *v) {
    if (![Str(Dict(v[@"file"])[@"name"]) hasSuffix:@".hmod"]) return NO;
    for (id c in Arr(v[@"capabilities"])) if (![c isEqual:@"registries"]) return YES;
    return NO;
}

static VHMPlace PlaceFor(NSString *kind, NSString *file) {
    if ([kind isEqualToString:@"mod"] && [file hasSuffix:@".hmod"]) return VHMPlaceMod;
    if ([kind isEqualToString:@"resourcepack"] && [file hasSuffix:@".zip"]) return VHMPlaceResource;
    if ([kind isEqualToString:@"shader"] && [file hasSuffix:@".hshader"]) return VHMPlaceShader;
    if ([kind isEqualToString:@"shaderpack"] && [file hasSuffix:@".zip"]) return VHMPlaceShader;
    return VHMPlaceNone;
}

static VHMPlace KindPlace(NSString *kind) {
    if ([kind isEqualToString:@"resourcepack"]) return VHMPlaceResource;
    if ([kind isEqualToString:@"shader"] || [kind isEqualToString:@"shaderpack"]) return VHMPlaceShader;
    return VHMPlaceMod;
}

static NSString *DirFor(VHMPlace place) {
    switch (place) {
        case VHMPlaceResource: return [GameDir() stringByAppendingPathComponent:@"resourcepacks"];
        case VHMPlaceShader: return [GameDir() stringByAppendingPathComponent:@"shaderpacks"];
        default: return [GameDir() stringByAppendingPathComponent:@"horizon-mods"];
    }
}

// Native mods compiled into this build of the game (ios/horizon/native_mods.py): their list, which
// the build puts beside their packages in the app bundle. They're installed with the app, so
// "installing" one switches it on, and it updates with the app.
static NSDictionary<NSString *, NSDictionary *> *Builtin(void) {
    static NSDictionary *byId;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"horizon-native-mods/index.json"];
        NSData *data = [NSData dataWithContentsOfFile:path];
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        for (id raw in Arr(Dict(data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil)[@"mods"])) {
            NSDictionary *mod = Dict(raw);
            if (Str(mod[@"id"]).length) m[mod[@"id"]] = mod;
        }
        byId = m;
    });
    return byId;
}

static BOOL IsNative(NSString *kind) { return [kind isEqualToString:@"native-mod"]; }

/// "ok" (installable), "built-in" (a native mod compiled into this build: switched on, not
/// downloaded), "native" (a native mod not in the iPhone build), "code" (a code mod the
/// game no longer runs), "version" (nothing for this game version), "other" (a kind not
/// installed here: modpacks, worlds, data packs).
static NSString *Support(NSDictionary *p) {
    NSString *kind = p[@"kind"];
    if (IsNative(kind)) return Builtin()[Str(p[@"id"])] ? @"built-in" : @"native";
    if (![@[@"mod", @"resourcepack", @"shader", @"shaderpack"] containsObject:kind]) return @"other";
    NSDictionary *v = Pick(p);
    if (!v) return @"version";
    if (HasCode(v)) return @"code";
    if (PlaceFor(kind, Str(Dict(v[@"file"])[@"name"])) == VHMPlaceNone) return @"other";
    return @"ok";
}

#pragma mark - what is installed

// What is installed, per profile: the Default profile keeps the first list's place.
static NSString *ManifestPath(void) {
    NSString *pid = VesperHorizonProfileId();
    if ([pid isEqualToString:@"default"]) return [SupportDir() stringByAppendingPathComponent:@"horizon-mods.json"];
    NSString *dir = [SupportDir() stringByAppendingPathComponent:@"profiles"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:[pid stringByAppendingString:@"-mods.json"]];
}

static NSMutableArray<NSDictionary *> *ReadItems(void) {
    NSData *data = [NSData dataWithContentsOfFile:ManifestPath()];
    NSArray *items = data ? Arr([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]) : @[];
    NSMutableArray *out = [NSMutableArray array];
    for (id i in items) if (Str(Dict(i)[@"id"]).length && SafeName(Str(Dict(i)[@"filename"]))) [out addObject:Dict(i)];
    return out;
}

static BOOL WriteItems(NSArray *items) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:items options:NSJSONWritingPrettyPrinted error:nil];
    return data && [data writeToFile:ManifestPath() atomically:YES];
}

static NSDictionary *ItemFor(NSArray *items, NSString *projectId) {
    for (NSDictionary *i in items) if ([i[@"id"] isEqualToString:projectId]) return i;
    return nil;
}

// The game keeps which content mods are on in horizon-mods.txt, one "mod.<id>:true" line each;
// a mod with no line is off.
static NSString *SettingsPath(void) { return [GameDir() stringByAppendingPathComponent:@"horizon-mods.txt"]; }

static BOOL IsEnabled(NSString *projectId) {
    NSString *want = [NSString stringWithFormat:@"mod.%@:true", projectId];
    NSString *text = [NSString stringWithContentsOfFile:SettingsPath() encoding:NSUTF8StringEncoding error:nil];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] isEqualToString:want]) return YES;
    }
    return NO;
}

static BOOL SetEnabled(NSString *projectId, BOOL on) {
    NSString *key = [NSString stringWithFormat:@"mod.%@:", projectId];
    NSString *text = [NSString stringWithContentsOfFile:SettingsPath() encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        NSString *trim = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (![trim hasPrefix:key]) [lines addObject:line];
    }
    if (on) [lines addObject:[key stringByAppendingString:@"true"]];
    NSString *out = lines.count ? [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] : @"";
    [NSFileManager.defaultManager createDirectoryAtPath:GameDir() withIntermediateDirectories:YES attributes:nil error:nil];
    return [out writeToFile:SettingsPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

#pragma mark - downloads

static void DownloadChecked(NSDictionary *p, NSDictionary *v, void (^done)(NSData *data, NSString *error)) {
    NSDictionary *f = Dict(v[@"file"]);
    NSString *name = Str(f[@"name"]), *url = Str(f[@"url"]), *sha = Str(f[@"sha256"]).lowercaseString;
    unsigned long long size = Num(f[@"size"]);
    if (!TrustedURL(url)) return done(nil, @"The library lists a download that isn't on a release server Vesper trusts, so it wasn't installed.");
    if (!SafeName(name) || PlaceFor(p[@"kind"], name) == VHMPlaceNone) return done(nil, [NSString stringWithFormat:@"Unexpected file: %@", name]);
    if (size == 0 || size > kMaxFile || !IsHex64(sha)) {
        return done(nil, [NSString stringWithFormat:@"The library lists %@ without a usable size and checksum, so it wasn't installed.", name]);
    }
    Fetch(url, kMaxFile, ^(NSData *data, NSString *error) {
        if (!data) return done(nil, [NSString stringWithFormat:@"Couldn't download %@: %@", name, error]);
        if (data.length != size) return done(nil, [NSString stringWithFormat:@"%@ isn't the size the library lists, so it wasn't installed.", name]);
        if (![Hex(data) isEqualToString:sha]) return done(nil, [NSString stringWithFormat:@"%@ didn't match its checksum, so it wasn't installed.", name]);
        NSString *key = [Str(p[@"key"]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (key.length) {
            NSString *sig = Str(f[@"signature"]);
            if (![sig stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
                return done(nil, [NSString stringWithFormat:@"%@ comes from a project with a signing key but has no signature, so it wasn't installed.", name]);
            }
#ifdef VESPER_HORIZON
            if (!vesper_minisign_verify(data.bytes, data.length, key.UTF8String, sig.UTF8String)) {
                return done(nil, [NSString stringWithFormat:@"The signature of %@ doesn't match its project's key, so it wasn't installed.", name]);
            }
#else
            return done(nil, @"This build of Vesper can't check signatures.");
#endif
        }
        done(data, nil);
    });
}

static void InstallOne(NSDictionary *p, void (^done)(NSString *error)) {
    NSString *support = Support(p), *pname = Str(p[@"name"]);
    if ([support isEqualToString:@"native"]) {
        return done([NSString stringWithFormat:@"%@ isn't built into this version of Vesper. A native mod has to be compiled into the game on iPhone, and this one can't be: it patches the game, has a license the app can't carry, or doesn't build for iPhone.", pname]);
    }
    if ([support isEqualToString:@"built-in"]) {
        // Compiled into the game already: list it and switch it on (from the next start).
        NSString *pid = p[@"id"];
        NSMutableArray *items = ReadItems();
        NSDictionary *old = ItemFor(items, pid);
        if (old) [items removeObject:old];
        [items addObject:@{@"id": pid, @"title": pname, @"version": Str(Builtin()[pid][@"version"]), @"filename": pid,
                           @"sha256": @"", @"icon": Str(p[@"icon"]), @"kind": @"native-mod"}];
        if (!WriteItems(items)) return done(@"Couldn't save the list of installed mods.");
        SetEnabled(pid, YES);
        return done(nil);
    }
    if ([support isEqualToString:@"code"]) return done([NSString stringWithFormat:@"%@ contains code that the game no longer runs.", pname]);
    if ([support isEqualToString:@"other"]) return done([NSString stringWithFormat:@"Vesper can't install a %@ yet.", p[@"kind"]]);
    if (![support isEqualToString:@"ok"]) return done([NSString stringWithFormat:@"%@ has no version for Minecraft %@.", pname, kGame]);
    NSDictionary *v = Pick(p);
    NSDictionary *f = Dict(v[@"file"]);
    NSString *name = Str(f[@"name"]);
    VHMPlace place = PlaceFor(p[@"kind"], name);
    NSString *pid = p[@"id"], *kind = p[@"kind"], *icon = Str(p[@"icon"]), *version = Str(v[@"version"]);
    NSString *sha = Str(f[@"sha256"]).lowercaseString;
    DownloadChecked(p, v, ^(NSData *data, NSString *error) {
        // On the network queue: check and write the file here, the list on the main thread.
        if (!data) return Main(^{ done(error); });
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *dir = DirFor(place);
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *target = [dir stringByAppendingPathComponent:name];
        NSString *part = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.part", name]];
        NSError *werr;
        if (![data writeToFile:part options:NSDataWritingAtomic error:&werr]) {
            NSString *m = werr.localizedDescription;
            return Main(^{ done(m); });
        }
        [fm removeItemAtPath:target error:nil];
        if (![fm moveItemAtPath:part toPath:target error:&werr]) {
            NSString *m = werr.localizedDescription;
            return Main(^{ done(m); });
        }
        Main(^{
            NSMutableArray *items = ReadItems();
            NSDictionary *old = ItemFor(items, pid);
            if (old) {
                [items removeObject:old];
                if (![old[@"filename"] isEqualToString:name]) {
                    [fm removeItemAtPath:[DirFor(KindPlace(Str(old[@"kind"]))) stringByAppendingPathComponent:old[@"filename"]] error:nil];
                }
            }
            [items addObject:@{@"id": pid, @"title": pname, @"version": version, @"filename": name,
                               @"sha256": sha, @"icon": icon, @"kind": kind}];
            if (!WriteItems(items)) return done(@"Couldn't save the list of installed mods.");
            // A mod is installed switched on (the game's Options > Mods still has the switch);
            // packs are picked in the game.
            if (place == VHMPlaceMod) SetEnabled(pid, YES);
            done(nil);
        });
    });
}

#pragma mark - Iris shader packs, from Modrinth

// The game reads shader packs in the Iris/OptiFine format itself (a zip with a shaders/ folder), so they come from
// Modrinth as they are. Their ids here are "modrinth:<project id>". One pack is on at a time, and the switch is in
// Vesper too: a pack too heavy for the phone can stop the game from starting, and then its own menu is out of reach.
static NSString *const kModrinth = @"https://api.modrinth.com/v2";
static NSString *const kModrinthId = @"modrinth:";

static NSString *ModrinthId(NSString *projectId) {
    if (![projectId hasPrefix:kModrinthId]) return nil;
    NSString *mid = [projectId substringFromIndex:kModrinthId.length];
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"].invertedSet;
    return mid.length && mid.length <= 32 && [mid rangeOfCharacterFromSet:bad].location == NSNotFound ? mid : nil;
}

static NSString *Hex512(NSData *data) {
    unsigned char h[CC_SHA512_DIGEST_LENGTH];
    CC_SHA512(data.bytes, (CC_LONG)data.length, h);
    NSMutableString *s = [NSMutableString stringWithCapacity:sizeof h * 2];
    for (size_t i = 0; i < sizeof h; i++) [s appendFormat:@"%02x", h[i]];
    return s;
}

/// JSON from Modrinth's API; `done` runs on the main thread.
static void Modrinth(NSString *path, NSDictionary<NSString *, NSString *> *query, void (^done)(id json, NSString *error)) {
    NSURLComponents *u = [NSURLComponents componentsWithString:[kModrinth stringByAppendingString:path]];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *k in query) [items addObject:[NSURLQueryItem queryItemWithName:k value:query[k]]];
    if (items.count) u.queryItems = items;
    // "+" means a space to the server, and NSURLComponents leaves one as it is.
    u.percentEncodedQuery = [u.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
    Fetch(u.URL.absoluteString, kMaxIndex, ^(NSData *data, NSString *error) {
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        Main(^{ json ? done(json, nil) : done(nil, error ?: @"Modrinth's answer couldn't be read."); });
    });
}

// The pack the game draws with: the pickedShaderPack line of horizon-graphics.txt (none: no pack).
static NSString *GraphicsPath(void) { return [GameDir() stringByAppendingPathComponent:@"horizon-graphics.txt"]; }
static NSString *const kPicked = @"pickedShaderPack:";

static NSString *PickedPack(void) {
    NSString *text = [NSString stringWithContentsOfFile:GraphicsPath() encoding:NSUTF8StringEncoding error:nil];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if ([line hasPrefix:kPicked]) return [line substringFromIndex:kPicked.length];
    }
    return @"";
}

static BOOL PickPack(NSString *file) {
    NSString *text = [NSString stringWithContentsOfFile:GraphicsPath() encoding:NSUTF8StringEncoding error:nil];
    // A file that is there but can't be read is left alone: it holds the player's graphics settings.
    if (!text && [NSFileManager.defaultManager fileExistsAtPath:GraphicsPath()]) return NO;
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (line.length && ![line hasPrefix:kPicked]) [lines addObject:line];
    }
    [lines addObject:[kPicked stringByAppendingString:file]];
    [NSFileManager.defaultManager createDirectoryAtPath:GameDir() withIntermediateDirectories:YES attributes:nil error:nil];
    return [[[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"]
        writeToFile:GraphicsPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

/// A Modrinth search hit or project, as the library page shows it.
static NSDictionary *ShaderHit(NSDictionary *m, NSArray *items) {
    NSString *mid = Str(m[@"project_id"]).length ? m[@"project_id"] : Str(m[@"id"]);
    NSString *pid = [kModrinthId stringByAppendingString:mid];
    NSString *author = Str(m[@"author"]), *updated = Str(m[@"date_modified"]).length ? m[@"date_modified"] : Str(m[@"updated"]);
    NSDictionary *item = ItemFor(items, pid);
    NSMutableDictionary *h = [@{
        @"id": pid, @"kind": @"shaderpack", @"name": Str(m[@"title"]), @"summary": Str(m[@"description"]),
        @"authors": author.length ? @[author] : @[], @"icon": Str(m[@"icon_url"]), @"downloads": @(Num(m[@"downloads"])),
        @"updated": updated, @"version": Str(item[@"version"]), @"support": @"ok", @"installed": @(item != nil), @"update": @NO,
    } mutableCopy];
    if (item) h[@"on"] = @([PickedPack() isEqualToString:item[@"filename"]]);
    return h;
}

/// The version to install, with its file: made for this game when there is one, else the newest.
static NSDictionary *ShaderVersion(id versions) {
    NSDictionary *any = nil;
    for (id raw in Arr(versions)) {
        NSDictionary *v = Dict(raw), *file = nil;
        NSArray *loaders = Arr(v[@"loaders"]);
        if (![loaders containsObject:@"iris"] && ![loaders containsObject:@"optifine"]) continue;
        for (id f in Arr(v[@"files"])) if (!file || [Dict(f)[@"primary"] isEqual:@YES]) file = Dict(f);
        if (![Str(file[@"filename"]).lowercaseString hasSuffix:@".zip"]) continue;
        NSDictionary *found = @{@"version": Str(v[@"version_number"]), @"changelog": Str(v[@"changelog"]), @"file": file};
        if ([Arr(v[@"game_versions"]) containsObject:kGame]) return found;
        if (!any) any = found;
    }
    return any;
}

static void InstallShader(NSString *projectId, VesperReply reply) {
    NSString *mid = ModrinthId(projectId);
    if (!mid) return reply(nil, @"That isn't a shader pack Vesper knows.");
    Modrinth([@"/project/" stringByAppendingString:mid], nil, ^(id project, NSString *perror) {
        if (perror) return reply(nil, perror);
        Modrinth([NSString stringWithFormat:@"/project/%@/version", mid], nil, ^(id versions, NSString *verror) {
            if (verror) return reply(nil, verror);
            NSDictionary *v = ShaderVersion(versions), *f = Dict(v[@"file"]), *m = Dict(project);
            NSString *name = Str(f[@"filename"]), *url = Str(f[@"url"]), *sha = Str(Dict(f[@"hashes"])[@"sha512"]).lowercaseString;
            if (!v || ![Str(m[@"project_type"]) isEqualToString:@"shader"]) return reply(nil, @"This pack has no version the game can use.");
            if (![url hasPrefix:@"https://cdn.modrinth.com/data/"] || !SafeName(name) || sha.length != 128) {
                return reply(nil, @"Modrinth lists this pack's file in a way Vesper can't check, so it wasn't installed.");
            }
            Fetch(url, kMaxFile, ^(NSData *data, NSString *error) {
                NSString *problem = !data ? [NSString stringWithFormat:@"Couldn't download %@: %@", name, error]
                    : ![Hex512(data) isEqualToString:sha] ? [NSString stringWithFormat:@"%@ didn't match its checksum, so it wasn't installed.", name] : nil;
                NSString *dir = DirFor(VHMPlaceShader);
                Main(^{
                    if (problem) return reply(nil, problem);
                    NSMutableArray *items = ReadItems();
                    for (NSDictionary *i in items) {
                        if (![i[@"id"] isEqualToString:projectId] && KindPlace(Str(i[@"kind"])) == VHMPlaceShader && [i[@"filename"] isEqualToString:name]) {
                            return reply(nil, [NSString stringWithFormat:@"%@ has a file with the same name. Remove it first.", Str(i[@"title"])]);
                        }
                    }
                    NSFileManager *fm = NSFileManager.defaultManager;
                    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
                    NSError *werr;
                    if (![data writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:&werr]) return reply(nil, werr.localizedDescription);
                    NSDictionary *old = ItemFor(items, projectId);
                    if (old) {
                        [items removeObject:old];
                        if (![old[@"filename"] isEqualToString:name]) {
                            if ([PickedPack() isEqualToString:old[@"filename"]]) PickPack(name);
                            [fm removeItemAtPath:[dir stringByAppendingPathComponent:old[@"filename"]] error:nil];
                        }
                    }
                    [items addObject:@{@"id": projectId, @"title": Str(m[@"title"]), @"version": v[@"version"], @"filename": name, @"sha256": Hex(data),
                                       @"icon": Str(m[@"icon_url"]), @"summary": Str(m[@"description"]), @"kind": @"shaderpack"}];
                    if (!WriteItems(items)) return reply(nil, @"Couldn't save the list of installed mods.");
                    reply(ShaderHit(m, items), nil);
                });
            });
        });
    });
}

#pragma mark - the player's own files

// Files that didn't come from the library: imported here, or put into the folders with the Files app. There is no
// list of them, only the folders. An id is "file:<folder>/<file name>".
static NSString *const kFileId = @"file:";
static const unsigned long long kMaxOwn = 2048ull << 20;

static NSString *FolderName(VHMPlace place) { return DirFor(place).lastPathComponent; }

/// The place and file name an id names; VHMPlaceNone for any other id.
static VHMPlace OwnFile(NSString *projectId, NSString **name) {
    if (![projectId hasPrefix:kFileId]) return VHMPlaceNone;
    NSString *rest = [projectId substringFromIndex:kFileId.length];
    for (NSNumber *n in @[@(VHMPlaceResource), @(VHMPlaceShader), @(VHMPlaceMod)]) {
        NSString *folder = [FolderName(n.integerValue) stringByAppendingString:@"/"];
        if (![rest hasPrefix:folder]) continue;
        *name = [rest substringFromIndex:folder.length];
        return SafeName(*name) ? n.integerValue : VHMPlaceNone;
    }
    return VHMPlaceNone;
}

/// id, name, version and native (YES: Rust source or a program, which iOS can't load) from a .hmod; nil if it isn't one.
static NSDictionary *ModInfo(NSString *path) {
    NSArray<NSString *> *names = [VesperPacks zipNames:path];
    NSData *data = [names containsObject:@"horizon-mod.toml"] ? [VesperPacks zipRead:path name:@"horizon-mod.toml" limit:1 << 20] : nil;
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (!text) return nil;
    // The keys above the first [table].
    NSRange table = [text rangeOfString:@"(?m)^\\s*\\[" options:NSRegularExpressionSearch];
    NSString *top = table.location == NSNotFound ? text : [text substringToIndex:table.location];
    NSString *(^key)(NSString *) = ^NSString *(NSString *k) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
            [NSString stringWithFormat:@"(?m)^\\s*%@\\s*=\\s*[\"']([^\"'\\n]*)[\"']", k] options:0 error:nil];
        NSTextCheckingResult *m = [re firstMatchInString:top options:0 range:NSMakeRange(0, top.length)];
        return m ? [top substringWithRange:[m rangeAtIndex:1]] : @"";
    };
    NSString *mid = key(@"id");
    if ([mid rangeOfString:@"^[a-z][a-z0-9_-]{0,63}$" options:NSRegularExpressionSearch].location == NSNotFound) return nil;
    BOOL native = ![names containsObject:@"mod.wasm"] && [text rangeOfString:@"(?m)^\\s*\\[native\\]" options:NSRegularExpressionSearch].location != NSNotFound;
    return @{@"id": mid, @"name": key(@"name").length ? key(@"name") : mid, @"version": key(@"version"), @"native": @(native)};
}

/// What the player put into the folders, shaped like the list's entries. `mod` is a mod's id in the game's settings.
static NSArray<NSDictionary *> *OwnItems(NSArray *items) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *out = [NSMutableArray array];
    for (NSNumber *n in @[@(VHMPlaceMod), @(VHMPlaceResource), @(VHMPlaceShader)]) {
        VHMPlace place = n.integerValue;
        NSMutableSet *listed = [NSMutableSet set];
        for (NSDictionary *i in items) if (!IsNative(Str(i[@"kind"])) && KindPlace(Str(i[@"kind"])) == place) [listed addObject:i[@"filename"]];
        NSArray *names = [[fm contentsOfDirectoryAtPath:DirFor(place) error:nil] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        for (NSString *name in names) {
            if (!SafeName(name) || [listed containsObject:name]) continue;
            NSString *path = [DirFor(place) stringByAppendingPathComponent:name], *ext = name.pathExtension.lowercaseString;
            BOOL dir = NO;
            [fm fileExistsAtPath:path isDirectory:&dir];
            NSString *kind = nil, *title = dir ? name : name.stringByDeletingPathExtension, *version = @"", *mod = nil;
            if (place == VHMPlaceMod) {
                NSDictionary *info = !dir && [ext isEqualToString:@"hmod"] ? ModInfo(path) : nil;
                if (!info) continue;
                kind = @"mod"; title = info[@"name"]; version = info[@"version"]; mod = info[@"id"];
            } else if (place == VHMPlaceResource) {
                if (dir ? [fm fileExistsAtPath:[path stringByAppendingPathComponent:@"pack.mcmeta"]] : [ext isEqualToString:@"zip"]) kind = @"resourcepack";
            } else if (dir ? [fm fileExistsAtPath:[path stringByAppendingPathComponent:@"shaders"]] : [ext isEqualToString:@"zip"]) {
                kind = @"shaderpack";
            } else if (!dir && [ext isEqualToString:@"hshader"]) {
                kind = @"shader";
            }
            if (!kind) continue;
            NSMutableDictionary *h = [@{@"id": [NSString stringWithFormat:@"%@%@/%@", kFileId, FolderName(place), name], @"title": title,
                                        @"version": version, @"filename": name, @"icon": @"", @"kind": kind, @"update": @NO,
                                        @"summary": @"Added by you."} mutableCopy];
            if (mod) { h[@"mod"] = mod; h[@"on"] = @(IsEnabled(mod)); }
            if ([kind isEqualToString:@"shaderpack"]) h[@"on"] = @([PickedPack() isEqualToString:name]);
            [out addObject:h];
        }
    }
    return out;
}

static NSDictionary *OwnItem(NSString *projectId) {
    NSString *name = nil;
    if (OwnFile(projectId, &name) == VHMPlaceNone) return nil;
    return ItemFor(OwnItems(ReadItems()), projectId);
}

/// Where a file goes and as what; nil and `error` for one the game can't use.
static NSString *KindOf(NSString *path, NSString *name, VHMPlace *place, NSString **error) {
    NSString *ext = name.pathExtension.lowercaseString;
    NSString *(^no)(NSString *) = ^NSString *(NSString *why) {
        *error = [NSString stringWithFormat:@"%@ %@", name, why];
        return nil;
    };
    if ([ext isEqualToString:@"jar"]) return no(@"is a Java mod (Fabric, Forge). The Rust game on iPhone runs its own mods (.hmod) only.");
    if ([ext isEqualToString:@"mrpack"]) return no(@"is a mod pack for the Java game, which the Rust game can't run.");
    if ([@[@"mcpack", @"mcaddon", @"mcworld", @"mctemplate"] containsObject:ext]) return no(@"is for Bedrock. Switch to Bedrock at the top, then add it there.");
    if ([ext isEqualToString:@"hshader"]) { *place = VHMPlaceShader; return @"shader"; }
    if (![@[@"zip", @"hmod"] containsObject:ext]) return no(@"isn't a resource pack (.zip), a shader pack (.zip) or a mod (.hmod).");
    NSArray<NSString *> *names = [VesperPacks zipNames:path];
    if (!names.count) return no(@"can't be opened. It may not have downloaded completely.");
    if ([ext isEqualToString:@"hmod"]) {
        NSDictionary *info = ModInfo(path);
        if (!info) return no(@"isn't a mod the game can read.");
        if (Builtin()[info[@"id"]]) return no(@"is built into Vesper already. Turn it on in Discover.");
        if ([info[@"native"] boolValue]) return no(@"is a native mod. iOS only runs code that came with the app, so it can't be added.");
        *place = VHMPlaceMod;
        return @"mod";
    }
    BOOL pack = NO, shaders = NO, nested = NO, bedrock = NO;
    for (NSString *n in names) {
        if ([n isEqualToString:@"pack.mcmeta"]) pack = YES;
        else if ([n hasPrefix:@"shaders/"]) shaders = YES;
        else if ([n isEqualToString:@"manifest.json"]) bedrock = YES;
        else if ([n componentsSeparatedByString:@"/"].count == 2 && [n hasSuffix:@"/pack.mcmeta"]) nested = YES;
        else if ([n rangeOfString:@"^[^/]+/shaders/" options:NSRegularExpressionSearch].location != NSNotFound) nested = YES;
    }
    if (pack) { *place = VHMPlaceResource; return @"resourcepack"; }
    if (shaders) { *place = VHMPlaceShader; return @"shaderpack"; }
    if (bedrock) return no(@"is a Bedrock pack. Switch to Bedrock at the top, then add it there.");
    if (nested) return no(@"has the pack inside another folder. Unzip it in Files, open the folder with pack.mcmeta or shaders in it, and compress what's inside.");
    return no(@"has no pack.mcmeta or shaders folder in it, so it isn't a pack for Java Edition.");
}

static NSDictionary *Hit(NSDictionary *p, NSArray *items) {
    NSDictionary *v = Pick(p);
    NSString *newest = Str(v[@"version"]);
    NSDictionary *item = ItemFor(items, p[@"id"]);
    if (IsNative(p[@"kind"])) newest = Str(Builtin()[Str(p[@"id"])][@"version"]) ?: newest;
    NSMutableDictionary *h = [@{
        @"id": p[@"id"], @"kind": p[@"kind"], @"name": p[@"name"], @"summary": Str(p[@"summary"]),
        @"authors": Arr(p[@"authors"]), @"icon": Str(p[@"icon"]), @"downloads": @(Num(p[@"downloads"])),
        @"stars": @(Num(p[@"stars"])), @"updated": Str(p[@"updated"]), @"categories": Arr(p[@"categories"]),
        @"version": newest, @"size": @(Num(Dict(v[@"file"])[@"size"])), @"support": Support(p),
        @"installed": @(item != nil),
        @"update": @(item && newest.length && ![item[@"version"] isEqualToString:newest]),
    } mutableCopy];
    if (item && KindPlace(p[@"kind"]) == VHMPlaceMod) h[@"on"] = @(IsEnabled(p[@"id"]));
    return h;
}

static BOOL InGroup(NSDictionary *p, NSString *group) {
    NSString *k = p[@"kind"];
    if ([group isEqualToString:@"native"]) return [k isEqualToString:@"native-mod"];
    if ([group isEqualToString:@"packs"]) return [@[@"resourcepack", @"shader", @"shaderpack"] containsObject:k];
    return [k isEqualToString:@"mod"];
}

@implementation VesperHorizonMods

+ (void)search:(NSDictionary *)args reply:(VesperReply)reply {
    if ([Str(args[@"group"]) isEqualToString:@"vesper"]) {
        // Vesper's own mods: all of them, by name, filtered by the search words.
        NSString *query = Str(args[@"query"]).lowercaseString;
        NSArray *items = ReadItems();
        NSMutableArray *hits = [NSMutableArray array];
        for (NSString *pid in Builtin()) {
            NSDictionary *p = VesperProject(pid);
            if (!p) continue;
            NSString *text = [NSString stringWithFormat:@"%@ %@", p[@"name"], p[@"summary"]].lowercaseString;
            if (query.length && ![text containsString:query]) continue;
            NSMutableDictionary *h = [Hit(p, items) mutableCopy];
            h[@"vesper"] = @YES;
            [hits addObject:h];
        }
        [hits sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
        }];
        return reply(@{@"hits": hits, @"total": @(hits.count), @"categories": @[]}, nil);
    }
    if ([Str(args[@"group"]) isEqualToString:@"shaders"]) {
        NSString *sort = Str(args[@"sort"]);
        NSString *index = [sort isEqualToString:@"updated"] ? @"updated" : [sort isEqualToString:@"stars"] ? @"follows"
            : [sort isEqualToString:@"relevance"] && Str(args[@"query"]).length ? @"relevance" : @"downloads";
        Modrinth(@"/search", @{
            @"query": Str(args[@"query"]), @"index": index, @"limit": @(kPage).stringValue, @"offset": @(Num(args[@"offset"])).stringValue,
            @"facets": @"[[\"project_type:shader\"],[\"categories:iris\",\"categories:optifine\"]]",
        }, ^(id json, NSString *error) {
            if (error) return reply(nil, error);
            NSArray *items = ReadItems();
            NSMutableArray *hits = [NSMutableArray array];
            for (id m in Arr(Dict(json)[@"hits"])) [hits addObject:ShaderHit(Dict(m), items)];
            reply(@{@"hits": hits, @"total": @(Num(Dict(json)[@"total_hits"])), @"categories": @[]}, nil);
        });
        return;
    }
    Library(^(NSString *error) {
        if (error) return reply(nil, error);
        NSString *group = Str(args[@"group"]).length ? args[@"group"] : @"mods";
        NSString *sort = Str(args[@"sort"]), *category = Str(args[@"category"]);
        NSUInteger offset = (NSUInteger)Num(args[@"offset"]);
        NSArray *words = [[Str(args[@"query"]).lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
            filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        NSArray *items = ReadItems();

        NSMutableArray *inGroup = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
        for (NSDictionary *p in gProjects) {
            if (!InGroup(p, group)) continue;
            [inGroup addObject:p];
            for (id c in Arr(p[@"categories"])) if ([c isKindOfClass:NSString.class]) counts[c] = @(counts[c].integerValue + 1);
        }
        NSArray *catNames = [counts.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSComparisonResult r = [counts[b] compare:counts[a]];
            return r != NSOrderedSame ? r : [a compare:b];
        }];
        NSMutableArray *categories = [NSMutableArray array];
        for (NSString *c in catNames) [categories addObject:@{@"name": c, @"count": counts[c]}];

        NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
        for (NSDictionary *p in inGroup) {
            if (category.length && ![Arr(p[@"categories"]) containsObject:category]) continue;
            NSString *hay = [@[Str(p[@"id"]), Str(p[@"name"]), Str(p[@"summary"]), [Arr(p[@"authors"]) componentsJoinedByString:@" "],
                               [Arr(p[@"categories"]) componentsJoinedByString:@" "], [Arr(p[@"tags"]) componentsJoinedByString:@" "]]
                componentsJoinedByString:@" "].lowercaseString;
            BOOL all = YES;
            for (NSString *w in words) if (![hay containsString:w]) { all = NO; break; }
            if (all) [found addObject:p];
        }
        [found sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            unsigned long long da = Num(a[@"downloads"]), db = Num(b[@"downloads"]);
            NSComparisonResult byDownloads = da == db ? NSOrderedSame : (da > db ? NSOrderedAscending : NSOrderedDescending);
            if ([sort isEqualToString:@"stars"]) {
                unsigned long long sa = Num(a[@"stars"]), sb = Num(b[@"stars"]);
                return sa == sb ? byDownloads : (sa > sb ? NSOrderedAscending : NSOrderedDescending);
            }
            if ([sort isEqualToString:@"updated"]) {
                NSComparisonResult r = [Str(b[@"updated"]) compare:Str(a[@"updated"])];
                return r != NSOrderedSame ? r : byDownloads;
            }
            if ([sort isEqualToString:@"name"]) return [Str(a[@"name"]) localizedCaseInsensitiveCompare:Str(b[@"name"])];
            if ([sort isEqualToString:@"downloads"]) return byDownloads;
            // What can be installed first, the most downloaded first.
            BOOL oa = [@[@"ok", @"built-in"] containsObject:Support(a)], ob = [@[@"ok", @"built-in"] containsObject:Support(b)];
            if (oa != ob) return oa ? NSOrderedAscending : NSOrderedDescending;
            return byDownloads;
        }];
        NSMutableArray *hits = [NSMutableArray array];
        for (NSUInteger i = offset; i < found.count && hits.count < kPage; i++) [hits addObject:Hit(found[i], items)];
        reply(@{@"hits": hits, @"total": @(found.count), @"categories": categories}, nil);
    });
}

+ (void)project:(NSString *)projectId reply:(VesperReply)reply {
    NSDictionary *own = VesperProject(projectId);
    if (own) {
        NSMutableDictionary *d = [Hit(own, ReadItems()) mutableCopy];
        d[@"vesper"] = @YES;
        d[@"description"] = own[@"description"];
        d[@"license"] = own[@"license"];
        d[@"source"] = [NSString stringWithFormat:@"https://github.com/Vesper-CO/vesper/tree/main/ios/horizon/vesper-mods/%@", projectId];
        d[@"page"] = @"";
        d[@"signed"] = @NO;
        return reply(d, nil);
    }
    NSString *mid = ModrinthId(projectId);
    if (mid) {
        Modrinth([@"/project/" stringByAppendingString:mid], nil, ^(id json, NSString *error) {
            if (error) return reply(nil, error);
            NSDictionary *m = Dict(json);
            NSMutableDictionary *d = [ShaderHit(m, ReadItems()) mutableCopy];
            // The long description is a web page's worth of markup: the page button opens it.
            d[@"description"] = Str(m[@"description"]);
            d[@"license"] = Str(Dict(m[@"license"])[@"id"]);
            NSString *source = Str(m[@"source_url"]);
            d[@"source"] = [source hasPrefix:@"https://"] ? source : @"";
            d[@"page"] = [@"https://modrinth.com/shader/" stringByAppendingString:mid];
            d[@"signed"] = @NO;
            reply(d, nil);
        });
        return;
    }
    Library(^(NSString *error) {
        if (error) return reply(nil, error);
        NSDictionary *p = Find(projectId ?: @"");
        if (!p) return reply(nil, @"That project isn't in the library any more.");
        NSMutableDictionary *d = [Hit(p, ReadItems()) mutableCopy];
        NSDictionary *v = Pick(p);
        d[@"description"] = Str(p[@"description"]);
        d[@"license"] = Str(p[@"license"]);
        NSString *source = Str(p[@"source"]);
        d[@"source"] = [source hasPrefix:@"https://"] ? source : @"";
        d[@"changelog"] = Str(v[@"changelog"]);
        d[@"published"] = Str(v[@"published"]);
        d[@"signed"] = @(Str(p[@"key"]).length > 0);
        d[@"page"] = [NSString stringWithFormat:@"https://playhorizon.dev/mods/%@", [projectId stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]];
        reply(d, nil);
    });
}

+ (void)install:(NSString *)projectId reply:(VesperReply)reply {
    if ([projectId hasPrefix:kModrinthId]) return InstallShader(projectId, reply);
    NSDictionary *own = VesperProject(projectId);
    if (own) {
        InstallOne(own, ^(NSString *ierr) { reply(ierr ? nil : Hit(own, ReadItems()), ierr); });
        return;
    }
    Library(^(NSString *error) {
        if (error) return reply(nil, error);
        NSDictionary *p = Find(projectId ?: @"");
        if (!p) return reply(nil, @"That project isn't in the library any more.");
        InstallOne(p, ^(NSString *ierr) { reply(ierr ? nil : Hit(p, ReadItems()), ierr); });
    });
}

+ (void)installed:(VesperReply)reply {
    Library(^(NSString *error) {
        // The list shows without the network; updates are marked when the library is known.
        NSMutableArray *out = [NSMutableArray array];
        for (NSDictionary *i in ReadItems()) {
            NSMutableDictionary *h = [i mutableCopy];
            NSDictionary *p = Find(i[@"id"]);
            NSString *newest = p ? Str(Pick(p)[@"version"]) : @"";
            h[@"update"] = @(newest.length && ![newest isEqualToString:i[@"version"]]);
            if (IsNative(Str(i[@"kind"]))) {
                // Updates with the app; a mod a newer app no longer builds in stays listed, off.
                NSDictionary *b = Builtin()[Str(i[@"id"])];
                h[@"update"] = @NO;
                if (b) h[@"version"] = Str(b[@"version"]);
                else h[@"summary"] = @"Not built into this version of Vesper.";
            }
            if (KindPlace(Str(i[@"kind"])) == VHMPlaceMod) h[@"on"] = @(IsEnabled(i[@"id"]));
            if (ModrinthId(i[@"id"])) h[@"on"] = @([PickedPack() isEqualToString:i[@"filename"]]);
            if (p && !h[@"summary"]) h[@"summary"] = Str(p[@"summary"]);
            [out addObject:h];
        }
        [out addObjectsFromArray:OwnItems(ReadItems())];
        reply(out, nil);
    });
}

+ (NSString *)packsFolder {
    // The other two as well, so there is a place to put things for anyone who looks in Files.
    for (NSNumber *n in @[@(VHMPlaceMod), @(VHMPlaceShader), @(VHMPlaceResource)]) {
        [NSFileManager.defaultManager createDirectoryAtPath:DirFor(n.integerValue) withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return DirFor(VHMPlaceResource);
}

+ (void)import:(NSArray<NSString *> *)paths reply:(VesperReply)reply {
    NSFileManager *fm = NSFileManager.defaultManager;
    [self packsFolder];
    NSArray *items = ReadItems();
    NSMutableArray *added = [NSMutableArray array], *errors = [NSMutableArray array];
    for (NSString *path in paths) {
        NSString *name = [VesperPacks safeFileName:path.lastPathComponent];
        if (!SafeName(name)) { [errors addObject:@"A file has a name Vesper can't use. Rename it and try again."]; continue; }
        if ([fm attributesOfItemAtPath:path error:nil].fileSize > kMaxOwn) { [errors addObject:[name stringByAppendingString:@" is too big."]]; continue; }
        VHMPlace place = VHMPlaceNone;
        NSString *problem = nil, *kind = KindOf(path, name, &place, &problem);
        if (!kind) { [errors addObject:problem]; continue; }
        NSDictionary *mod = place == VHMPlaceMod ? ModInfo(path) : nil, *clash = nil;
        for (NSDictionary *i in items) {
            BOOL sameFile = !IsNative(Str(i[@"kind"])) && KindPlace(Str(i[@"kind"])) == place && [Str(i[@"filename"]) isEqualToString:name];
            if (sameFile || (mod && [i[@"id"] isEqualToString:mod[@"id"]])) clash = i;
        }
        if (clash) { [errors addObject:[NSString stringWithFormat:@"%@ is installed from the library already. Remove it first.", Str(clash[@"title"])]]; continue; }
        // Another file of the same mod would be a second copy of it: the new one replaces it.
        NSMutableArray *old = [NSMutableArray array];
        if (mod) for (NSDictionary *i in OwnItems(items)) if ([i[@"mod"] isEqual:mod[@"id"]]) [old addObject:i[@"filename"]];
        NSString *dir = DirFor(place), *part = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.part", name]];
        NSString *target = [dir stringByAppendingPathComponent:name];
        NSError *error;
        [fm removeItemAtPath:part error:nil];
        if (![fm copyItemAtPath:path toPath:part error:&error]) { [errors addObject:error.localizedDescription]; [fm removeItemAtPath:part error:nil]; continue; }
        for (NSString *o in old) [fm removeItemAtPath:[dir stringByAppendingPathComponent:o] error:nil];
        [fm removeItemAtPath:target error:nil];
        if (![fm moveItemAtPath:part toPath:target error:&error]) { [errors addObject:error.localizedDescription]; continue; }
        if (mod) SetEnabled(mod[@"id"], YES);
        [added addObject:@{@"title": mod ? mod[@"name"] : name.stringByDeletingPathExtension, @"kind": kind}];
    }
    Main(^{ reply(@{@"added": added, @"errors": errors}, nil); });
}

+ (BOOL)isOn:(NSString *)projectId {
    return ItemFor(ReadItems(), projectId ?: @"") != nil && IsEnabled(projectId);
}

+ (void)toggle:(NSString *)projectId reply:(VesperReply)reply {
    NSDictionary *own = OwnItem(projectId ?: @""), *item = own ?: ItemFor(ReadItems(), projectId ?: @"");
    if (!item) return reply(nil, @"That mod isn't installed.");
    if (ModrinthId(projectId) || (own && [own[@"kind"] isEqualToString:@"shaderpack"])) {
        BOOL pick = ![PickedPack() isEqualToString:item[@"filename"]];
        if (!PickPack(pick ? item[@"filename"] : @"")) return reply(nil, @"Couldn't save the change.");
        return reply(@{@"on": @(pick)}, nil);
    }
    if (KindPlace(Str(item[@"kind"])) != VHMPlaceMod) return reply(nil, @"Packs are switched on in the game, under Options › Resource Packs or Shader Packs.");
    NSString *mid = own ? own[@"mod"] : projectId;
    BOOL on = !IsEnabled(mid);
    if (!SetEnabled(mid, on)) return reply(nil, @"Couldn't save the change.");
    reply(@{@"on": @(on)}, nil);
}

+ (void)remove:(NSString *)projectId reply:(VesperReply)reply {
    NSDictionary *own = OwnItem(projectId ?: @"");
    if (own) {
        NSString *path = [DirFor(KindPlace(own[@"kind"])) stringByAppendingPathComponent:own[@"filename"]];
        NSError *error;
        if (![NSFileManager.defaultManager removeItemAtPath:path error:&error]) return reply(nil, error.localizedDescription);
        if ([own[@"kind"] isEqualToString:@"shaderpack"] && [PickedPack() isEqualToString:own[@"filename"]]) PickPack(@"");
        if (own[@"mod"]) SetEnabled(own[@"mod"], NO);
        return reply(@{}, nil);
    }
    NSMutableArray *items = ReadItems();
    NSDictionary *item = ItemFor(items, projectId ?: @"");
    if (!item) return reply(@{}, nil);
    // A built-in native mod has no file: it stays in the game, switched off.
    if (!IsNative(Str(item[@"kind"]))) {
        [NSFileManager.defaultManager removeItemAtPath:[DirFor(KindPlace(Str(item[@"kind"]))) stringByAppendingPathComponent:item[@"filename"]] error:nil];
    }
    if (ModrinthId(projectId) && [PickedPack() isEqualToString:item[@"filename"]]) PickPack(@"");
    [items removeObject:item];
    WriteItems(items);
    if (KindPlace(Str(item[@"kind"])) == VHMPlaceMod) SetEnabled(projectId, NO);
    reply(@{}, nil);
}

+ (void)updateAll:(VesperReply)reply {
    Library(^(NSString *error) {
        if (error) return reply(nil, error);
        NSMutableArray *todo = [NSMutableArray array];
        for (NSDictionary *i in ReadItems()) {
            if (IsNative(Str(i[@"kind"]))) continue; // updates with the app
            NSDictionary *p = Find(i[@"id"]);
            NSString *newest = p ? Str(Pick(p)[@"version"]) : @"";
            if (newest.length && ![newest isEqualToString:i[@"version"]]) [todo addObject:p];
        }
        // One at a time. The block keeps itself (through `next`) until the last one is done.
        __block NSUInteger updated = 0;
        __block NSString *firstError = nil;
        __block void (^next)(NSUInteger) = nil;
        next = ^(NSUInteger at) {
            if (at >= todo.count) {
                reply(@{@"updated": @(updated), @"error": firstError ?: [NSNull null]}, nil);
                next = nil;
                return;
            }
            InstallOne(todo[at], ^(NSString *ierr) {
                if (ierr) { if (!firstError) firstError = ierr; } else updated++;
                next(at + 1);
            });
        };
        next(0);
    });
}

@end
