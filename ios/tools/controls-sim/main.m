// The touch controls in the iOS Simulator, without the game: VesperControlsLayout.m,
// VesperControlsEditor.m and VesperHorizonControls.m as the app has them, with Horizon's input
// functions recorded instead of sent. run.sh builds it and runs it twice over:
//   VCE_STATE=test   checks: the default layout, the file (saving, reading, broken ones), the keys,
//                    the editor (dragging, snapping, the bin, adding, reset, width and height, any
//                    button's key, the hotbar moved) and the controls in
//                    play (a custom key button, a sprint toggle, no hotbar, the editor from a menu)
//                    with touches made up in code; prints PASS or FAIL lines, exits 1 on a failure
//   VCE_STATE=<a state>  the screen in that state, for a screenshot (see Show below)
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import "VesperControlsLayout.h"
#import "VesperControlsEditor.h"
#import "VesperHorizonControls.h"
#import "VesperHorizonMods.h"

#pragma mark - Horizon, recorded

static NSMutableArray<NSString *> *gSent;
static BOOL gCaptured = YES;
static void Sent(NSString *s) { if (!gSent) gSent = [NSMutableArray array]; [gSent addObject:s]; }

void vesper_horizon_key(unsigned key, bool pressed) { Sent([NSString stringWithFormat:@"key %u %d", key, pressed]); }
void vesper_horizon_mouse_button(unsigned button, bool pressed) { Sent([NSString stringWithFormat:@"mouse %u %d", button, pressed]); }
void vesper_horizon_look(double dx, double dy) { Sent(@"look"); }
void vesper_horizon_pointer(double x, double y) { Sent(@"pointer"); }
void vesper_horizon_scroll(float lines) { Sent(@"scroll"); }
bool vesper_horizon_captured(void) { return gCaptured; }
static uint32_t gVoice;
uint32_t vesper_voice_state(void) { return gVoice; }
void vesper_voice_mic(uint8_t answer) { Sent([NSString stringWithFormat:@"mic %d", answer]); }
void vesper_voice_talk(bool on) { Sent([NSString stringWithFormat:@"talk %d", on]); }
void vesper_voice_menu(void) { Sent(@"voice menu"); }
uint8_t vesper_horizon_target(void) { return 0; }
// Whether the item in hand is one to hold down to use, as a test sets it.
static BOOL gHoldUses = NO;
bool vesper_horizon_hold_uses(void) { return gHoldUses; }
// The hotbar as a test sets it, and the slot buttons the controls last sent.
static uint8_t gSelected = 0;
static uint16_t gFilled = 0;
static NSArray<NSArray<NSNumber *> *> *gSlotButtons;
uint16_t vesper_horizon_hotbar(uint8_t *selected) { if (selected) *selected = gSelected; return gFilled; }
void vesper_horizon_set_slot_buttons(const float *b, size_t n) {
    NSMutableArray *list = [NSMutableArray array];
    for (size_t i = 0; i < n; i++) [list addObject:@[@(b[i * 5]), @(b[i * 5 + 1]), @(b[i * 5 + 2]), @(b[i * 5 + 3]), @(b[i * 5 + 4])]];
    gSlotButtons = list;
}
// Where the player put the hotbar, as last sent, and whether Key Binds waits for a key.
static CGRect gHotbarPlace;
void vesper_horizon_set_hotbar_place(float left, float top, float width) { gHotbarPlace = CGRectMake(left, top, width, 0); }
static BOOL gKeyWanted;
bool vesper_horizon_key_wanted(void) { return gKeyWanted; }
// Studio's free camera as a test sets it: flags (1 flying, 2 a top bar menu open), bars' fractions.
static uint8_t gStudio = 0;
static float gStudioTop = 0, gStudioBottom = 0;
uint8_t vesper_horizon_studio(float *out) { if (out) { out[0] = gStudioTop; out[1] = gStudioBottom; } return gStudio; }
// A focused text box as a test sets it: its place in the game's pixels.
static BOOL gTextFocused = NO;
static double gTextArea[4];
bool vesper_horizon_text_focused(void) { return gTextFocused; }
void vesper_horizon_pad(uint32_t b, float lx, float ly, float rx, float ry, float lt, float rt) {}
void vesper_horizon_pad_connected(bool connected, uint8_t family) {}
bool vesper_horizon_text_area(double *out) { if (!gTextFocused) return false; memcpy(out, gTextArea, sizeof gTextArea); return true; }

NSString *VesperHorizonGameDir(void) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"game"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
NSString *VesperHorizonProfileId(void) { return @"default"; }

@implementation VesperHorizonMods
+ (BOOL)isOn:(NSString *)projectId { return NO; }
@end

#pragma mark - touches made up in code

@interface FakeTouch : UITouch
@property(nonatomic) CGPoint at;
@property(nonatomic) NSTimeInterval when;
@end
@implementation FakeTouch
- (CGPoint)locationInView:(UIView *)view { return _at; }
- (CGPoint)previousLocationInView:(UIView *)view { return _at; }
- (NSTimeInterval)timestamp { return _when; }
@end

static FakeTouch *Down(UIView *v, CGPoint p) {
    FakeTouch *t = [FakeTouch new];
    t.at = p;
    t.when = CACurrentMediaTime();
    [v touchesBegan:[NSSet setWithObject:t] withEvent:nil];
    return t;
}
static void Move(UIView *v, FakeTouch *t, CGPoint p) { t.at = p; [v touchesMoved:[NSSet setWithObject:t] withEvent:nil]; }
static void Up(UIView *v, FakeTouch *t) { t.when = CACurrentMediaTime(); [v touchesEnded:[NSSet setWithObject:t] withEvent:nil]; }
static void Drag(UIView *v, CGPoint from, CGPoint to) {
    FakeTouch *t = Down(v, from);
    for (int i = 1; i <= 10; i++) Move(v, t, CGPointMake(from.x + (to.x - from.x) * i / 10, from.y + (to.y - from.y) * i / 10));
    Up(v, t);
}
static void Spin(NSTimeInterval s) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

#pragma mark - checks

static int gFailed;
static void Check(BOOL ok, NSString *what) {
    printf("%s %s\n", ok ? "PASS" : "FAIL", what.UTF8String);
    fflush(stdout);
    if (!ok) gFailed++;
}

static VesperControl *Find(NSArray<VesperControl *> *list, NSString *kind) {
    for (VesperControl *c in list) if ([c.kind isEqualToString:kind]) return c;
    return nil;
}

// The editor's private parts, reached for the checks.
@interface VesperControlsEditor (Peek)
@property(nonatomic) NSMutableArray<VesperControl *> *controls;
@property(nonatomic, copy) NSString *selected;
@property(nonatomic) BOOL isDefault;
@property(nonatomic) UIView *canvas, *toolbar, *lineX, *inspector, *sheet, *grip;
@property(nonatomic) UIControl *trash;
- (void)showPalette;
- (void)showKeys;
- (void)add:(NSString *)kind;
- (void)reset;
- (void)close:(BOOL)save;
- (void)select:(NSString *)ident;
- (BOOL)importText:(NSString *)text;
@property(nonatomic) BOOL gestures;
@end

// The view somewhere in this one with this label.
static UIView *Labelled(UIView *view, NSString *label) {
    for (UIView *v in view.subviews) {
        if ([v.accessibilityLabel isEqualToString:label]) return v;
        UIView *in = Labelled(v, label);
        if (in) return in;
    }
    return nil;
}
static UIControl *Slider(UIView *panel, NSString *label) {
    for (UIView *v in panel.subviews) if ([v isKindOfClass:UIControl.class] && [v.accessibilityLabel isEqualToString:label]) return (UIControl *)v;
    return nil;
}
static void Tap(UIView *v) { [(UIControl *)v sendActionsForControlEvents:UIControlEventTouchUpInside]; }

// Width and height, another key on any button, the hotbar moved, and Key Binds waiting for a key.
static void RunShapeChecks(UIView *host) {
    CGSize screen = host.bounds.size;
    CGFloat scale = host.window.screen.scale;
    NSData *(^bytes)(NSString *) = ^(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; };

    // A layout from before: everything as it was, and saved again without the new fields.
    NSArray<VesperControl *> *old = VesperControlsParse(bytes(@"{\"version\":1,\"controls\":[{\"id\":\"j\",\"kind\":\"jump\",\"x\":0.9,\"y\":0.6,\"size\":1.5},"
        "{\"id\":\"h\",\"kind\":\"hotbar\",\"x\":0.2,\"y\":0.2,\"size\":2}]}"), NULL);
    CGRect jf = VesperControlFrame(old[0], screen, scale);
    CGFloat side = VesperControlBase(@"jump") * 1.5 * VesperControlsUnit();
    Check(fabs(jf.size.width - side) < 0.01 && fabs(jf.size.height - side) < 0.01 && !VesperControlShowsText(old[0]), @"an older layout: a button is as it was");
    Check(CGRectEqualToRect(VesperControlFrame(old[1], screen, scale), VesperControlsHotbarRect(screen, scale)), @"an older layout: the hotbar is where the game has it");
    NSDictionary *plain = [NSJSONSerialization JSONObjectWithData:VesperControlsJSON(old, YES, NO) options:0 error:nil];
    BOOL none = YES;
    for (NSDictionary *d in plain[@"controls"]) for (NSString *k in @[@"w", @"h", @"action", @"placed"]) if (d[k]) none = NO;
    Check(none && [plain[@"version"] isEqual:@1], @"an older layout: saved again without new fields");

    // The new fields, through a share code, and out of range.
    VesperControl *wide = [VesperControl kind:@"jump" x:0.7 y:0.3];
    wide.w = 2; wide.h = 0.75; wide.action = @"KeyR"; wide.label = @"zoom"; wide.toggle = YES;
    VesperControl *mouse = [VesperControl kind:@"key" x:0.4 y:0.3];
    mouse.key = @"KeyG"; mouse.action = @"mouse:1"; mouse.look = NO;
    VesperControl *bar = [VesperControl kind:@"hotbar" x:0.5 y:0.3];
    bar.placed = YES; bar.size = 1.2;
    NSArray<VesperControl *> *back = VesperControlsParse(VesperControlsDecodeShare(VesperControlsShareCode(@[wide, mouse, bar], YES)), NULL);
    Check(back.count == 3 && back[0].w == 2 && back[0].h == 0.75 && [back[0].action isEqualToString:@"KeyR"] && [back[0].label isEqualToString:@"zoom"] && back[0].toggle
          && [back[1].action isEqualToString:@"mouse:1"] && [back[1].key isEqualToString:@"KeyG"] && !back[1].look && back[2].placed && back[2].size == 1.2,
          @"width, height, key and hotbar place: read back from a share code");
    NSArray<VesperControl *> *odd = VesperControlsParse(bytes(@"{\"controls\":[{\"kind\":\"jump\",\"w\":99,\"h\":0,\"action\":\"NoSuchKey\",\"placed\":true},"
        "{\"kind\":\"joystick\",\"w\":2,\"action\":\"KeyR\"},{\"kind\":\"slot\",\"action\":\"KeyR\"},{\"kind\":\"use\",\"action\":7}]}"), NULL);
    Check(odd.count == 4 && odd[0].w == 3 && odd[0].h == 0.5 && !odd[0].action && !odd[0].placed && odd[1].w == 1 && !odd[1].action && !odd[2].action && !odd[3].action,
          @"width and height kept in range, unknown keys and what can't have one left out");
    VesperControl *edge = [VesperControl kind:@"jump" x:0.98 y:0.5];
    edge.w = 3;
    Check(CGRectGetMaxX(VesperControlFrame(edge, screen, scale)) <= screen.width + 0.01, @"a wide button at the edge stays on the screen");
    Check([VesperControlAction(wide) isEqualToString:[NSString stringWithFormat:@"key:%ld", (long)VesperControlKeyIndex(@"KeyR")]] && [VesperControlText(wide) isEqualToString:@"zoom"]
          && [VesperControlAction(mouse) isEqualToString:@"mouse:1"] && [VesperControlText(mouse) isEqualToString:@"RMB"], @"a button presses the key given to it and says so");

    // The editor: the sliders' and the handle's sizes, the key picker on any button, the hotbar dragged.
    VesperControlsSave(@[[VesperControl kind:@"jump" x:0.7 y:0.3], [VesperControl kind:@"hotbar" x:0.5 y:0.95]], YES);
    VesperControlsEditor *ed = [[VesperControlsEditor alloc] initWithFrame:host.bounds overGame:NO];
    [host addSubview:ed];
    [ed layoutIfNeeded];
    VesperControl *jump = ed.controls[0], *hot = ed.controls[1];
    [ed select:jump.ident];
    Check(Slider(ed.inspector, @"Width") && Slider(ed.inspector, @"Height") && Labelled(ed.inspector, @"Key Spc") && !ed.grip.hidden, @"editor: a button has width, height, a key and a handle");
    UIControl *slider = Slider(ed.inspector, @"Width");
    [slider setValue:@2 forKey:@"value"];
    [slider sendActionsForControlEvents:UIControlEventValueChanged];
    Check(jump.w == 2 && jump.h == 1 && jump.size == 1, @"editor: the width slider changes only the width");
    CGPoint g = ed.grip.center;
    Drag(ed, g, CGPointMake(g.x, g.y + 40));
    Check(jump.h > 1.5 && fabs(jump.w - 2) < 0.06 && fabs(jump.x - 0.7) < 0.001, [NSString stringWithFormat:@"editor: the handle pulled down makes it taller (%.2f x %.2f)", jump.w, jump.h]);
    [ed showKeys];
    Tap(Labelled(ed.sheet, @"KeyR"));
    Check([jump.action isEqualToString:@"KeyR"] && ed.sheet == nil, @"editor: the jump button given R");
    [ed showKeys];
    Tap(Labelled(ed.sheet, @"mouse:0"));
    Check([jump.action isEqualToString:@"mouse:0"] && Labelled(ed.inspector, @"Sliding on this button turns the camera"), @"editor: the jump button given the left mouse button");
    [ed showKeys];
    Tap(Labelled(ed.sheet, [@"Its own: " stringByAppendingString:VesperControlName(@"jump")]));
    Check(jump.action == nil && [VesperControlAction(jump) isEqualToString:@"key:4"], @"editor: and its own key again");
    CGRect usual = VesperControlsHotbarRect(screen, scale);
    Drag(ed, CGPointMake(CGRectGetMidX(usual), CGRectGetMidY(usual)), CGPointMake(CGRectGetMidX(usual) + 60, screen.height * 0.6));
    CGRect moved = VesperControlFrame(hot, screen, scale);
    Check(hot.placed && fabs(CGRectGetMidX(moved) - CGRectGetMidX(usual) - 60) < 1 && fabs(CGRectGetMidY(moved) - screen.height * 0.6) < 1 && fabs(moved.size.width - usual.size.width) < 0.5,
          @"editor: the hotbar dragged to a new place, as big as before");
    [ed close:YES];
    Spin(0.4);

    // In play: the game is told the place, a tap there picks a slot, and none where the bar was.
    UIView *game = [[UIView alloc] initWithFrame:host.bounds];
    game.contentScaleFactor = scale; // as the game sets its own view
    gCaptured = YES;
    [host addSubview:game];
    VesperHorizonControls *controls = [[VesperHorizonControls alloc] initWithFrame:game.bounds];
    [game addSubview:controls];
    [controls layoutIfNeeded];
    Check(fabs(gHotbarPlace.origin.x * screen.width - moved.origin.x) < 0.5 && fabs(gHotbarPlace.origin.y * screen.height - moved.origin.y) < 0.5
          && fabs(gHotbarPlace.size.width * screen.width - moved.size.width) < 0.5, @"moved hotbar: the game is told where");
    UIView *shaped = Labelled(controls, VesperControlName(@"jump"));
    Check(fabs(shaped.bounds.size.width / shaped.bounds.size.height - jump.w / jump.h) < 0.01, @"in play: the button has its width and height");
    [gSent removeAllObjects];
    CGFloat cell = moved.size.width / 9;
    Up(controls, Down(controls, CGPointMake(moved.origin.x + cell * 8.5, CGRectGetMidY(moved))));
    Check([gSent.firstObject isEqual:@"key 18 1"], [NSString stringWithFormat:@"moved hotbar: a tap on its last slot picks 9 (%@)", [gSent componentsJoinedByString:@", "]]);
    [gSent removeAllObjects];
    Up(controls, Down(controls, CGPointMake(CGRectGetMidX(usual), CGRectGetMidY(usual))));
    Check(![gSent containsObject:@"key 14 1"], @"moved hotbar: a tap where it was picks no slot");
    Spin(0.2);

    // Key Binds waits for a key: the buttons show over the menu and press theirs once, toggles too.
    VesperControl *esc = [VesperControl kind:@"pause" x:0.5 y:0.1], *run = [VesperControl kind:@"sprint" x:0.8 y:0.3];
    run.toggle = YES;
    VesperControlsSave(@[esc, run], YES);
    [controls performSelector:@selector(loadLayout)];
    [controls layoutIfNeeded];
    Check(gHotbarPlace.size.width == 0, @"no moved hotbar: the game has its own place back");
    gCaptured = NO;
    Spin(0.5);
    UIView *runView = Labelled(controls, VesperControlName(@"sprint")), *escView = Labelled(controls, VesperControlName(@"pause"));
    Check(runView.hidden, @"in a menu: no buttons");
    gKeyWanted = YES;
    Spin(0.5);
    Check(!runView.hidden && escView.hidden, @"Key Binds waits for a key: the buttons show, but not Escape");
    [gSent removeAllObjects];
    Up(controls, Down(controls, runView.center));
    Check([gSent isEqual:(@[@"key 6 1", @"key 6 0"])], [NSString stringWithFormat:@"Key Binds: a toggle presses its key once (%@)", [gSent componentsJoinedByString:@", "]]);
    gKeyWanted = NO;
    Spin(0.5);
    Check(runView.hidden, @"Key Binds has its key: the buttons are gone again");
    gCaptured = YES;
    [game removeFromSuperview];
    VesperControlsSave(nil, YES);
}

static void RunChecks(UIView *host) {
    NSString *path = VesperControlsLayoutPath();
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    CGSize screen = host.bounds.size;
    UIEdgeInsets safe = host.safeAreaInsets;
    printf("screen %.0f x %.0f, safe %.0f %.0f %.0f %.0f\n", screen.width, screen.height, safe.top, safe.left, safe.bottom, safe.right);

    // The default layout: the controls as before the editor.
    NSArray<VesperControl *> *def = VesperControlsDefault(screen, safe, 3);
    NSMutableArray *kinds = [NSMutableArray array];
    for (VesperControl *c in def) [kinds addObject:c.kind];
    Check([kinds isEqual:(@[@"joystick", @"jump", @"sneak", @"perspective", @"chat", @"pause", @"inventory", @"hotbar"])],
          [NSString stringWithFormat:@"default layout has today's controls: %@", [kinds componentsJoinedByString:@","]]);
    Check(Find(def, @"sneak").toggle && !Find(def, @"jump").toggle, @"default sneak toggles, jump holds");
    Check(Find(def, @"joystick").x < 0.3 && Find(def, @"joystick").y > 0.5, @"joystick bottom left");
    Check(Find(def, @"jump").x > 0.8 && Find(def, @"sneak").y > Find(def, @"jump").y, @"jump above sneak, bottom right");
    Check(fabs(Find(def, @"chat").x - 0.5) < 0.001 && Find(def, @"chat").y < 0.2, @"chat top middle");
    CGRect bar = VesperControlsHotbarRect(screen, 3);
    Check(Find(def, @"inventory").x * screen.width > CGRectGetMaxX(bar), @"inventory just right of the hotbar");

    // No file, a broken one, one with odd values.
    Check(VesperControlsLoad() == nil, @"no file: no saved layout");
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [@"{not json" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Check(VesperControlsLoad() == nil, @"broken file: the default");
    [@"{\"version\":1,\"controls\":\"no\"}" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Check(VesperControlsLoad() == nil, @"wrong shape: the default");
    NSString *odd = @"{\"version\":1,\"controls\":[{\"id\":\"a\",\"kind\":\"jump\",\"x\":2,\"y\":-1,\"size\":9,\"opacity\":0},"
                     "{\"id\":\"a\",\"kind\":\"key\",\"x\":0.5,\"y\":0.5,\"key\":\"KeyG\",\"label\":\"GLIDE123\"},"
                     "{\"kind\":\"rocket\",\"x\":0.1,\"y\":0.1},{\"kind\":\"joystick\",\"x\":0.2,\"y\":0.8},{\"kind\":\"joystick\",\"x\":0.3,\"y\":0.8},"
                     "{\"kind\":\"key\",\"x\":0.4,\"y\":0.4,\"key\":\"NoSuchKey\"},{\"kind\":\"jump\",\"x\":0.6,\"y\":0.6,\"toggle\":true}]}";
    [odd writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSArray<VesperControl *> *read = VesperControlsLoad();
    Check(read.count == 4, [NSString stringWithFormat:@"odd file: unknown kind, unknown key and second joystick left out (%lu read)", (unsigned long)read.count]);
    VesperControl *j = read.firstObject;
    Check(j.x == 1 && j.y == 0 && j.size == 2.5 && j.opacity == 0.1, @"odd file: values kept in range");
    Check(![read[1].ident isEqualToString:@"a"], @"odd file: a repeated id gets a new one");
    Check([read[1].key isEqualToString:@"KeyG"] && [read[1].label isEqualToString:@"GLIDE1"], @"key button: key kept, label cut to 6");
    Check([read[2].kind isEqualToString:@"joystick"] && !read[3].toggle, @"jump can't toggle");
    Check(VesperControlCanToggle(@"key") && VesperControlCanToggle(@"sprint") && VesperControlCanToggle(@"attack") && VesperControlCanToggle(@"use") && !VesperControlCanToggle(@"drop"), @"keys, sneak, sprint, attack and use can toggle");
    Check(VesperControlsScreenGestures(), @"no screenGestures in the file: on");
    Check([VesperControlName(@"attack") isEqualToString:@"Attack / break"] && [VesperControlName(@"use") isEqualToString:@"Use / interact"], @"palette names attack and use clearly");

    // Saving and reading back: the same layout, in the shared format.
    VesperControl *k = [VesperControl kind:@"key" x:0.25 y:0.75];
    k.key = @"F3"; k.label = @"dbg"; k.size = 1.35; k.opacity = 0.6;
    VesperControl *sp = [VesperControl kind:@"sprint" x:0.9 y:0.4];
    sp.toggle = YES;
    VesperControlsSave(@[k, sp], YES);
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:nil];
    Check([json[@"version"] isEqual:@1] && [json[@"controls"] count] == 2, @"saved file: version 1, two controls");
    Check([json[@"screenGestures"] isEqual:@YES] && VesperControlsScreenGestures(), @"saved file: screenGestures true");
    VesperControlsSave(@[k, sp], NO);
    Check(!VesperControlsScreenGestures() && VesperControlsLoad().count == 2, @"screenGestures false read back");
    NSDictionary *first = json[@"controls"][0];
    Check([first[@"kind"] isEqual:@"key"] && [first[@"key"] isEqual:@"F3"] && [first[@"label"] isEqual:@"dbg"]
          && [first[@"x"] doubleValue] == 0.25 && [first[@"size"] doubleValue] == 1.35 && [first[@"opacity"] doubleValue] == 0.6
          && [first[@"toggle"] isEqual:@NO] && [first[@"id"] length] > 0, @"saved file: every field of a key button");
    Check(json[@"controls"][1][@"key"] == nil && [json[@"controls"][1][@"toggle"] isEqual:@YES], @"saved file: no key on other kinds, toggle kept");
    NSArray<VesperControl *> *back = VesperControlsLoad();
    Check(back.count == 2 && [back[0].ident isEqualToString:k.ident] && back[1].toggle, @"saved file reads back the same");
    VesperControlsSave(nil, YES);
    Check(![NSFileManager.defaultManager fileExistsAtPath:path], @"saving none deletes the file");

    // The keys.
    BOOL keysOk = YES;
    for (NSString *key in VesperControlKeyNames()) if (VesperControlKeyIndex(key) < 0 || [VesperControlKeyShort(key) isEqualToString:@"?"]) keysOk = NO;
    Check(keysOk && VesperControlKeyNames().count >= 70, [NSString stringWithFormat:@"%lu keys to pick, all known", (unsigned long)VesperControlKeyNames().count]);
    Check(VesperControlKeyIndex(@"KeyW") == 0 && VesperControlKeyIndex(@"KeyC") == 26 && VesperControlKeyIndex(@"CapsLock") == 77, @"key table in lib.rs order");
    NSDictionary *actions = @{@"jump": @"key:4", @"sneak": @"key:5", @"sprint": @"key:6", @"inventory": @"key:7", @"drop": @"key:8",
                              @"pause": @"key:9", @"chat": @"key:20", @"perspective": @"key:21", @"playerlist": @"key:24",
                              @"swap": [NSString stringWithFormat:@"key:%ld", (long)VesperControlKeyIndex(@"KeyF")], @"attack": @"mouse:0", @"use": @"mouse:1"};
    BOOL actOk = YES;
    for (NSString *kind in actions) if (![VesperControlAction([VesperControl kind:kind x:0 y:0]) isEqualToString:actions[kind]]) actOk = NO;
    Check(actOk, @"each button presses its key");

    // The editor: drag, snap, bin, add, reset, save.
    VesperControlsEditor *ed = [[VesperControlsEditor alloc] initWithFrame:host.bounds overGame:NO];
    __block BOOL closed = NO;
    ed.onClose = ^{ closed = YES; };
    [host addSubview:ed];
    [ed layoutIfNeeded];
    Check(ed.isDefault && ed.controls.count == 8, @"editor starts from the default layout");
    VesperControl *jump = Find(ed.controls, @"jump");
    CGPoint from = CGPointMake(jump.x * screen.width, jump.y * screen.height);
    Drag(ed, from, CGPointMake(screen.width / 2 + 5, screen.height * 0.3));
    Check(jump.x == 0.5, [NSString stringWithFormat:@"drag near the middle snaps to it (x %.3f)", jump.x]);
    Check(fabs(jump.y - 0.3) < 0.01 && !ed.isDefault, @"dragged control follows the finger");
    Drag(ed, CGPointMake(screen.width / 2, screen.height * 0.3), CGPointMake(-200, -200));
    Check(jump.x * screen.width >= 31 && jump.y * screen.height >= 31, @"a control stays on the screen");
    Check([ed.selected isEqualToString:jump.ident] && ed.inspector != nil, @"a dragged control is selected, its settings show");
    FakeTouch *t = Down(ed, CGPointMake(screen.width * 0.5, screen.height * 0.82));
    Up(ed, t);
    Check(ed.selected == nil && ed.inspector == nil, @"a tap on nothing drops the selection");
    VesperControl *chat = Find(ed.controls, @"chat");
    CGPoint chatAt = CGPointMake(chat.x * screen.width, chat.y * screen.height);
    t = Down(ed, chatAt);
    for (int i = 1; i <= 10; i++) Move(ed, t, CGPointMake(chatAt.x, chatAt.y + i * 10));
    Check(!ed.trash.hidden && ed.toolbar.hidden, @"while dragging: the bin shows, the toolbar hides");
    Move(ed, t, CGPointMake(CGRectGetMidX(ed.trash.frame), CGRectGetMidY(ed.trash.frame)));
    Check(ed.trash.highlighted, @"over the bin: it lights");
    Up(ed, t);
    Check(Find(ed.controls, @"chat") == nil && ed.controls.count == 7, @"dropped on the bin: removed");
    [ed showPalette];
    Check(ed.sheet != nil, @"Add opens the palette");
    [ed add:@"key"];
    VesperControl *added = ed.controls.lastObject;
    Check([added.kind isEqualToString:@"key"] && [ed.selected isEqualToString:added.ident] && ed.sheet != nil, @"adding a key button opens the key picker");
    [ed add:@"attack"];
    [ed add:@"sprint"];
    Check(ed.controls.count == 10, @"added three");
    [ed close:YES];
    Spin(0.4);
    Check(closed && ed.superview == nil, @"Done closes the editor");
    NSArray<VesperControl *> *saved = VesperControlsLoad();
    Check(saved.count == 10 && Find(saved, @"chat") == nil && Find(saved, @"attack") != nil, @"Done saved the layout");

    VesperControlsEditor *ed2 = [[VesperControlsEditor alloc] initWithFrame:host.bounds overGame:NO];
    [host addSubview:ed2];
    [ed2 layoutIfNeeded];
    Check(!ed2.isDefault && ed2.controls.count == 10, @"editor opens the saved layout");
    [ed2 reset];
    Check(ed2.isDefault && ed2.controls.count == 8, @"Reset: the default layout");
    [ed2 close:NO];
    Spin(0.4);
    Check(VesperControlsLoad().count == 10, @"Cancel leaves the saved layout");

    // Hotbar slot buttons in the file, and share codes.
    VesperControl *slot7 = [VesperControl kind:@"slot" x:0.25 y:0.15];
    slot7.slot = 6;
    VesperControl *keyH = [VesperControl kind:@"key" x:0.5 y:0.5];
    keyH.key = @"KeyH";
    keyH.label = @"home";
    NSArray *shareMe = @[slot7, keyH];
    NSDictionary *slotJson = [NSJSONSerialization JSONObjectWithData:VesperControlsJSON(shareMe, NO, NO) options:0 error:nil];
    Check([slotJson[@"controls"][0][@"slot"] isEqual:@6] && slotJson[@"controls"][1][@"slot"] == nil, @"slot button: its slot saved, only on slot buttons");
    NSArray<VesperControl *> *slotBack = VesperControlsParse([@"{\"controls\":[{\"kind\":\"slot\",\"slot\":4},{\"kind\":\"slot\",\"slot\":42},{\"kind\":\"slot\"}]}" dataUsingEncoding:NSUTF8StringEncoding], NULL);
    Check(slotBack.count == 3 && slotBack[0].slot == 4 && slotBack[1].slot == 8 && slotBack[2].slot == 0, @"slot read back, kept 0 to 8, missing is 0");
    Check([VesperControlAction(slot7) isEqualToString:@"slot:6"] && [VesperControlText(slot7) isEqualToString:@"7"], @"slot button: selects its slot, shows its number");
    NSString *code = VesperControlsShareCode(shareMe, NO);
    printf("SHARE CODE %s\n", code.UTF8String); // for checking Android's decoder against
    BOOL codeGestures = YES;
    NSArray<VesperControl *> *fromCode = VesperControlsParse(VesperControlsDecodeShare(code), &codeGestures);
    Check([code hasPrefix:@"VCL1:"] && fromCode.count == 2 && fromCode[0].slot == 6 && [fromCode[1].label isEqualToString:@"home"] && !codeGestures,
          [NSString stringWithFormat:@"share code reads back the layout (%lu characters)", (unsigned long)code.length]);
    NSString *inMessage = [NSString stringWithFormat:@"try my layout!\n%@\nhave fun", code];
    Check(VesperControlsParse(VesperControlsDecodeShare(inMessage), NULL).count == 2, @"share code found inside a message");
    BOOL tailsOk = YES;
    for (NSString *tail in @[@" enjoy!", @"\nenjoy", @"\na", @"\nab", @"\nabc", @"\r\nabcde fun"])
        if (VesperControlsParse(VesperControlsDecodeShare([code stringByAppendingString:tail]), NULL).count != 2) tailsOk = NO;
    Check(tailsOk, @"share code with words after it, on the same line or the next");
    Check(VesperControlsParse(VesperControlsDecodeShare([[NSString alloc] initWithData:VesperControlsJSON(shareMe, YES, YES) encoding:NSUTF8StringEncoding]), NULL).count == 2,
          @"the file's text pasted works too");
    Check(VesperControlsDecodeShare(@"VCL1:notacode!!") == nil && VesperControlsDecodeShare(@"hello") == nil, @"garbage is no layout");
    VesperControlsEditor *ed3 = [[VesperControlsEditor alloc] initWithFrame:host.bounds overGame:NO];
    [host addSubview:ed3];
    [ed3 layoutIfNeeded];
    Check([ed3 importText:code] && ed3.controls.count == 2 && !ed3.gestures && !ed3.isDefault, @"editor: paste code takes the layout in");
    Check(![ed3 importText:@"nope"] && ed3.controls.count == 2, @"editor: pasting no code changes nothing");
    [host.window.rootViewController dismissViewControllerAnimated:NO completion:nil];
    [ed3 close:NO];
    Spin(0.4);
    Check(VesperControlsLoad().count == 10, @"editor: a pasted layout is kept only with Done");
    ed2 = [[VesperControlsEditor alloc] initWithFrame:host.bounds overGame:NO];
    [host addSubview:ed2];
    [ed2 layoutIfNeeded];
    [ed2 reset];
    [ed2 close:YES];
    Spin(0.4);
    Check(![NSFileManager.defaultManager fileExistsAtPath:path], @"Reset then Done: back to no file (the default)");

    // The controls in play, from a saved layout.
    VesperControl *g = [VesperControl kind:@"key" x:0.2 y:0.3];
    g.key = @"KeyG";
    VesperControl *run = [VesperControl kind:@"sprint" x:0.8 y:0.3];
    run.toggle = YES;
    VesperControl *stick = [VesperControl kind:@"joystick" x:0.2 y:0.7];
    VesperControlsSave(@[g, run, stick], YES); // no hotbar
    UIView *game = [[UIView alloc] initWithFrame:host.bounds];
    [host addSubview:game];
    VesperHorizonControls *controls = [[VesperHorizonControls alloc] initWithFrame:game.bounds];
    [game addSubview:controls];
    [controls layoutIfNeeded];
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.2 * screen.width, 0.3 * screen.height));
    Up(controls, t);
    NSString *gIndex = [NSString stringWithFormat:@"%ld", (long)VesperControlKeyIndex(@"KeyG")];
    Check([gSent isEqual:(@[[NSString stringWithFormat:@"key %@ 1", gIndex], [NSString stringWithFormat:@"key %@ 0", gIndex]])],
          [NSString stringWithFormat:@"key button presses G: %@", [gSent componentsJoinedByString:@", "]]);
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.8 * screen.width, 0.3 * screen.height));
    Up(controls, t);
    Check([gSent isEqual:@[@"key 6 1"]], [NSString stringWithFormat:@"sprint toggle: down and stays (%@)", [gSent componentsJoinedByString:@", "]]);
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.2 * screen.width, 0.7 * screen.height - 30));
    Up(controls, t);
    Check([gSent containsObject:@"key 0 1"] && ![gSent containsObject:@"key 6 0"], @"joystick up: W, and the toggled sprint stays down");
    [gSent removeAllObjects];
    CGRect hb = VesperControlsHotbarRect(screen, controls.window.screen.scale);
    t = Down(controls, CGPointMake(CGRectGetMidX(hb), CGRectGetMidY(hb)));
    Up(controls, t);
    Check(![gSent containsObject:@"key 14 1"], @"no hotbar in the layout: a tap there picks no slot");
    Check([gSent containsObject:@"mouse 1 1"], @"screen gestures on: a tap on the world uses");
    // Voice chat: Talk and Voice show only while the server has it; Talk switches the microphone.
    UIView *talk = nil, *voice = nil;
    for (UIView *v in controls.subviews) {
        if ([v.accessibilityLabel isEqualToString:VesperControlName(@"talk")]) talk = v;
        if ([v.accessibilityLabel isEqualToString:VesperControlName(@"voice")]) voice = v;
    }
    Check(talk.hidden && voice.hidden, @"voice chat: no buttons on a server without it");
    gVoice = 1;
    Spin(0.3);
    [controls layoutIfNeeded];
    Check(!talk.hidden && !voice.hidden, @"voice chat: Talk and Voice show on a server with it");
    BOOL clear = !CGRectIntersectsRect(talk.frame, voice.frame);
    for (UIView *v in controls.subviews) {
        if (v == talk || v == voice || v.hidden) continue;
        clear = clear && !CGRectIntersectsRect(v.frame, talk.frame) && !CGRectIntersectsRect(v.frame, voice.frame);
    }
    Check(clear, @"voice chat: its buttons cover no other");
    [gSent removeAllObjects];
    Up(controls, Down(controls, talk.center));
    Check([gSent isEqual:@[@"talk 1"]] && [[talk valueForKey:@"on"] boolValue], @"voice chat: Talk turns the microphone on");
    gVoice = 3;
    Spin(0.7);
    Check([[talk valueForKey:@"on"] boolValue], @"voice chat: Talk stays lit while the microphone is on");
    [gSent removeAllObjects];
    Up(controls, Down(controls, talk.center));
    Up(controls, Down(controls, voice.center));
    Check([gSent isEqual:(@[@"talk 0", @"voice menu"])], [NSString stringWithFormat:@"voice chat: Talk again is off, Voice opens the menu (%@)", [gSent componentsJoinedByString:@", "]]);
    gVoice = 0;
    Spin(0.7);
    Check(talk.hidden && voice.hidden && ![[talk valueForKey:@"on"] boolValue], @"voice chat: gone with the server");
    [gSent removeAllObjects];
    // A hold on the world breaks, or with food, a shield or a bow in hand uses it until the finger lifts.
    for (int uses = 0; uses < 2; uses++) {
        Spin(0.2);
        [gSent removeAllObjects];
        gHoldUses = uses;
        t = Down(controls, CGPointMake(0.5 * screen.width, 0.4 * screen.height));
        Spin(0.6);
        gHoldUses = !uses; // the last bite eaten: the same button is let go
        Up(controls, t);
        Check([gSent isEqual:(uses ? @[@"mouse 1 1", @"mouse 1 0"] : @[@"mouse 0 1", @"mouse 0 0"])],
              [NSString stringWithFormat:@"hold on the world %@ (%@)", uses ? @"with food in hand: uses it" : @"breaks", [gSent componentsJoinedByString:@", "]]);
    }
    gHoldUses = NO;
    // Attack and Use buttons hold their mouse button while pressed; with screen gestures off a tap does nothing.
    VesperControl *atk = [VesperControl kind:@"attack" x:0.6 y:0.3];
    VesperControl *use = [VesperControl kind:@"use" x:0.6 y:0.6];
    VesperControlsSave(@[atk, use], NO);
    [controls layoutIfNeeded];
    Spin(0.2); // the tap's release from before
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.6 * screen.width, 0.3 * screen.height));
    Spin(0.6);
    Check([gSent isEqual:@[@"mouse 0 1"]], [NSString stringWithFormat:@"attack button: left click held (%@)", [gSent componentsJoinedByString:@", "]]);
    Up(controls, t);
    Check([gSent.lastObject isEqual:@"mouse 0 0"], @"attack button: let go on release");
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.6 * screen.width, 0.6 * screen.height));
    Up(controls, t);
    Check([gSent isEqual:(@[@"mouse 1 1", @"mouse 1 0"])], @"use button: right click");
    [gSent removeAllObjects];
    // Shield up: the thumb on Use slides to turn the view, and a second finger on the world turns it too.
    t = Down(controls, CGPointMake(0.6 * screen.width, 0.6 * screen.height));
    Move(controls, t, CGPointMake(0.6 * screen.width + 30, 0.6 * screen.height + 10));
    Check([gSent isEqual:(@[@"mouse 1 1", @"look"])], [NSString stringWithFormat:@"holding use: sliding the same finger turns the view (%@)", [gSent componentsJoinedByString:@", "]]);
    FakeTouch *t2 = Down(controls, CGPointMake(0.3 * screen.width, 0.4 * screen.height));
    Move(controls, t2, CGPointMake(0.3 * screen.width + 40, 0.4 * screen.height));
    Check([gSent.lastObject isEqual:@"look"] && ![gSent containsObject:@"mouse 1 0"], @"holding use: a second finger turns the view, use stays held");
    Up(controls, t2);
    Up(controls, t);
    Check([gSent.lastObject isEqual:@"mouse 1 0"], @"holding use: let go on release");
    Spin(0.2);
    [gSent removeAllObjects];
    // Hotbar slot buttons: their places go to the game (it draws the items), a tap picks the slot,
    // the selected one lights up, an empty one shows its number.
    VesperControl *sl3 = [VesperControl kind:@"slot" x:0.2 y:0.2];
    sl3.slot = 3;
    VesperControl *sl5 = [VesperControl kind:@"slot" x:0.4 y:0.2];
    sl5.slot = 5;
    gFilled = 1 << 3;
    gSelected = 0;
    VesperControlsSave(@[sl3, sl5], NO);
    [controls layoutIfNeeded];
    Spin(0.3);
    Check(gSlotButtons.count == 2 && [gSlotButtons[0][0] intValue] == 3 && fabs([gSlotButtons[0][1] doubleValue] - 0.2) < 0.001
          && fabs([gSlotButtons[0][3] doubleValue] * screen.width - 56 * VesperControlsUnit()) < 0.5,
          [NSString stringWithFormat:@"slot buttons: sent to the game to draw their items (%@)", gSlotButtons]);
    t = Down(controls, CGPointMake(0.4 * screen.width, 0.2 * screen.height));
    Up(controls, t);
    Check([gSent isEqual:(@[@"key 15 1", @"key 15 0"])], [NSString stringWithFormat:@"slot button: a tap picks slot 6 (%@)", [gSent componentsJoinedByString:@", "]]);
    UIView *slotView = nil;
    for (UIView *v in controls.subviews) if ([v.accessibilityLabel isEqualToString:@"Hotbar slot 6"]) slotView = v;
    Check(slotView && [[slotView valueForKey:@"selected"] boolValue] && [[slotView valueForKey:@"empty"] boolValue], @"slot button: lit once picked, empty shows its number");
    gCaptured = NO;
    Spin(0.3);
    Check(gSlotButtons.count == 0, @"slot buttons: none drawn while a menu is open");
    gCaptured = YES;
    Spin(0.3);
    Check(gSlotButtons.count == 2, @"slot buttons: back when playing again");
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.3 * screen.width, 0.5 * screen.height));
    Up(controls, t);
    t = Down(controls, CGPointMake(0.3 * screen.width, 0.5 * screen.height));
    Spin(0.6);
    Up(controls, t);
    Check(gSent.count == 0, [NSString stringWithFormat:@"screen gestures off: tap and hold on the world send nothing (%@)", [gSent componentsJoinedByString:@", "]]);
    gCaptured = NO; // a menu
    Spin(0.5);
    [controls layoutIfNeeded];
    // Quick move: Shift held while on (shift-click a slot, craft all), let go when the menu closes.
    UIView *quick = nil;
    for (UIView *v in controls.subviews) if ([v.accessibilityLabel isEqualToString:@"Quick move (Shift)"]) quick = v;
    Check(quick && !quick.hidden, @"in a menu: the Shift (quick move) button shows");
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(CGRectGetMidX(quick.frame), CGRectGetMidY(quick.frame)));
    Up(controls, t);
    Check([gSent isEqualToArray:@[@"key 5 1"]], [NSString stringWithFormat:@"Shift button: Shift held after the tap (%@)", [gSent componentsJoinedByString:@", "]]);
    [gSent removeAllObjects];
    gCaptured = YES;
    Spin(0.5);
    Check([gSent containsObject:@"key 5 0"] && quick.hidden, [NSString stringWithFormat:@"Shift button: let go when the menu closes (%@)", [gSent componentsJoinedByString:@", "]]);
    gCaptured = NO;
    Spin(0.5);
    [controls layoutIfNeeded];
    UIView *edit = nil;
    for (UIView *v in controls.subviews) if ([v.accessibilityLabel isEqualToString:@"Edit controls"]) edit = v;
    Check(edit && !edit.hidden, @"in a menu: the edit button shows");
    t = Down(controls, CGPointMake(CGRectGetMidX(edit.frame), CGRectGetMidY(edit.frame)));
    Up(controls, t);
    VesperControlsEditor *inGame = nil;
    for (UIView *v in game.subviews) if ([v isKindOfClass:VesperControlsEditor.class]) inGame = (VesperControlsEditor *)v;
    Check(inGame != nil && controls.hidden, @"the edit button opens the editor over the game");
    [inGame close:NO];
    Spin(0.4);
    Check(!controls.hidden, @"closing it brings the controls back");

    // Studio's free camera flying with the pointer free (Free cam on the top bar or the timeline).
    VesperControl *fstick = [VesperControl kind:@"joystick" x:0.2 y:0.6];
    VesperControl *fjump = [VesperControl kind:@"jump" x:0.85 y:0.45];
    VesperControl *fsneak = [VesperControl kind:@"sneak" x:0.85 y:0.65];
    fsneak.toggle = YES;
    VesperControl *fatk = [VesperControl kind:@"attack" x:0.6 y:0.45];
    VesperControlsSave(@[fstick, fjump, fsneak, fatk], YES);
    [controls performSelector:@selector(loadLayout)];
    gCaptured = NO;
    gStudio = 1;
    gStudioTop = 0.06;
    gStudioBottom = 0.2;
    Spin(0.4);
    [controls layoutIfNeeded];
    UIView *(^Labeled)(NSString *) = ^UIView *(NSString *label) {
        for (UIView *v in controls.subviews) if ([v.accessibilityLabel isEqualToString:label]) return v;
        return nil;
    };
    UIView *flyJump = Labeled(VesperControlName(@"jump")), *flySneak = Labeled(VesperControlName(@"sneak")), *flyAttack = Labeled(VesperControlName(@"attack"));
    UIView *stickBase = [controls valueForKey:@"stickBase"];
    Check(flyJump && !flyJump.hidden && flySneak && !flySneak.hidden && flyAttack && flyAttack.hidden && !stickBase.hidden,
          @"free cam: the stick, jump and sneak show; attack doesn't");
    [gSent removeAllObjects];
    Drag(controls, CGPointMake(0.5 * screen.width, 0.45 * screen.height), CGPointMake(0.56 * screen.width, 0.4 * screen.height));
    Check([gSent containsObject:@"look"] && ![gSent containsObject:@"pointer"] && ![gSent containsObject:@"mouse 0 1"] && ![gSent containsObject:@"mouse 1 1"],
          [NSString stringWithFormat:@"free cam: a drag on the world turns the view (%@)", [gSent componentsJoinedByString:@", "]]);
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.3 * screen.width, 0.03 * screen.height));
    Up(controls, t);
    Spin(0.3);
    Check([gSent containsObject:@"pointer"] && [gSent containsObject:@"mouse 0 1"] && [gSent containsObject:@"mouse 0 0"],
          [NSString stringWithFormat:@"free cam: a tap on Studio's top bar clicks (%@)", [gSent componentsJoinedByString:@", "]]);
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.4 * screen.width, 0.93 * screen.height));
    Up(controls, t);
    Spin(0.3);
    Check([gSent containsObject:@"pointer"] && [gSent containsObject:@"mouse 0 1"], @"free cam: a tap on the timeline clicks");
    [gSent removeAllObjects];
    NSString *shift = [NSString stringWithFormat:@"%ld", (long)VesperControlKeyIndex(@"ShiftLeft")];
    t = Down(controls, flySneak.center);
    Check([gSent isEqual:@[[NSString stringWithFormat:@"key %@ 1", shift]]], @"free cam: sneak flies down while held");
    Up(controls, t);
    Check([gSent.lastObject isEqual:[NSString stringWithFormat:@"key %@ 0", shift]], @"free cam: sneak let go stops (held, not toggled)");
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(stickBase.center.x, stickBase.center.y - 30));
    Up(controls, t);
    Check([gSent containsObject:@"key 0 1"], @"free cam: the stick flies forward");
    gStudio = 3; // a top bar menu open: a tap anywhere clicks
    Spin(0.3);
    [gSent removeAllObjects];
    t = Down(controls, CGPointMake(0.5 * screen.width, 0.45 * screen.height));
    Up(controls, t);
    Spin(0.3);
    Check([gSent containsObject:@"pointer"] && [gSent containsObject:@"mouse 0 1"], @"free cam: with a top bar menu open, a tap picks from it");
    gStudio = 0;
    Spin(0.4);
    Check(flyJump.hidden && stickBase.hidden, @"free cam off: back to the menu's controls");

    // Typing: the chat box at the bottom slides up over the keyboard, and back when it goes.
    CGFloat px = game.contentScaleFactor ?: UIScreen.mainScreen.scale;
    gTextFocused = YES;
    gTextArea[0] = 4 * px; gTextArea[1] = (screen.height - 24) * px; gTextArea[2] = (screen.width - 8) * px; gTextArea[3] = 14 * px;
    CGRect keysIn = CGRectMake(0, screen.height * 0.55, screen.width, screen.height * 0.45);
    CGRect keysOn = host.window ? [host.window convertRect:keysIn toCoordinateSpace:host.window.screen.coordinateSpace] : keysIn;
    [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillChangeFrameNotification object:nil
                                                    userInfo:@{UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:keysOn]}];
    Spin(0.5);
    CGFloat lifted = -game.transform.ty;
    CGFloat want = (screen.height - 24 + 14 + 10) - screen.height * 0.55;
    Check(fabs(lifted - want) < 1.5, [NSString stringWithFormat:@"typing: the box slides up over the keyboard (%.0f, want %.0f)", lifted, want]);
    printf("TYPING LIFT %.0f of %.0f\n", lifted, screen.height);
    // What winit's layout did on a phone: the frame set back to the window's bounds, which moved
    // the slid game back down. It slides up again on its own.
    game.frame = host.bounds;
    Spin(0.7);
    CGFloat onScreen = -(CGRectGetMinY(game.frame) - CGRectGetMinY(host.bounds));
    Check(fabs(onScreen - want) < 1.5, [NSString stringWithFormat:@"typing: still over the keyboard after the frame is set again (%.0f, want %.0f)", onScreen, want]);
    // What UIKit did on an iPad: the frame set again while the game is slid, then Return and the
    // keyboard goes. Read back, that frame looked right, so only the slide came off, and the game
    // sat lower by as much, the top of the screen empty.
    game.frame = host.bounds;
    [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillHideNotification object:nil userInfo:@{}];
    Spin(0.5);
    Check(fabs(game.transform.ty) < 0.5, @"typing: back down when the keyboard goes");
    CGFloat offset = CGRectGetMinY(game.frame) - CGRectGetMinY(host.bounds);
    Check(fabs(offset) < 1 && fabs(game.center.y - CGRectGetMidY(host.bounds)) < 1,
          [NSString stringWithFormat:@"typing: the game fills the screen again after the keyboard goes, not left low (%.0f)", offset]);
    gTextFocused = NO;
    [game removeFromSuperview];
    VesperControlsSave(nil, YES);
    RunShapeChecks(host);

    printf("%s: %d failed\n", gFailed ? "FAILED" : "ALL PASSED", gFailed);
    fflush(stdout);
    exit(gFailed ? 1 : 0);
}

#pragma mark - leaving the app and coming back

@interface SimRoot : UIViewController
@end
@implementation SimRoot
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
@end


// Stand-ins for winit's window and view (the controls find the window by its class name). Each
// layout pass writes down the size the game would be sent: as winit worked it out (the window's
// bounds turned into the screen's space) and as Vesper's winit does now (the bounds as they are).
static NSString *SizesLog(void) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"sizes.log"];
}
static void LogLine(NSString *line) {
    NSString *state = @[@"active", @"inactive", @"background"][UIApplication.sharedApplication.applicationState];
    line = [NSString stringWithFormat:@"%.2f %@ %@\n", CACurrentMediaTime(), state, line];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:SizesLog()];
    if (!h) { [line writeToFile:SizesLog() atomically:NO encoding:NSUTF8StringEncoding error:nil]; return; }
    [h seekToEndOfFile];
    [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

@interface FakeWinitView : UIView
@end
@implementation FakeWinitView
- (void)layoutSubviews {
    [super layoutSubviews];
    UIWindow *w = self.window;
    if (!w) return;
    CGRect bounds = w.bounds;
    CGRect old = [self convertRect:bounds toCoordinateSpace:w.screen.coordinateSpace];
    LogLine([NSString stringWithFormat:@"size old=%.0fx%.0f new=%.0fx%.0f", old.size.width, old.size.height, bounds.size.width, bounds.size.height]);
}
@end

@interface WinitUIWindow : UIWindow
@end
@implementation WinitUIWindow
@end

static UIWindow *gGameWindow;

static void ShowBackgroundTest(UIView *host) {
    [NSFileManager.defaultManager removeItemAtPath:SizesLog() error:nil];
    UIWindowScene *scene = host.window.windowScene;
    gGameWindow = [[WinitUIWindow alloc] initWithWindowScene:scene];
    SimRoot *root = [SimRoot new];
    FakeWinitView *view = [[FakeWinitView alloc] initWithFrame:scene.coordinateSpace.bounds];
    view.backgroundColor = [UIColor colorWithRed:0.47 green:0.65 blue:0.95 alpha:1];
    root.view = view;
    gGameWindow.rootViewController = root;
    [gGameWindow makeKeyAndVisible];
    for (NSNotificationName name in @[UIApplicationDidEnterBackgroundNotification, UIApplicationDidBecomeActiveNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { LogLine(n.name); }];
    }
    [VesperHorizonControls attachWhenReady];
}

#pragma mark - states to see

// A stand-in for the game behind the controls: sky, ground, the hotbar.
static UIView *FakeGame(CGRect frame) {
    UIView *game = [[UIView alloc] initWithFrame:frame];
    game.contentScaleFactor = UIScreen.mainScreen.scale; // as the game sets its own view
    game.backgroundColor = [UIColor colorWithRed:0.47 green:0.65 blue:0.95 alpha:1];
    UIView *ground = [[UIView alloc] initWithFrame:CGRectMake(0, frame.size.height * 0.62, frame.size.width, frame.size.height * 0.38)];
    ground.backgroundColor = [UIColor colorWithRed:0.38 green:0.55 blue:0.25 alpha:1];
    [game addSubview:ground];
    UIView *bar = [[UIView alloc] initWithFrame:VesperControlsHotbarRect(frame.size, UIScreen.mainScreen.scale)];
    bar.layer.contents = (__bridge id)VesperHotbarArt();
    bar.layer.magnificationFilter = kCAFilterNearest;
    [game addSubview:bar];
    return game;
}

static NSArray<VesperControl *> *SampleLayout(void) {
    NSMutableArray *a = [NSMutableArray array];
    VesperControl *c;
    [a addObject:[VesperControl kind:@"joystick" x:0.14 y:0.66]];
    [a addObject:[VesperControl kind:@"jump" x:0.92 y:0.62]];
    c = [VesperControl kind:@"sneak" x:0.92 y:0.84]; [a addObject:c];
    c = [VesperControl kind:@"attack" x:0.80 y:0.50]; c.size = 0.9; [a addObject:c];
    c = [VesperControl kind:@"use" x:0.80 y:0.74]; c.size = 0.9; [a addObject:c];
    c = [VesperControl kind:@"sprint" x:0.30 y:0.80]; c.size = 0.75; c.opacity = 0.7; [a addObject:c];
    c = [VesperControl kind:@"key" x:0.12 y:0.30]; c.key = @"KeyG"; c.label = @"glide"; [a addObject:c];
    c = [VesperControl kind:@"key" x:0.12 y:0.45]; c.key = @"F3"; [a addObject:c];
    [a addObject:[VesperControl kind:@"perspective" x:0.44 y:0.07]];
    [a addObject:[VesperControl kind:@"chat" x:0.5 y:0.07]];
    [a addObject:[VesperControl kind:@"pause" x:0.56 y:0.07]];
    [a addObject:[VesperControl kind:@"playerlist" x:0.94 y:0.07]];
    c = [VesperControl kind:@"swap" x:0.70 y:0.86]; c.size = 0.8; [a addObject:c];
    c = [VesperControl kind:@"drop" x:0.62 y:0.86]; c.size = 0.8; [a addObject:c];
    VesperControl *hot = [VesperControl kind:@"hotbar" x:0.5 y:0.95];
    [a addObject:hot];
    c = [VesperControl kind:@"inventory" x:0.73 y:0.95]; [a addObject:c];
    return a;
}

// Wide and tall buttons, a jump button on another key, the hotbar at the top.
static NSArray<VesperControl *> *ShapedLayout(void) {
    NSMutableArray *a = [SampleLayout() mutableCopy];
    for (VesperControl *c in a) {
        if ([c.kind isEqualToString:@"jump"]) { c.w = 1.8; c.action = @"KeyR"; c.label = @"dash"; }
        if ([c.kind isEqualToString:@"attack"]) c.h = 1.6;
        if ([c.kind isEqualToString:@"hotbar"]) { c.placed = YES; c.x = 0.5; c.y = 0.25; c.size = 1.3; }
    }
    return a;
}

static void Show(UIView *host, NSString *state) {
    NSString *path = VesperControlsLayoutPath();
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    if ([state hasPrefix:@"custom"] || [state hasPrefix:@"play-custom"]) VesperControlsSave(SampleLayout(), YES);
    if ([state hasPrefix:@"shaped"] || [state hasPrefix:@"play-shaped"]) VesperControlsSave(ShapedLayout(), YES);
    if ([state hasPrefix:@"play"]) {
        UIView *game = FakeGame(host.bounds);
        [host addSubview:game];
        gCaptured = ![state containsString:@"menu"];
        gVoice = [state hasSuffix:@"-voice"] ? 3 : 0;
        VesperHorizonControls *controls = [[VesperHorizonControls alloc] initWithFrame:game.bounds];
        [game addSubview:controls];
        if ([state isEqualToString:@"play-menu-editor"] || [state isEqualToString:@"play-menu-shift"]) {
            NSString *tap = [state hasSuffix:@"shift"] ? @"Quick move (Shift)" : @"Edit controls";
            [controls layoutIfNeeded];
            for (UIView *v in controls.subviews) {
                if (![v.accessibilityLabel isEqualToString:tap]) continue;
                FakeTouch *t = Down(controls, CGPointMake(CGRectGetMidX(v.frame), CGRectGetMidY(v.frame)));
                Up(controls, t);
            }
        }
        return;
    }
    VesperControlsEditor *ed = [[VesperControlsEditor alloc] initWithFrame:host.bounds overGame:NO];
    [host addSubview:ed];
    [ed layoutIfNeeded];
    CGSize s = host.bounds.size;
    if ([state hasSuffix:@"-selected"]) {
        for (VesperControl *c in ed.controls) if ([c.kind isEqualToString:[state hasPrefix:@"custom"] ? @"key" : [state hasPrefix:@"shaped"] ? @"jump" : @"sneak"]) { [ed select:c.ident]; break; }
    } else if ([state hasSuffix:@"-palette"]) {
        [ed showPalette];
    } else if ([state hasSuffix:@"-keys"]) {
        for (VesperControl *c in ed.controls) if ([c.kind isEqualToString:@"key"]) { [ed select:c.ident]; break; }
        [ed showKeys];
    } else if ([state hasSuffix:@"-gestures-off"]) {
        // The switch under the toolbar, turned off.
        for (UIView *v in ed.toolbar.subviews) if ([v.accessibilityLabel hasPrefix:@"Tap and hold"]) [(UIControl *)v sendActionsForControlEvents:UIControlEventTouchUpInside];
    } else if ([state hasSuffix:@"-drag"]) {
        // Mid-drag: the jump button pulled near the middle, snapped, the bin showing.
        VesperControl *jump = nil;
        for (VesperControl *c in ed.controls) if ([c.kind isEqualToString:@"jump"]) jump = c;
        CGPoint from = CGPointMake(jump.x * s.width, jump.y * s.height);
        FakeTouch *t = Down(ed, from);
        for (int i = 1; i <= 10; i++) Move(ed, t, CGPointMake(from.x + (s.width / 2 + 4 - from.x) * i / 10, from.y + (s.height * 0.45 - from.y) * i / 10));
    }
}

#pragma mark - the app

@interface SimDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@end


@implementation SimDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    _window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    _window.rootViewController = [SimRoot new];
    _window.backgroundColor = UIColor.blackColor;
    [_window makeKeyAndVisible];
    NSString *state = NSProcessInfo.processInfo.environment[@"VCE_STATE"] ?: @"test";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *root = self.window.rootViewController.view;
        printf("window %.0f x %.0f\n", root.bounds.size.width, root.bounds.size.height);
        if ([state isEqualToString:@"test"]) RunChecks(root);
        else if ([state isEqualToString:@"background"]) ShowBackgroundTest(root);
        else Show(root, state);
    });
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(SimDelegate.class));
    }
}
