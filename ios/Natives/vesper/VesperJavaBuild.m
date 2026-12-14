#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
#import "VesperJavaBuild.h"
#import "VesperAccount.h"
#import "VesperJava.h"

// Horizon's preparer, linked from libvesper_horizon.a (ios/horizon/vesper-horizon/lib.rs)
extern char *vesper_prepare(const char *root, const char *serverJar, const char *minecraft, const char *output,
                            void (*report)(double fraction, const char *line));
extern void vesper_prepare_free(char *text);

static NSString *const kManifest = @"https://piston-meta.mojang.com/mc/game/version_manifest_v2.json";

static BOOL running;
static NSString *stage = @"";
static double fraction;
static NSString *message = @"";
static void (^progressBlock)(NSDictionary *);
static NSFileHandle *buildLog;

static NSString *Documents(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

static NSString *BundleRoot(void) {
    return [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"horizon-prepare-root"];
}

static BOOL Available(void) {
#if defined(VESPER_JAVA) && defined(VESPER_HORIZON)
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    return [fm fileExistsAtPath:[BundleRoot() stringByAppendingPathComponent:@"research-lock.json"]]
        && [fm fileExistsAtPath:[bundle stringByAppendingPathComponent:@"lib/vesper-host"]]
        && [fm fileExistsAtPath:[bundle stringByAppendingPathComponent:@"lib/modules/java.base"]];
#else
    return NO;
#endif
}

NSDictionary *VesperJavaBuildStatus(void) {
    return @{@"available": @(Available()), @"running": @(running), @"stage": stage, @"fraction": @(fraction),
             @"message": message};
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
        if (progressBlock) progressBlock(@{@"stage": stage, @"fraction": @(fraction), @"message": message});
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

// Every file in `jobs` ({url, path, sha1, size}) not already there, eight at a time, each checked.
static NSString *DownloadAll(NSArray<NSDictionary *> *jobs) {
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
    config.HTTPMaximumConnectionsPerHost = 8;
    config.timeoutIntervalForRequest = 120;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    dispatch_semaphore_t slots = dispatch_semaphore_create(8);
    dispatch_group_t group = dispatch_group_create();
    __block long long got = 0;
    __block NSString *failure;
    NSObject *lock = [NSObject new];
    for (NSDictionary *j in todo) {
        @synchronized (lock) { if (failure) break; }
        dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
        dispatch_group_enter(group);
        [[session downloadTaskWithURL:[NSURL URLWithString:j[@"url"]]
                    completionHandler:^(NSURL *tmp, NSURLResponse *r, NSError *e) {
            NSString *problem;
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
            @synchronized (lock) {
                if (problem && !failure) failure = [NSString stringWithFormat:@"%@: %@", [j[@"url"] lastPathComponent], problem];
                got += [j[@"size"] longLongValue];
                long long g = got;
                Report(nil, total ? (double)g / total : 0,
                       [NSString stringWithFormat:@"Downloading from Mojang… %lld of %lld MB", g >> 20, total >> 20]);
            }
            dispatch_semaphore_signal(slots);
            dispatch_group_leave(group);
        }] resume];
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    [session finishTasksAndInvalidate];
    return failure;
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

// The pinned version into `mc` (versions/, libraries/, assets/) and its server jar to `serverJar`.
static NSString *GetMinecraft(NSDictionary *pins, NSString *mc, NSString *serverJar) {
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
    NSDictionary *objects = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:indexPath] options:0 error:nil][@"objects"];
    for (NSDictionary *o in objects.allValues) {
        NSString *h = o[@"hash"], *two = [h substringToIndex:2];
        [jobs addObject:@{@"url": [NSString stringWithFormat:@"https://resources.download.minecraft.net/%@/%@", two, h],
                          @"path": [mc stringByAppendingPathComponent:[NSString stringWithFormat:@"assets/objects/%@/%@", two, h]],
                          @"sha1": h, @"size": o[@"size"] ?: @0}];
    }
    return DownloadAll(jobs);
}

// ---------- the preparer ----------

static void PrepareReport(double f, const char *line) {
    NSString *text = line ? @(line) : @"";
    if (text.length) {
        Log(text);
        NSLog(@"Vesper build: %@", text);
    }
    Report(nil, f >= 0 ? f : -1, text);
}

// A writable copy of the preparer's folder in the app (research-lock.json, the exporters), made again when this
// build of Vesper carries another.
static NSString *PrepareRoot(NSString **error) {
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

static void Finish(NSString *error, void (^done)(NSString *)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        running = NO;
        progressBlock = nil;
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        if (error) { stage = @"failed"; message = error; }
        else { stage = @"done"; fraction = 1; message = @"Java Edition is ready."; }
        [buildLog closeFile];
        buildLog = nil;
        done(error);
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
    NSString *horizon = [Documents() stringByAppendingPathComponent:@"Horizon"];
    NSString *logs = [horizon stringByAppendingPathComponent:@"logs"];
    [NSFileManager.defaultManager createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *logPath = [logs stringByAppendingPathComponent:@"build-on-iphone.log"];
    [NSFileManager.defaultManager createFileAtPath:logPath contents:nil attributes:nil];
    buildLog = [NSFileHandle fileHandleForWritingAtPath:logPath];

    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            NSFileManager *fm = NSFileManager.defaultManager;
            NSDate *began = NSDate.date;
            NSString *error;
            NSString *root = PrepareRoot(&error);
            if (!root) { Finish(error, done); return; }
            NSDictionary *lock = [NSJSONSerialization JSONObjectWithData:
                [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"research-lock.json"]] options:0 error:nil];
            NSDictionary *pins = lock[@"minecraft"];
            if (![pins[@"version"] isKindOfClass:NSString.class]) { Finish(@"The preparer names no Minecraft version", done); return; }
            Log([NSString stringWithFormat:@"Vesper %@: building Minecraft %@'s resources on this %@ (%@, %llu MB)",
                 [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"], pins[@"version"],
                 UIDevice.currentDevice.model, UIDevice.currentDevice.systemVersion,
                 NSProcessInfo.processInfo.physicalMemory >> 20]);

            NSString *mc = [VesperJavaWorkDirectory() stringByAppendingPathComponent:@"minecraft"];
            NSString *serverJar = [mc stringByAppendingPathComponent:@"server.jar"];
            if ((error = GetMinecraft(pins, mc, serverJar))) { Finish([@"Downloading from Mojang failed: " stringByAppendingString:error], done); return; }
            Log([NSString stringWithFormat:@"Downloaded in %.0f s", -began.timeIntervalSinceNow]);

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
                { Finish(error, done); return; }
            }
            Log([NSString stringWithFormat:@"Built in %.0f s (%.0f s in all)", -prepared.timeIntervalSinceNow, -began.timeIntervalSinceNow]);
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
