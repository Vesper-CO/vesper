#import "VesperPacks.h"
#import "UnzipKit.h"

#pragma mark - helpers

static NSString *VPClean(NSString *src, BOOL commas) {
    NSUInteger n = src.length;
    unichar *c = malloc(sizeof(unichar) * (n + 1));
    [src getCharacters:c range:NSMakeRange(0, n)];
    NSMutableString *res = [NSMutableString stringWithCapacity:n];
    NSUInteger i = 0;
    BOOL inStr = NO;
    while (i < n) {
        unichar ch = c[i];
        if (inStr) {
            [res appendFormat:@"%C", ch];
            if (ch == '\\' && i + 1 < n) {
                [res appendFormat:@"%C", c[i + 1]];
                i += 2;
                continue;
            }
            inStr = ch != '"';
            i++;
        } else if (ch == '"') {
            inStr = YES;
            [res appendFormat:@"%C", ch];
            i++;
        } else if (!commas && ch == '/' && i + 1 < n && c[i + 1] == '/') {
            while (i < n && c[i] != '\n') i++;
        } else if (!commas && ch == '/' && i + 1 < n && c[i + 1] == '*') {
            i += 2;
            while (i + 1 < n && !(c[i] == '*' && c[i + 1] == '/')) i++;
            i += 2;
        } else if (commas && ch == ',') {
            NSUInteger j = i + 1;
            while (j < n && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c[j]]) j++;
            if (!(j < n && (c[j] == '}' || c[j] == ']'))) {
                [res appendFormat:@"%C", ch];
            }
            i++;
        } else {
            [res appendFormat:@"%C", ch];
            i++;
        }
    }
    free(c);
    return res;
}

static NSString *VPDirOf(NSString *name) {
    NSRange r = [name rangeOfString:@"/" options:NSBackwardsSearch];
    return r.location == NSNotFound ? @"" : [name substringToIndex:r.location + 1];
}

static NSString *VPLastComponent(NSString *name) {
    NSRange r = [name rangeOfString:@"/" options:NSBackwardsSearch];
    return r.location == NSNotFound ? name : [name substringFromIndex:r.location + 1];
}

static NSUInteger VPSlashes(NSString *s) {
    return [s componentsSeparatedByString:@"/"].count - 1;
}

static NSString *VPVersionString(id v) {
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *parts = [NSMutableArray new];
        for (id x in (NSArray *)v) [parts addObject:[NSString stringWithFormat:@"%@", x]];
        return [parts componentsJoinedByString:@"."];
    }
    if ([v isKindOfClass:NSString.class]) return v;
    if (v == nil || v == NSNull.null) return @"";
    return [NSString stringWithFormat:@"%@", v];
}

static NSString *VPModuleKind(NSString *t) {
    NSDictionary *m = @{
        @"resources": @"Resource pack",
        @"data": @"Behaviour pack",
        @"script": @"Behaviour pack",
        @"client_data": @"Behaviour pack",
        @"javascript": @"Behaviour pack",
        @"skin_pack": @"Skin pack",
        @"world_template": @"World template",
        @"persona_piece": @"Persona piece",
    };
    return m[t] ?: @"Pack";
}

static NSString *VPStripFormatting(NSString *s) {
    NSMutableString *out = [NSMutableString new];
    BOOL skip = NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar ch = [s characterAtIndex:i];
        if (skip) { skip = NO; continue; }
        if (ch == 0x00A7) { skip = YES; continue; }
        [out appendFormat:@"%C", ch];
    }
    return [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static BOOL VPLooksLikeKey(NSString *s) {
    if (s.length == 0 || [s containsString:@" "] || ![s containsString:@"."]) return NO;
    NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    return [s stringByTrimmingCharactersInSet:ok].length == 0;
}

static NSComparisonResult VPCompareVersion(NSString *a, NSString *b) {
    NSArray *pa = [a componentsSeparatedByString:@"."], *pb = [b componentsSeparatedByString:@"."];
    NSUInteger n = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < n; i++) {
        long long x = i < pa.count ? [pa[i] longLongValue] : -1;
        long long y = i < pb.count ? [pb[i] longLongValue] : -1;
        if (x < y) return NSOrderedAscending;
        if (x > y) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

#pragma mark - zip access

@interface VPZip : NSObject
@property(nonatomic) UZKArchive *archive;
@property(nonatomic) NSArray<NSString *> *names;
@property(nonatomic) NSDictionary<NSString *, NSNumber *> *sizes;
@end

@implementation VPZip

+ (instancetype)open:(NSString *)path {
    NSError *error;
    UZKArchive *a = [[UZKArchive alloc] initWithPath:path error:&error];
    if (!a) return nil;
    NSArray<UZKFileInfo *> *infos = [a listFileInfo:&error];
    if (!infos) return nil;
    VPZip *z = [VPZip new];
    z.archive = a;
    NSMutableArray *names = [NSMutableArray new];
    NSMutableDictionary *sizes = [NSMutableDictionary new];
    for (UZKFileInfo *info in infos) {
        if (info.isDirectory) continue;
        [names addObject:info.filename];
        sizes[info.filename] = @(info.uncompressedSize);
    }
    z.names = names;
    z.sizes = sizes;
    return z;
}

- (NSData *)read:(NSString *)name limit:(unsigned long long)limit {
    NSNumber *size = self.sizes[name];
    if (!size || size.unsignedLongLongValue > limit) return nil;
    NSError *error;
    return [self.archive extractDataFromFile:name error:&error];
}

@end

#pragma mark - scanning

@interface VPScan : NSObject
@property(nonatomic) NSMutableArray<NSDictionary *> *found;
@property(nonatomic) BOOL world, templ, shaderBin;
@property(nonatomic) NSString *worldName, *worldIcon;
@end
@implementation VPScan
@end

@implementation VesperPacks

+ (id)lenientJSON:(NSString *)text {
    if ([text hasPrefix:@"﻿"]) text = [text substringFromIndex:1];
    NSString *clean = VPClean(VPClean(text, NO), YES);
    NSData *data = [clean dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return nil;
    return [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil];
}

+ (NSString *)localize:(VPZip *)z base:(NSString *)base key:(NSString *)key {
    NSMutableArray<NSString *> *langs = [NSMutableArray new];
    for (NSString *n in z.names) {
        if ([n hasPrefix:base] && [n hasSuffix:@".lang"] && [[n substringFromIndex:base.length] hasPrefix:@"texts/"]) {
            [langs addObject:n];
        }
    }
    [langs sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        BOOL ea = [a hasSuffix:@"en_US.lang"], eb = [b hasSuffix:@"en_US.lang"];
        return ea == eb ? NSOrderedSame : (ea ? NSOrderedAscending : NSOrderedDescending);
    }];
    for (NSString *lang in langs) {
        NSData *bytes = [z read:lang limit:1 << 20];
        if (!bytes) continue;
        NSString *text = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding]
            ?: [[NSString alloc] initWithData:bytes encoding:NSISOLatin1StringEncoding];
        for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSRange eq = [line rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;
            NSString *k = [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (![k isEqualToString:key]) continue;
            NSString *v = [line substringFromIndex:eq.location + 1];
            v = [v componentsSeparatedByString:@"\t"].firstObject;
            v = [v componentsSeparatedByString:@"##"].firstObject;
            return [v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        }
    }
    return nil;
}

+ (NSString *)iconData:(VPZip *)z base:(NSString *)base {
    NSArray *candidates = @[
        @[@"pack_icon.png", @"image/png"],
        @[@"world_icon.jpeg", @"image/jpeg"],
        @[@"world_icon.jpg", @"image/jpeg"],
        @[@"pack_icon.jpg", @"image/jpeg"],
    ];
    for (NSArray *c in candidates) {
        NSData *bytes = [z read:[base stringByAppendingString:c[0]] limit:768 * 1024];
        if (bytes) {
            return [NSString stringWithFormat:@"data:%@;base64,%@", c[1], [bytes base64EncodedStringWithOptions:0]];
        }
    }
    return nil;
}

+ (NSDictionary *)readManifest:(VPZip *)z name:(NSString *)manifest {
    NSData *bytes = [z read:manifest limit:1 << 20];
    if (!bytes) return nil;
    NSString *text = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithData:bytes encoding:NSISOLatin1StringEncoding];
    NSDictionary *v = [self lenientJSON:text];
    if (![v isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *header = [v[@"header"] isKindOfClass:NSDictionary.class] ? v[@"header"] : @{};
    NSString *base = VPDirOf(manifest);
    NSString *name = [header[@"name"] isKindOfClass:NSString.class] ? header[@"name"] : @"";
    NSString *description = [header[@"description"] isKindOfClass:NSString.class] ? header[@"description"] : @"";
    if (VPLooksLikeKey(name)) {
        NSString *n = [self localize:z base:base key:name];
        if (n) name = n;
    }
    if (VPLooksLikeKey(description)) {
        description = [self localize:z base:base key:description] ?: @"";
    }
    NSArray *modules = [v[@"modules"] isKindOfClass:NSArray.class] ? v[@"modules"] : @[];
    NSMutableArray<NSString *> *types = [NSMutableArray new];
    for (NSDictionary *m in modules) {
        if ([m isKindOfClass:NSDictionary.class] && [m[@"type"] isKindOfClass:NSString.class]) {
            [types addObject:[m[@"type"] lowercaseString]];
        }
    }
    NSString *kind = @"Pack";
    for (NSString *t in types) {
        NSString *k = VPModuleKind(t);
        if (![k isEqualToString:@"Pack"]) { kind = k; break; }
    }
    BOOL pbr = NO;
    if ([v[@"capabilities"] isKindOfClass:NSArray.class]) {
        for (id cap in v[@"capabilities"]) {
            if ([cap isKindOfClass:NSString.class]) {
                NSString *l = [cap lowercaseString];
                if ([l isEqualToString:@"pbr"] || [l isEqualToString:@"raytraced"]) pbr = YES;
            }
        }
    }
    BOOL scripts = [types containsObject:@"script"] || [types containsObject:@"javascript"];
    if (!scripts && [v[@"dependencies"] isKindOfClass:NSArray.class]) {
        for (id d in v[@"dependencies"]) {
            if ([d isKindOfClass:NSDictionary.class] && d[@"module_name"]) { scripts = YES; break; }
        }
    }
    return @{
        @"name": VPStripFormatting(name),
        @"description": VPStripFormatting(description),
        @"version": VPVersionString(header[@"version"]),
        @"min_engine": VPVersionString(header[@"min_engine_version"]),
        @"kind": kind,
        @"pbr": @(pbr),
        @"scripts": @(scripts),
        @"icon": [self iconData:z base:base] ?: NSNull.null,
    };
}

+ (void)scan:(VPZip *)z depth:(int)depth into:(VPScan *)s {
    // shallowest manifests first; ignore manifests nested inside another pack's subfolders
    NSMutableArray<NSString *> *manifests = [NSMutableArray new];
    for (NSString *n in z.names) {
        if ([n containsString:@"__MACOSX"]) continue;
        if ([VPLastComponent(n) caseInsensitiveCompare:@"manifest.json"] == NSOrderedSame) {
            [manifests addObject:n];
        }
    }
    [manifests sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSUInteger x = VPSlashes(a), y = VPSlashes(b);
        return x < y ? NSOrderedAscending : (x > y ? NSOrderedDescending : NSOrderedSame);
    }];
    NSMutableArray<NSString *> *taken = [NSMutableArray new];
    for (NSString *m in manifests) {
        NSString *base = VPDirOf(m);
        BOOL nested = NO;
        for (NSString *t in taken) {
            if (t.length > 0 && [base hasPrefix:t] && ![base isEqualToString:t]) { nested = YES; break; }
        }
        if (nested) continue;
        NSDictionary *f = [self readManifest:z name:m];
        if (f) {
            if ([f[@"kind"] isEqualToString:@"World template"]) s.templ = YES;
            [taken addObject:base];
            [s.found addObject:f];
        }
    }
    for (NSString *n in z.names) {
        NSString *l = n.lowercaseString;
        if ([l hasSuffix:@".material.bin"] || [l containsString:@"renderer/materials/"]) s.shaderBin = YES;
        if ([VPLastComponent(l) isEqualToString:@"level.dat"] && VPSlashes(n) <= 1) {
            s.world = YES;
            NSString *base = VPDirOf(n);
            if (!s.worldName) {
                NSData *b = [z read:[base stringByAppendingString:@"levelname.txt"] limit:4096];
                s.worldName = b ? VPStripFormatting([[NSString alloc] initWithData:b encoding:NSUTF8StringEncoding] ?: @"") : @"";
                s.worldIcon = [self iconData:z base:base];
            }
        }
    }
    // .mcaddon made of .mcpack/.mcworld files: look inside them
    if (depth == 0) {
        for (NSString *n in z.names) {
            NSString *l = n.lowercaseString;
            if (!([l hasSuffix:@".mcpack"] || [l hasSuffix:@".zip"] || [l hasSuffix:@".mcworld"] || [l hasSuffix:@".mctemplate"])) continue;
            NSData *bytes = [z read:n limit:256ull << 20];
            if (!bytes) continue;
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"vesper-inner-%@.zip", NSUUID.UUID.UUIDString]];
            if (![bytes writeToFile:tmp atomically:NO]) continue;
            VPZip *inner = [VPZip open:tmp];
            if (inner) [self scan:inner depth:depth + 1 into:s];
            [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
        }
    }
}

+ (NSDictionary *)inspect:(NSString *)path {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    NSString *file = path.lastPathComponent;
    NSMutableDictionary *info = @{
        @"file": file,
        @"path": path,
        @"size": attrs[NSFileSize] ?: @0,
        @"modified": @((long long)[attrs[NSFileModificationDate] timeIntervalSince1970]),
        @"ext": @"unknown",
        @"kind": @"Unknown file",
        @"title": file,
        @"description": @"",
        @"version": @"",
        @"min_engine": @"",
        @"packs": @[],
        @"vibrant": @NO,
        @"shader_bin": @NO,
        @"scripts": @NO,
        @"icon": NSNull.null,
    }.mutableCopy;
    NSMutableArray *warnings = [NSMutableArray new];
    info[@"warnings"] = warnings;

    VPZip *z = [VPZip open:path];
    if (!z) {
        [warnings addObject:@"This isn't a zip file, so it isn't a Minecraft pack."];
        return info;
    }
    VPScan *s = [VPScan new];
    s.found = [NSMutableArray new];
    [self scan:z depth:0 into:s];

    NSMutableArray *packs = [NSMutableArray new];
    BOOL vibrant = NO, scripts = NO;
    NSString *minEngine = @"";
    for (NSDictionary *f in s.found) {
        [packs addObject:@{@"name": f[@"name"], @"kind": f[@"kind"], @"version": f[@"version"]}];
        vibrant |= [f[@"pbr"] boolValue];
        scripts |= [f[@"scripts"] boolValue];
        NSString *me = f[@"min_engine"];
        if (me.length && (minEngine.length == 0 || VPCompareVersion(me, minEngine) == NSOrderedDescending)) minEngine = me;
    }
    info[@"packs"] = packs;
    info[@"vibrant"] = @(vibrant);
    info[@"scripts"] = @(scripts);
    info[@"shader_bin"] = @(s.shaderBin);
    info[@"min_engine"] = minEngine;

    if (s.templ) {
        info[@"ext"] = @"mctemplate"; info[@"kind"] = @"World template";
    } else if (s.world) {
        info[@"ext"] = @"mcworld"; info[@"kind"] = @"World";
    } else if (s.found.count > 1) {
        info[@"ext"] = @"mcaddon"; info[@"kind"] = @"Add-on";
    } else if (s.found.count == 1) {
        info[@"ext"] = @"mcpack"; info[@"kind"] = s.found[0][@"kind"];
    }

    NSDictionary *first = s.found.firstObject;
    if (first) {
        info[@"title"] = first[@"name"];
        info[@"description"] = first[@"description"];
        info[@"version"] = first[@"version"];
        for (NSDictionary *f in s.found) {
            if (f[@"icon"] != NSNull.null) { info[@"icon"] = f[@"icon"]; break; }
        }
    }
    if (s.world) {
        if (s.worldName.length) info[@"title"] = s.worldName;
        if (s.worldIcon) info[@"icon"] = s.worldIcon;
    }
    if ([info[@"title"] length] == 0) info[@"title"] = file;

    if (s.shaderBin) {
        [warnings addObject:@"Contains RenderDragon shader files (material.bin). Minecraft on stock iOS ignores them: they only work with a jailbreak or a patched game."];
    }
    if ([info[@"ext"] isEqualToString:@"unknown"]) {
        [warnings addObject:@"No manifest.json or level.dat inside, so Minecraft won't know what to do with it."];
    }
    if (vibrant) {
        [warnings addObject:@"Vibrant Visuals pack: needs Minecraft 1.21.120+ and an A12 chip or newer, with Vibrant Visuals turned on in Video settings."];
    }
    return info;
}

+ (NSString *)properName:(NSString *)file ext:(NSString *)ext {
    if ([ext isEqualToString:@"unknown"]) return file;
    NSString *lower = file.lowercaseString;
    NSString *stem = file;
    for (NSString *e in @[@"mcpack", @"mcaddon", @"mcworld", @"mctemplate", @"zip"]) {
        NSString *suffix = [@"." stringByAppendingString:e];
        if ([lower hasSuffix:suffix]) {
            stem = [file substringToIndex:file.length - suffix.length];
            break;
        }
    }
    return [NSString stringWithFormat:@"%@.%@", stem, ext];
}

+ (NSArray<NSString *> *)zipNames:(NSString *)path {
    return [VPZip open:path].names;
}

+ (NSData *)zipRead:(NSString *)path name:(NSString *)name limit:(unsigned long long)limit {
    return [[VPZip open:path] read:name limit:limit];
}

+ (NSString *)safeFileName:(NSString *)name {
    if (![name isKindOfClass:NSString.class]) return nil;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|"];
    NSMutableString *out = [NSMutableString new];
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar ch = [name characterAtIndex:i];
        if ([bad characterIsMember:ch] || ch == 0 || [NSCharacterSet.controlCharacterSet characterIsMember:ch]) {
            [out appendString:@"_"];
        } else {
            [out appendFormat:@"%C", ch];
        }
    }
    NSString *s = [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    while ([s hasPrefix:@"."]) s = [s substringFromIndex:1];
    if (s.length == 0) return nil;
    if (s.length > 120) s = [s substringToIndex:120];
    return s;
}

@end
