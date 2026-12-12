#import "VesperHorizonControls.h"
#import "VesperHorizonProfiles.h"

// ios/horizon/vesper-horizon/lib.rs
extern void vesper_horizon_key(unsigned key, bool pressed);
extern void vesper_horizon_mouse_button(unsigned button, bool pressed);
extern void vesper_horizon_look(double dx, double dy);
extern void vesper_horizon_pointer(double x, double y);
extern void vesper_horizon_scroll(float lines);
extern bool vesper_horizon_captured(void);
extern uint8_t vesper_horizon_target(void);
extern bool vesper_horizon_text_focused(void);
extern bool vesper_horizon_text_area(double *out);

// The same order as KEYS in lib.rs.
typedef NS_ENUM(unsigned, VHKey) {
    VHKeyW, VHKeyA, VHKeyS, VHKeyD, VHKeySpace, VHKeyShift, VHKeyCtrl, VHKeyE, VHKeyQ, VHKeyEscape,
    VHKey1, VHKey2, VHKey3, VHKey4, VHKey5, VHKey6, VHKey7, VHKey8, VHKey9,
    VHKeyEnter, VHKeyT, VHKeyF5, VHKeySlash, VHKeyF3, VHKeyTab, VHKeyBackspace,
};

enum { VHLeft = 0, VHRight = 1 };

typedef NS_ENUM(NSInteger, VHRole) { VHRoleNone, VHRoleStick, VHRoleLook, VHRoleButton, VHRolePoint, VHRoleScroll, VHRoleHotbar };

// Sizes at the default control size (1.0), in points; the Controls size setting scales them.
static const CGFloat kStickRadius = 62, kKnob = 54, kAction = 64, kTop = 40, kLookScale = 2.2, kTapMove = 12;
static const NSTimeInterval kHold = 0.32, kTap = 0.28, kDropHold = 0.45, kDropRepeat = 0.22;

static NSString *const kSizeKey = @"VesperControlsSize";

double VesperHorizonControlsSize(void) {
    double v = [NSUserDefaults.standardUserDefaults doubleForKey:kSizeKey];
    return v >= 0.6 && v <= 1.6 ? v : 1.0;
}

void VesperHorizonSetControlsSize(double size) {
    [NSUserDefaults.standardUserDefaults setDouble:MIN(1.6, MAX(0.6, size)) forKey:kSizeKey];
}

// A touch button in the style of phone Minecraft's (square, translucent, a light edge, a white
// glyph), made modern: rounded, a soft glass shading, a bright press.
@interface VHButton : UIView
@property(nonatomic) NSString *name;   // which control
@property(nonatomic) NSString *symbol; // its SF Symbol
@property(nonatomic) NSString *action; // "key:<n>", "mouse:<n>", "scroll:<±1>"
@property(nonatomic) BOOL menu;   // also shown while a menu is open
@property(nonatomic) BOOL toggle; // sneak: stays down until tapped again
@property(nonatomic) BOOL on, lit;
@property(nonatomic) UIImageView *icon;
@property(nonatomic) CAGradientLayer *shade;
@property(nonatomic) CGFloat drawnSide;
- (void)paint;
@end

@implementation VHButton

- (instancetype)initWithName:(NSString *)name symbol:(NSString *)symbol {
    if (!(self = [super initWithFrame:CGRectMake(0, 0, 48, 48)])) return nil;
    _name = name;
    _symbol = symbol;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = name;
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 1.5;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _shade = [CAGradientLayer layer];
    [self.layer addSublayer:_shade];
    _icon = [UIImageView new];
    _icon.contentMode = UIViewContentModeCenter;
    [self addSubview:_icon];
    [self paint];
    return self;
}

- (void)setSymbol:(NSString *)symbol {
    if ([symbol isEqualToString:_symbol]) return;
    _symbol = symbol;
    _drawnSide = 0;
    [self setNeedsLayout];
}

- (void)setLit:(BOOL)lit {
    if (lit == _lit) return;
    _lit = lit;
    [self paint];
}

- (void)paint {
    [CATransaction begin];
    [CATransaction setDisableActions:YES]; // a press shows at once
    BOOL lit = _lit || _on;
    self.backgroundColor = [UIColor colorWithWhite:lit ? 0.92 : 0.08 alpha:lit ? 0.62 : 0.34];
    _shade.colors = @[(id)[UIColor colorWithWhite:1 alpha:lit ? 0.35 : 0.20].CGColor,
                      (id)[UIColor colorWithWhite:1 alpha:lit ? 0.10 : 0.04].CGColor];
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:lit ? 0.95 : 0.42].CGColor;
    _icon.tintColor = lit ? [UIColor colorWithWhite:0.1 alpha:1] : [UIColor colorWithWhite:1 alpha:0.95];
    [CATransaction commit];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _shade.frame = self.bounds;
    self.layer.cornerRadius = side * 0.24;
    [CATransaction commit];
    _icon.frame = self.bounds;
    if (side != _drawnSide) {
        _drawnSide = side;
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:side * 0.4 weight:UIImageSymbolWeightBold];
        _icon.image = [[UIImage systemImageNamed:_symbol withConfiguration:cfg] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
}

@end

@interface VHTouch : NSObject
@property(nonatomic) VHRole role;
@property(nonatomic) CGPoint start, last;
@property(nonatomic) NSTimeInterval began;
@property(nonatomic) BOOL holding; // look touch turned into breaking
@property(nonatomic) BOOL pressed, releaseOnPress; // a menu click, pressed a frame after the move
@property(nonatomic, weak) VHButton *button;
@property(nonatomic) NSTimer *holdTimer;
@end
@implementation VHTouch
@end

@interface VesperHorizonControls ()
@property(nonatomic) NSMapTable<UITouch *, VHTouch *> *touches;
@property(nonatomic) NSMutableArray<VHButton *> *buttons;
@property(nonatomic) UIView *stickBase, *stickKnob;
@property(nonatomic) NSMutableSet<NSNumber *> *stickKeys;
@property(nonatomic) BOOL captured;
@property(nonatomic) NSTimer *modeTimer;
@property(nonatomic) CGFloat size; // the Controls size setting (iPads a little larger)
@end

@implementation VesperHorizonControls

+ (void)attachWhenReady {
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        UIView *gameView = [self gameView];
        if (!gameView) return;
        [timer invalidate];
        // The game's window covers the whole scene and turns it to landscape (its view
        // controller allows landscape only; iOS 16 and later rotate on request).
        UIWindow *window = gameView.window;
        UIWindowScene *scene = window.windowScene;
        if (scene) window.frame = scene.coordinateSpace.bounds;
        if (@available(iOS 16.0, *)) {
            [window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
            UIWindowSceneGeometryPreferencesIOS *landscape =
                [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
            [scene requestGeometryUpdateWithPreferences:landscape errorHandler:nil];
        }
        VesperHorizonControls *controls = [[VesperHorizonControls alloc] initWithFrame:gameView.bounds];
        controls.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [gameView addSubview:controls];
    }];
}

// Horizon's view: the root view of winit's window (class WinitUIWindow).
+ (UIView *)gameView {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if ([NSStringFromClass(window.class) isEqualToString:@"WinitUIWindow"] && window.rootViewController.view) {
                return window.rootViewController.view;
            }
        }
    }
    return nil;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.multipleTouchEnabled = YES;
    self.backgroundColor = UIColor.clearColor;
    _touches = [NSMapTable strongToStrongObjectsMapTable];
    _buttons = [NSMutableArray array];
    _stickKeys = [NSMutableSet set];
    _size = VesperHorizonControlsSize() * (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? 1.2 : 1.0);

    // The joystick: a glass ring and its knob.
    CGFloat r = kStickRadius * _size, k = kKnob * _size;
    _stickBase = [[UIView alloc] initWithFrame:CGRectMake(0, 0, r * 2, r * 2)];
    _stickBase.layer.cornerRadius = r;
    _stickBase.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.30];
    _stickBase.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.40].CGColor;
    _stickBase.layer.borderWidth = 2;
    _stickBase.userInteractionEnabled = NO;
    [self addSubview:_stickBase];
    _stickKnob = [[UIView alloc] initWithFrame:CGRectMake(0, 0, k, k)];
    _stickKnob.layer.cornerRadius = k / 2;
    _stickKnob.backgroundColor = [UIColor colorWithWhite:0.92 alpha:0.50];
    _stickKnob.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.85].CGColor;
    _stickKnob.layer.borderWidth = 2;
    _stickKnob.userInteractionEnabled = NO;
    [self addSubview:_stickKnob];

    // Top, in the middle: three small buttons. Bottom right: jump and sneak, nothing else. The
    // inventory is the "…" beside the hotbar; hold a hotbar slot to drop what's in it; tap the
    // world to use or hit, hold it to break.
    [self button:@"View" symbol:@"camera.rotate.fill" action:[NSString stringWithFormat:@"key:%u", VHKeyF5] menu:NO toggle:NO];
    [self button:@"Chat" symbol:@"bubble.left.fill" action:[NSString stringWithFormat:@"key:%u", VHKeyT] menu:NO toggle:NO];
    [self button:@"Pause" symbol:@"line.horizontal.3" action:[NSString stringWithFormat:@"key:%u", VHKeyEscape] menu:YES toggle:NO];
    [self button:@"Jump" symbol:@"arrow.up.to.line" action:[NSString stringWithFormat:@"key:%u", VHKeySpace] menu:NO toggle:NO];
    [self button:@"Sneak" symbol:@"arrow.down.to.line" action:[NSString stringWithFormat:@"key:%u", VHKeyShift] menu:NO toggle:YES];
    [self button:@"Inventory" symbol:@"ellipsis" action:[NSString stringWithFormat:@"key:%u", VHKeyE] menu:NO toggle:NO];

    __weak typeof(self) weak = self;
    _modeTimer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
        [weak refreshMode];
    }];
    [self refreshMode];
    return self;
}

- (void)dealloc {
    [_modeTimer invalidate];
}

- (void)button:(NSString *)name symbol:(NSString *)symbol action:(NSString *)action menu:(BOOL)menu toggle:(BOOL)toggle {
    VHButton *b = [[VHButton alloc] initWithName:name symbol:symbol];
    b.action = action;
    b.menu = menu;
    b.toggle = toggle;
    [_buttons addObject:b];
    [self addSubview:b];
}

- (void)paint:(VHButton *)b down:(BOOL)down {
    b.lit = down;
    [b paint];
}

- (VHButton *)named:(NSString *)name {
    for (VHButton *b in _buttons) if ([b.name isEqualToString:name]) return b;
    return nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIEdgeInsets safe = self.safeAreaInsets;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, u = _size;
    CGFloat left = MAX(safe.left, 16) + 10, right = w - MAX(safe.right, 16) - 10;
    CGFloat bottom = h - MAX(safe.bottom, 12) - 10, top = MAX(safe.top, 8) + 8;
    CGFloat r = kStickRadius * u;
    _stickBase.center = CGPointMake(left + r + 8 * u, bottom - r - 8 * u);
    if (![self stickTouch]) _stickKnob.center = _stickBase.center;

    // Jump above sneak, in the corner.
    CGFloat a = kAction * u;
    [self named:@"Sneak"].frame = CGRectMake(right - a, bottom - a, a, a);
    [self named:@"Jump"].frame = CGRectMake(right - a, bottom - 2 * a - 10 * u, a, a);

    // Three small buttons side by side at the top, in the middle; in a menu, only the back
    // button, in the top left corner, clear of the menu's title.
    CGFloat t = kTop * u, gap = 8 * u, x = w / 2 - (3 * t + 2 * gap) / 2;
    NSArray *row = @[@"View", @"Chat", @"Pause"];
    for (NSUInteger i = 0; i < row.count; i++) [self named:row[i]].frame = CGRectMake(x + i * (t + gap), top, t, t);
    VHButton *pause = [self named:@"Pause"];
    if (!_captured) pause.frame = CGRectMake(left, top, t, t);
    pause.symbol = _captured ? @"line.horizontal.3" : @"chevron.left";
    pause.accessibilityLabel = _captured ? @"Pause" : @"Back";
    [self placeInventory];
}

// The inventory button is the hotbar's tenth square, just right of it, as on phone Minecraft.
- (void)placeInventory {
    CGRect bar = [self hotbarRect];
    CGFloat slot = bar.size.height, gap = slot / 11;
    CGRect f = CGRectMake(CGRectGetMaxX(bar) + gap, bar.origin.y, slot, slot);
    VHButton *inv = [self named:@"Inventory"];
    if (!CGRectEqualToRect(inv.frame, f)) inv.frame = f;
}

#pragma mark - hotbar

// The GUI scale in the game's options (0: automatic), read again at most every 2 s.
static NSInteger GuiScaleSetting(void) {
    static NSInteger value;
    static CFAbsoluteTime read;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - read < 2) return value;
    read = now;
    value = 0;
    // The profile in use can't change while the game runs: its folder is looked up once.
    static NSString *options;
    if (!options) options = [VesperHorizonGameDir() stringByAppendingPathComponent:@"options.txt"];
    NSString *text = [NSString stringWithContentsOfFile:options encoding:NSUTF8StringEncoding error:nil];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"guiScale:"]) { value = MAX(0, [[line substringFromIndex:9] integerValue]); break; }
    }
    return value;
}

// Where the game draws its hotbar, in this view's points: Minecraft's GUI scale is the largest
// whole number (up to the setting) that keeps the screen at least 320 x 240 GUI pixels, and the
// hotbar is 182 x 22 of them, centred at the bottom.
- (CGRect)hotbarRect {
    CGFloat scale = self.superview.contentScaleFactor ?: UIScreen.mainScreen.scale;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat pw = w * scale, ph = h * scale;
    NSInteger want = GuiScaleSetting(), i = 1;
    while (i != want && i < pw && i < ph && pw / (i + 1) >= 320 && ph / (i + 1) >= 240) i++;
    CGFloat u = i / scale; // points per GUI pixel
    return CGRectMake(floor(w / 2 - 91 * u), h - 22 * u, 182 * u, 22 * u);
}

// The slot (0 to 8) under p, or -1. A little above the bar counts too.
- (NSInteger)slotAt:(CGPoint)p {
    CGRect r = [self hotbarRect];
    if (p.x < r.origin.x || p.x >= CGRectGetMaxX(r) || p.y < r.origin.y - 8) return -1;
    return MIN(8, MAX(0, (NSInteger)floor((p.x - r.origin.x) / (r.size.width / 9))));
}

- (void)selectSlot:(NSInteger)slot {
    if (slot < 0) return;
    [self key:VHKey1 + (unsigned)slot down:YES];
    [self key:VHKey1 + (unsigned)slot down:NO];
}

#pragma mark - mode

- (void)refreshMode {
    BOOL captured = vesper_horizon_captured();
    BOOL changed = captured != _captured;
    _captured = captured;
    for (VHButton *b in _buttons) b.hidden = !(captured || b.menu);
    _stickBase.hidden = _stickKnob.hidden = !captured;
    if (changed) {
        [self releaseAll];
        [self setNeedsLayout];
    }
    if (captured) [self placeInventory]; // follows the game's GUI scale
}

- (void)releaseAll {
    for (UITouch *t in [[_touches keyEnumerator] allObjects]) [self end:t cancelled:YES];
    [_touches removeAllObjects];
    [self setStickKeys:[NSSet set]];
}

#pragma mark - input

- (void)key:(unsigned)key down:(BOOL)down { vesper_horizon_key(key, down); }

- (void)perform:(NSString *)action down:(BOOL)down {
    NSArray *parts = [action componentsSeparatedByString:@":"];
    NSString *kind = parts.firstObject;
    int n = [parts.lastObject intValue];
    if ([kind isEqualToString:@"key"]) vesper_horizon_key((unsigned)n, down);
    else if ([kind isEqualToString:@"mouse"]) vesper_horizon_mouse_button((unsigned)n, down);
    else if ([kind isEqualToString:@"scroll"] && down) vesper_horizon_scroll((float)n);

}

// Pixels of the game view, which share the scale of Horizon's view (this view's superview).
- (void)pointAt:(CGPoint)p {
    CGFloat scale = self.superview.contentScaleFactor ?: UIScreen.mainScreen.scale;
    vesper_horizon_pointer(p.x * scale, p.y * scale);
}

// Return puts the keyboard away (winit, prepare.py) while a search box keeps the focus; a tap in
// the focused box brings it back. The box's place comes from the game (set_ime_cursor_area), a
// little larger, so a finger's tap counts.
- (void)keyboardAgainAt:(CGPoint)p {
    UIView *game = self.superview;
    if (!game || game.isFirstResponder || !vesper_horizon_text_focused()) return;
    double a[4];
    if (!vesper_horizon_text_area(a)) return;
    CGFloat scale = game.contentScaleFactor ?: UIScreen.mainScreen.scale;
    CGRect box = CGRectMake(a[0] / scale, a[1] / scale, a[2] / scale, a[3] / scale);
    // A caret rather than a box: widen it around its middle.
    if (box.size.width < 120) box = CGRectInset(box, (box.size.width - 120) / 2, 0);
    if (box.size.height < 20) box = CGRectInset(box, 0, (box.size.height - 20) / 2);
    if (CGRectContainsPoint(CGRectInset(box, -16, -14), p)) [game becomeFirstResponder];
}

// Run loop timers, not GCD: they fire inside the game's run loop.
- (void)after:(NSTimeInterval)delay do:(void (^)(void))block {
    [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *t) { block(); }];
}

// The game handles the pointer's move and the click in the order of its frames; a click in the
// same instant as the move could land before the button under it lit up, and be missed.
- (void)pressSoon:(VHTouch *)s {
    [self after:0.035 do:^{
        if (s.role != VHRolePoint) return; // became a scroll
        vesper_horizon_mouse_button(VHLeft, true);
        s.pressed = YES;
        if (s.releaseOnPress) [self after:0.05 do:^{ vesper_horizon_mouse_button(VHLeft, false); }];
    }];
}

// Held still on a hotbar slot: drop one of what's in it, then one more every moment while the
// finger stays (the drop key held, as phone Minecraft's long press).
- (void)dropAfterHold:(VHTouch *)s {
    [s.holdTimer invalidate];
    __weak VHTouch *weakTouch = s;
    s.holdTimer = [NSTimer scheduledTimerWithTimeInterval:kDropHold repeats:NO block:^(NSTimer *t) {
        VHTouch *ws = weakTouch;
        if (!ws || ws.role != VHRoleHotbar) return;
        [self key:VHKeyQ down:YES];
        [self key:VHKeyQ down:NO];
        ws.holdTimer = [NSTimer scheduledTimerWithTimeInterval:kDropRepeat repeats:YES block:^(NSTimer *again) {
            VHTouch *ws2 = weakTouch;
            if (!ws2 || ws2.role != VHRoleHotbar) { [again invalidate]; return; }
            [self key:VHKeyQ down:YES];
            [self key:VHKeyQ down:NO];
        }];
    }];
}

- (VHTouch *)stickTouch {
    for (UITouch *t in _touches) if ([_touches objectForKey:t].role == VHRoleStick) return [_touches objectForKey:t];
    return nil;
}

- (void)setStickKeys:(NSSet<NSNumber *> *)keys {
    for (NSNumber *k in [_stickKeys copy]) if (![keys containsObject:k]) { [self key:k.unsignedIntValue down:NO]; [_stickKeys removeObject:k]; }
    for (NSNumber *k in keys) if (![_stickKeys containsObject:k]) { [self key:k.unsignedIntValue down:YES]; [_stickKeys addObject:k]; }
}

- (void)moveStick:(CGPoint)p {
    CGPoint c = _stickBase.center;
    CGFloat radius = kStickRadius * _size;
    CGFloat dx = p.x - c.x, dy = p.y - c.y, len = hypot(dx, dy);
    CGFloat k = len > radius ? radius / len : 1;
    _stickKnob.center = CGPointMake(c.x + dx * k, c.y + dy * k);
    CGFloat nx = dx / radius, ny = dy / radius;
    NSMutableSet *keys = [NSMutableSet set];
    if (ny < -0.35) [keys addObject:@(VHKeyW)];
    if (ny > 0.35) [keys addObject:@(VHKeyS)];
    if (nx < -0.35) [keys addObject:@(VHKeyA)];
    if (nx > 0.35) [keys addObject:@(VHKeyD)];
    if (ny < -0.35 && len > radius * 1.15) [keys addObject:@(VHKeyCtrl)]; // pushed past the edge: sprint
    [self setStickKeys:keys];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        CGPoint p = [t locationInView:self];
        VHTouch *s = [VHTouch new];
        s.start = s.last = p;
        s.began = t.timestamp;
        [_touches setObject:s forKey:t];

        for (VHButton *b in _buttons) {
            if (b.hidden || !CGRectContainsPoint(CGRectInset(b.frame, -6, -6), p)) continue;
            s.role = VHRoleButton;
            s.button = b;
            if (b.toggle) {
                b.on = !b.on;
                [self perform:b.action down:b.on];
            } else {
                [self perform:b.action down:YES];
            }
            [self paint:b down:YES];
            break;
        }
        if (s.role != VHRoleNone) continue;

        // Playing: tap a hotbar slot to hold it, or slide along the bar.
        NSInteger slot = _captured ? [self slotAt:p] : -1;
        if (slot >= 0) {
            s.role = VHRoleHotbar;
            [self selectSlot:slot];
            s.start = CGPointMake(slot, 0);
            [self dropAfterHold:s];
            continue;
        }

        if (!_captured) {
            if ([self countRole:VHRolePoint] + [self countRole:VHRoleScroll] >= 1) {
                // A second finger in a menu: scroll; the first finger's click is let go.
                for (UITouch *o in _touches) {
                    VHTouch *os = [_touches objectForKey:o];
                    if (os.role == VHRolePoint) { vesper_horizon_mouse_button(VHLeft, false); os.role = VHRoleScroll; }
                }
                s.role = VHRoleScroll;
            } else {
                s.role = VHRolePoint;
                [self pointAt:p];
                [self pressSoon:s];
            }
            continue;
        }

        if (!_stickBase.hidden && hypot(p.x - _stickBase.center.x, p.y - _stickBase.center.y) < kStickRadius * _size * 1.6 && ![self stickTouch]) {
            s.role = VHRoleStick;
            [self moveStick:p];
            continue;
        }

        s.role = VHRoleLook;
        __weak VHTouch *weakTouch = s;
        s.holdTimer = [NSTimer scheduledTimerWithTimeInterval:kHold repeats:NO block:^(NSTimer *timer) {
            VHTouch *ws = weakTouch;
            if (!ws || ws.role != VHRoleLook || hypot(ws.last.x - ws.start.x, ws.last.y - ws.start.y) > kTapMove) return;
            ws.holding = YES; // held still: break
            vesper_horizon_mouse_button(VHLeft, true);
        }];
    }
}

- (NSInteger)countRole:(VHRole)role {
    NSInteger n = 0;
    for (UITouch *t in _touches) if ([_touches objectForKey:t].role == role) n++;
    return n;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        VHTouch *s = [_touches objectForKey:t];
        if (!s) continue;
        CGPoint p = [t locationInView:self];
        CGPoint prev = s.last;
        s.last = p;
        switch (s.role) {
            case VHRoleStick: [self moveStick:p]; break;
            case VHRoleLook: vesper_horizon_look((p.x - prev.x) * kLookScale, (p.y - prev.y) * kLookScale); break;
            case VHRolePoint: [self pointAt:p]; break;
            case VHRoleHotbar: {
                CGRect bar = [self hotbarRect];
                NSInteger slot = MIN(8, MAX(0, (NSInteger)floor((p.x - bar.origin.x) / (bar.size.width / 9))));
                if (slot != (NSInteger)s.start.x) {
                    [self selectSlot:slot];
                    s.start = CGPointMake(slot, 0);
                    [self dropAfterHold:s]; // the hold starts again on the new slot
                }
                break;
            }
            case VHRoleScroll: {
                CGFloat dy = p.y - s.start.y;
                if (fabs(dy) >= 24) {
                    vesper_horizon_scroll(dy > 0 ? 1 : -1);
                    s.start = p;
                }
                break;
            }
            default: break;
        }
    }
}

- (void)end:(UITouch *)t cancelled:(BOOL)cancelled {
    VHTouch *s = [_touches objectForKey:t];
    if (!s) return;
    [s.holdTimer invalidate];
    switch (s.role) {
        case VHRoleButton:
            if (!s.button.toggle) [self perform:s.button.action down:NO];
            [self paint:s.button down:NO];
            break;
        case VHRoleStick:
            [self setStickKeys:[NSSet set]];
            _stickKnob.center = _stickBase.center;
            break;
        case VHRoleLook:
            if (s.holding) {
                vesper_horizon_mouse_button(VHLeft, false);
            } else if (!cancelled && t.timestamp - s.began < kTap && hypot(s.last.x - s.start.x, s.last.y - s.start.y) <= kTapMove) {
                // A quick tap, as on phone Minecraft: hit a mob, use or place on anything else.
                unsigned button = vesper_horizon_target() == 2 ? VHLeft : VHRight;
                vesper_horizon_mouse_button(button, true);
                [self after:0.05 do:^{ vesper_horizon_mouse_button(button, false); }];
            }
            break;
        case VHRolePoint:
            if (s.pressed) vesper_horizon_mouse_button(VHLeft, false);
            else s.releaseOnPress = YES; // still waiting for its press: click then let go
            if (!cancelled) [self keyboardAgainAt:s.last];
            break;
        default: break;
    }
    [_touches removeObjectForKey:t];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) [self end:t cancelled:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) [self end:t cancelled:YES];
}

@end
