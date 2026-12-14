#import "VesperHorizonProfiles.h"
#import "VesperHorizon.h"

static NSString *const kDefault = @"default";

static NSString *Horizon(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:@"Horizon"];
}

static NSString *StatePath(void) {
    NSString *base = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [base stringByAppendingPathComponent:@"Vesper"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"profiles.json"];
}

static BOOL SafeId(NSString *s) {
    if (s.length < 1 || s.length > 40) return NO;
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789-"] invertedSet];
    return [s rangeOfCharacterFromSet:bad].location == NSNotFound;
}

static NSString *DirOf(NSString *profileId) {
    if ([profileId isEqualToString:kDefault]) return [Horizon() stringByAppendingPathComponent:@"game"];
    return [[Horizon() stringByAppendingPathComponent:@"profiles"] stringByAppendingPathComponent:profileId];
}

// {current, profiles: [{id, name}]}, always with the Default profile first and a current one that exists.
static NSMutableDictionary *ReadState(void) {
    NSData *data = [NSData dataWithContentsOfFile:StatePath()];
    id raw = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSDictionary *d = [raw isKindOfClass:NSDictionary.class] ? raw : @{};
    NSMutableArray *list = [NSMutableArray arrayWithObject:@{@"id": kDefault, @"name": @"Default"}];
    for (id p in ([d[@"profiles"] isKindOfClass:NSArray.class] ? d[@"profiles"] : @[])) {
        if (![p isKindOfClass:NSDictionary.class]) continue;
        NSString *pid = [p[@"id"] isKindOfClass:NSString.class] ? p[@"id"] : @"";
        NSString *name = [p[@"name"] isKindOfClass:NSString.class] ? p[@"name"] : @"";
        if ([pid isEqualToString:kDefault]) { list[0] = @{@"id": kDefault, @"name": name.length ? name : @"Default"}; continue; }
        if (SafeId(pid) && name.length) [list addObject:@{@"id": pid, @"name": name}];
    }
    NSString *current = [d[@"current"] isKindOfClass:NSString.class] ? d[@"current"] : kDefault;
    if (![[list valueForKey:@"id"] containsObject:current]) current = kDefault;
    return [@{@"current": current, @"profiles": list} mutableCopy];
}

static BOOL WriteState(NSDictionary *state) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:state options:NSJSONWritingPrettyPrinted error:nil];
    return data && [data writeToFile:StatePath() atomically:YES];
}

NSString *VesperHorizonProfileId(void) { return ReadState()[@"current"]; }

NSString *VesperHorizonGameDir(void) {
    NSString *dir = DirOf(VesperHorizonProfileId());
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *CleanName(NSString *name) {
    NSString *raw = [name isKindOfClass:NSString.class] ? name : @"";
    NSString *n = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    n = [[n componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@""];
    return n.length > 32 ? [n substringToIndex:32] : n;
}

static NSUInteger CountIn(NSString *dir, BOOL folders) {
    NSUInteger n = 0;
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        if ([f hasPrefix:@"."]) continue;
        BOOL isDir = NO;
        [NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:f] isDirectory:&isDir];
        if (isDir == folders) n++;
    }
    return n;
}

static NSUInteger ModsOn(NSString *dir) {
    NSString *text = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"horizon-mods.txt"] encoding:NSUTF8StringEncoding error:nil];
    NSUInteger n = 0;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSString *t = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([t hasPrefix:@"mod."] && [t hasSuffix:@":true"]) n++;
    }
    return n;
}

static NSString *BusyError(void) {
    NSDictionary *s = VesperHorizonStatus();
    if ([s[@"running"] boolValue]) return @"The game is running. Change profiles once it has stopped.";
    return nil;
}

@implementation VesperHorizonProfiles

+ (NSDictionary *)list {
    NSDictionary *state = ReadState();
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *p in state[@"profiles"]) {
        NSString *dir = DirOf(p[@"id"]);
        [out addObject:@{@"id": p[@"id"], @"name": p[@"name"],
                         @"worlds": @(CountIn([dir stringByAppendingPathComponent:@"saves"], YES)),
                         @"mods": @(ModsOn(dir))}];
    }
    return @{@"current": state[@"current"], @"profiles": out};
}

+ (void)create:(NSString *)name reply:(VesperReply)reply {
    if (BusyError()) return reply(nil, BusyError());
    NSString *n = CleanName(name);
    if (!n.length) return reply(nil, @"Give the profile a name.");
    NSMutableDictionary *state = ReadState();
    NSMutableArray *list = [state[@"profiles"] mutableCopy];
    if (list.count >= 20) return reply(nil, @"That's the most profiles Vesper keeps (20).");
    for (NSDictionary *p in list) if ([p[@"name"] caseInsensitiveCompare:n] == NSOrderedSame) return reply(nil, @"A profile has that name already.");
    NSString *pid = nil;
    for (int i = 0; i < 8 && !pid; i++) {
        NSString *candidate = [[NSUUID UUID].UUIDString.lowercaseString substringToIndex:8];
        if (![NSFileManager.defaultManager fileExistsAtPath:DirOf(candidate)]) pid = candidate;
    }
    if (!pid) return reply(nil, @"Couldn't make the profile's folder.");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = DirOf(pid);
    NSError *err;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err]) return reply(nil, err.localizedDescription);
    // Controls, video settings and keys carry over; worlds, mods and packs don't.
    NSString *options = [DirOf(state[@"current"]) stringByAppendingPathComponent:@"options.txt"];
    if ([fm fileExistsAtPath:options]) [fm copyItemAtPath:options toPath:[dir stringByAppendingPathComponent:@"options.txt"] error:nil];
    [list addObject:@{@"id": pid, @"name": n}];
    state[@"profiles"] = list;
    state[@"current"] = pid;
    if (!WriteState(state)) return reply(nil, @"Couldn't save the profiles.");
    reply([self list], nil);
}

+ (void)select:(NSString *)profileId reply:(VesperReply)reply {
    if (BusyError()) return reply(nil, BusyError());
    NSMutableDictionary *state = ReadState();
    if (![[state[@"profiles"] valueForKey:@"id"] containsObject:profileId ?: @""]) return reply(nil, @"That profile doesn't exist.");
    state[@"current"] = profileId;
    if (!WriteState(state)) return reply(nil, @"Couldn't save the profiles.");
    reply([self list], nil);
}

+ (void)rename:(NSString *)profileId name:(NSString *)name reply:(VesperReply)reply {
    NSString *n = CleanName(name);
    if (!n.length) return reply(nil, @"Give the profile a name.");
    NSMutableDictionary *state = ReadState();
    NSMutableArray *list = [state[@"profiles"] mutableCopy];
    NSUInteger at = [[list valueForKey:@"id"] indexOfObject:profileId ?: @""];
    if (at == NSNotFound) return reply(nil, @"That profile doesn't exist.");
    for (NSDictionary *p in list) {
        if (![p[@"id"] isEqualToString:profileId] && [p[@"name"] caseInsensitiveCompare:n] == NSOrderedSame) return reply(nil, @"A profile has that name already.");
    }
    list[at] = @{@"id": profileId, @"name": n};
    state[@"profiles"] = list;
    if (!WriteState(state)) return reply(nil, @"Couldn't save the profiles.");
    reply([self list], nil);
}

+ (void)remove:(NSString *)profileId reply:(VesperReply)reply {
    if (BusyError()) return reply(nil, BusyError());
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
    if ([profileId isEqualToString:kDefault]) {
        // Horizon/game is the Default profile's place: emptied, not removed
        NSError *err;
        NSString *dir = DirOf(kDefault);
        for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
            if (![fm removeItemAtPath:[dir stringByAppendingPathComponent:name] error:&err]) return reply(nil, err.localizedDescription);
        }
        [fm removeItemAtPath:[base stringByAppendingPathComponent:@"Vesper/horizon-mods.json"] error:nil];
        return reply([self list], nil);
    }
    NSMutableDictionary *state = ReadState();
    NSMutableArray *list = [state[@"profiles"] mutableCopy];
    NSUInteger at = [[list valueForKey:@"id"] indexOfObject:profileId ?: @""];
    if (at == NSNotFound || !SafeId(profileId)) return reply(nil, @"That profile doesn't exist.");
    NSError *err;
    NSString *dir = DirOf(profileId);
    if ([fm fileExistsAtPath:dir] && ![fm removeItemAtPath:dir error:&err]) {
        return reply(nil, err.localizedDescription);
    }
    [list removeObjectAtIndex:at];
    state[@"profiles"] = list;
    if ([state[@"current"] isEqualToString:profileId]) state[@"current"] = kDefault;
    // Its list of installed mods (VesperHorizonMods keeps one per profile).
    [fm removeItemAtPath:[base stringByAppendingFormat:@"/Vesper/profiles/%@-mods.json", profileId] error:nil];
    if (!WriteState(state)) return reply(nil, @"Couldn't save the profiles.");
    reply([self list], nil);
}

@end
