#import "VesperShare.h"
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
#include <arpa/inet.h>
#include <sys/stat.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *const kService = @"_vesper-share._tcp.";
static const char kMagic[] = "VSPR1\n";

static NSString *HorizonDirectory(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:@"Horizon"];
}

// ---------- finding computers ----------

@interface VesperShareBrowser : NSObject <NSNetServiceBrowserDelegate, NSNetServiceDelegate>
@property(nonatomic, strong) NSNetServiceBrowser *browser;
@property(nonatomic, strong) NSMutableArray<NSNetService *> *services;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *found;
@property(nonatomic, copy) void (^onFound)(NSArray<NSDictionary *> *);
@end

@implementation VesperShareBrowser
- (void)start {
    self.services = [NSMutableArray array];
    self.found = [NSMutableDictionary dictionary];
    self.browser = [NSNetServiceBrowser new];
    self.browser.delegate = self;
    [self.browser searchForServicesOfType:kService inDomain:@"local."];
}
- (void)stop {
    [self.browser stop];
    for (NSNetService *s in self.services) [s stop];
    [self.services removeAllObjects];
}
- (void)report {
    if (self.onFound) self.onFound([self.found.allValues sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]]);
}
- (void)netServiceBrowser:(NSNetServiceBrowser *)b didFindService:(NSNetService *)s moreComing:(BOOL)more {
    [self.services addObject:s];
    s.delegate = self;
    [s resolveWithTimeout:10];
}
- (void)netServiceBrowser:(NSNetServiceBrowser *)b didRemoveService:(NSNetService *)s moreComing:(BOOL)more {
    [self.found removeObjectForKey:s.name];
    [self.services removeObject:s];
    if (!more) [self report];
}
- (void)netServiceDidResolveAddress:(NSNetService *)s {
    NSString *host = nil;
    for (NSData *d in s.addresses) {
        const struct sockaddr *sa = d.bytes;
        if (d.length >= sizeof(struct sockaddr_in) && sa->sa_family == AF_INET) {
            char buf[INET_ADDRSTRLEN];
            const struct sockaddr_in *in = d.bytes;
            if (inet_ntop(AF_INET, &in->sin_addr, buf, sizeof buf)) { host = @(buf); break; }
        }
    }
    if (!host) host = s.hostName;
    if (!host || s.port <= 0) return;
    self.found[s.name] = @{@"name": s.name ?: @"Computer", @"host": host, @"port": @(s.port)};
    [self report];
}
@end

static VesperShareBrowser *browser;

void VesperShareBrowse(void (^found)(NSArray<NSDictionary *> *)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [browser stop];
        browser = [VesperShareBrowser new];
        browser.onFound = found;
        [browser start];
    });
}

void VesperShareStopBrowse(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [browser stop];
        browser = nil;
    });
}

// ---------- receiving ----------

typedef NS_ENUM(int, Stage) { StageMagic, StageLen, StagePath, StageSize, StageData, StageTrailer, StageDone };

@interface VesperShareReceiver : NSObject <NSURLSessionDataDelegate>
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic, copy) void (^progress)(int64_t, int64_t);
@property(nonatomic, copy) void (^done)(NSDictionary *, NSString *);
@property(nonatomic, copy) NSString *incoming;
@property(nonatomic, copy) NSString *error;
@property(nonatomic, copy) NSString *path;
@property(nonatomic, copy) NSURLRequest *doneRequest; // tells the computer it can close its window
@end

@implementation VesperShareReceiver {
    Stage stage;
    NSMutableData *field;   // a header field being gathered
    NSUInteger need;        // its length
    uint64_t left;          // bytes of the current file still to come
    FILE *file;
    CC_SHA256_CTX sha;
    int64_t got, total;
    NSUInteger files;
    NSString *lastDir;
    CFAbsoluteTime lastReport;
    BOOL finished;
}

- (instancetype)init {
    if ((self = [super init])) {
        CC_SHA256_Init(&sha);
        stage = StageMagic;
        need = sizeof kMagic - 1;
        field = [NSMutableData data];
    }
    return self;
}

- (void)fail:(NSString *)message {
    if (!self.error) self.error = message;
}

// A path from the computer: relative, `/`-separated, no `..`, no empty parts.
static BOOL SafePath(NSString *p) {
    if (p.length == 0 || p.length > 1024 || [p hasPrefix:@"/"] || [p containsString:@"\\"] || [p containsString:@":"]) return NO;
    for (NSString *part in [p componentsSeparatedByString:@"/"]) {
        if (part.length == 0 || [part isEqualToString:@"."] || [part isEqualToString:@".."]) return NO;
    }
    return YES;
}

- (BOOL)openFile:(NSString *)rel {
    if (!SafePath(rel)) { [self fail:[NSString stringWithFormat:@"The computer sent an unsafe file name: %@", rel]]; return NO; }
    NSString *full = [self.incoming stringByAppendingPathComponent:rel];
    NSString *dir = full.stringByDeletingLastPathComponent;
    if (![dir isEqualToString:lastDir]) {
        NSError *e = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&e]) {
            [self fail:e.localizedDescription];
            return NO;
        }
        lastDir = dir;
    }
    file = fopen(full.fileSystemRepresentation, "wb");
    if (!file) { [self fail:[NSString stringWithFormat:@"Could not write %@ (%s). Is the iPhone full?", rel, strerror(errno)]]; return NO; }
    files++;
    return YES;
}

- (BOOL)closeFile {
    if (!file) return YES;
    BOOL ok = fclose(file) == 0;
    file = NULL;
    if (!ok) [self fail:@"Could not finish writing a file. Is the iPhone full?"];
    return ok;
}

// The stream, in whatever pieces the network delivers it.
- (void)consume:(const uint8_t *)p length:(NSUInteger)n {
    while (n > 0 && !self.error && stage != StageDone) {
        if (stage == StageData) {
            NSUInteger take = (NSUInteger)MIN((uint64_t)n, left);
            CC_SHA256_Update(&sha, p, (CC_LONG)take);
            if (take && fwrite(p, 1, take, file) != take) { [self fail:@"Could not write a file. Is the iPhone full?"]; return; }
            p += take; n -= take; left -= take;
            if (left == 0) {
                if (![self closeFile]) return;
                stage = StageLen; need = 2;
            }
            continue;
        }
        NSUInteger take = MIN(n, need - field.length);
        [field appendBytes:p length:take];
        if (stage != StageTrailer) CC_SHA256_Update(&sha, p, (CC_LONG)take);
        p += take; n -= take;
        if (field.length < need) continue;
        const uint8_t *f = field.bytes;
        switch (stage) {
            case StageMagic:
                if (memcmp(f, kMagic, need) != 0) { [self fail:@"That computer is not running a Vesper this iPhone understands. Update both."]; return; }
                stage = StageLen; need = 2;
                break;
            case StageLen: {
                NSUInteger len = ((NSUInteger)f[0] << 8) | f[1];
                if (len == 0) { stage = StageTrailer; need = CC_SHA256_DIGEST_LENGTH; }
                else { stage = StagePath; need = len; }
                break;
            }
            case StagePath:
                self.path = [[NSString alloc] initWithData:field encoding:NSUTF8StringEncoding];
                if (!self.path) { [self fail:@"The computer sent a file name that is not UTF-8."]; return; }
                stage = StageSize; need = 8;
                break;
            case StageSize: {
                uint64_t size = 0;
                for (int i = 0; i < 8; i++) size = (size << 8) | f[i];
                if (![self openFile:self.path]) return;
                left = size;
                if (left == 0) { if (![self closeFile]) return; stage = StageLen; need = 2; }
                else stage = StageData;
                break;
            }
            case StageTrailer: {
                uint8_t digest[CC_SHA256_DIGEST_LENGTH];
                CC_SHA256_Final(digest, &sha);
                if (memcmp(digest, f, CC_SHA256_DIGEST_LENGTH) != 0) { [self fail:@"The files arrived damaged (checksum mismatch). Try again."]; return; }
                stage = StageDone;
                break;
            }
            default:
                break;
        }
        [field setLength:0];
    }
    if (n > 0 && stage == StageDone) [self fail:@"The computer sent more than it announced."];
}

- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)r completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    NSInteger status = [(NSHTTPURLResponse *)r statusCode];
    if (status == 403) { [self fail:@"That code doesn't match the one on the computer."]; handler(NSURLSessionResponseCancel); return; }
    if (status != 200) { [self fail:[NSString stringWithFormat:@"The computer answered %ld.", (long)status]]; handler(NSURLSessionResponseCancel); return; }
    total = r.expectedContentLength;
    handler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)data {
    if (self.error) return;
    [data enumerateByteRangesUsingBlock:^(const void *bytes, NSRange range, BOOL *stop) {
        [self consume:bytes length:range.length];
        if (self.error) *stop = YES;
    }];
    got += data.length;
    if (self.error) { [t cancel]; return; }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (self.progress && now - lastReport > 0.25) { lastReport = now; self.progress(got, total); }
}

- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    if (finished) return;
    finished = YES;
    [self closeFile];
    if (!self.error && e) self.error = e.code == NSURLErrorCancelled ? @"Cancelled." : [NSString stringWithFormat:@"The transfer stopped: %@", e.localizedDescription];
    if (!self.error && stage != StageDone) self.error = @"The transfer ended early. Try again.";
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dest = [HorizonDirectory() stringByAppendingPathComponent:@"resources"];
    if (!self.error) {
        // Swap only now, so a failed transfer leaves the old resources (if any) as they were.
        NSString *old = [HorizonDirectory() stringByAppendingPathComponent:@"resources.old"];
        [fm removeItemAtPath:old error:nil];
        if ([fm fileExistsAtPath:dest]) [fm moveItemAtPath:dest toPath:old error:nil];
        NSError *mv = nil;
        if (![fm moveItemAtPath:self.incoming toPath:dest error:&mv]) {
            [fm moveItemAtPath:old toPath:dest error:nil];
            self.error = mv.localizedDescription;
        } else {
            [fm removeItemAtPath:old error:nil];
        }
    }
    if (self.error) [fm removeItemAtPath:self.incoming error:nil];
    [s finishTasksAndInvalidate];
    if (self.progress && !self.error) self.progress(total, total);
    if (!self.error && self.doneRequest) {
        NSURLSession *tell = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
        [[tell dataTaskWithRequest:self.doneRequest completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) { [tell finishTasksAndInvalidate]; }] resume];
    }
    void (^done)(NSDictionary *, NSString *) = self.done;
    NSDictionary *result = @{@"files": @(files), @"bytes": @(got)};
    NSString *error = self.error;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        done(error ? nil : result, error);
    });
}
@end

static VesperShareReceiver *receiver;

static NSMutableURLRequest *Request(NSString *host, NSInteger port, NSString *path, NSString *code) {
    NSURLComponents *u = [NSURLComponents new];
    u.scheme = @"http";
    u.host = host;
    u.port = @(port);
    u.path = path;
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u.URL];
    [r setValue:code forHTTPHeaderField:@"X-Vesper-Code"];
    r.timeoutInterval = 60;
    return r;
}

void VesperShareReceive(NSString *host, NSInteger port, NSString *code,
                        void (^progress)(int64_t, int64_t),
                        void (^done)(NSDictionary *, NSString *)) {
    if (!host.length || port <= 0 || port > 65535) { done(nil, @"Enter the computer's address, like 192.168.1.20:53111."); return; }
    if (receiver) { done(nil, @"A transfer is already running."); return; }
    code = [code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    // The code first, so a typo fails in a second, not after the first file.
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForRequest = 60;
    cfg.waitsForConnectivity = NO;
    NSURLSession *probe = [NSURLSession sessionWithConfiguration:cfg];
    [[probe dataTaskWithRequest:Request(host, port, @"/v1/info", code) completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        [probe finishTasksAndInvalidate];
        NSInteger status = [(NSHTTPURLResponse *)r statusCode];
        NSString *error = nil;
        if (e) error = [NSString stringWithFormat:@"Couldn't reach the computer: %@ Check that both are on the same Wi-Fi and Vesper there still shows the code.", e.localizedDescription];
        else if (status == 403) error = @"That code doesn't match the one on the computer.";
        else if (status != 200) error = [NSString stringWithFormat:@"The computer answered %ld.", (long)status];
        if (error) { dispatch_async(dispatch_get_main_queue(), ^{ done(nil, error); }); return; }

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *incoming = [HorizonDirectory() stringByAppendingPathComponent:@"resources.incoming"];
        [fm removeItemAtPath:incoming error:nil];
        [fm createDirectoryAtPath:incoming withIntermediateDirectories:YES attributes:nil error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (receiver) { done(nil, @"A transfer is already running."); return; }
            UIApplication.sharedApplication.idleTimerDisabled = YES; // a locked phone would pause the transfer
            VesperShareReceiver *rx = [VesperShareReceiver new];
            rx.incoming = incoming;
            rx.doneRequest = Request(host, port, @"/v1/done", code);
            rx.progress = progress;
            rx.done = ^(NSDictionary *result, NSString *err) { receiver = nil; done(result, err); };
            NSOperationQueue *q = [NSOperationQueue new];
            q.maxConcurrentOperationCount = 1;
            NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
            c.timeoutIntervalForRequest = 60;
            c.timeoutIntervalForResource = 6 * 3600;
            rx.session = [NSURLSession sessionWithConfiguration:c delegate:rx delegateQueue:q];
            receiver = rx;
            [[rx.session dataTaskWithRequest:Request(host, port, @"/v1/resources", code)] resume];
        });
    }] resume];
}

void VesperShareCancel(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [receiver.session invalidateAndCancel];
    });
}

#pragma clang diagnostic pop
