#import <UIKit/UIKit.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import <CommonCrypto/CommonDigest.h>
#import "VesperJavaBuild.h"
#import "VesperAccount.h"
#import "VesperJava.h"
#import "VesperHorizon.h"

// Horizon's preparer, linked from libvesper_horizon.a (ios/horizon/vesper-horizon/lib.rs)
extern char *vesper_prepare(const char *root, const char *serverJar, const char *minecraft, const char *output,
                            void (*report)(double fraction, const char *line));
extern char *vesper_prepare_check(const char *root, const char *output);
extern void vesper_prepare_free(char *text);
extern char *vesper_unpack(const char *zip, const char *out, bool (*report)(uint32_t done, uint32_t total));

static NSString *const kManifest = @"https://piston-meta.mojang.com/mc/game/version_manifest_v2.json";

static BOOL running;
static NSString *stage = @"";
static double fraction;
static NSString *message = @"";
static NSString *detail = @"";
static BOOL fetchingLater, fetchedLater;
static id continued;  // the BGContinuedProcessingTask that lets the build go on when Vesper leaves the screen
static void (^progressBlock)(NSDictionary *);
static NSFileHandle *buildLog;

static NSString *Documents(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

static NSString *BundleRoot(void) {
    return [VesperJavaFiles() stringByAppendingPathComponent:@"horizon-prepare-root"];
}

static BOOL Available(void) {
#if defined(VESPER_JAVA) && defined(VESPER_HORIZON)
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"java.zip"]]) return YES;
    NSString *files = VesperJavaFiles();
    return [fm fileExistsAtPath:[BundleRoot() stringByAppendingPathComponent:@"research-lock.json"]]
        && [fm fileExistsAtPath:[files stringByAppendingPathComponent:@"lib/vesper-host"]]
        && [fm fileExistsAtPath:[files stringByAppendingPathComponent:@"lib/modules/java.base"]];
#else
    return NO;
#endif
}

NSDictionary *VesperJavaBuildStatus(void) {
    return @{@"available": @(Available()), @"running": @(running), @"stage": stage, @"fraction": @(fraction),
             @"message": message, @"detail": detail};
}

BOOL VesperJavaBuildBusy(void) {
    return running || fetchingLater;
}

// What a build leaves in Library/Java (jvm.log and hs_err.log stay, for a bug report)
static NSArray<NSString *> *BuildFiles(void) {
    NSString *work = VesperJavaWorkDirectory();
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:work error:nil]) {
        if ([name hasSuffix:@".log"]) continue;
        [out addObject:[work stringByAppendingPathComponent:name]];
    }
    return out;
}

unsigned long long VesperJavaBuildFilesSize(void) {
    unsigned long long total = 0;
    for (NSString *path in BuildFiles()) {
        BOOL dir = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir]) continue;
        total += dir ? VesperFolderSize(path) : [[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil] fileSize];
    }
    return total;
}

NSString *VesperJavaBuildDeleteFiles(void) {
    if (VesperJavaBuildBusy()) return @"A build is running. Delete these once it has finished.";
    if (VesperJavaStarted()) return @"Java has these open. Close Vesper, open it again, then delete them.";
    NSError *error;
    for (NSString *path in BuildFiles()) {
        if (![NSFileManager.defaultManager removeItemAtPath:path error:&error]) return error.localizedDescription;
    }
    return nil;
}

static void Log(NSString *line) {
    if (!buildLog || !line.length) return;
    [buildLog writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
}

static void Report(NSString *newStage, double f, NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (newStage) stage = newStage;
        if (f >= 0) fraction = f;
        if (text.length) message = text;
        if (@available(iOS 26.0, *)) {
            BGContinuedProcessingTask *task = continued;
            if (task) {
                double whole = [stage isEqualToString:@"java"] ? 0 : [stage isEqualToString:@"download"] ? fraction * 0.1 : 0.1 + fraction * 0.9;
                task.progress.completedUnitCount = (int64_t)(whole * 1000);
            }
        }
        if (progressBlock) progressBlock(@{@"stage": stage, @"fraction": @(fraction), @"message": message, @"detail": detail});
    });
}

// The line under the bar: the downloads that run beside the build
static void Detail(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        detail = text ?: @"";
        if (progressBlock) progressBlock(@{@"stage": stage, @"fraction": @(fraction), @"message": message, @"detail": detail});
    });
}

// ---------- Mojang's files ----------

static NSString *Sha1(NSString *path) {
    NSInputStream *in = [NSInputStream inputStreamWithFileAtPath:path];
    if (!in) return nil;
    [in open];
    CC_SHA1_CTX ctx;
    CC_SHA1_Init(&ctx);
    uint8_t buf[1 << 16];
    NSInteger n;
    while ((n = [in read:buf maxLength:sizeof buf]) > 0) CC_SHA1_Update(&ctx, buf, (CC_LONG)n);
    [in close];
    if (n < 0) return nil;
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static NSData *Get(NSString *url, NSString **error) {
    __block NSData *result;
    __block NSString *failed;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:url]
                               completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        NSInteger status = [(NSHTTPURLResponse *)r statusCode];
        if (e || status != 200) failed = e.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)status];
        else result = data;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (failed && error) *error = [NSString stringWithFormat:@"%@: %@", url.lastPathComponent, failed];
    return result;
}

typedef void (^Progress)(long long got, long long total);

// One download, checked against its sha1 and moved to `path`; nil when it worked, else what went wrong.
static NSString *Fetch(NSURLSession *session, NSDictionary *j) {
    __block NSString *problem;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[session downloadTaskWithURL:[NSURL URLWithString:j[@"url"]] completionHandler:^(NSURL *tmp, NSURLResponse *r, NSError *e) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSInteger status = [(NSHTTPURLResponse *)r statusCode];
        if (e || status != 200) {
            problem = e.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)status];
        } else if (![Sha1(tmp.path) isEqualToString:j[@"sha1"]]) {
            problem = @"the file didn't match its checksum";
        } else {
            NSString *path = j[@"path"];
            [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            [fm removeItemAtPath:path error:nil];
            NSError *moveError;
            if (![fm moveItemAtPath:tmp.path toPath:path error:&moveError]) problem = moveError.localizedDescription;
        }
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return problem;
}

// Every file in `jobs` ({url, path, sha1, size}) not already there, 16 at a time (HTTP/2 to one host), each checked
// and tried three times. A file already there and right is kept, so a stopped download picks up where it was.
static NSString *DownloadAllWith(NSArray<NSDictionary *> *jobs, Progress progress) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *todo = [NSMutableArray array];
    long long total = 0;
    for (NSDictionary *j in jobs) {
        if ([fm fileExistsAtPath:j[@"path"]] && [Sha1(j[@"path"]) isEqualToString:j[@"sha1"]]) continue;
        [todo addObject:j];
        total += [j[@"size"] longLongValue];
    }
    if (!todo.count) return nil;
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.defaultSessionConfiguration;
    config.HTTPMaximumConnectionsPerHost = 16;
    config.timeoutIntervalForRequest = 60;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    dispatch_semaphore_t slots = dispatch_semaphore_create(16);
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    __block long long got = 0;
    __block NSString *failure;
    NSObject *lock = [NSObject new];
    for (NSDictionary *j in todo) {
        @synchronized (lock) { if (failure) break; }
        dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
        dispatch_group_async(group, queue, ^{
            NSString *problem;
            for (int attempt = 0; attempt < 3; attempt++) {
                if (attempt) [NSThread sleepForTimeInterval:1 << attempt];
                if (!(problem = Fetch(session, j))) break;
            }
            @synchronized (lock) {
                if (problem && !failure) failure = [NSString stringWithFormat:@"%@: %@", [j[@"url"] lastPathComponent], problem];
                got += [j[@"size"] longLongValue];
                if (progress) progress(got, total);
            }
            dispatch_semaphore_signal(slots);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    [session finishTasksAndInvalidate];
    return failure;
}

static NSString *DownloadAll(NSArray<NSDictionary *> *jobs) {
    return DownloadAllWith(jobs, ^(long long got, long long total) {
        Report(nil, total ? (double)got / total : 0,
               [NSString stringWithFormat:@"Downloading from Mojang… %lld of %lld MB", got >> 20, total >> 20]);
    });
}

static BOOL Allowed(NSArray *rules) {
    if (![rules isKindOfClass:NSArray.class] || !rules.count) return YES;
    BOOL ok = NO;
    // Horizon's preparer reads the version's rules as Linux's (it isn't macOS or Windows)
    for (NSDictionary *rule in rules) {
        NSString *os = rule[@"os"][@"name"];
        if (!os || [os isEqualToString:@"linux"]) ok = [rule[@"action"] isEqualToString:@"allow"];
    }
    return ok;
}

// The pinned version's jars, libraries and asset index into `mc` (versions/, libraries/, assets/indexes/), and its server
// jar to `serverJar`: what the Java steps need. The index's objects go to `objects`.
static NSString *GetMinecraft(NSDictionary *pins, NSString *mc, NSString *serverJar, NSDictionary **objects, NSData **indexData) {
    NSString *version = pins[@"version"], *error;
    Report(@"download", 0, [NSString stringWithFormat:@"Asking Mojang for Minecraft %@…", version]);
    // The version file the preparer pins, which Mojang keeps by its sha1 (it republishes version files; the preparer
    // knows the ones from before it), else the one Mojang lists now.
    NSData *raw;
    NSString *pin = pins[@"manifest_sha1"];
    if ([pin isKindOfClass:NSString.class]) {
        raw = Get([NSString stringWithFormat:@"https://piston-meta.mojang.com/v1/packages/%@/%@.json", pin, version], NULL);
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"vesper-version.json"];
        if (raw && !([raw writeToFile:path atomically:YES] && [Sha1(path) isEqualToString:pin])) raw = nil;
    }
    if (!raw) {
        NSData *manifestData = Get(kManifest, &error);
        if (!manifestData) return error;
        NSDictionary *listed;
        for (NSDictionary *v in [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:nil][@"versions"]) {
            if ([v[@"id"] isEqualToString:version]) listed = v;
        }
        if (!listed) return [NSString stringWithFormat:@"Mojang doesn't list Minecraft %@", version];
        raw = Get(listed[@"url"], &error);
        if (!raw) return error;
    }
    NSDictionary *meta = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
    NSString *vdir = [mc stringByAppendingPathComponent:[@"versions" stringByAppendingPathComponent:version]];
    [NSFileManager.defaultManager createDirectoryAtPath:vdir withIntermediateDirectories:YES attributes:nil error:nil];
    [raw writeToFile:[vdir stringByAppendingPathComponent:[version stringByAppendingString:@".json"]] atomically:YES];

    NSMutableArray *jobs = [NSMutableArray array];
    NSDictionary *client = meta[@"downloads"][@"client"], *server = meta[@"downloads"][@"server"];
    if (!client || !server) return @"Mojang's version file names no game files";
    [jobs addObject:@{@"url": client[@"url"], @"path": [vdir stringByAppendingPathComponent:[version stringByAppendingString:@".jar"]],
                      @"sha1": client[@"sha1"], @"size": client[@"size"] ?: @0}];
    [jobs addObject:@{@"url": server[@"url"], @"path": serverJar, @"sha1": server[@"sha1"], @"size": server[@"size"] ?: @0}];
    for (NSDictionary *lib in meta[@"libraries"]) {
        NSDictionary *art = lib[@"downloads"][@"artifact"];
        if (!art || !Allowed(lib[@"rules"])) continue;
        [jobs addObject:@{@"url": art[@"url"], @"path": [mc stringByAppendingPathComponent:[@"libraries" stringByAppendingPathComponent:art[@"path"]]],
                          @"sha1": art[@"sha1"], @"size": art[@"size"] ?: @0}];
    }
    NSDictionary *index = meta[@"assetIndex"];
    NSString *indexPath = [mc stringByAppendingPathComponent:[NSString stringWithFormat:@"assets/indexes/%@.json", index[@"id"]]];
    if ((error = DownloadAll(@[@{@"url": index[@"url"], @"path": indexPath, @"sha1": index[@"sha1"], @"size": index[@"size"] ?: @0}]))) return error;
    *indexData = [NSData dataWithContentsOfFile:indexPath];
    *objects = [NSJSONSerialization JSONObjectWithData:*indexData ?: NSData.data options:0 error:nil][@"objects"];
    if (![*objects isKindOfClass:NSDictionary.class]) return @"Mojang's asset index has no objects";
    return DownloadAll(jobs);
}

// ---------- the asset objects ----------

// What the preparer's asset steps copy from the index (horizon-prepare sounds, languages, fonts, panorama, packs)
static BOOL Wanted(NSString *name) {
    if ([name hasPrefix:@"/"] || [name containsString:@".."]) return NO;
    return [name isEqualToString:@"pack.mcmeta"] || [name isEqualToString:@"minecraft/sounds.json"]
        || [name hasPrefix:@"minecraft/sounds/"] || [name hasPrefix:@"minecraft/lang/"] || [name hasPrefix:@"minecraft/font/"]
        || [name hasPrefix:@"minecraft/resourcepacks/"] || [name hasPrefix:@"minecraft/textures/gui/title/background/"];
}

// English and the phone's languages, as the game names them (de_de, pt_br, zh_cn)
static NSSet<NSString *> *PhoneLanguages(NSDictionary *objects) {
    NSMutableSet *codes = [NSMutableSet setWithObject:@"en_us"];
    for (NSString *preferred in NSLocale.preferredLanguages) {
        NSLocale *locale = [NSLocale localeWithLocaleIdentifier:preferred];
        NSString *language = locale.languageCode.lowercaseString, *region = locale.countryCode.lowercaseString;
        if (!language.length) continue;
        NSString *exact = region.length ? [NSString stringWithFormat:@"%@_%@", language, region] : nil;
        if (exact && objects[[NSString stringWithFormat:@"minecraft/lang/%@.json", exact]]) { [codes addObject:exact]; continue; }
        NSString *prefix = [NSString stringWithFormat:@"minecraft/lang/%@_", language];
        for (NSString *name in objects) {
            if ([name hasPrefix:prefix]) { [codes addObject:name.lastPathComponent.stringByDeletingPathExtension]; break; }
        }
    }
    return codes;
}

// What can wait until after the build: the music and records (silent until they arrive) and the other languages
static BOOL Later(NSString *name, NSSet *languages) {
    if ([name hasPrefix:@"minecraft/sounds/music/"] || [name hasPrefix:@"minecraft/sounds/records/"]) return YES;
    if ([name hasPrefix:@"minecraft/lang/"]) return ![languages containsObject:name.lastPathComponent.stringByDeletingPathExtension];
    return NO;
}

static NSString *ObjectURL(NSString *hash) {
    return [NSString stringWithFormat:@"https://resources.download.minecraft.net/%@/%@", [hash substringToIndex:2], hash];
}

static NSString *ObjectPath(NSString *mc, NSString *hash) {
    return [mc stringByAppendingPathComponent:[NSString stringWithFormat:@"assets/objects/%@/%@", [hash substringToIndex:2], hash]];
}

// Moves the downloaded objects `names` from the store in `mc` to `resources`/assets/<name>, where the game reads them
// (over the client jar's placeholders), as the preparer's asset steps copy them.
static NSString *Place(NSDictionary *objects, NSArray<NSString *> *names, NSString *mc, NSString *resources) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableDictionary<NSString *, NSString *> *placed = [NSMutableDictionary dictionary];
    for (NSString *name in names) {
        NSString *hash = objects[name][@"hash"];
        NSString *destination = [resources stringByAppendingPathComponent:[@"assets" stringByAppendingPathComponent:name]];
        [fm createDirectoryAtPath:destination.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [fm removeItemAtPath:destination error:nil];
        NSError *e;
        BOOL ok = placed[hash] ? [fm copyItemAtPath:placed[hash] toPath:destination error:&e]
                               : [fm moveItemAtPath:ObjectPath(mc, hash) toPath:destination error:&e];
        if (!ok) return [NSString stringWithFormat:@"%@: %@", name, e.localizedDescription];
        placed[hash] = destination;
    }
    return nil;
}

void VesperJavaBuildFetchLater(void) {
    if (running || fetchingLater || fetchedLater || ![VesperAccountStatus()[@"signedIn"] boolValue]) return;
    NSString *resources = [Documents() stringByAppendingPathComponent:@"Horizon/resources"];
    NSData *index = [NSData dataWithContentsOfFile:[resources stringByAppendingPathComponent:@"asset-index.json"]];
    NSDictionary *objects = index ? [NSJSONSerialization JSONObjectWithData:index options:0 error:nil][@"objects"] : nil;
    if (![objects isKindOfClass:NSDictionary.class]) return;
    fetchingLater = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // Whatever the game would read that isn't there: after "Build on this iPhone", the music and the other
        // languages; resources from a computer have it all already.
        NSFileManager *fm = NSFileManager.defaultManager;
        NSMutableArray *jobs = [NSMutableArray array];
        for (NSString *name in objects) {
            NSString *hash = objects[name][@"hash"];
            if (!Wanted(name) || ![hash isKindOfClass:NSString.class] || hash.length != 40) continue;
            NSString *path = [resources stringByAppendingPathComponent:[@"assets" stringByAppendingPathComponent:name]];
            if ([fm fileExistsAtPath:path]) continue;
            [jobs addObject:@{@"url": ObjectURL(hash), @"path": path, @"sha1": hash, @"size": objects[name][@"size"] ?: @0}];
        }
        NSString *error = jobs.count ? DownloadAllWith(jobs, ^(long long got, long long total) {
            Detail([NSString stringWithFormat:@"Music and languages: %lld of %lld MB", got >> 20, total >> 20]);
        }) : nil;
        if (error) NSLog(@"Vesper: the music and languages will come later: %@", error);
        Detail(@"");
        dispatch_async(dispatch_get_main_queue(), ^{
            fetchingLater = NO;
            fetchedLater = !error;
        });
    });
}

// ---------- the preparer ----------

static void PrepareReport(double f, const char *line) {
    NSString *text = line ? @(line) : @"";
    if (text.length) {
        // The memory on each step: when iOS ends the app for using too much, nothing else is written.
        Log([NSString stringWithFormat:@"%@  [%@]", text, VesperMemoryLine()]);
        NSLog(@"Vesper build: %@", text);
    }
    Report(nil, f >= 0 ? f : -1, text);
}

// How far unpacking is, and whether to give up on it.
static _Atomic unsigned unpackSteps;
static _Atomic BOOL unpackStop;
static bool UnpackReport(uint32_t done, uint32_t total) {
    unpackSteps++;
    if (done % 200 == 0 || done == total) Report(nil, total ? (double)done / total : 0, @"Getting Java ready…");
    return !unpackStop;
}

static NSString *FreeSpace(void) {
    NSNumber *free = [NSFileManager.defaultManager attributesOfFileSystemForPath:VesperJavaWorkDirectory() error:nil][NSFileSystemFreeSize];
    return [NSByteCountFormatter stringFromByteCount:free.longLongValue countStyle:NSByteCountFormatterCountStyleFile];
}

// Java's files out of java.zip into Library/Java/files, once for each build of Vesper (java.zip.id): loose class files
// in the bundle would break sideloading, which takes their CAFEBABE for a Mach-O to sign.
static BOOL UnpackJava(NSString **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    NSString *zip = [bundle stringByAppendingPathComponent:@"java.zip"];
    if (![fm fileExistsAtPath:zip]) return YES;
    NSString *files = VesperJavaFiles();
    NSString *shipped = [NSString stringWithContentsOfFile:[bundle stringByAppendingPathComponent:@"java.zip.id"]
                                                  encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSString *mine = [NSString stringWithContentsOfFile:[files stringByAppendingPathComponent:@".id"]
                                               encoding:NSUTF8StringEncoding error:nil];
    if (shipped.length && [mine isEqualToString:shipped]) return YES;
    Report(@"java", 0, @"Getting Java ready…");
    Log(@"Unpacking Java");
    NSDate *began = NSDate.date;
    // A new folder each time: one that got stuck may still be writing to its own.
    NSString *folder = files.stringByDeletingLastPathComponent, *start = [files.lastPathComponent stringByAppendingString:@".new"];
    NSString *temp = [files stringByAppendingFormat:@".new-%@", NSUUID.UUID.UUIDString];
    unpackStop = NO;
    unpackSteps = 0;
    __block NSString *problem;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil]) {
                if ([name hasPrefix:start]) [fm removeItemAtPath:[folder stringByAppendingPathComponent:name] error:nil];
            }
            unpackSteps++;
            char *failed = vesper_unpack(zip.fileSystemRepresentation, temp.fileSystemRepresentation, UnpackReport);
            if (failed) { problem = @(failed) ?: @"unknown"; vesper_prepare_free(failed); }
            dispatch_semaphore_signal(done);
        }
    }];
    thread.name = @"Vesper unpack Java";
    thread.qualityOfService = NSQualityOfServiceUserInitiated;
    thread.stackSize = 4 << 20;
    [thread start];
    // It takes seconds. A minute without one more file is stuck: say so, with where, rather than wait forever. Counted
    // in waits, not by the clock, which goes on while iOS has the app paused.
    unsigned last = 0;
    int still = 0;
    while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        unsigned now = unpackSteps;
        still = now == last ? still + 1 : 0;
        last = now;
        if (still < 12) continue;
        unpackStop = YES;
        Log([NSString stringWithFormat:@"Unpacking Java got stuck after %u files; %@ free", now, FreeSpace()]);
        *error = [NSString stringWithFormat:@"Unpacking Java got stuck after %u files (%@ free on this device). Close Vesper fully, open it and try again.", now, FreeSpace()];
        return NO;
    }
    NSError *e;
    if (problem) {
        [fm removeItemAtPath:temp error:nil];
        *error = [NSString stringWithFormat:@"Couldn't unpack Java (%@ free on this device): %@", FreeSpace(), problem];
        return NO;
    }
    [shipped writeToFile:[temp stringByAppendingPathComponent:@".id"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [[NSURL fileURLWithPath:temp] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    [fm removeItemAtPath:files error:nil];
    if (![fm moveItemAtPath:temp toPath:files error:&e]) {
        *error = [@"Couldn't unpack Java: " stringByAppendingString:e.localizedDescription];
        return NO;
    }
    Log([NSString stringWithFormat:@"Unpacked Java in %.1f s", -began.timeIntervalSinceNow]);
    return YES;
}

// A writable copy of the preparer's folder in the app (research-lock.json, the exporters), made again when this
// build of Vesper carries another.
static NSString *PrepareRoot(NSString **error) {
    if (!UnpackJava(error)) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [VesperJavaWorkDirectory() stringByAppendingPathComponent:@"root"];
    NSData *mine = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"research-lock.json"]];
    NSData *shipped = [NSData dataWithContentsOfFile:[BundleRoot() stringByAppendingPathComponent:@"research-lock.json"]];
    NSData *mineExp = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"exporters/manifest.json"]];
    NSData *shippedExp = [NSData dataWithContentsOfFile:[BundleRoot() stringByAppendingPathComponent:@"exporters/manifest.json"]];
    if (mine && [mine isEqualToData:shipped] && [mineExp isEqualToData:shippedExp]) return root;
    [fm removeItemAtPath:root error:nil];
    NSError *e;
    if (![fm copyItemAtPath:BundleRoot() toPath:root error:&e]) {
        *error = [@"Couldn't set up the preparer: " stringByAppendingString:e.localizedDescription];
        return nil;
    }
    return root;
}

// iOS 26 and later: a build the player started may go on, with the system's progress, while Vesper is off the
// screen. A safety net only: the system slows it down there and may stop it, so the way is still to keep Vesper open.
// Sideloading may rename the app, and the identifiers then don't match: the build simply runs without it.
static void AskToGoOnInBackground(void) {
    if (@available(iOS 26.0, *)) {
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        NSString *wildcard = [bundle stringByAppendingString:@".build.*"];
        NSArray *permitted = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BGTaskSchedulerPermittedIdentifiers"];
        if (!bundle || ![permitted containsObject:wildcard]) return;
        @try {
            static BOOL registered;
            if (!registered) {
                registered = [BGTaskScheduler.sharedScheduler registerForTaskWithIdentifier:wildcard usingQueue:nil
                                                                              launchHandler:^(BGTask *task) {
                    BGContinuedProcessingTask *build = (BGContinuedProcessingTask *)task;
                    build.progress.totalUnitCount = 1000;
                    build.expirationHandler = ^{
                        dispatch_async(dispatch_get_main_queue(), ^{ if (continued == build) continued = nil; });
                        [build setTaskCompletedWithSuccess:NO];
                    };
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (running) continued = build;
                        else [build setTaskCompletedWithSuccess:YES];
                    });
                }];
            }
            if (!registered) return;
            NSString *identifier = [NSString stringWithFormat:@"%@.build.%@", bundle, NSUUID.UUID.UUIDString];
            BGContinuedProcessingTaskRequest *request = [[BGContinuedProcessingTaskRequest alloc]
                initWithIdentifier:identifier title:@"Building Java Edition" subtitle:@"Faster with Vesper open"];
            NSError *error;
            if (![BGTaskScheduler.sharedScheduler submitTaskRequest:request error:&error]) NSLog(@"Vesper: no background build: %@", error);
        } @catch (NSException *exception) {
            NSLog(@"Vesper: no background build: %@", exception.reason);
        }
    }
}

// iOS's memory warnings during the build go in the log, and ask Java to give back what its heap doesn't need.
static dispatch_source_t pressure, memoryTimer;
static void WatchPressure(BOOL on) {
    if (pressure) { dispatch_source_cancel(pressure); pressure = nil; }
    if (memoryTimer) { dispatch_source_cancel(memoryTimer); memoryTimer = nil; }
    if (!on) return;
    // Every 10 s, a line when the memory moved by 100 MB or more since the last one: a step can take minutes.
    memoryTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    __block unsigned long long logged = 0;
    dispatch_source_set_timer(memoryTimer, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), 10 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(memoryTimer, ^{
        unsigned long long used = VesperMemoryUsed();
        if (used > logged + (100 << 20) || used + (100 << 20) < logged) {
            logged = used;
            Log([@"Memory: " stringByAppendingString:VesperMemoryLine()]);
        }
    });
    dispatch_resume(memoryTimer);
    pressure = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
        DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_t source = pressure;
    dispatch_source_set_event_handler(source, ^{
        BOOL critical = dispatch_source_get_data(source) & DISPATCH_MEMORYPRESSURE_CRITICAL;
        Log([NSString stringWithFormat:@"iOS says memory is %@: %@", critical ? @"critical" : @"low", VesperMemoryLine()]);
        VesperJavaCollect();
        Log([@"After a collection: " stringByAppendingString:VesperMemoryLine()]);
    });
    dispatch_resume(source);
}

// What a build that ended without a word left behind (iOS ending the app writes nothing): its log and Java's, kept
// beside the new one for a report.
static void KeepUnfinished(NSString *logs, NSString *logPath) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *last = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil];
    if (!last.length || [last containsString:@"\nReady in "] || [last containsString:@"\nFailed: "] || [last containsString:@"\nStopped: "]) return;
    NSString *kept = [logs stringByAppendingPathComponent:@"build-on-iphone-unfinished.log"];
    [fm removeItemAtPath:kept error:nil];
    [fm moveItemAtPath:logPath toPath:kept error:nil];
    for (NSString *name in @[@"jvm.log", @"hs_err.log"]) {
        NSString *from = [VesperJavaWorkDirectory() stringByAppendingPathComponent:name];
        NSString *to = [logs stringByAppendingPathComponent:[@"unfinished-" stringByAppendingString:name]];
        [fm removeItemAtPath:to error:nil];
        if ([fm fileExistsAtPath:from]) [fm copyItemAtPath:from toPath:to error:nil];
    }
}

static void Finish(NSString *error, void (^done)(NSString *)) {
    WatchPressure(NO);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (@available(iOS 26.0, *)) {
            [(BGContinuedProcessingTask *)continued setTaskCompletedWithSuccess:!error];
            continued = nil;
        }
        running = NO;
        progressBlock = nil;
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        if (error) { Log([@"Stopped: " stringByAppendingString:error]); stage = @"failed"; message = error; }
        else { stage = @"done"; fraction = 1; message = @"Java Edition is ready."; }
        [buildLog closeFile];
        buildLog = nil;
        done(error);
        if (!error) VesperJavaBuildFetchLater();
    });
}

void VesperJavaBuildStart(void (^progress)(NSDictionary *), void (^done)(NSString *)) {
    if (running) { progressBlock = progress; return; }
    if (!Available()) { done(@"This build of Vesper can't build Java Edition's resources on the phone."); return; }
    if (![VesperAccountStatus()[@"signedIn"] boolValue]) { done(@"Sign in with your Microsoft account first: the game files come from Mojang for your account."); return; }
    running = YES;
    progressBlock = progress;
    stage = @"download";
    fraction = 0;
    message = @"Starting…";
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    AskToGoOnInBackground();
    NSString *horizon = [Documents() stringByAppendingPathComponent:@"Horizon"];
    NSString *logs = [horizon stringByAppendingPathComponent:@"logs"];
    [NSFileManager.defaultManager createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *logPath = [logs stringByAppendingPathComponent:@"build-on-iphone.log"];
    KeepUnfinished(logs, logPath);
    [NSFileManager.defaultManager createFileAtPath:logPath contents:nil attributes:nil];
    buildLog = [NSFileHandle fileHandleForWritingAtPath:logPath];
    VesperJavaSetLog(^(NSString *line) { Log(line); });
    WatchPressure(YES);

    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            NSFileManager *fm = NSFileManager.defaultManager;
            NSDate *began = NSDate.date;
            NSString *error;
            // First, so a build that stops anywhere after this says on what it ran.
            Log([NSString stringWithFormat:@"Vesper %@ on this %@ (%@, %llu MB, %@ free)",
                 [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
                 UIDevice.currentDevice.model, UIDevice.currentDevice.systemVersion,
                 NSProcessInfo.processInfo.physicalMemory >> 20, FreeSpace()]);
            NSString *root = PrepareRoot(&error);
            if (!root) { Finish(error, done); return; }
            NSDictionary *lock = [NSJSONSerialization JSONObjectWithData:
                [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"research-lock.json"]] options:0 error:nil];
            NSDictionary *pins = lock[@"minecraft"];
            if (![pins[@"version"] isKindOfClass:NSString.class]) { Finish(@"The preparer names no Minecraft version", done); return; }
            Log([NSString stringWithFormat:@"Building Minecraft %@'s resources", pins[@"version"]]);
            Log([NSString stringWithFormat:@"Memory: %@; increased-memory-limit %@, extended-virtual-addressing %@; Java's heap %lld MB; biggest free address range %lld MB",
                 VesperMemoryLine(), VesperHasEntitlement(@"com.apple.developer.kernel.increased-memory-limit") ? @"yes" : @"no",
                 VesperHasEntitlement(@"com.apple.developer.kernel.extended-virtual-addressing") ? @"yes" : @"no",
                 VesperJavaHeapMegabytes(), VesperLargestReservable()]);

            NSString *mc = [VesperJavaWorkDirectory() stringByAppendingPathComponent:@"minecraft"];
            NSString *serverJar = [mc stringByAppendingPathComponent:@"server.jar"];
            NSDictionary *objects;
            NSData *index;
            if ((error = GetMinecraft(pins, mc, serverJar, &objects, &index))) { Finish([@"Downloading from Mojang failed: " stringByAppendingString:error], done); return; }
            Log([NSString stringWithFormat:@"Downloaded the game in %.0f s", -began.timeIntervalSinceNow]);

            // The sounds, languages and fonts download beside the build (the Java steps need only the jars); the
            // music and the other languages wait until after it.
            NSSet *languages = PhoneLanguages(objects);
            NSMutableArray<NSString *> *now = [NSMutableArray array];
            NSMutableArray *jobs = [NSMutableArray array];
            long long later = 0;
            for (NSString *name in objects) {
                NSString *hash = objects[name][@"hash"];
                if (!Wanted(name) || ![hash isKindOfClass:NSString.class] || hash.length != 40) continue;
                if (Later(name, languages)) { later += [objects[name][@"size"] longLongValue]; continue; }
                [now addObject:name];
                [jobs addObject:@{@"url": ObjectURL(hash), @"path": ObjectPath(mc, hash), @"sha1": hash, @"size": objects[name][@"size"] ?: @0}];
            }
            Log([NSString stringWithFormat:@"%lu sounds, languages and fonts now (%@), %lld MB of music and languages after",
                 (unsigned long)now.count, [languages.allObjects componentsJoinedByString:@", "], later >> 20]);
            __block NSString *assetError;
            dispatch_group_t assets = dispatch_group_create();
            dispatch_group_async(assets, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                NSDate *start = NSDate.date;
                assetError = DownloadAllWith(jobs, ^(long long got, long long total) {
                    Detail([NSString stringWithFormat:@"Sounds and languages: %lld of %lld MB", got >> 20, total >> 20]);
                });
                Log([NSString stringWithFormat:@"Sounds and languages downloaded in %.0f s", -start.timeIntervalSinceNow]);
                Detail(@"");
            });

            Report(@"prepare", 0, @"Building the resources… keep Vesper open");
            NSDate *prepared = NSDate.date;
            NSString *building = [horizon stringByAppendingPathComponent:@".resources-building"];
            [fm removeItemAtPath:building error:nil];
            char *failed = vesper_prepare(root.fileSystemRepresentation, serverJar.fileSystemRepresentation,
                                          mc.fileSystemRepresentation, building.fileSystemRepresentation, PrepareReport);
            if (failed) {
                error = @(failed);
                vesper_prepare_free(failed);
                Log([@"Failed: " stringByAppendingString:error]);
                Log([NSString stringWithFormat:@"Java's log: %@", [VesperJavaWorkDirectory() stringByAppendingPathComponent:@"jvm.log"]]);
                dispatch_group_wait(assets, DISPATCH_TIME_FOREVER);
                { Finish(error, done); return; }
            }
            Log([NSString stringWithFormat:@"Built in %.0f s", -prepared.timeIntervalSinceNow]);
            if (dispatch_group_wait(assets, DISPATCH_TIME_NOW)) {
                Report(nil, -1, @"Finishing the sounds and languages download…");
                dispatch_group_wait(assets, DISPATCH_TIME_FOREVER);
            }
            if (assetError) { Finish([@"Downloading from Mojang failed: " stringByAppendingString:assetError], done); return; }
            if ((error = Place(objects, now, mc, building))) { Finish([@"Couldn't put the sounds in place: " stringByAppendingString:error], done); return; }
            [index writeToFile:[building stringByAppendingPathComponent:@"asset-index.json"] atomically:YES];
            if ((failed = vesper_prepare_check(root.fileSystemRepresentation, building.fileSystemRepresentation))) {
                error = @(failed);
                vesper_prepare_free(failed);
                Log([@"Failed: " stringByAppendingString:error]);
                { Finish(error, done); return; }
            }
            Log([NSString stringWithFormat:@"Ready in %.0f s in all", -began.timeIntervalSinceNow]);
            NSString *resources = [horizon stringByAppendingPathComponent:@"resources"];
            [fm removeItemAtPath:resources error:nil];
            NSError *moveError;
            if (![fm moveItemAtPath:building toPath:resources error:&moveError]) { Finish(moveError.localizedDescription, done); return; }
            // The game reads only the resources: Mojang's files and the preparer's copies of them can go.
            [fm removeItemAtPath:mc error:nil];
            [fm removeItemAtPath:[root stringByAppendingPathComponent:@".local"] error:nil];
            Finish(nil, done);
        }
    }];
    thread.name = @"Vesper build on iPhone";
    thread.stackSize = 64 << 20;
    [thread start];
}
