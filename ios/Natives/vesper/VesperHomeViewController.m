#import <WebKit/WebKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <SafariServices/SafariServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "VesperBridge.h"
#import "VesperPacks.h"
#import "VesperHorizonMods.h"
#import "VesperHorizonProfiles.h"
#import "VesperHorizon.h"
#import "VesperHorizonControls.h"
#import "VesperControlsEditor.h"
#import "VesperAccount.h"
#import "VesperShare.h"
#if VESPER_JAVA
#import "VesperJavaBuild.h"
#endif

#if __has_include("VesperSecrets.h")
#import "VesperSecrets.h" // written by CI: #define VESPER_CF_KEY "..."
#endif
#ifndef VESPER_CF_KEY
#define VESPER_CF_KEY ""
#endif

static NSString *VesperUserAgent(void) {
    NSString *v = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.0";
    return [NSString stringWithFormat:@"VesperMobile/%@ (github.com/Vesper-CO/vesper)", v];
}

// The Vesper repo, which signing apps take as a source (scripts/make-ios-source.mjs).
static NSString *const VesperRepo = @"https://github.com/Vesper-CO/vesper/releases/latest/download/apps.json";
static NSString *const VesperReleases = @"https://github.com/Vesper-CO/vesper/releases/download/";

static NSError *VError(NSString *msg) {
    return [NSError errorWithDomain:@"Vesper" code:1 userInfo:@{NSLocalizedDescriptionKey: msg}];
}

#pragma mark - download helper

@interface VesperDownload : NSObject <NSURLSessionDownloadDelegate>
@property(nonatomic, copy) void (^progress)(int64_t got, int64_t total);
@property(nonatomic, copy) void (^done)(NSURL *tmp, NSURLResponse *resp, NSError *error);
@property(nonatomic) NSURLSession *session;
@end

@implementation VesperDownload

+ (void)get:(NSURL *)url progress:(void (^)(int64_t, int64_t))progress done:(void (^)(NSURL *, NSURLResponse *, NSError *))done {
    VesperDownload *d = [VesperDownload new];
    d.progress = progress;
    d.done = done;
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.defaultSessionConfiguration;
    cfg.timeoutIntervalForRequest = 60;
    cfg.HTTPAdditionalHeaders = @{@"User-Agent": VesperUserAgent()};
    d.session = [NSURLSession sessionWithConfiguration:cfg delegate:d delegateQueue:nil];
    [[d.session downloadTaskWithURL:url] resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)got totalBytesExpectedToWrite:(int64_t)total {
    if (self.progress) self.progress(got, total > 0 ? total : 0);
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)location {
    // The file is deleted when this returns: move it somewhere we own first.
    NSURL *keep = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    NSError *error;
    [NSFileManager.defaultManager moveItemAtURL:location toURL:keep error:&error];
    void (^done)(NSURL *, NSURLResponse *, NSError *) = self.done;
    self.done = nil;
    if (done) done(error ? nil : keep, task.response, error);
    [session finishTasksAndInvalidate];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    void (^done)(NSURL *, NSURLResponse *, NSError *) = self.done;
    self.done = nil;
    if (done) done(nil, task.response, error ?: VError(@"Download failed"));
    [session finishTasksAndInvalidate];
}

@end

#pragma mark - view controller

@interface VesperHomeViewController () <WKScriptMessageHandler, WKNavigationDelegate, UITabBarDelegate, UIDocumentPickerDelegate>
@property(nonatomic) WKWebView *webView;
@property(nonatomic) BOOL gameRunning; // the page is cut off: see VesperHorizonWillStartNotification
@property(nonatomic) UITabBar *tabBar;
@property(nonatomic) NSArray<NSString *> *tabIds;
@property(nonatomic) UIDocumentInteractionController *docController;
@property(nonatomic, copy) VesperReply pendingPick;
@property(nonatomic) BOOL pickForJava; // the picker's files are packs and mods for the Rust game
@property(nonatomic) NSInteger lastTab;
@end

@implementation VesperHomeViewController

+ (instancetype)shared {
    static VesperHomeViewController *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [VesperHomeViewController new];
    });
    return shared;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (BOOL)prefersStatusBarHidden {
    return NO;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UIColor *bg = [UIColor colorWithRed:0x0b / 255.0 green:0x0b / 255.0 blue:0x17 / 255.0 alpha:1];
    self.view.backgroundColor = bg;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    __weak VesperHomeViewController *weakSelf = self;
    // While the game runs, the page can't reach the app and the app runs no JavaScript.
    [NSNotificationCenter.defaultCenter addObserverForName:VesperHorizonWillStartNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        VesperHomeViewController *me = weakSelf;
        if (!me) return;
        me.gameRunning = YES;
        [me.webView.configuration.userContentController removeScriptMessageHandlerForName:@"vesper"];
        [me.webView removeFromSuperview];
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:VesperHorizonPausedNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        VesperHomeViewController *me = weakSelf;
        if (!me) return;
        [me pageAgain];
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:VesperHorizonEndedNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        VesperHomeViewController *me = weakSelf;
        if (!me) return;
        [me pageAgain];
        [me emit:@"horizon-ended" payload:@{@"code": n.userInfo[@"code"] ?: @0, @"log": VesperHorizonLogTail()}];
    }];

    [self makeWebView];
}

// Back from the game: a new page. The one put away when the game started stays as it was: iOS
// suspends a page out of sight, and one put back didn't come to life again (an iPhone 17).
- (void)pageAgain {
    if (!self.gameRunning) return;
    self.gameRunning = NO;
    [self.webView removeFromSuperview];
    self.webView.navigationDelegate = nil;
    self.webView = nil;
    [self makeWebView];
    fprintf(stderr, "Vesper: back from the game, the page loads again\n");
}

- (void)makeWebView {
    UIColor *bg = [UIColor colorWithRed:0x0b / 255.0 green:0x0b / 255.0 blue:0x17 / 255.0 alpha:1];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    [config.userContentController addScriptMessageHandler:self name:@"vesper"];
    config.allowsInlineMediaPlayback = YES;
    self.webView = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:config];
    self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.webView.opaque = NO;
    self.webView.backgroundColor = bg;
    self.webView.scrollView.backgroundColor = bg;
    self.webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.webView.scrollView.bounces = NO;
    self.webView.navigationDelegate = self;
    if (self.tabBar) [self.view insertSubview:self.webView belowSubview:self.tabBar];
    else [self.view addSubview:self.webView];

    NSURL *index = [NSBundle.mainBundle URLForResource:@"index" withExtension:@"html" subdirectory:@"vesper-ui"];
    if (index) {
        [self.webView loadFileURL:index allowingReadAccessToURL:index.URLByDeletingLastPathComponent];
    } else {
        [self.webView loadHTMLString:@"<body style='background:#0b0b17;color:#fff;font:17px -apple-system'>Vesper UI is missing from this build.</body>" baseURL:nil];
    }
}

#pragma mark bridge

- (NSString *)json:(id)value {
    NSArray *wrapped = @[value ?: NSNull.null];
    if (![NSJSONSerialization isValidJSONObject:wrapped]) wrapped = @[[NSString stringWithFormat:@"%@", value]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:wrapped options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[null]";
}

- (void)emit:(NSString *)event payload:(id)payload {
    NSString *js = [NSString stringWithFormat:@"window.__vesperEmit && window.__vesperEmit(%@[0], %@[0])", [self json:event], [self json:payload]];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.gameRunning) [self.webView evaluateJavaScript:js completionHandler:nil];
    });
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *body = message.body;
    if (![body isKindOfClass:NSDictionary.class]) return;
    id callId = body[@"id"];
    NSString *cmd = body[@"cmd"];
    NSDictionary *args = [body[@"args"] isKindOfClass:NSDictionary.class] ? body[@"args"] : @{};
    __weak VesperHomeViewController *weakSelf = self;
    VesperReply reply = ^(id result, NSString *error) {
        NSString *js = [NSString stringWithFormat:@"window.__vesperReply(%@[0], %@[0], %@[0])",
            [weakSelf json:callId], [weakSelf json:@(error == nil)], [weakSelf json:error ?: result]];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weakSelf.gameRunning) [weakSelf.webView evaluateJavaScript:js completionHandler:nil];
        });
    };
    @try {
        [self handle:cmd args:args reply:reply];
    } @catch (NSException *e) {
        reply(nil, e.reason ?: @"Internal error");
    }
}

// A sideloaded app can't update itself: GitHub's releases say whether a newer Vesper-<version>.ipa is
// out. Replies {current, latest, newer, ipa, page}; the newest release (not a draft or a beta) that
// carries an .ipa wins, so a desktop-only release doesn't hide one.
- (void)checkUpdate:(VesperReply)reply {
    NSString *current = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.github.com/repos/Vesper-CO/vesper/releases?per_page=20"]];
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"Vesper-iOS" forHTTPHeaderField:@"User-Agent"];
    req.timeoutInterval = 15;
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *latest = nil, *ipa = nil, *page = nil, *sha = @"";
        NSNumber *size = @0;
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^Vesper-([0-9]+(\\.[0-9]+)*)\\.ipa$" options:0 error:nil];
        for (id r in ([json isKindOfClass:NSArray.class] ? json : @[])) {
            NSDictionary *rel = [r isKindOfClass:NSDictionary.class] ? r : nil;
            if (!rel || [rel[@"draft"] boolValue] || [rel[@"prerelease"] boolValue]) continue;
            for (id as in ([rel[@"assets"] isKindOfClass:NSArray.class] ? rel[@"assets"] : @[])) {
                NSString *name = [as isKindOfClass:NSDictionary.class] && [as[@"name"] isKindOfClass:NSString.class] ? as[@"name"] : @"";
                NSString *url = [as isKindOfClass:NSDictionary.class] && [as[@"browser_download_url"] isKindOfClass:NSString.class] ? as[@"browser_download_url"] : @"";
                NSTextCheckingResult *m = [re firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
                if (!m || ![url hasPrefix:@"https://github.com/"]) continue;
                NSString *v = [name substringWithRange:[m rangeAtIndex:1]];
                if (!latest || [v compare:latest options:NSNumericSearch] == NSOrderedDescending) {
                    latest = v;
                    ipa = url;
                    NSString *digest = [as[@"digest"] isKindOfClass:NSString.class] ? as[@"digest"] : @"";
                    sha = [digest hasPrefix:@"sha256:"] ? [digest substringFromIndex:7] : @"";
                    size = [as[@"size"] isKindOfClass:NSNumber.class] ? as[@"size"] : @0;
                    page = [rel[@"html_url"] isKindOfClass:NSString.class] ? rel[@"html_url"] : @"https://github.com/Vesper-CO/vesper/releases";
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!latest) return reply(nil, @"Couldn't check for a newer Vesper.");
            BOOL newer = [latest compare:current options:NSNumericSearch] == NSOrderedDescending;
            reply(@{@"current": current, @"latest": latest, @"newer": @(newer), @"ipa": ipa, @"page": page, @"size": size, @"sha256": sha,
                @"tools": [self signingTools], @"repo": VesperRepo}, nil);
        });
    }] resume];
}

/// The signing apps on this iPhone that take a link to install or to add a repo.
- (NSArray *)signingTools {
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *scheme in @[@"sidestore", @"altstore", @"feather", @"ksign"]) {
        if ([UIApplication.sharedApplication canOpenURL:[NSURL URLWithString:[scheme stringByAppendingString:@"://"]]]) [out addObject:scheme];
    }
    return out;
}

/// Hands the new .ipa (action "install") or the Vesper repo ("source") to a signing app.
- (void)updateWith:(NSString *)tool action:(NSString *)action ipa:(NSString *)ipa reply:(VesperReply)reply {
    BOOL install = [action isEqualToString:@"install"];
    if (![@[@"sidestore", @"altstore", @"feather", @"ksign"] containsObject:tool ?: @""]) return reply(nil, @"Unknown app");
    if (install && !([ipa hasPrefix:VesperReleases] && [ipa hasSuffix:@".ipa"])) return reply(nil, @"Blocked link");
    NSString *target = install ? ipa : VesperRepo, *link;
    if ([tool hasSuffix:@"store"]) { // altstore://install?url=<encoded>
        NSCharacterSet *plain = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
        link = [NSString stringWithFormat:@"%@://%@?url=%@", tool, install ? @"install" : @"source", [target stringByAddingPercentEncodingWithAllowedCharacters:plain]];
    } else { // feather://install/<url>
        link = [NSString stringWithFormat:@"%@://%@/%@", tool, install ? @"install" : @"source", target];
    }
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:link] options:@{} completionHandler:^(BOOL ok) {
        reply(ok ? @{} : nil, ok ? nil : @"That app didn't open.");
    }];
}

/// Downloads the new .ipa, checks it against the release's SHA-256, and opens the share sheet with it.
- (void)updateFile:(NSString *)ipa sha256:(NSString *)sha reply:(VesperReply)reply {
    if (!([ipa hasPrefix:VesperReleases] && [ipa hasSuffix:@".ipa"]) || sha.length != 64) return reply(nil, @"This update can't be checked. Get it from the release page instead.");
    __block int64_t last = 0;
    [VesperDownload get:[NSURL URLWithString:ipa] progress:^(int64_t got, int64_t total) {
        if (got - last > 1024 * 1024 || got == total) {
            last = got;
            [self emit:@"update-progress" payload:@{@"got": @(got), @"total": @(total)}];
        }
    } done:^(NSURL *tmp, NSURLResponse *resp, NSError *error) {
        if (error || !tmp) return reply(nil, error.localizedDescription ?: @"Download failed");
        NSFileManager *fm = NSFileManager.defaultManager;
        NSInputStream *in = [NSInputStream inputStreamWithURL:tmp];
        [in open];
        CC_SHA256_CTX ctx;
        CC_SHA256_Init(&ctx);
        NSMutableData *buf = [NSMutableData dataWithLength:1 << 20];
        NSInteger n;
        while ((n = [in read:buf.mutableBytes maxLength:buf.length]) > 0) CC_SHA256_Update(&ctx, buf.bytes, (CC_LONG)n);
        [in close];
        unsigned char md[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256_Final(md, &ctx);
        NSMutableString *hex = [NSMutableString new];
        for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", md[i]];
        if (n < 0 || ![hex isEqualToString:sha.lowercaseString]) {
            [fm removeItemAtURL:tmp error:nil];
            return reply(nil, @"The download doesn't match the release. Try again.");
        }
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:ipa.lastPathComponent];
        [fm removeItemAtPath:path error:nil];
        NSError *moveError;
        if (![fm moveItemAtPath:tmp.path toPath:path error:&moveError]) return reply(nil, moveError.localizedDescription);
        [self share:path reply:^(id result, NSString *shareError) {
            [fm removeItemAtPath:path error:nil];
            reply(result, shareError);
        }];
    }];
}

- (void)handle:(NSString *)cmd args:(NSDictionary *)a reply:(VesperReply)reply {
    NSString *(^str)(NSString *) = ^NSString *(NSString *k) {
        id v = a[k];
        return [v isKindOfClass:NSString.class] ? v : ([v isKindOfClass:NSNumber.class] ? [v stringValue] : nil);
    };
    if ([cmd isEqualToString:@"app_info"]) {
        reply(@{
            @"version": NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"",
            @"platform": @"ios",
            @"library": [self bedrockDir] ?: @"",
            @"cfKey": @(strlen(VESPER_CF_KEY) > 0),
        }, nil);
    } else if ([cmd isEqualToString:@"http_json"]) {
        [self httpJSON:str(@"url") curseforge:[a[@"cf"] boolValue] text:[a[@"text"] boolValue] reply:reply];
    } else if ([cmd isEqualToString:@"library"]) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            reply([self library], nil);
        });
    } else if ([cmd isEqualToString:@"download"]) {
        [self download:str(@"url") id:str(@"id") fileName:str(@"fileName") reply:reply];
    } else if ([cmd isEqualToString:@"import_pick"]) {
        [self importPick:NO reply:reply];
    } else if ([cmd isEqualToString:@"delete_pack"]) {
        NSError *error;
        NSString *p = [self libFile:str(@"file") error:&error];
        if (p) [NSFileManager.defaultManager removeItemAtPath:p error:&error];
        reply(error ? nil : @{}, error.localizedDescription);
    } else if ([cmd isEqualToString:@"share_pack"]) {
        NSError *error;
        NSString *p = [self libFile:str(@"file") error:&error];
        if (!p) return reply(nil, error.localizedDescription);
        [self share:p reply:reply];
    } else if ([cmd isEqualToString:@"open_in"]) {
        NSError *error;
        NSString *p = [self libFile:str(@"file") error:&error];
        if (!p) return reply(nil, error.localizedDescription);
        [self openIn:p reply:reply];
    } else if ([cmd isEqualToString:@"reveal"]) {
        NSString *p = [self bedrockDir];
        if (str(@"file")) {
            NSError *error;
            p = [self libFile:str(@"file") error:&error];
            if (!p) return reply(nil, error.localizedDescription);
        }
        [self reveal:p reply:reply];
    } else if ([cmd isEqualToString:@"horizon_status"]) {
        reply(VesperHorizonStatus(), nil);
    } else if ([cmd isEqualToString:@"horizon_log"]) {
        reply(@{@"text": VesperHorizonLogTail()}, nil);
    } else if ([cmd isEqualToString:@"horizon_play"]) {
        [self horizonPlay:a reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_search"]) {
        [VesperHorizonMods search:a reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_project"]) {
        [VesperHorizonMods project:str(@"id") reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_install"]) {
        [VesperHorizonMods install:str(@"id") reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_installed"]) {
        [VesperHorizonMods installed:reply];
    } else if ([cmd isEqualToString:@"hzmods_import"]) {
        [self importPick:YES reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_folder"]) {
        [self reveal:[VesperHorizonMods packsFolder] reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_toggle"]) {
        [VesperHorizonMods toggle:str(@"id") reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_remove"]) {
        [VesperHorizonMods remove:str(@"id") reply:reply];
    } else if ([cmd isEqualToString:@"hzmods_update_all"]) {
        [VesperHorizonMods updateAll:reply];
    } else if ([cmd isEqualToString:@"controls_size"]) {
        NSNumber *size = [a[@"size"] isKindOfClass:NSNumber.class] ? a[@"size"] : nil;
        if (size) VesperHorizonSetControlsSize(size.doubleValue);
        reply(@{@"size": @(VesperHorizonControlsSize())}, nil);
    } else if ([cmd isEqualToString:@"controls_edit"]) {
        [self presentViewController:[VesperControlsEditorController new] animated:YES completion:nil];
        reply(@{}, nil);
    } else if ([cmd isEqualToString:@"horizon_tune"]) {
        NSString *r = VesperHorizonTuneSettings();
        if (![r hasPrefix:@"ok:"]) return reply(nil, r);
        reply(@{@"tier": [r substringFromIndex:3]}, nil);
    } else if ([cmd isEqualToString:@"app_exit"]) {
        // After the game has ended: Horizon sets up parts of itself once per run of the app (its mod
        // list, its platform hooks, winit's event loop), so playing again needs a fresh start, and iOS
        // has no way for an app to reopen itself. The page offers this; the player opens Vesper again.
        if (![VesperHorizonStatus()[@"ended"] boolValue]) return reply(nil, @"Vesper closes itself only after the game has ended.");
        reply(@{}, nil);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
    } else if ([cmd isEqualToString:@"profiles_list"]) {
        reply([VesperHorizonProfiles list], nil);
    } else if ([cmd isEqualToString:@"profiles_create"]) {
        [VesperHorizonProfiles create:str(@"name") reply:reply];
    } else if ([cmd isEqualToString:@"profiles_select"]) {
        [VesperHorizonProfiles select:str(@"id") reply:reply];
    } else if ([cmd isEqualToString:@"profiles_rename"]) {
        [VesperHorizonProfiles rename:str(@"id") name:str(@"name") reply:reply];
    } else if ([cmd isEqualToString:@"profiles_remove"]) {
        [VesperHorizonProfiles remove:str(@"id") reply:reply];
    } else if ([cmd isEqualToString:@"horizon_versions"]) {
        // The version's resources and what building on this iPhone keeps, with their sizes (walks the folders)
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *resources = VesperHorizonResources();
#if VESPER_JAVA
            unsigned long long build = VesperJavaBuildFilesSize();
#else
            unsigned long long build = 0;
#endif
            reply(@{@"resources": resources ?: (id)NSNull.null, @"packed": @(VesperHorizonHasPackedResources()),
                    @"build": @(build)}, nil);
        });
    } else if ([cmd isEqualToString:@"horizon_delete_resources"]) {
#if VESPER_JAVA
        if (VesperJavaBuildBusy()) return reply(nil, @"A build is writing them. Delete them once it has finished.");
#endif
        NSString *error = VesperHorizonDeleteResources();
        reply(error ? nil : VesperHorizonStatus(), error);
    } else if ([cmd isEqualToString:@"build_delete_files"]) {
#if VESPER_JAVA
        NSString *error = VesperJavaBuildDeleteFiles();
        reply(error ? nil : @{}, error);
#else
        reply(@{}, nil);
#endif
    } else if ([cmd isEqualToString:@"share_browse"]) {
        __weak VesperHomeViewController *weakSelf = self;
        VesperShareBrowse(^(NSArray<NSDictionary *> *computers) { [weakSelf emit:@"share-found" payload:computers]; });
        reply(@{}, nil);
    } else if ([cmd isEqualToString:@"share_stop_browse"]) {
        VesperShareStopBrowse();
        reply(@{}, nil);
    } else if ([cmd isEqualToString:@"share_receive"]) {
        __weak VesperHomeViewController *weakSelf = self;
        VesperShareReceive(str(@"host"), [str(@"port") integerValue], str(@"code") ?: @"",
            ^(int64_t got, int64_t total) { [weakSelf emit:@"share-progress" payload:@{@"got": @(got), @"total": @(total)}]; },
            ^(NSDictionary *result, NSString *error) { reply(result, error); });
    } else if ([cmd isEqualToString:@"build_status"]) {
#if VESPER_JAVA
        VesperJavaBuildFetchLater();  // what a build left for later, if anything
        reply(VesperJavaBuildStatus(), nil);
#else
        reply(@{@"available": @NO}, nil);
#endif
    } else if ([cmd isEqualToString:@"build_start"]) {
        // "Build on this iPhone": replies when the resources are ready (or it failed); build-progress meanwhile
#if VESPER_JAVA
        __weak VesperHomeViewController *weakSelf = self;
        VesperJavaBuildStart(^(NSDictionary *update) { [weakSelf emit:@"build-progress" payload:update]; },
            ^(NSString *error) { reply(error ? nil : @{}, error); });
#else
        reply(nil, @"This build of Vesper can't build Java Edition's resources on the phone.");
#endif
    } else if ([cmd isEqualToString:@"share_cancel"]) {
        VesperShareCancel();
        reply(@{}, nil);
    } else if ([cmd isEqualToString:@"haptic"]) {
        // The page's micro-interactions (fx.js): light/medium/rigid taps, selection ticks, success/error.
        NSString *kind = str(@"kind") ?: @"light";
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([kind isEqualToString:@"success"] || [kind isEqualToString:@"error"] || [kind isEqualToString:@"warning"]) {
                UINotificationFeedbackType type = [kind isEqualToString:@"success"] ? UINotificationFeedbackTypeSuccess
                    : [kind isEqualToString:@"error"] ? UINotificationFeedbackTypeError : UINotificationFeedbackTypeWarning;
                [[UINotificationFeedbackGenerator new] notificationOccurred:type];
            } else if ([kind isEqualToString:@"select"]) {
                [[UISelectionFeedbackGenerator new] selectionChanged];
            } else {
                UIImpactFeedbackStyle style = [kind isEqualToString:@"medium"] ? UIImpactFeedbackStyleMedium
                    : [kind isEqualToString:@"rigid"] ? UIImpactFeedbackStyleRigid : UIImpactFeedbackStyleLight;
                [[[UIImpactFeedbackGenerator alloc] initWithStyle:style] impactOccurred];
            }
            reply(@{}, nil);
        });
    } else if ([cmd isEqualToString:@"account_status"]) {
        reply(VesperAccountStatus(), nil);
    } else if ([cmd isEqualToString:@"account_login_start"]) {
        VesperAccountLoginStart(reply);
    } else if ([cmd isEqualToString:@"account_login_finish"]) {
        VesperAccountLoginFinish(str(@"device_code") ?: @"", [a[@"interval"] integerValue], [a[@"expires_in"] integerValue], reply);
    } else if ([cmd isEqualToString:@"account_login_cancel"]) {
        VesperAccountLoginCancel();
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self.presentedViewController isKindOfClass:SFSafariViewController.class]) [self dismissViewControllerAnimated:YES completion:nil];
        });
        reply(@{}, nil);
    } else if ([cmd isEqualToString:@"account_sign_out"]) {
        VesperAccountSignOut();
        reply(VesperAccountStatus(), nil);
    } else if ([cmd isEqualToString:@"account_open_link"]) {
        // Microsoft's own verification page (as desktop Vesper opens it), in an in-app browser so Vesper
        // stays in front. The code is copied for pasting. Not microsoft.com/link?otc=CODE: that
        // pre-filled route refuses third-party apps ("first party application ... invalid_request").
        NSString *code = str(@"code") ?: @"";
        if (code.length) UIPasteboard.generalPasteboard.string = code;
        NSURL *page = [NSURL URLWithString:str(@"url") ?: @""];
        NSString *host = page.host.lowercaseString ?: @"";
        BOOL microsoft = [page.scheme isEqualToString:@"https"] &&
            ([host isEqualToString:@"microsoft.com"] || [host hasSuffix:@".microsoft.com"] || [host hasSuffix:@".live.com"] || [host hasSuffix:@".microsoftonline.com"]);
        if (!microsoft) page = [NSURL URLWithString:@"https://www.microsoft.com/link"];
        dispatch_async(dispatch_get_main_queue(), ^{
            SFSafariViewController *web = [[SFSafariViewController alloc] initWithURL:page];
            web.preferredControlTintColor = [UIColor colorWithRed:0x8f / 255.0 green:0x7c / 255.0 blue:1 alpha:1];
            [self presentViewController:web animated:YES completion:nil];
            reply(@{}, nil);
        });
    } else if ([cmd isEqualToString:@"account_close_link"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self.presentedViewController isKindOfClass:SFSafariViewController.class]) [self dismissViewControllerAnimated:YES completion:nil];
            reply(@{}, nil);
        });
    } else if ([cmd isEqualToString:@"horizon_reveal"]) {
        [self reveal:VesperHorizonStatus()[@"folder"] reply:reply];
    } else if ([cmd isEqualToString:@"app_update"]) {
        [self checkUpdate:reply];
    } else if ([cmd isEqualToString:@"update_with"]) {
        [self updateWith:str(@"tool") action:str(@"action") ipa:str(@"ipa") reply:reply];
    } else if ([cmd isEqualToString:@"update_file"]) {
        [self updateFile:str(@"ipa") sha256:str(@"sha256") reply:reply];
    } else if ([cmd isEqualToString:@"open_url"]) {
        NSString *url = str(@"url") ?: @"";
        if (!([url hasPrefix:@"https://"] || [url hasPrefix:@"minecraft:"])) return reply(nil, @"Blocked link");
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:url] options:@{} completionHandler:^(BOOL ok) {
            reply(@{@"opened": @(ok)}, nil);
        }];
    } else if ([cmd isEqualToString:@"native_bar"]) {
        [self setupBar:a[@"items"] selected:str(@"selected") reply:reply];
    } else if ([cmd isEqualToString:@"set_tab"]) {
        NSUInteger i = [self.tabIds indexOfObject:str(@"id") ?: @""];
        if (i != NSNotFound && i < self.tabBar.items.count) {
            self.lastTab = (NSInteger)i;
            if (self.tabBar.selectedItem != self.tabBar.items[i]) self.tabBar.selectedItem = self.tabBar.items[i];
        }
        reply(@{}, nil);
    } else if ([cmd isEqualToString:@"set_badge"]) {
        NSUInteger i = [self.tabIds indexOfObject:str(@"id") ?: @""];
        if (i != NSNotFound && i < self.tabBar.items.count) {
            NSString *v = str(@"value");
            v = v.length ? v : nil;
            UITabBarItem *item = self.tabBar.items[i];
            if (!(v == item.badgeValue || [v isEqualToString:item.badgeValue])) {
                UITabBarItem *selected = self.tabBar.selectedItem;
                [UIView performWithoutAnimation:^{
                    item.badgeValue = v;
                    if (self.tabBar.selectedItem != selected) self.tabBar.selectedItem = selected;
                }];
            }
        }
        reply(@{}, nil);
    } else {
        reply(nil, [NSString stringWithFormat:@"Unknown command %@", cmd]);
    }
}

#pragma mark http

// Play: with the signed-in account when there is one (offline: true skips it), else offline.
- (void)horizonPlay:(NSDictionary *)a reply:(VesperReply)reply {
    NSMutableDictionary *opts = [a mutableCopy];
    [opts removeObjectForKey:@"session_file"]; // only set here, never from the page
    if (VesperHorizonIsPaused()) { // back to the game, already signed in or offline
        NSString *error = VesperHorizonPlay(opts);
        return reply(error ? nil : @{@"resumed": @YES}, error);
    }
    if ([a[@"offline"] boolValue] || ![VesperAccountStatus()[@"signedIn"] boolValue]) {
        NSString *error = VesperHorizonPlay(opts);
        return reply(error ? nil : @{@"online": @NO}, error);
    }
    VesperAccountSession(^(NSDictionary *session, NSString *error) {
        if (!session) return reply(nil, error);
        // Library/Application Support is private to the app (Documents shows in Files).
        NSString *dir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
            stringByAppendingPathComponent:@"Vesper"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"horizon-session.json"];
        NSData *json = [NSJSONSerialization dataWithJSONObject:session options:0 error:nil];
        NSError *writeError;
        if (!json || ![json writeToFile:path options:NSDataWritingAtomic | NSDataWritingFileProtectionComplete error:&writeError]) {
            return reply(nil, writeError.localizedDescription ?: @"Couldn't hand the account to the game.");
        }
        [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:path error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            opts[@"session_file"] = path;
            NSString *playError = VesperHorizonPlay(opts);
            if (playError) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            reply(playError ? nil : @{@"online": @YES, @"name": session[@"name"] ?: @""}, playError);
        });
    });
}

- (void)httpJSON:(NSString *)urlString curseforge:(BOOL)cf text:(BOOL)text reply:(VesperReply)reply {
    NSURLComponents *comp = [NSURLComponents componentsWithString:urlString ?: @""];
    NSArray *hosts = @[@"api.curseforge.com"];
    if (![comp.scheme isEqualToString:@"https"] || ![hosts containsObject:comp.host.lowercaseString ?: @""]) {
        return reply(nil, @"Blocked host");
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:comp.URL];
    req.timeoutInterval = 30;
    [req setValue:VesperUserAgent() forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (cf || [comp.host isEqualToString:@"api.curseforge.com"]) {
        if (strlen(VESPER_CF_KEY) == 0) return reply(nil, @"This build has no CurseForge API key.");
        [req setValue:@VESPER_CF_KEY forHTTPHeaderField:@"x-api-key"];
    }
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        if (error) return reply(nil, error.localizedDescription);
        NSInteger status = [(NSHTTPURLResponse *)resp statusCode];
        if ([comp.host isEqualToString:@"api.curseforge.com"] && (status == 401 || status == 403)) {
            return reply(nil, @"CurseForge rejected Vesper's API key.");
        }
        if (status < 200 || status >= 300) return reply(nil, [NSString stringWithFormat:@"The server answered %ld.", (long)status]);
        if (text) return reply([[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding] ?: @"", nil);
        id json = [NSJSONSerialization JSONObjectWithData:data ?: NSData.data options:NSJSONReadingFragmentsAllowed error:&error];
        if (!json) return reply(nil, @"The server sent something that isn't JSON.");
        reply(json, nil);
    }] resume];
}

#pragma mark Bedrock library (Documents/bedrock, visible in Files)

- (NSString *)bedrockDir {
    NSString *base = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [base stringByAppendingPathComponent:@"bedrock"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (NSString *)libFile:(NSString *)file error:(NSError **)error {
    NSString *name = [VesperPacks safeFileName:file];
    if (!name || ![name isEqualToString:file]) {
        if (error) *error = VError(@"Bad file name");
        return nil;
    }
    NSString *p = [[self bedrockDir] stringByAppendingPathComponent:name];
    BOOL dir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&dir] || dir) {
        if (error) *error = VError([NSString stringWithFormat:@"%@ is no longer in the library", file]);
        return nil;
    }
    return p;
}

- (NSString *)uniquePath:(NSString *)dir name:(NSString *)name {
    NSString *p = [dir stringByAppendingPathComponent:name];
    if (![NSFileManager.defaultManager fileExistsAtPath:p]) return p;
    NSString *stem = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    for (int n = 2;; n++) {
        NSString *candidate = ext.length ? [NSString stringWithFormat:@"%@ (%d).%@", stem, n, ext] : [NSString stringWithFormat:@"%@ (%d)", stem, n];
        p = [dir stringByAppendingPathComponent:candidate];
        if (![NSFileManager.defaultManager fileExistsAtPath:p]) return p;
    }
}

/// Inspects a new file and renames it to the extension Minecraft needs (e.g. .zip -> .mcpack).
- (NSDictionary *)finish:(NSString *)path {
    NSDictionary *info = [VesperPacks inspect:path];
    NSString *wanted = [VesperPacks properName:info[@"file"] ext:info[@"ext"]];
    if (![wanted isEqualToString:info[@"file"]]) {
        NSString *target = [self uniquePath:path.stringByDeletingLastPathComponent name:wanted];
        if ([NSFileManager.defaultManager moveItemAtPath:path toPath:target error:nil]) {
            return [VesperPacks inspect:target];
        }
    }
    return info;
}

- (NSArray *)library {
    NSString *dir = [self bedrockDir];
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        if ([name hasPrefix:@"."] || [name hasSuffix:@".part"]) continue;
        NSString *p = [dir stringByAppendingPathComponent:name];
        BOOL isDir = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&isDir] || isDir) continue;
        [out addObject:[VesperPacks inspect:p]];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        return [y[@"modified"] compare:x[@"modified"]];
    }];
    return out;
}

- (void)download:(NSString *)urlString id:(NSString *)callId fileName:(NSString *)fileName reply:(VesperReply)reply {
    NSURL *url = [NSURL URLWithString:[urlString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @""];
    if (!url || !url.host) return reply(nil, @"That isn't a valid link.");
    if (![url.scheme isEqualToString:@"https"] && ![url.scheme isEqualToString:@"http"]) {
        return reply(nil, @"Only http(s) links can be downloaded.");
    }
    __block int64_t last = 0;
    [VesperDownload get:url progress:^(int64_t got, int64_t total) {
        if (got - last > 256 * 1024 || got == total) {
            last = got;
            [self emit:@"progress" payload:@{@"id": callId ?: @"", @"got": @(got), @"total": @(total)}];
        }
    } done:^(NSURL *tmp, NSURLResponse *resp, NSError *error) {
        if (error || !tmp) return reply(nil, error.localizedDescription ?: @"Download failed");
        NSInteger status = [resp isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)resp statusCode] : 200;
        if (status < 200 || status >= 300) {
            [NSFileManager.defaultManager removeItemAtURL:tmp error:nil];
            return reply(nil, [NSString stringWithFormat:@"The server answered %ld.", (long)status]);
        }
        if ([resp.MIMEType hasPrefix:@"text/html"]) {
            [NSFileManager.defaultManager removeItemAtURL:tmp error:nil];
            return reply(nil, @"That link is a web page, not a file. Open it in Safari, download the file, then import it here.");
        }
        NSString *name = [VesperPacks safeFileName:fileName.length ? fileName : resp.suggestedFilename] ?: @"download.zip";
        NSString *target = [self uniquePath:[self bedrockDir] name:name];
        NSError *moveError;
        if (![NSFileManager.defaultManager moveItemAtPath:tmp.path toPath:target error:&moveError]) {
            return reply(nil, moveError.localizedDescription);
        }
        reply([self finish:target], nil);
    }];
}

- (void)importPick:(BOOL)java reply:(VesperReply)reply {
    if (self.pendingPick) self.pendingPick(nil, @"cancelled");
    self.pendingPick = reply;
    self.pickForJava = java;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = java;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    VesperReply reply = self.pendingPick;
    self.pendingPick = nil;
    if (!reply) return;
    NSURL *url = urls.firstObject;
    if (!url) return reply(nil, @"cancelled");
    if (self.pickForJava) return [self importJava:urls reply:reply];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *name = [VesperPacks safeFileName:url.lastPathComponent] ?: @"import.zip";
        NSString *target = [self uniquePath:[self bedrockDir] name:name];
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSError *error;
        [NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:target] error:&error];
        if (scoped) [url stopAccessingSecurityScopedResource];
        if (error) return reply(nil, error.localizedDescription);
        reply([self finish:target], nil);
    });
}

/// Packs and mods for the Rust game (VesperHorizonMods). The picker's copies are Vesper's own, so they go afterwards.
- (void)importJava:(NSArray<NSURL *> *)urls reply:(VesperReply)reply {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (NSURL *url in urls) [paths addObject:url.path];
        [VesperHorizonMods import:paths reply:^(id result, NSString *error) {
            for (NSString *path in paths) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            reply(result, error);
        }];
    });
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    if (self.pendingPick) self.pendingPick(nil, @"cancelled");
    self.pendingPick = nil;
}

#pragma mark hand-off to Minecraft / Files

- (CGRect)anchor {
    CGRect b = self.view.bounds;
    return CGRectMake(CGRectGetMidX(b), CGRectGetMaxY(b) - 80, 1, 1);
}

/// The system share sheet with the file: "Minecraft" / "Copy to Minecraft" is in the app row.
- (void)share:(NSString *)path reply:(VesperReply)reply {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
        sheet.popoverPresentationController.sourceView = self.view;
        sheet.popoverPresentationController.sourceRect = [self anchor];
        sheet.completionWithItemsHandler = ^(UIActivityType activity, BOOL completed, NSArray *items, NSError *error) {
            if (error) return reply(nil, error.localizedDescription);
            reply(@{@"completed": @(completed), @"activity": activity ?: @""}, nil);
        };
        [self presentViewController:sheet animated:YES completion:nil];
    });
}

/// "Open in…" menu: only apps that accept this file type (Minecraft for .mcpack/.mcaddon/.mcworld).
- (void)openIn:(NSString *)path reply:(VesperReply)reply {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.docController = [UIDocumentInteractionController interactionControllerWithURL:[NSURL fileURLWithPath:path]];
        BOOL shown = [self.docController presentOpenInMenuFromRect:[self anchor] inView:self.view animated:YES];
        reply(@{@"shown": @(shown)}, nil);
    });
}

/// Shows a file or folder in the Files app (Documents is shared there).
- (void)reveal:(NSString *)path reply:(VesperReply)reply {
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: path;
    NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:encoded]];
    if (!url) return reply(nil, @"Bad path");
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL ok) {
            reply(@{@"opened": @(ok)}, nil);
        }];
    });
}

#pragma mark native tab bar

- (void)setupBar:(NSArray *)items selected:(NSString *)selected reply:(VesperReply)reply {
    if (![items isKindOfClass:NSArray.class]) return reply(nil, @"Bad items");
    if (!self.tabBar) {
        UITabBar *bar = [UITabBar new];
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        bar.delegate = self;
        bar.tintColor = [UIColor colorWithRed:0.56 green:0.49 blue:1.0 alpha:1.0]; // Vesper accent #8f7cff
        bar.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        if (@available(iOS 26.0, *)) {
            // Liquid Glass is the default for bars built with the iOS 26 SDK.
        } else {
            UITabBarAppearance *look = [UITabBarAppearance new];
            [look configureWithDefaultBackground];
            bar.standardAppearance = look;
            if (@available(iOS 15.0, *)) bar.scrollEdgeAppearance = look;
        }
        [self.view addSubview:bar];
        [NSLayoutConstraint activateConstraints:@[
            [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [bar.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        ]];
        self.tabBar = bar;
    }
    if (self.tabBar.items.count) {
        NSUInteger j = [self.tabIds indexOfObject:selected ?: @""];
        if (j != NSNotFound && self.tabBar.selectedItem != self.tabBar.items[j]) self.tabBar.selectedItem = self.tabBar.items[j];
        CGFloat h = self.tabBar.frame.size.height - self.view.safeAreaInsets.bottom;
        return reply(@{@"native": @YES, @"height": @(MAX(h, 49))}, nil);
    }
    NSMutableArray *ids = [NSMutableArray new];
    NSMutableArray *barItems = [NSMutableArray new];
    for (NSDictionary *it in items) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        [ids addObject:it[@"id"] ?: @""];
        UITabBarItem *barItem = [[UITabBarItem alloc] initWithTitle:it[@"title"] image:[UIImage systemImageNamed:it[@"symbol"] ?: @"circle"] tag:barItems.count];
        barItem.badgeColor = [UIColor colorWithRed:0.56 green:0.49 blue:1.0 alpha:1.0];
        [barItems addObject:barItem];
    }
    self.tabIds = ids;
    [self.tabBar setItems:barItems animated:NO];
    NSUInteger i = [ids indexOfObject:selected ?: @""];
    if (i != NSNotFound) self.tabBar.selectedItem = barItems[i];
    self.lastTab = i != NSNotFound ? (NSInteger)i : 0;
    [self.view bringSubviewToFront:self.tabBar];
    [self.view layoutIfNeeded];
    CGFloat height = self.tabBar.frame.size.height - self.view.safeAreaInsets.bottom;
    reply(@{@"native": @YES, @"height": @(MAX(height, 49))}, nil);
}

- (void)tabBar:(UITabBar *)tabBar didSelectItem:(UITabBarItem *)item {
    if (item.tag < 0 || item.tag >= (NSInteger)self.tabIds.count) return;
    if (item.tag == self.lastTab) return;
    self.lastTab = item.tag;
    [self emit:@"tab" payload:self.tabIds[item.tag]];
}

#pragma mark navigation

// iOS may end the page's process to make room while the game plays: load the page again.
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    fprintf(stderr, "Vesper: the page's process ended\n");
    if (!self.gameRunning) [webView reload];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    fprintf(stderr, "Vesper: page loaded\n");
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = action.request.URL;
    if ([url.scheme isEqualToString:@"file"] || [url.scheme isEqualToString:@"about"]) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }
    if ([url.scheme isEqualToString:@"https"]) {
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
    decisionHandler(WKNavigationActionPolicyCancel);
}

@end
