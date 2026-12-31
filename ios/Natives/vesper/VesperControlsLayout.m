#import "VesperControlsLayout.h"
#import "VesperHorizonProfiles.h"
#import <zlib.h>

NSString *const VesperControlsLayoutChanged = @"VesperControlsLayoutChanged";

#pragma mark - controls

@implementation VesperControl

+ (instancetype)kind:(NSString *)kind x:(CGFloat)x y:(CGFloat)y {
    VesperControl *c = [self new];
    c.ident = [NSString stringWithFormat:@"%@-%@", kind, [[NSUUID UUID].UUIDString substringToIndex:8].lowercaseString];
    c.kind = kind;
    c.x = x;
    c.y = y;
    c.size = 1;
    c.opacity = 1;
    c.w = c.h = 1;
    c.toggle = [kind isEqualToString:@"sneak"]; // sneak was always a toggle
    c.look = YES;
    if ([kind isEqualToString:@"key"]) c.key = @"KeyF";
    return c;
}

- (id)copyWithZone:(NSZone *)zone {
    VesperControl *c = [VesperControl new];
    c.ident = _ident; c.kind = _kind; c.key = _key; c.label = _label; c.slot = _slot;
    c.w = _w; c.h = _h; c.action = _action; c.placed = _placed;
    c.x = _x; c.y = _y; c.size = _size; c.opacity = _opacity; c.toggle = _toggle; c.look = _look;
    return c;
}

@end

typedef struct { const char *kind, *name, *glyph; CGFloat base; BOOL toggle; } Kind;

static const Kind kKinds[] = {
    {"joystick", "Joystick", "", 124, NO},
    {"jump", "Jump", "jump", 64, NO},
    {"sneak", "Sneak", "sneak", 64, YES},
    {"sprint", "Sprint", "sprint", 64, YES},
    {"attack", "Attack / break", "attack", 64, YES},  // left click held while pressed, or a toggle (tap on, tap off)
    {"use", "Use / interact", "use", 64, YES},        // right click held while pressed, or a toggle
    {"drop", "Drop", "drop", 48, NO},
    {"swap", "Swap hands", "swap", 48, NO},
    {"inventory", "Inventory", "more", 32, NO},
    {"chat", "Chat", "chat", 32, NO},
    {"pause", "Pause", "menu", 32, NO},
    {"perspective", "View (F5)", "view", 32, NO},
    {"playerlist", "Player list", "list", 32, NO},
    {"talk", "Talk (voice chat)", "mic", 48, NO},   // the microphone on, tap again for off (VesperVoice)
    {"voice", "Voice chat menu", "voice", 32, NO},
    {"slot", "Hotbar slot", "", 56, NO},             // shows the slot's item, a tap selects it
    {"hotbar", "Hotbar", "", 0, NO},
    {"key", "Key", "", 48, YES},
};

static const Kind *KindOf(NSString *kind) {
    for (size_t i = 0; i < sizeof kKinds / sizeof *kKinds; i++) {
        if ([kind isEqualToString:@(kKinds[i].kind)]) return &kKinds[i];
    }
    return NULL;
}

NSArray<NSString *> *VesperControlKinds(void) {
    NSMutableArray *kinds = [NSMutableArray array];
    for (size_t i = 0; i < sizeof kKinds / sizeof *kKinds; i++) [kinds addObject:@(kKinds[i].kind)];
    return kinds;
}

NSString *VesperControlName(NSString *kind) { const Kind *k = KindOf(kind); return k ? @(k->name) : kind; }
NSString *VesperControlGlyph(NSString *kind) { const Kind *k = KindOf(kind); return k ? @(k->glyph) : @""; }
BOOL VesperControlCanToggle(NSString *kind) { const Kind *k = KindOf(kind); return k && k->toggle; }
BOOL VesperControlSingle(NSString *kind) { return [kind isEqualToString:@"joystick"] || [kind isEqualToString:@"hotbar"]; }
CGFloat VesperControlBase(NSString *kind) { const Kind *k = KindOf(kind); return k ? k->base : 48; }

#pragma mark - keys

// lib.rs KEYS, in its order: a key's index there is what vesper_horizon_key takes.
static NSArray<NSString *> *KeyTable(void) {
    static NSArray *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[
            @"KeyW", @"KeyA", @"KeyS", @"KeyD", @"Space", @"ShiftLeft", @"ControlLeft", @"KeyE", @"KeyQ", @"Escape",
            @"Digit1", @"Digit2", @"Digit3", @"Digit4", @"Digit5", @"Digit6", @"Digit7", @"Digit8", @"Digit9",
            @"Enter", @"KeyT", @"F5", @"Slash", @"F3", @"Tab", @"Backspace", @"KeyC",
            @"KeyB", @"KeyF", @"KeyG", @"KeyH", @"KeyI", @"KeyJ", @"KeyK", @"KeyL", @"KeyM", @"KeyN", @"KeyO",
            @"KeyP", @"KeyR", @"KeyU", @"KeyV", @"KeyX", @"KeyY", @"KeyZ", @"Digit0",
            @"F1", @"F2", @"F4", @"F6", @"F7", @"F8", @"F9", @"F10", @"F11", @"F12",
            @"AltLeft", @"ArrowUp", @"ArrowDown", @"ArrowLeft", @"ArrowRight",
            @"Minus", @"Equal", @"BracketLeft", @"BracketRight", @"Backquote", @"Comma", @"Period",
            @"Semicolon", @"Quote", @"Backslash", @"Delete", @"Home", @"End", @"PageUp", @"PageDown",
            @"Insert", @"CapsLock",
        ];
    });
    return keys;
}

NSInteger VesperControlKeyIndex(NSString *name) {
    if (!name) return -1;
    NSUInteger i = [KeyTable() indexOfObject:name];
    return i == NSNotFound ? -1 : (NSInteger)i;
}

NSArray<NSString *> *VesperControlMouseNames(void) { return @[@"mouse:0", @"mouse:1", @"mouse:2"]; }

NSArray<NSString *> *VesperControlKeyNames(void) {
    static NSArray *order;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *a = [NSMutableArray array];
        for (char c = 'A'; c <= 'Z'; c++) [a addObject:[NSString stringWithFormat:@"Key%c", c]];
        for (int d = 1; d <= 10; d++) [a addObject:[NSString stringWithFormat:@"Digit%d", d % 10]];
        for (int f = 1; f <= 12; f++) [a addObject:[NSString stringWithFormat:@"F%d", f]];
        [a addObjectsFromArray:@[@"Space", @"ShiftLeft", @"ControlLeft", @"AltLeft", @"Tab", @"Escape", @"Enter",
                                 @"Backspace", @"ArrowUp", @"ArrowDown", @"ArrowLeft", @"ArrowRight", @"Minus", @"Equal",
                                 @"BracketLeft", @"BracketRight", @"Semicolon", @"Quote", @"Comma", @"Period", @"Slash",
                                 @"Backslash", @"Backquote", @"Delete", @"Insert", @"Home", @"End", @"PageUp",
                                 @"PageDown", @"CapsLock"]];
        order = a;
    });
    return order;
}

NSString *VesperControlKeyShort(NSString *name) {
    if (!name) return @"?";
    if ([name hasPrefix:@"Key"] && name.length == 4) return [name substringFromIndex:3];
    if ([name hasPrefix:@"Digit"]) return [name substringFromIndex:5];
    if ([name hasPrefix:@"F"] && name.length <= 3 && name.length >= 2 && [name characterAtIndex:1] <= '9') return name;
    NSDictionary *named = @{
        @"mouse:0": @"LMB", @"mouse:1": @"RMB", @"mouse:2": @"MMB",
        @"Space": @"SPC", @"ShiftLeft": @"SHF", @"ControlLeft": @"CTL", @"AltLeft": @"ALT", @"Tab": @"TAB",
        @"Escape": @"ESC", @"Enter": @"ENT", @"Backspace": @"BKS", @"ArrowUp": @"UP", @"ArrowDown": @"DN",
        @"ArrowLeft": @"LT", @"ArrowRight": @"RT", @"Minus": @"-", @"Equal": @"=", @"BracketLeft": @"[",
        @"BracketRight": @"]", @"Semicolon": @";", @"Quote": @"'", @"Comma": @",", @"Period": @".", @"Slash": @"/",
        @"Backslash": @"\\", @"Backquote": @"`", @"Delete": @"DEL", @"Insert": @"INS", @"Home": @"HOM",
        @"End": @"END", @"PageUp": @"PGU", @"PageDown": @"PGD", @"CapsLock": @"CAP",
    };
    return named[name] ?: @"?";
}

NSString *VesperControlText(VesperControl *c) {
    if ([c.kind isEqualToString:@"slot"]) return [NSString stringWithFormat:@"%ld", (long)c.slot + 1];
    NSString *label = [c.label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return label.length ? label : VesperControlKeyShort(VesperControlAssigned(c) ? c.action : c.key);
}

NSString *VesperControlOwnKey(NSString *kind) {
    static NSDictionary *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @{@"jump": @"Space", @"sneak": @"ShiftLeft", @"sprint": @"ControlLeft", @"inventory": @"KeyE",
                 @"drop": @"KeyQ", @"chat": @"KeyT", @"pause": @"Escape", @"perspective": @"F5", @"swap": @"KeyF",
                 @"playerlist": @"Tab", @"attack": @"mouse:0", @"use": @"mouse:1"};
    });
    return keys[kind];
}

BOOL VesperControlAssignable(VesperControl *c) { return [c.kind isEqualToString:@"key"] || VesperControlOwnKey(c.kind) != nil; }
BOOL VesperControlAssigned(VesperControl *c) { return c.action.length > 0 && VesperControlAssignable(c); }
BOOL VesperControlToggles(VesperControl *c) { return VesperControlCanToggle(c.kind) || VesperControlAssigned(c); }
BOOL VesperControlLooks(VesperControl *c) { return [VesperControlAction(c) hasPrefix:@"mouse:"]; }
BOOL VesperControlShowsText(VesperControl *c) { return [c.kind isEqualToString:@"key"] || VesperControlAssigned(c); }
BOOL VesperControlStretches(VesperControl *c) { return !VesperControlSingle(c.kind); }

const CGFloat VesperControlMinStretch = 0.5, VesperControlMaxStretch = 3;

CGRect VesperControlFrame(VesperControl *c, CGSize screen, CGFloat scale) {
    CGFloat w, h, x = c.x * screen.width, y = c.y * screen.height;
    if ([c.kind isEqualToString:@"hotbar"]) {
        CGRect bar = VesperControlsHotbarRect(screen, scale);
        if (!c.placed) return bar;
        // Where the player put it, whole on the screen.
        w = MIN(screen.width, bar.size.width * c.size);
        h = w * 22 / 182;
        x = MAX(w / 2, MIN(screen.width - w / 2, x));
        y = MAX(h / 2, MIN(screen.height - h / 2, y));
    } else {
        CGFloat side = VesperControlBase(c.kind) * c.size * VesperControlsUnit();
        BOOL stretch = VesperControlStretches(c);
        w = side * (stretch ? c.w : 1);
        h = side * (stretch ? c.h : 1);
        if (stretch && (c.w != 1 || c.h != 1)) { // made wider or taller: still whole on the screen
            x = MAX(w / 2, MIN(screen.width - w / 2, x));
            y = MAX(h / 2, MIN(screen.height - h / 2, y));
        }
    }
    return CGRectMake(x - w / 2, y - h / 2, w, h);
}

NSString *VesperControlAction(VesperControl *c) {
    NSString *own = VesperControlAssigned(c) ? c.action : VesperControlOwnKey(c.kind);
    if ([own hasPrefix:@"mouse:"]) return own;
    if ([c.kind isEqualToString:@"talk"]) return @"talk:0";
    if ([c.kind isEqualToString:@"voice"]) return @"voice:0";
    if ([c.kind isEqualToString:@"slot"]) return [NSString stringWithFormat:@"slot:%ld", (long)c.slot];
    NSInteger i = VesperControlKeyIndex(own ?: ([c.kind isEqualToString:@"key"] ? c.key : nil));
    return i < 0 ? @"" : [NSString stringWithFormat:@"key:%ld", (long)i];
}

#pragma mark - size

static NSString *const kSizeKey = @"VesperControlsSize";

double VesperHorizonControlsSize(void) {
    double v = [NSUserDefaults.standardUserDefaults doubleForKey:kSizeKey];
    return v >= 0.6 && v <= 1.6 ? v : 1.0;
}

void VesperHorizonSetControlsSize(double size) {
    [NSUserDefaults.standardUserDefaults setDouble:MIN(1.6, MAX(0.6, size)) forKey:kSizeKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:VesperControlsLayoutChanged object:nil];
    });
}

CGFloat VesperControlsUnit(void) {
    return VesperHorizonControlsSize() * (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? 1.2 : 1.0);
}

#pragma mark - hotbar

// The GUI scale in the game's options (0: automatic), read again at most every 2 s.
static NSInteger GuiScaleSetting(void) {
    static NSInteger value;
    static CFAbsoluteTime read;
    static NSString *profile, *options;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - read < 2) return value;
    read = now;
    value = 0;
    NSString *current = VesperHorizonProfileId() ?: @"";
    if (!options || ![profile isEqualToString:current]) {
        profile = current;
        options = [VesperHorizonGameDir() stringByAppendingPathComponent:@"options.txt"];
    }
    NSString *text = [NSString stringWithContentsOfFile:options encoding:NSUTF8StringEncoding error:nil];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"guiScale:"]) { value = MAX(0, [[line substringFromIndex:9] integerValue]); break; }
    }
    return value;
}

// Minecraft's GUI scale is the largest whole number (up to the setting) that keeps the screen at
// least 320 x 240 GUI pixels, and the hotbar is 182 x 22 of them, centred at the bottom.
CGRect VesperControlsHotbarRect(CGSize screen, CGFloat scale) {
    if (scale <= 0) scale = UIScreen.mainScreen.scale;
    CGFloat w = screen.width, h = screen.height, pw = w * scale, ph = h * scale;
    NSInteger want = GuiScaleSetting(), i = 1;
    while (i != want && i < pw && i < ph && pw / (i + 1) >= 320 && ph / (i + 1) >= 240) i++;
    CGFloat u = i / scale; // points per GUI pixel
    return CGRectMake(floor(w / 2 - 91 * u), h - 22 * u, 182 * u, 22 * u);
}

#pragma mark - the file

NSString *VesperControlsLayoutPath(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [[docs stringByAppendingPathComponent:@"Horizon"] stringByAppendingPathComponent:@"controls-layout.json"];
}

NSTimeInterval VesperControlsLayoutStamp(void) {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:VesperControlsLayoutPath() error:nil];
    return attrs.fileModificationDate.timeIntervalSince1970;
}

static CGFloat Number(id v, CGFloat fallback, CGFloat lo, CGFloat hi) {
    if (![v isKindOfClass:NSNumber.class]) return fallback;
    double d = [v doubleValue];
    if (!isfinite(d)) return fallback;
    return MIN(hi, MAX(lo, d));
}

NSArray<VesperControl *> *VesperControlsLoad(void) {
    NSData *data = [NSData dataWithContentsOfFile:VesperControlsLayoutPath()];
    return data ? VesperControlsParse(data, NULL) : nil;
}

NSArray<VesperControl *> *VesperControlsParse(NSData *data, BOOL *screenGestures) {
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:NSDictionary.class] || ![root[@"controls"] isKindOfClass:NSArray.class]) return nil;
    if (screenGestures) *screenGestures = ![root[@"screenGestures"] isKindOfClass:NSNumber.class] || [root[@"screenGestures"] boolValue];
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *ids = [NSMutableSet set], *singles = [NSMutableSet set];
    for (id d in root[@"controls"]) {
        if (![d isKindOfClass:NSDictionary.class] || ![d[@"kind"] isKindOfClass:NSString.class]) continue;
        NSString *kind = d[@"kind"];
        if (!KindOf(kind)) continue; // a kind from a newer Vesper: left out
        if (VesperControlSingle(kind) && [singles containsObject:kind]) continue;
        VesperControl *c = [VesperControl kind:kind x:Number(d[@"x"], 0.5, 0, 1) y:Number(d[@"y"], 0.5, 0, 1)];
        if ([d[@"id"] isKindOfClass:NSString.class] && [d[@"id"] length] && ![ids containsObject:d[@"id"]]) c.ident = d[@"id"];
        c.size = Number(d[@"size"], 1, 0.4, 2.5);
        c.opacity = Number(d[@"opacity"], 1, 0.1, 1);
        if (VesperControlStretches(c)) {
            c.w = Number(d[@"w"], 1, VesperControlMinStretch, VesperControlMaxStretch);
            c.h = Number(d[@"h"], 1, VesperControlMinStretch, VesperControlMaxStretch);
        }
        c.placed = [kind isEqualToString:@"hotbar"] && [d[@"placed"] isKindOfClass:NSNumber.class] && [d[@"placed"] boolValue];
        NSString *action = [d[@"action"] isKindOfClass:NSString.class] ? d[@"action"] : nil;
        if (VesperControlAssignable(c) && ([VesperControlMouseNames() containsObject:action ?: @""] || VesperControlKeyIndex(action) >= 0)) c.action = action;
        if ([d[@"toggle"] isKindOfClass:NSNumber.class]) c.toggle = VesperControlToggles(c) && [d[@"toggle"] boolValue];
        if ([d[@"look"] isKindOfClass:NSNumber.class]) c.look = !VesperControlLooks(c) || [d[@"look"] boolValue];
        if ([kind isEqualToString:@"slot"]) c.slot = (NSInteger)Number(d[@"slot"], 0, 0, 8);
        if ([kind isEqualToString:@"key"]) {
            // A key this Vesper can't press (from a newer one): left out, as Android does.
            if (![d[@"key"] isKindOfClass:NSString.class] || VesperControlKeyIndex(d[@"key"]) < 0) continue;
            c.key = d[@"key"];
        }
        if (VesperControlShowsText(c)) {
            if ([d[@"label"] isKindOfClass:NSString.class]) c.label = [d[@"label"] substringToIndex:MIN(6, [d[@"label"] length])];
        }
        [ids addObject:c.ident];
        if (VesperControlSingle(kind)) [singles addObject:kind];
        [out addObject:c];
    }
    return out;
}

BOOL VesperControlsScreenGestures(void) {
    NSData *data = [NSData dataWithContentsOfFile:VesperControlsLayoutPath()];
    id root = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![root isKindOfClass:NSDictionary.class] || ![root[@"screenGestures"] isKindOfClass:NSNumber.class]) return YES;
    return [root[@"screenGestures"] boolValue];
}

NSData *VesperControlsJSON(NSArray<VesperControl *> *controls, BOOL screenGestures, BOOL pretty) {
    NSMutableArray *list = [NSMutableArray array];
    double (^round3)(CGFloat) = ^double(CGFloat v) { return round(v * 10000) / 10000; };
    for (VesperControl *c in controls) {
        NSMutableDictionary *d = [@{@"id": c.ident, @"kind": c.kind, @"x": @(round3(c.x)), @"y": @(round3(c.y)),
                                    @"size": @(round3(c.size)), @"opacity": @(round3(c.opacity)), @"toggle": @(c.toggle)} mutableCopy];
        if ([c.kind isEqualToString:@"key"]) {
            d[@"key"] = c.key ?: @"KeyF";
        }
        if (VesperControlShowsText(c)) d[@"label"] = c.label ?: @"";
        if (VesperControlAssigned(c)) d[@"action"] = c.action;
        if (c.w != 1) d[@"w"] = @(round3(c.w));
        if (c.h != 1) d[@"h"] = @(round3(c.h));
        if (c.placed) d[@"placed"] = @YES;
        if (VesperControlLooks(c)) d[@"look"] = @(c.look);
        if ([c.kind isEqualToString:@"slot"]) d[@"slot"] = @(MIN(8, MAX(0, c.slot)));
        [list addObject:d];
    }
    return [NSJSONSerialization dataWithJSONObject:@{@"version": @1, @"screenGestures": @(screenGestures), @"controls": list}
                                           options:(pretty ? NSJSONWritingPrettyPrinted : 0) | NSJSONWritingSortedKeys error:nil];
}

BOOL VesperControlsSave(NSArray<VesperControl *> *controls, BOOL screenGestures) {
    NSString *path = VesperControlsLayoutPath();
    BOOL ok = YES;
    if (!controls) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    } else {
        NSData *data = VesperControlsJSON(controls, screenGestures, YES);
        [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                withIntermediateDirectories:YES attributes:nil error:nil];
        ok = [data writeToFile:path atomically:YES];
    }
    void (^post)(void) = ^{ [NSNotificationCenter.defaultCenter postNotificationName:VesperControlsLayoutChanged object:nil]; };
    if (NSThread.isMainThread) post(); else dispatch_async(dispatch_get_main_queue(), post);
    return ok;
}

// The controls as they were placed before the editor: the joystick bottom left, jump above sneak
// bottom right, view, chat and pause small at the top in the middle, the inventory just right of
// the hotbar (its tenth square, as on phone Minecraft).
NSArray<VesperControl *> *VesperControlsDefault(CGSize screen, UIEdgeInsets safe, CGFloat scale) {
    CGFloat w = MAX(1, screen.width), h = MAX(1, screen.height), u = VesperControlsUnit();
    CGFloat left = MAX(safe.left, 16) + 10, right = w - MAX(safe.right, 16) - 10;
    CGFloat bottom = h - MAX(safe.bottom, 12) - 10, top = MAX(safe.top, 8) + 8;
    NSMutableArray *out = [NSMutableArray array];
    VesperControl *(^add)(NSString *, CGFloat, CGFloat) = ^VesperControl *(NSString *kind, CGFloat x, CGFloat y) {
        VesperControl *c = [VesperControl kind:kind x:x / w y:y / h];
        c.ident = kind; // one of each: the kind is enough
        [out addObject:c];
        return c;
    };
    CGFloat r = 62 * u, a = 64 * u, t = 32 * u, gap = 4 * u;
    add(@"joystick", left + r + 8 * u, bottom - r - 8 * u);
    add(@"jump", right - a / 2, bottom - 1.5 * a - 10 * u);
    add(@"sneak", right - a / 2, bottom - a / 2);
    CGFloat x = w / 2 - (3 * t + 2 * gap) / 2 + t / 2;
    add(@"perspective", x, top + t / 2);
    add(@"chat", x + t + gap, top + t / 2);
    add(@"pause", x + 2 * (t + gap), top + t / 2);
    CGRect bar = VesperControlsHotbarRect(screen, scale);
    CGFloat slot = bar.size.height;
    VesperControl *inv = add(@"inventory", CGRectGetMaxX(bar) + slot / 11 + slot / 2, CGRectGetMidY(bar));
    inv.size = slot / (32 * u);
    add(@"hotbar", CGRectGetMidX(bar), CGRectGetMidY(bar));
    return out;
}

#pragma mark - art

// The buttons' glyphs: 10 x 10 pixel art, '#' drawn.
static NSDictionary<NSString *, NSArray<NSString *> *> *Glyphs(void) {
    static NSDictionary *glyphs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        glyphs = @{
            @"shift": @[@"....##....", @"...#..#...", @"..#....#..", @".#......#.", @"###....###",
                        @"..#....#..", @"..#....#..", @"..#....#..", @"..######..", @".........."],
            @"jump": @[@"....##....", @"...####...", @"..######..", @".########.", @"....##....",
                       @"....##....", @"....##....", @"..........", @"##########", @"##########"],
            @"sneak": @[@"##########", @"##########", @"..........", @"....##....", @"....##....",
                        @"....##....", @".########.", @"..######..", @"...####...", @"....##...."],
            @"view": @[@"..........", @"...####...", @"..#....#..", @".#..##..#.", @"#..####..#",
                       @"#..####..#", @".#..##..#.", @"..#....#..", @"...####...", @".........."],
            @"chat": @[@"##########", @"#........#", @"#.######.#", @"#........#", @"#.####...#",
                       @"#........#", @"##########", @"..###.....", @"..##......", @"..#......."],
            @"menu": @[@"..........", @"##########", @"##########", @"..........", @"##########",
                       @"##########", @"..........", @"##########", @"##########", @".........."],
            @"back": @[@"......##..", @".....##...", @"....##....", @"...##.....", @"..##......",
                       @"..##......", @"...##.....", @"....##....", @".....##...", @"......##.."],
            @"more": @[@"..........", @"..........", @"..........", @"..........", @"##..##..##",
                       @"##..##..##", @"..........", @"..........", @"..........", @".........."],
            @"sprint": @[@"..........", @"....##....", @"...####...", @"..##..##..", @".##....##.",
                         @"....##....", @"...####...", @"..##..##..", @".##....##.", @".........."],
            @"attack": @[@"........##", @".......###", @"......###.", @".....###..", @".#..###...",
                         @".#####....", @"..###.....", @".#####....", @"##..#.....", @"#........."],
            @"use": @[@"....##....", @"..##..##..", @"##......##", @"#.##..##.#", @"#...##...#",
                      @"#...##...#", @"#...##...#", @".##.##.##.", @"...####...", @"....##...."],
            @"drop": @[@"....##....", @"....##....", @"....##....", @"..######..", @"...####...",
                       @"....##....", @"..........", @"#........#", @"#........#", @"##########"],
            @"swap": @[@"......#...", @"......##..", @"#########.", @"......##..", @"......#...",
                       @"...#......", @"..##......", @".#########", @"..##......", @"...#......"],
            @"list": @[@"..........", @"##.######.", @"##.######.", @"..........", @"##.######.",
                       @"##.######.", @"..........", @"##.######.", @"##.######.", @".........."],
            @"layout": @[@"....##....", @"...####...", @"....##....", @".#..##..#.", @"##########",
                         @"##########", @".#..##..#.", @"....##....", @"...####...", @"....##...."],
            @"mic": @[@"...####...", @"...####...", @"...####...", @"...####...", @".#.####.#.",
                      @".#..##..#.", @"..######..", @"....##....", @"....##....", @"..######.."],
            @"voice": @[@"....#.....", @"...##..#..", @".####...#.", @"#####.#..#", @"#####..#.#",
                        @"#####..#.#", @"#####.#..#", @".####...#.", @"...##..#..", @"....#....."],
            @"trash": @[@"...####...", @"##########", @"..........", @".########.", @".#.#..#.#.",
                        @".#.#..#.#.", @".#.#..#.#.", @".#.#..#.#.", @".########.", @".........."],
            @"plus": @[@"..........", @"....##....", @"....##....", @"....##....", @".########.",
                       @".########.", @"....##....", @"....##....", @"....##....", @".........."],
        };
    });
    return glyphs;
}

// Vesper's 3 x 5 pixel font: each character five rows of three, '#' drawn.
static NSDictionary<NSString *, NSString *> *Font(void) {
    static NSDictionary *font;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        font = @{
            @"A": @".#.#.#####.##.#", @"B": @"##.#.###.#.###.", @"C": @".###..#..#...##", @"D": @"##.#.##.##.###.",
            @"E": @"####..##.#..###", @"F": @"####..##.#..#..", @"G": @".###..#.##.#.##", @"H": @"#.##.#####.##.#",
            @"I": @"###.#..#..#.###", @"J": @"..#..#..##.#.#.", @"K": @"#.##.###.#.##.#", @"L": @"#..#..#..#..###",
            @"M": @"#.########.##.#", @"N": @"##.#.##.##.##.#", @"O": @".#.#.##.##.#.#.", @"P": @"##.#.###.#..#..",
            @"Q": @".#.#.##.###..##", @"R": @"##.#.###.#.##.#", @"S": @".###...#...###.", @"T": @"###.#..#..#..#.",
            @"U": @"#.##.##.##.####", @"V": @"#.##.##.##.#.#.", @"W": @"#.##.########.#", @"X": @"#.##.#.#.#.##.#",
            @"Y": @"#.##.#.#..#..#.", @"Z": @"###..#.#.#..###", @"0": @"####.##.##.####", @"1": @".#.##..#..#.###",
            @"2": @"##...#.#.#..###", @"3": @"##...#.#...###.", @"4": @"#.##.####..#..#", @"5": @"####..##...###.",
            @"6": @".###..####.####", @"7": @"###..#.#..#..#.", @"8": @"####.#####.####", @"9": @"####.####..###.",
            @"+": @"....#.###.#....", @"-": @"......###......", @".": @".............#.", @"/": @"..#..#.#.#..#..",
            @"?": @"##...#.#.....#.", @"!": @".#..#..#.....#.", @"=": @"...###...###...", @"[": @"##.#..#..#..##.",
            @"]": @".##..#..#..#.##", @",": @"..........#.#..", @";": @"....#.....#.#..", @"'": @".#..#..........",
            @"`": @"#...#..........", @"\\": @"#..#...#...#..#", @"<": @"..#.#.#...#...#", @">": @"#...#...#.#.#..",
            @"^": @".#.#.#.........", @"_": @"............###", @"*": @"#.#.#.#.#......", @":": @"....#.....#....",
            @"#": @"#.#####.#####.#", @"(": @".#.#..#..#...#.", @")": @".#...#..#..#.#.",
        };
    });
    return font;
}

// A character's five rows of three, or nil for one the font doesn't have (drawn as a space).
static NSString *FontRows(unichar ch) {
    NSString *rows = Font()[[[NSString stringWithCharacters:&ch length:1] uppercaseString]];
    return rows.length == 15 ? rows : nil;
}

// Draws text at (x, y) in font pixels of 1 x 1, with a gap of one between characters.
static void DrawText(NSString *text, CGFloat x, CGFloat y, UIColor *color) {
    [color setFill];
    for (NSUInteger i = 0; i < text.length; i++) {
        NSString *rows = FontRows([text characterAtIndex:i]);
        for (int p = 0; rows && p < 15; p++) {
            if ([rows characterAtIndex:p] == '#') UIRectFill(CGRectMake(x + i * 4 + p % 3, y + p / 3, 1, 1));
        }
    }
}

UIImage *VesperPixelText(NSString *text, UIColor *color) {
    text = text.uppercaseString;
    CGSize size = CGSizeMake(MAX(1, (CGFloat)text.length * 4 - 1), 5);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        DrawText(text, 0, 0, color);
    }];
}

// A 16 x 16 pixel button: a dark outline, a light bevel above and left, a shadow below and right
// (the other way round while pressed), a translucent grey face and the glyph or text in the middle.
CGImageRef VesperControlArt(NSString *glyph, NSString *text, BOOL lit) { return VesperControlArtShaped(glyph, text, lit, 1, 1); }

// The pixels of a button this shape: 16 on its shorter side.
static void ShapePixels(CGFloat w, CGFloat h, int *cols, int *rows) {
    CGFloat px = MAX(0.001, MIN(w, h)) / 16;
    *cols = (int)MIN(128, MAX(16, round(w / px)));
    *rows = (int)MIN(128, MAX(16, round(h / px)));
}

CGImageRef VesperControlArtShaped(NSString *glyph, NSString *text, BOOL lit, CGFloat shapeW, CGFloat shapeH) {
    static NSMutableDictionary *cache;
    if (!cache || cache.count > 300) cache = [NSMutableDictionary dictionary]; // sizes tried out in the editor
    int W, H;
    ShapePixels(shapeW, shapeH, &W, &H);
    text = [(text ?: @"") uppercaseString];
    if (text.length > 6) text = [text substringToIndex:6];
    NSString *key = [NSString stringWithFormat:@"%@/%@/%d/%dx%d", glyph ?: @"", glyph ? @"" : text, lit, W, H];
    UIImage *done = cache[key];
    if (done) return done.CGImage;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(W, H) format:format];
    UIImage *image = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        void (^px)(UIColor *, int, int, int, int) = ^(UIColor *c, int x, int y, int w, int h) {
            [c setFill];
            UIRectFill(CGRectMake(x, y, w, h));
        };
        px([UIColor colorWithWhite:lit ? 0.93 : 0.72 alpha:lit ? 0.80 : 0.46], 1, 1, W - 2, H - 2); // face
        UIColor *light = [UIColor colorWithWhite:1 alpha:lit ? 0.25 : 0.55], *dark = [UIColor colorWithWhite:0 alpha:lit ? 0.35 : 0.28];
        px(lit ? dark : light, 1, 1, W - 2, 1); px(lit ? dark : light, 1, 2, 1, H - 3);         // top, left
        px(lit ? light : dark, 1, H - 2, W - 2, 1); px(lit ? light : dark, W - 2, 1, 1, H - 3); // bottom, right
        UIColor *edge = [UIColor colorWithWhite:0 alpha:0.62];                                  // outline
        px(edge, 1, 0, W - 2, 1); px(edge, 1, H - 1, W - 2, 1); px(edge, 0, 1, 1, H - 2); px(edge, W - 1, 1, 1, H - 2);
        UIColor *ink = [UIColor colorWithWhite:0.13 alpha:0.92];
        int sink = lit ? 1 : 0; // pressed: sinks a pixel
        if (glyph) {
            NSArray<NSString *> *rows = Glyphs()[glyph];
            for (int y = 0; y < (int)rows.count; y++) {
                NSString *row = rows[y];
                for (int x = 0; x < (int)row.length; x++) {
                    if ([row characterAtIndex:x] == '#') px(ink, (W - 10) / 2 + x, (H - 10) / 2 + y + sink, 1, 1);
                }
            }
        } else if (text.length <= 3 || (NSInteger)text.length * 4 + 1 <= W - 4) { // on one line where it fits
            DrawText(text, floor((W - ((CGFloat)text.length * 4 - 1)) / 2), (H - 6) / 2 + sink, ink);
        } else {
            NSUInteger half = (text.length + 1) / 2;
            NSString *a = [text substringToIndex:half], *b = [text substringFromIndex:half];
            DrawText(a, floor((W - ((CGFloat)a.length * 4 - 1)) / 2), (H - 12) / 2 + sink, ink);
            DrawText(b, floor((W - ((CGFloat)b.length * 4 - 1)) / 2), (H - 12) / 2 + 6 + sink, ink);
        }
    }];
    cache[key] = image;
    return image.CGImage;
}

// A slot button: the button's outline and bevel round a faint middle (the game draws the item under
// it); selected, a white frame inside, as round the hotbar's selected slot.
CGImageRef VesperSlotArt(NSString *number, BOOL selected, BOOL lit) { return VesperSlotArtShaped(number, selected, lit, 1, 1); }

CGImageRef VesperSlotArtShaped(NSString *number, BOOL selected, BOOL lit, CGFloat shapeW, CGFloat shapeH) {
    static NSMutableDictionary *cache;
    if (!cache || cache.count > 300) cache = [NSMutableDictionary dictionary];
    int W, H;
    ShapePixels(shapeW, shapeH, &W, &H);
    NSString *key = [NSString stringWithFormat:@"%@/%d/%d/%dx%d", number ?: @"", selected, lit, W, H];
    UIImage *done = cache[key];
    if (done) return done.CGImage;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(W, H) format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        void (^px)(UIColor *, int, int, int, int) = ^(UIColor *c, int x, int y, int w, int h) {
            [c setFill];
            UIRectFill(CGRectMake(x, y, w, h));
        };
        px([UIColor colorWithWhite:lit ? 0.9 : 0.6 alpha:lit ? 0.35 : 0.16], 1, 1, W - 2, H - 2); // faint face
        UIColor *light = [UIColor colorWithWhite:1 alpha:0.55], *dark = [UIColor colorWithWhite:0 alpha:0.28];
        px(lit ? dark : light, 1, 1, W - 2, 1); px(lit ? dark : light, 1, 2, 1, H - 3);
        px(lit ? light : dark, 1, H - 2, W - 2, 1); px(lit ? light : dark, W - 2, 1, 1, H - 3);
        UIColor *edge = [UIColor colorWithWhite:0 alpha:0.62];
        px(edge, 1, 0, W - 2, 1); px(edge, 1, H - 1, W - 2, 1); px(edge, 0, 1, 1, H - 2); px(edge, W - 1, 1, 1, H - 2);
        if (selected) {
            UIColor *white = [UIColor colorWithWhite:1 alpha:0.95];
            px(white, 2, 2, W - 4, 1); px(white, 2, H - 3, W - 4, 1); px(white, 2, 3, 1, H - 6); px(white, W - 3, 3, 1, H - 6);
        }
        if (number.length) DrawText(number, floor((W - ((CGFloat)number.length * 4 - 1)) / 2), (H - 6) / 2 + (lit ? 1 : 0), [UIColor colorWithWhite:0.13 alpha:0.92]);
    }];
    cache[key] = image;
    return image.CGImage;
}

// The joystick in the same pixel art as the buttons: squares with cut corners, the base 22 pixels
// across (o outline, r light rim above and left, d shadow below and right, m see-through middle)
// and the knob 10 (h light edge, f face, s shadow), so their pixels are the same size.
CGImageRef VesperStickArt(BOOL knob) {
    static UIImage *images[2];
    if (images[knob]) return images[knob].CGImage;
    NSMutableArray<NSString *> *rows = [NSMutableArray array];
    if (knob) {
        [rows addObject:@".oooooooo."];
        [rows addObject:@"ohhhhhhhso"];
        for (int i = 0; i < 6; i++) [rows addObject:@"ohffffffso"];
        [rows addObject:@"osssssssso"];
        [rows addObject:@".oooooooo."];
    } else {
        [rows addObject:@".oooooooooooooooooooo."];
        [rows addObject:@"orrrrrrrrrrrrrrrrrrrro"];
        for (int i = 0; i < 18; i++) [rows addObject:@"ormmmmmmmmmmmmmmmmmmdo"];
        [rows addObject:@"ordddddddddddddddddddo"];
        [rows addObject:@".oooooooooooooooooooo."];
    }
    NSDictionary<NSString *, UIColor *> *colors = @{
        @"o": [UIColor colorWithWhite:0 alpha:0.62], @"r": [UIColor colorWithWhite:0.85 alpha:0.42],
        @"d": [UIColor colorWithWhite:0 alpha:0.30],
        @"m": [UIColor colorWithWhite:0.08 alpha:0.26], @"h": [UIColor colorWithWhite:1 alpha:0.62],
        @"f": [UIColor colorWithWhite:0.75 alpha:0.66], @"s": [UIColor colorWithWhite:0.25 alpha:0.6],
    };
    int n = (int)rows.count;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(n, n) format:format];
    images[knob] = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        for (int y = 0; y < n; y++) {
            for (int x = 0; x < n; x++) {
                UIColor *c = colors[[rows[y] substringWithRange:NSMakeRange(x, 1)]];
                if (!c) continue;
                [c setFill];
                UIRectFill(CGRectMake(x, y, 1, 1));
            }
        }
    }];
    return images[knob].CGImage;
}

CGImageRef VesperHotbarArt(void) {
    static UIImage *image;
    if (image) return image.CGImage;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    image = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(182, 22) format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithWhite:0 alpha:0.7] setFill];
        UIRectFill(CGRectMake(0, 0, 182, 22));
        for (int i = 0; i < 9; i++) {
            CGFloat x = 1 + i * 20;
            [[UIColor colorWithWhite:0.55 alpha:0.8] setFill];
            UIRectFill(CGRectMake(x, 1, 20, 20));
            [[UIColor colorWithWhite:0.18 alpha:0.9] setFill];
            UIRectFill(CGRectMake(x + 2, 3, 16, 16));
        }
        [[UIColor colorWithWhite:1 alpha:0.9] setFill]; // the selected slot's frame
        UIRectFrame(CGRectMake(0, 0, 22, 22));
    }];
    return image.CGImage;
}

#pragma mark - share codes

static NSString *const kCodePrefix = @"VCL1:";

NSString *VesperControlsShareCode(NSArray<VesperControl *> *controls, BOOL screenGestures) {
    NSData *json = VesperControlsJSON(controls, screenGestures, NO);
    uLongf size = compressBound((uLong)json.length);
    NSMutableData *z = [NSMutableData dataWithLength:size];
    if (compress2(z.mutableBytes, &size, json.bytes, (uLong)json.length, 9) != Z_OK) return nil;
    z.length = size;
    NSString *b64 = [z base64EncodedStringWithOptions:0];
    b64 = [[[b64 stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
            stringByReplacingOccurrencesOfString:@"/" withString:@"_"]
           stringByReplacingOccurrencesOfString:@"=" withString:@""];
    return [kCodePrefix stringByAppendingString:b64];
}

NSData *VesperControlsDecodeShare(NSString *text) {
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([text hasPrefix:@"{"]) return [text dataUsingEncoding:NSUTF8StringEncoding]; // the file itself, pasted
    NSRange at = [text rangeOfString:kCodePrefix];
    if (at.location == NSNotFound) return nil;
    NSMutableString *b64 = [NSMutableString string];
    NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_+/"];
    for (NSUInteger i = NSMaxRange(at); i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if ([ok characterIsMember:ch]) [b64 appendFormat:@"%C", ch == '-' ? (unichar)'+' : ch == '_' ? (unichar)'/' : ch];
        else if (ch == '=' || ch == '\n' || ch == '\r') continue; // padding, or a code broken over lines
        else break; // a space or anything else: the code ended
    }
    // Words after a line break may have been read in. The zlib stream ends before them and ignores
    // them, but base64 can't end with one lone character: drop it.
    if (b64.length % 4 == 1) [b64 deleteCharactersInRange:NSMakeRange(b64.length - 1, 1)];
    while (b64.length % 4) [b64 appendString:@"="];
    NSData *z = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    if (!z.length) return nil;
    // Inflate, up to 1 MB (a layout is a few KB).
    z_stream s = {0};
    if (inflateInit(&s) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:1 << 20];
    s.next_in = (Bytef *)z.bytes;
    s.avail_in = (uInt)z.length;
    s.next_out = out.mutableBytes;
    s.avail_out = (uInt)out.length;
    int r = inflate(&s, Z_FINISH);
    inflateEnd(&s);
    if (r != Z_STREAM_END) return nil;
    out.length = s.total_out;
    return out;
}
