#import "VesperHorizonControls.h"
#import <QuartzCore/QuartzCore.h>
#import "VesperControlsEditor.h"
#import "VesperHorizonProfiles.h"
#import "VesperHorizonMods.h"
#import "VesperGamepad.h"
#import "VesperMouseKeys.h"
#import "VesperVoice.h"

// ios/horizon/vesper-horizon/lib.rs
extern void vesper_horizon_key(unsigned key, bool pressed);
extern void vesper_horizon_mouse_button(unsigned button, bool pressed);
extern void vesper_horizon_look(double dx, double dy);
extern void vesper_horizon_pointer(double x, double y);
extern void vesper_horizon_scroll(float lines);
extern bool vesper_horizon_captured(void);
extern uint8_t vesper_horizon_target(void);
extern bool vesper_horizon_hold_uses(void);
extern uint16_t vesper_horizon_hotbar(uint8_t *selected);
extern void vesper_horizon_set_slot_buttons(const float *buttons, size_t count);
extern void vesper_horizon_set_hotbar_place(float left, float top, float width);
extern bool vesper_horizon_key_wanted(void);
extern bool vesper_horizon_text_focused(void);
extern bool vesper_horizon_text_area(double *out);
extern uint8_t vesper_horizon_studio(float *out);

// The same order as KEYS in lib.rs.
typedef NS_ENUM(unsigned, VHKey) {
    VHKeyW, VHKeyA, VHKeyS, VHKeyD, VHKeySpace, VHKeyShift, VHKeyCtrl, VHKeyE, VHKeyQ, VHKeyEscape,
    VHKey1, VHKey2, VHKey3, VHKey4, VHKey5, VHKey6, VHKey7, VHKey8, VHKey9,
    VHKeyEnter, VHKeyT, VHKeyF5, VHKeySlash, VHKeyF3, VHKeyTab, VHKeyBackspace, VHKeyC,
};

enum { VHLeft = 0, VHRight = 1 };

typedef NS_ENUM(NSInteger, VHRole) { VHRoleNone, VHRoleStick, VHRoleLook, VHRoleButton, VHRolePoint, VHRoleScroll, VHRoleHotbar, VHRolePinch };

// Sizes at the default control size (1.0), in points; the Controls size setting and each control's
// own size in the layout (VesperControlsLayout) scale them.
static const CGFloat kStickRadius = 62, kKnob = 54, kTop = 32, kLookScale = 2.2, kTapMove = 12;
static const NSTimeInterval kHold = 0.32, kTap = 0.28, kDropHold = 0.45, kDropRepeat = 0.22;

// A touch button in phone Minecraft's style: pixel art, square, bevelled, a dark glyph.
@interface VHButton : UIView
@property(nonatomic) NSString *name;   // which control
@property(nonatomic) NSString *symbol; // its glyph (VesperControlArt), or nil to show text
@property(nonatomic) NSString *text;   // a key button's label
@property(nonatomic) NSString *action; // "key:<n>", "mouse:<n>", "edit"
@property(nonatomic) BOOL menu;   // shown while a menu is open, and only then
@property(nonatomic) BOOL toggle; // stays down until tapped again
@property(nonatomic) BOOL still;  // Attack or Use that leaves the camera alone while a finger slides on it
@property(nonatomic) BOOL on, lit;
@property(nonatomic) CGPoint spot; // its centre as a fraction of the screen (from the layout)
@property(nonatomic) CGFloat side; // its side at size 1, before the size setting
@property(nonatomic) CGFloat scale; // its size in the layout
@property(nonatomic) CGFloat wide, tall; // its width and height in the layout, on top of that
@property(nonatomic) NSInteger slot; // a hotbar slot button's slot (0 to 8), else -1
@property(nonatomic) BOOL selected, empty; // a slot button: its slot is the selected one, holds nothing
- (void)paint;
- (BOOL)binds;
@end

@implementation VHButton

- (instancetype)initWithName:(NSString *)name symbol:(NSString *)symbol {
    if (!(self = [super initWithFrame:CGRectMake(0, 0, 48, 48)])) return nil;
    _name = name;
    _symbol = symbol;
    _scale = _wide = _tall = 1;
    _slot = -1;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = name;
    self.layer.magnificationFilter = kCAFilterNearest; // crisp pixels
    self.layer.contentsGravity = kCAGravityResize;
    [self paint];
    return self;
}

- (void)setSymbol:(NSString *)symbol {
    if ([symbol isEqualToString:_symbol]) return;
    _symbol = symbol;
    [self paint];
}

- (void)setLit:(BOOL)lit {
    if (lit == _lit) return;
    _lit = lit;
    [self paint];
}

- (void)paint {
    [CATransaction begin];
    [CATransaction setDisableActions:YES]; // a press shows at once
    self.layer.contents = (__bridge id)(_slot >= 0 ? VesperSlotArtShaped(_empty ? _text : nil, _selected, _lit, _wide, _tall)
                                                   : VesperControlArtShaped(_symbol, _text, _lit || _on, _wide, _tall));
    [CATransaction commit];
}

// Presses a key, a hotbar slot or a mouse button, which Key Binds can take; not Escape, which unbinds.
- (BOOL)binds {
    if ([_action isEqualToString:[NSString stringWithFormat:@"key:%u", VHKeyEscape]]) return NO;
    return [_action hasPrefix:@"key:"] || [_action hasPrefix:@"slot:"] || [_action hasPrefix:@"mouse:"];
}

@end

@interface VHTouch : NSObject
@property(nonatomic) VHRole role;
@property(nonatomic) CGPoint start, last;
@property(nonatomic) NSTimeInterval began;
@property(nonatomic) BOOL holding; // look touch turned into breaking, or using the item in hand
@property(nonatomic) unsigned holdButton; // the mouse button it holds
@property(nonatomic) BOOL momentary; // a toggle pressed like a plain button
@property(nonatomic) BOOL pressed, releaseOnPress; // a menu click, pressed a frame after the move
@property(nonatomic, weak) VHButton *button;
@property(nonatomic) NSTimer *holdTimer;
@end
@implementation VHTouch
@end

@interface VesperHorizonControls ()
@property(nonatomic) NSMapTable<UITouch *, VHTouch *> *touches;
@property(nonatomic) NSMutableArray<VHButton *> *buttons;
@property(nonatomic) VHButton *back, *edit; // in a menu: back (Esc) and the layout editor, top left
// In a menu, beside them: Shift held while it is on, so a tap on a slot moves the stack straight
// across (shift-click) and a tap on a crafting result crafts all it can. Off again when the menu closes.
@property(nonatomic) VHButton *quick;
// Talk and the voice chat's menu, at the top while the server has voice chat, unless the layout has its own.
@property(nonatomic) VHButton *talk, *voice;
@property(nonatomic) uint32_t voiceState; // VesperVoice.h
@property(nonatomic) CFAbsoluteTime talkTapped;
@property(nonatomic) UIView *stickBase, *stickKnob;
@property(nonatomic) CGPoint stickSpot; // the joystick's centre as a fraction of the screen
@property(nonatomic) CGFloat stickScale; // its size in the layout
@property(nonatomic) VesperControl *hotbar; // the layout's hotbar, or nil: a tap on it picks a slot
@property(nonatomic) BOOL gestures; // a tap on the world uses or hits, a hold breaks (else only Attack and Use do)
@property(nonatomic) BOOL defaultLayout; // no saved layout: placed as before the editor, each layout pass
@property(nonatomic) NSTimeInterval stamp; // the layout file's time when it was read
@property(nonatomic) CFAbsoluteTime stampChecked;
@property(nonatomic) CGRect lastHotbar;
@property(nonatomic) NSMutableSet<NSNumber *> *stickKeys;
@property(nonatomic) BOOL captured, editing;
@property(nonatomic) BOOL keyWanted; // Key Binds waits for a key: the buttons show over the menu, to press one
// Studio's free camera flying with the pointer free: the stick and the fly buttons show, a drag on the
// world turns the view, and taps on Studio's top bar and timeline (fractions of the screen) still click.
@property(nonatomic) BOOL fly, studioMenu;
// A game controller (VesperGamepad) or a mouse (VesperMouseKeys) was used last: the touch controls step
// aside until a touch.
@property(nonatomic) BOOL padInUse;
@property(nonatomic) CGFloat studioTop, studioBottom;
// The on-screen keyboard's frame (screen coordinates), empty while it's away.
@property(nonatomic) CGRect keyboard;
@property(nonatomic) NSTimer *modeTimer;
@property(nonatomic) CGFloat size; // the Controls size setting (iPads a little larger)
@property(nonatomic) CFAbsoluteTime slotPicked; // when a slot button was last tapped
// Pinch to zoom (Vesper Zoom): the fingers' spread when the pinch began, and the zoom steps sent since.
@property(nonatomic) CGFloat pinchFrom;
@property(nonatomic) NSInteger pinchSteps;
@end

// One zoom step per this much change in the fingers' spread (Vesper Zoom zooms 1.25× a step).
static const CGFloat kPinchStep = 1.25;

@implementation VesperHorizonControls

// The screen's refresh rate. The game draws to its Metal layer from winit's drawRect, which nothing
// ties to the screen, so a ProMotion screen (120 Hz) stayed at 60, or wandered between rates and
// paced the game's frames to 40; screen recording holds the screen at 60, which is why it "fixed"
// it. A display link asking for the screen's full rate tells iOS the app wants it (Info.plist's
// CADisableMinimumFrameDurationOnPhone allows it). It does nothing on each frame: the game's own
// frame limit still applies below that. Low Power Mode still caps the screen at 60.
+ (void)vesperFrame:(CADisplayLink *)link {}

+ (void)askForFullFrameRate {
    static CADisplayLink *link;
    if (link) return;
    link = [CADisplayLink displayLinkWithTarget:self selector:@selector(vesperFrame:)];
    NSInteger max = UIScreen.mainScreen.maximumFramesPerSecond;
    if (@available(iOS 15.0, *)) {
        float top = (float)MAX(max, 60);
        link.preferredFrameRateRange = CAFrameRateRangeMake(MIN(60.f, top), top, top);
    } else {
        link.preferredFramesPerSecond = max;
    }
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

+ (void)attachWhenReady {
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        UIView *gameView = [self gameView];
        if (!gameView) return;
        [timer invalidate];
        VesperGamepadStart(); // controllers, for Horizon's own controller support
        VesperMouseKeysStart(); // a real mouse and keyboard
        [self askForFullFrameRate];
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
        // Back from the background: iOS turned the app to portrait for its snapshot, so the game's
        // size is set again once the screen is landscape again.
        for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification, UIApplicationWillEnterForegroundNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
                [VesperHorizonControls refreshGameSize];
            }];
        }
    }];
}

+ (void)refreshGameSize {
    UIView *gameView = [self gameView];
    if (!gameView) return;
    UIWindow *window = gameView.window;
    UIWindowScene *scene = window.windowScene;
    if (@available(iOS 16.0, *)) {
        [window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        [scene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape] errorHandler:nil];
    }
    // A few times while iOS finishes turning: each layout pass sends the game the view's size
    // (winit's layoutSubviews), which is what its picture must be. Run loop timers: they fire in
    // the game's run loop.
    for (NSNumber *delay in @[@0.05, @0.4, @1.2]) {
        [NSTimer scheduledTimerWithTimeInterval:delay.doubleValue repeats:NO block:^(NSTimer *t) {
            UIView *view = [self gameView];
            UIWindow *w = view.window;
            CGRect screen = w.windowScene.coordinateSpace.bounds;
            if (w && !CGRectEqualToRect(w.frame, screen) && screen.size.width > 0) w.frame = screen;
            [view setNeedsLayout];
            [view layoutIfNeeded];
        }];
    }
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

    // The joystick: a pixel ring and its knob.
    _stickBase = [UIView new];
    _stickBase.layer.contents = (__bridge id)VesperStickArt(NO);
    _stickBase.layer.magnificationFilter = kCAFilterNearest;
    _stickBase.userInteractionEnabled = NO;
    [self addSubview:_stickBase];
    _stickKnob = [UIView new];
    _stickKnob.layer.contents = (__bridge id)VesperStickArt(YES);
    _stickKnob.layer.magnificationFilter = kCAFilterNearest;
    _stickKnob.userInteractionEnabled = NO;
    [self addSubview:_stickKnob];

    // In a menu: back, and beside it the button that opens the layout editor.
    _back = [[VHButton alloc] initWithName:@"Back" symbol:@"back"];
    _back.action = [NSString stringWithFormat:@"key:%u", VHKeyEscape];
    _back.menu = YES;
    [self addSubview:_back];
    _edit = [[VHButton alloc] initWithName:@"Edit controls" symbol:@"layout"];
    _edit.action = @"edit";
    _edit.menu = YES;
    [self addSubview:_edit];
    _quick = [[VHButton alloc] initWithName:@"Quick move (Shift)" symbol:@"shift"];
    _quick.action = [NSString stringWithFormat:@"key:%u", VHKeyShift];
    _quick.toggle = YES;
    _quick.menu = YES;
    [self addSubview:_quick];
    _talk = [[VHButton alloc] initWithName:VesperControlName(@"talk") symbol:VesperControlGlyph(@"talk")];
    _talk.action = @"talk:0";
    _voice = [[VHButton alloc] initWithName:VesperControlName(@"voice") symbol:VesperControlGlyph(@"voice")];
    _voice.action = @"voice:0";
    for (VHButton *b in @[_talk, _voice]) {
        b.hidden = YES;
        [self addSubview:b];
    }

    [self addGestureRecognizer:[[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(hovered:)]];

    [self loadLayout];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(layoutChanged) name:VesperControlsLayoutChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardMoved:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardMoved:) name:UIKeyboardWillHideNotification object:nil];

    __weak typeof(self) weak = self;
    _modeTimer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
        [weak refreshMode];
    }];
    [self refreshMode];
    return self;
}

- (void)dealloc {
    [_modeTimer invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

// The layout's controls, from Documents/Horizon/controls-layout.json or the default.
- (void)loadLayout {
    [self releaseAll];
    for (VHButton *b in _buttons) [b removeFromSuperview];
    [_buttons removeAllObjects];
    _size = VesperControlsUnit();
    _stamp = VesperControlsLayoutStamp();
    NSArray<VesperControl *> *saved = VesperControlsLoad();
    _defaultLayout = saved == nil;
    _gestures = VesperControlsScreenGestures();
    NSArray<VesperControl *> *layout = saved ?: VesperControlsDefault(self.bounds.size, self.safeAreaInsets, [self pixelScale]);
    _hotbar = nil;
    _stickBase.hidden = _stickKnob.hidden = YES;
    _stickSpot = CGPointMake(-1, -1);
    for (VesperControl *c in layout) {
        if ([c.kind isEqualToString:@"hotbar"]) { _hotbar = c; continue; }
        if ([c.kind isEqualToString:@"joystick"]) {
            _stickSpot = CGPointMake(c.x, c.y);
            _stickScale = c.size;
            _stickBase.alpha = _stickKnob.alpha = c.opacity;
            continue;
        }
        NSString *action = VesperControlAction(c);
        if (!action.length) continue;
        NSString *glyph = VesperControlShowsText(c) ? @"" : VesperControlGlyph(c.kind);
        VHButton *b = [[VHButton alloc] initWithName:VesperControlName(c.kind) symbol:glyph.length ? glyph : nil];
        if (!glyph.length) {
            b.symbol = nil;
            b.text = VesperControlText(c);
            b.accessibilityLabel = [NSString stringWithFormat:@"Key %@", b.text];
            [b paint];
        }
        if ([c.kind isEqualToString:@"slot"]) {
            b.slot = c.slot;
            b.empty = YES;
            b.accessibilityLabel = [NSString stringWithFormat:@"Hotbar slot %ld", (long)c.slot + 1];
            [b paint];
        }
        b.action = action;
        b.toggle = c.toggle;
        b.still = !c.look;
        b.spot = CGPointMake(c.x, c.y);
        b.side = VesperControlBase(c.kind);
        b.scale = c.size;
        b.wide = c.w;
        b.tall = c.h;
        [b paint];
        b.alpha = c.opacity;
        [_buttons addObject:b];
        [self insertSubview:b belowSubview:_back];
    }
    [self refreshMode];
    [self setNeedsLayout];
}

- (void)layoutChanged {
    if (!_editing) [self loadLayout];
}

- (CGFloat)pixelScale {
    return self.superview.contentScaleFactor ?: UIScreen.mainScreen.scale;
}

- (BOOL)hasStick {
    return _stickSpot.x >= 0;
}

- (CGFloat)stickRadius {
    return kStickRadius * _size * _stickScale;
}

- (void)paint:(VHButton *)b down:(BOOL)down {
    b.lit = down;
    [b paint];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize screen = self.bounds.size;
    if (_defaultLayout) {
        // Placed for this screen each time, as before the editor: follows the safe area and the hotbar.
        NSArray<VesperControl *> *layout = VesperControlsDefault(screen, self.safeAreaInsets, [self pixelScale]);
        NSUInteger i = 0;
        for (VesperControl *c in layout) {
            if ([c.kind isEqualToString:@"joystick"]) { _stickSpot = CGPointMake(c.x, c.y); _stickScale = c.size; continue; }
            if ([c.kind isEqualToString:@"hotbar"]) continue;
            if (i < _buttons.count) { _buttons[i].spot = CGPointMake(c.x, c.y); _buttons[i].scale = c.size; }
            i++;
        }
        _lastHotbar = [self hotbarRect];
    }
    UIEdgeInsets safe = self.safeAreaInsets;
    CGFloat w = screen.width, h = screen.height, u = _size;
    for (VHButton *b in _buttons) {
        CGFloat side = b.side * b.scale * u;
        b.bounds = CGRectMake(0, 0, side * b.wide, side * b.tall);
        b.center = CGPointMake(b.spot.x * w, b.spot.y * h);
    }
    if ([self hasStick]) {
        CGFloat r = [self stickRadius], k = kKnob * u * _stickScale;
        _stickBase.bounds = CGRectMake(0, 0, r * 2, r * 2);
        _stickKnob.bounds = CGRectMake(0, 0, k, k);
        _stickBase.center = CGPointMake(_stickSpot.x * w, _stickSpot.y * h);
        if (![self stickTouch]) _stickKnob.center = _stickBase.center;
    }
    // In a menu: back in the top left corner, clear of the menu's title; the editor beside it.
    CGFloat t = kTop * u, left = MAX(safe.left, 16) + 10, top = MAX(safe.top, 8) + 8;
    _back.frame = CGRectMake(left, top, t, t);
    _edit.frame = CGRectMake(left + t + 6 * u, top, t, t);
    _quick.frame = CGRectMake(left + 2 * (t + 6 * u), top, t, t);
    // Talk and Voice right of the default layout's top row, past any button that's there.
    CGFloat step = t + 4 * u, x = w / 2 + 1.5 * t + 12 * u, end = w - MAX(safe.right, 16) - 10;
    for (VHButton *b in @[_talk, _voice]) {
        CGRect place = CGRectMake(x, top, t, t);
        for (BOOL taken = YES; taken && CGRectGetMaxX(place) + step <= end;) {
            taken = NO;
            for (VHButton *o in _buttons) taken = taken || CGRectIntersectsRect(o.frame, place);
            if (taken) place.origin.x += step;
        }
        b.frame = place;
        x = place.origin.x + step;
    }
    [self sendSlotButtons];
    // Where the player put the hotbar, for the game to draw it there.
    CGRect bar = [self barRect];
    if (_hotbar.placed && w > 0 && h > 0) vesper_horizon_set_hotbar_place(bar.origin.x / w, bar.origin.y / h, bar.size.width / w);
    else vesper_horizon_set_hotbar_place(0, 0, 0);
}

// Where the slot buttons are, for the game to draw their items in them: none while they're hidden.
- (void)sendSlotButtons {
    NSMutableData *data = [NSMutableData data];
    CGSize screen = self.bounds.size;
    size_t n = 0;
    if (_captured && !_editing && !self.hidden && screen.width > 0 && screen.height > 0) {
        for (VHButton *b in _buttons) {
            if (b.slot < 0 || b.hidden) continue;
            float v[5] = {(float)b.slot, (float)(b.center.x / screen.width), (float)(b.center.y / screen.height),
                          (float)(b.bounds.size.width / screen.width), (float)(b.bounds.size.height / screen.height)};
            [data appendBytes:v length:sizeof v];
            n++;
        }
    }
    vesper_horizon_set_slot_buttons(data.bytes, n);
}

// The slot buttons follow the hotbar: lit round the selected slot, their number shown when empty.
- (void)refreshSlots {
    // Just tapped: the game may not have taken the key yet, so the light stays where the tap put it.
    if (CFAbsoluteTimeGetCurrent() - _slotPicked < 0.4) return;
    uint8_t selected = 0;
    uint16_t filled = vesper_horizon_hotbar(&selected);
    for (VHButton *b in _buttons) {
        if (b.slot < 0) continue;
        BOOL sel = b.slot == selected, empty = !((filled >> b.slot) & 1);
        if (sel == b.selected && empty == b.empty) continue;
        b.selected = sel;
        b.empty = empty;
        [b paint];
    }
}

#pragma mark - hotbar

// Where the hotbar is: the player's place for it, else the game's.
- (CGRect)barRect {
    return _hotbar.placed ? VesperControlFrame(_hotbar, self.bounds.size, [self pixelScale]) : [self hotbarRect];
}

// Where the game puts its hotbar, in this view's points.
- (CGRect)hotbarRect {
    return VesperControlsHotbarRect(self.bounds.size, [self pixelScale]);
}

// The slot (0 to 8) under p, or -1. A little above the bar counts too.
- (NSInteger)slotAt:(CGPoint)p {
    if (!_hotbar) return -1;
    CGRect r = [self barRect];
    if (p.x < r.origin.x || p.x >= CGRectGetMaxX(r) || p.y < r.origin.y - 8 || p.y > CGRectGetMaxY(r) + 8) return -1;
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
    float bars[2] = {0, 0};
    uint8_t studio = vesper_horizon_studio(bars);
    BOOL fly = !captured && (studio & 1);
    _studioMenu = (studio & 2) != 0;
    _studioTop = bars[0];
    _studioBottom = bars[1];
    VesperMouseKeysUpdate(captured, _editing || self.window == nil, self.superview);
    _voiceState = VesperVoiceUpdate(self.superview);
    BOOL pad = VesperGamepadInUse() || VesperMouseInUse();
    BOOL wanted = !captured && vesper_horizon_key_wanted();
    BOOL changed = captured != _captured || fly != _fly || pad != _padInUse || wanted != _keyWanted;
    _keyWanted = wanted;
    _captured = captured;
    _fly = fly;
    _padInUse = pad;
    for (VHButton *b in _buttons) b.hidden = pad || !(captured || (fly && [self flies:b]) || (wanted && [b binds]));
    [self refreshVoice];
    _back.hidden = pad || captured;
    _edit.hidden = _quick.hidden = pad || captured || wanted;
    _stickBase.hidden = _stickKnob.hidden = pad || !(captured || fly) || ![self hasStick];
    if (changed) {
        [self releaseAll];
        if (_quick.on) { _quick.on = NO; [self perform:_quick.action down:NO]; [self paint:_quick down:NO]; }
        [self setNeedsLayout];
        [self sendSlotButtons];
    }
    [self refreshSlots];
    [self followKeyboard];
    // The default layout's inventory follows the game's GUI scale.
    if (captured && _defaultLayout && !CGRectEqualToRect([self hotbarRect], _lastHotbar)) [self setNeedsLayout];
    // A layout changed elsewhere (the Files app, a copy from another device): read again.
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - _stampChecked > 2) {
        _stampChecked = now;
        if (VesperControlsLayoutStamp() != _stamp && !_editing) [self loadLayout];
    }
}

// Talk and Voice show while the server has voice chat; Talk is lit while the microphone is on.
- (void)refreshVoice {
    BOOL here = (_voiceState & VesperVoiceHere) != 0, on = (_voiceState & VesperVoiceTalk) != 0;
    BOOL ownTalk = NO, ownVoice = NO;
    // Just tapped: the voice chat may not have heard yet, so the light stays where the tap put it.
    BOOL wait = CFAbsoluteTimeGetCurrent() - _talkTapped < 0.4;
    for (VHButton *b in [_buttons arrayByAddingObject:_talk]) {
        BOOL talk = [b.action isEqualToString:@"talk:0"], voice = [b.action isEqualToString:@"voice:0"];
        if (!talk && !voice) continue;
        if (b != _talk) {
            ownTalk = ownTalk || talk;
            ownVoice = ownVoice || voice;
            if (!here) b.hidden = YES;
        }
        if (talk && b.on != on && !wait) { b.on = on; [b paint]; }
    }
    BOOL show = here && _captured && !_padInUse;
    _talk.hidden = !show || ownTalk;
    _voice.hidden = !show || ownVoice;
}

- (void)tapTalk {
    BOOL on = !_talk.on;
    vesper_voice_talk(on);
    _talkTapped = CFAbsoluteTimeGetCurrent();
    for (VHButton *b in [_buttons arrayByAddingObject:_talk]) {
        if ([b.action isEqualToString:@"talk:0"]) { b.on = on; [b paint]; }
    }
}

// The buttons that fly Studio's free camera: jump up, sneak down, sprint fast (and E and Q, its own keys).
- (BOOL)flies:(VHButton *)b {
    static NSSet<NSString *> *actions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableSet *set = [NSMutableSet set];
        for (NSString *key in @[@"Space", @"ShiftLeft", @"ControlLeft", @"KeyE", @"KeyQ"]) {
            NSInteger i = VesperControlKeyIndex(key);
            if (i >= 0) [set addObject:[NSString stringWithFormat:@"key:%ld", (long)i]];
        }
        actions = set;
    });
    return [actions containsObject:b.action];
}

// On Studio's top bar or timeline (or anywhere while a top bar menu is open): a tap there clicks.
- (BOOL)onStudioBars:(CGPoint)p {
    CGFloat h = self.bounds.size.height;
    return _studioMenu || p.y <= _studioTop * h || (_studioBottom > 0 && p.y >= h - _studioBottom * h);
}

- (void)releaseAll {
    for (UITouch *t in [[_touches keyEnumerator] allObjects]) [self end:t cancelled:YES];
    [_touches removeAllObjects];
    [self setStickKeys:[NSSet set]];
    // Toggled keys (sneak, sprint) go up too: a new layout or a menu starts with nothing held.
    for (VHButton *b in _buttons) {
        if (b.on && ![b.action isEqualToString:@"talk:0"]) { b.on = NO; [self perform:b.action down:NO]; [b paint]; }
    }
}

#pragma mark - the editor

- (void)openEditor {
    UIView *game = self.superview;
    if (!game || _editing) return;
    [self releaseAll];
    _editing = YES;
    self.hidden = YES;
    [self sendSlotButtons];
    VesperControlsEditor *editor = [[VesperControlsEditor alloc] initWithFrame:game.bounds overGame:YES];
    editor.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    __weak typeof(self) weak = self;
    editor.onClose = ^{
        VesperHorizonControls *me = weak;
        if (!me) return;
        me.editing = NO;
        me.hidden = NO;
        [me loadLayout];
    };
    [game addSubview:editor];
}

#pragma mark - input

- (void)key:(unsigned)key down:(BOOL)down { vesper_horizon_key(key, down); }

- (void)perform:(NSString *)action down:(BOOL)down {
    NSArray *parts = [action componentsSeparatedByString:@":"];
    NSString *kind = parts.firstObject;
    int n = [parts.lastObject intValue];
    if ([kind isEqualToString:@"key"]) vesper_horizon_key((unsigned)n, down);
    else if ([kind isEqualToString:@"mouse"]) vesper_horizon_mouse_button((unsigned)n, down);
    else if ([kind isEqualToString:@"talk"]) { if (down) [self tapTalk]; }
    else if ([kind isEqualToString:@"voice"]) { if (down) vesper_voice_menu(); }
    else if ([kind isEqualToString:@"scroll"] && down) vesper_horizon_scroll((float)n);
    else if ([kind isEqualToString:@"slot"] && down) {
        [self selectSlot:n];
        _slotPicked = CFAbsoluteTimeGetCurrent();
        for (VHButton *b in _buttons) if (b.slot >= 0 && b.selected != (b.slot == n)) { b.selected = b.slot == n; [b paint]; }
    }

}

// Pixels of the game view, which share the scale of Horizon's view (this view's superview).
- (void)pointAt:(CGPoint)p {
    CGFloat scale = self.superview.contentScaleFactor ?: UIScreen.mainScreen.scale;
    vesper_horizon_pointer(p.x * scale, p.y * scale);
}

#pragma mark - typing

- (void)keyboardMoved:(NSNotification *)note {
    CGRect frame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    BOOL away = [note.name isEqualToString:UIKeyboardWillHideNotification] || CGRectIsEmpty(frame);
    UIScreen *screen = self.window.screen ?: UIScreen.mainScreen;
    // Gone below the screen counts as away (a hardware keyboard leaves only its bar, or nothing).
    if (!away && CGRectGetMinY(frame) >= CGRectGetMaxY(screen.bounds) - 1) away = YES;
    _keyboard = away ? CGRectZero : frame;
    [self followKeyboard];
}

// What's typed shows above the keyboard: while a text box has focus (chat, a sign, a command, a
// search) and the keyboard would cover it, the game slides up until the box sits just over the
// keyboard, with its caret and the command suggestions. The box's place comes from the game
// (set_ime_cursor_area), as for a tap that brings the keyboard back.
- (void)followKeyboard {
    UIView *game = self.superview;
    if (!game) return;
    CGFloat shift = 0;
    double a[4];
    if (!CGRectIsEmpty(_keyboard) && !_editing && vesper_horizon_text_focused() && vesper_horizon_text_area(a)) {
        CGFloat scale = game.contentScaleFactor ?: UIScreen.mainScreen.scale;
        CGRect box = CGRectMake(a[0] / scale, a[1] / scale, a[2] / scale, a[3] / scale);
        UIWindow *window = game.window;
        CGRect keys = window ? [window convertRect:_keyboard fromCoordinateSpace:window.screen.coordinateSpace] : _keyboard;
        CGFloat over = CGRectGetMaxY(box) + 10 - CGRectGetMinY(keys);
        // No further than keeps the box's top on the screen.
        shift = MAX(0, MIN(over, CGRectGetMinY(box) - 4));
    }
    // Its size and centre, not its frame. A frame set while the game is slid (winit on a layout,
    // prepare.py; UIKit on an iPad as the keyboard comes and goes) moves the centre down by the
    // slide to make up for it. Read back, that frame looked right, so the slide came off on its own
    // and left the game sitting that much lower, the top of the screen empty. The frame is
    // undefined under a transform anyway; the centre and bounds are what's kept, and a game left
    // low that way comes back up too.
    UIView *host = game.superview;
    if (host) {
        CGRect b = host.bounds;
        CGPoint mid = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
        if (fabs(game.bounds.size.width - b.size.width) >= 0.5 || fabs(game.bounds.size.height - b.size.height) >= 0.5)
            game.bounds = CGRectMake(0, 0, b.size.width, b.size.height);
        if (fabs(game.center.x - mid.x) >= 0.5 || fabs(game.center.y - mid.y) >= 0.5) game.center = mid;
    }
    if (fabs(-game.transform.ty - shift) < 1) return;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        game.transform = shift > 0 ? CGAffineTransformMakeTranslation(0, -shift) : CGAffineTransformIdentity;
    } completion:nil];
}

// Return puts the keyboard away (winit, prepare.py) while a search box keeps the focus; a tap in
// the focused box brings it back. The box's place comes from the game (set_ime_cursor_area), a
// little larger, so a finger's tap counts.
- (void)keyboardAgainAt:(CGPoint)p {
    UIView *game = self.superview;
    if (!game || game.isFirstResponder || !vesper_horizon_text_focused()) return;
    if (_voiceState & VesperVoiceTyping) { [game becomeFirstResponder]; return; } // its box's place isn't known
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

// A toggled button (sneak, sprint) holding this key: the joystick doesn't let it go.
- (BOOL)keyHeldByButton:(unsigned)key {
    NSString *action = [NSString stringWithFormat:@"key:%u", key];
    for (VHButton *b in _buttons) if (b.on && [b.action isEqualToString:action]) return YES;
    return NO;
}

- (void)setStickKeys:(NSSet<NSNumber *> *)keys {
    for (NSNumber *k in [_stickKeys copy]) {
        if ([keys containsObject:k]) continue;
        if (![self keyHeldByButton:k.unsignedIntValue]) [self key:k.unsignedIntValue down:NO];
        [_stickKeys removeObject:k];
    }
    for (NSNumber *k in keys) if (![_stickKeys containsObject:k]) { [self key:k.unsignedIntValue down:YES]; [_stickKeys addObject:k]; }
}

- (void)moveStick:(CGPoint)p {
    CGPoint c = _stickBase.center;
    CGFloat radius = [self stickRadius];
    CGFloat dx = p.x - c.x, dy = p.y - c.y;
    // The knob stays inside the square base.
    _stickKnob.center = CGPointMake(c.x + MAX(-radius, MIN(radius, dx)), c.y + MAX(-radius, MIN(radius, dy)));
    CGFloat nx = dx / radius, ny = dy / radius;
    NSMutableSet *keys = [NSMutableSet set];
    if (ny < -0.35) [keys addObject:@(VHKeyW)];
    if (ny > 0.35) [keys addObject:@(VHKeyS)];
    if (nx < -0.35) [keys addObject:@(VHKeyA)];
    if (nx > 0.35) [keys addObject:@(VHKeyD)];
    if (ny < -0.35 && -dy > radius * 1.15) [keys addObject:@(VHKeyCtrl)]; // pushed past the top edge: sprint
    [self setStickKeys:keys];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    BOOL finger = NO;
    for (UITouch *t in touches) if (![self isMouse:t]) finger = YES;
    if (!finger) {
        // The mouse's own click: its buttons come from VesperMouseKeys, here only where it points.
        if (!_captured) [self pointAt:[touches.anyObject locationInView:self]];
        return;
    }
    // Back from a controller or the mouse: the touch controls show again before this touch is placed.
    VesperGamepadTouched();
    VesperMouseTouched();
    if (_padInUse) [self refreshMode];
    for (UITouch *t in touches) {
        if ([self isMouse:t]) continue;
        CGPoint p = [t locationInView:self];
        VHTouch *s = [VHTouch new];
        s.start = s.last = p;
        s.began = t.timestamp;
        [_touches setObject:s forKey:t];

        // The topmost button first: the last placed, then the menu's two.
        NSMutableArray<VHButton *> *order = [[[_buttons reverseObjectEnumerator] allObjects] mutableCopy];
        [order insertObject:_back atIndex:0];
        [order insertObject:_edit atIndex:0];
        [order insertObject:_quick atIndex:0];
        [order addObjectsFromArray:@[_talk, _voice]];
        for (VHButton *b in order) {
            if (b.hidden || !CGRectContainsPoint(CGRectInset(b.frame, -6, -6), p)) continue;
            s.role = VHRoleButton;
            s.button = b;
            s.momentary = _fly || _keyWanted;
            if (b.toggle && !s.momentary) {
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

        if (!_captured && !(_fly && ![self onStudioBars:p])) {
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

        if (!_stickBase.hidden && hypot(p.x - _stickBase.center.x, p.y - _stickBase.center.y) < [self stickRadius] * 1.6 && ![self stickTouch]) {
            s.role = VHRoleStick;
            [self moveStick:p];
            continue;
        }

        // A second finger on the game while Vesper Zoom is on: the two pinch to zoom. The zoom key
        // is held while they do, and the spread turns into scroll steps, as on a keyboard and mouse.
        VHTouch *other = nil;
        for (UITouch *o in _touches) {
            VHTouch *os = [_touches objectForKey:o];
            if (os != s && os.role == VHRoleLook) other = os;
        }
        if (other && [self countRole:VHRolePinch] == 0 && [VesperHorizonMods isOn:@"vesper_zoom"]) {
            [other.holdTimer invalidate];
            if (other.holding) { vesper_horizon_mouse_button(other.holdButton, false); other.holding = NO; }
            other.role = VHRolePinch;
            s.role = VHRolePinch;
            _pinchFrom = MAX(1, hypot(p.x - other.last.x, p.y - other.last.y));
            _pinchSteps = 0;
            vesper_horizon_key(VHKeyC, true);
            continue;
        }

        s.role = VHRoleLook;
        __weak VHTouch *weakTouch = s;
        s.holdTimer = [NSTimer scheduledTimerWithTimeInterval:kHold repeats:NO block:^(NSTimer *timer) {
            VHTouch *ws = weakTouch;
            if (!ws || ws.role != VHRoleLook || !self.gestures || !self.captured || hypot(ws.last.x - ws.start.x, ws.last.y - ws.start.y) > kTapMove) return;
            // Held still: eat, drink, block or draw a bow with such an item in hand, else break.
            ws.holding = YES;
            ws.holdButton = vesper_horizon_hold_uses() ? VHRight : VHLeft;
            vesper_horizon_mouse_button(ws.holdButton, true);
        }];
    }
}

// A mouse's click arriving as a touch: from its pointer on an iPad, or AssistiveTouch's on an iPhone (playing only:
// in a menu that touch is the click).
- (BOOL)isMouse:(UITouch *)t {
    if (!VesperMouseConnected()) return NO;
    if (t.type == UITouchTypeIndirectPointer) return YES;
    return _captured && UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone && VesperMouseJustClicked();
}

// The mouse's pointer in a menu (iPad): the game's pointer goes where it is.
- (void)hovered:(UIHoverGestureRecognizer *)hover {
    if (_captured || _editing) return;
    if (hover.state == UIGestureRecognizerStateBegan || hover.state == UIGestureRecognizerStateChanged) [self pointAt:[hover locationInView:self]];
}

- (NSInteger)countRole:(VHRole)role {
    NSInteger n = 0;
    for (UITouch *t in _touches) if ([_touches objectForKey:t].role == role) n++;
    return n;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        VHTouch *s = [_touches objectForKey:t];
        if (!s) {
            if (!_captured && t.type == UITouchTypeIndirectPointer) [self pointAt:[t locationInView:self]]; // dragging with the mouse
            continue;
        }
        VesperMouseTouched();
        CGPoint p = [t locationInView:self];
        CGPoint prev = s.last;
        s.last = p;
        switch (s.role) {
            case VHRoleStick: [self moveStick:p]; break;
            case VHRoleLook: vesper_horizon_look((p.x - prev.x) * kLookScale, (p.y - prev.y) * kLookScale); break;
            case VHRoleButton:
                // The finger on Attack or Use turns the view as it slides, so a shield held up or a
                // block being broken can be aimed with the same thumb (as on phone Minecraft), unless
                // the layout editor turned that off for the button.
                if (!s.button.still && [s.button.action hasPrefix:@"mouse:"])
                    vesper_horizon_look((p.x - prev.x) * kLookScale, (p.y - prev.y) * kLookScale);
                break;
            case VHRolePinch: [self pinchMoved]; break;
            case VHRolePoint: [self pointAt:p]; break;
            case VHRoleHotbar: {
                CGRect bar = [self barRect];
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

- (void)pinchMoved {
    NSMutableArray<VHTouch *> *two = [NSMutableArray array];
    for (UITouch *o in _touches) {
        VHTouch *os = [_touches objectForKey:o];
        if (os.role == VHRolePinch) [two addObject:os];
    }
    if (two.count != 2) return;
    CGFloat spread = MAX(1, hypot(two[0].last.x - two[1].last.x, two[0].last.y - two[1].last.y));
    // Fingers apart zooms in (scroll up), together zooms out.
    NSInteger steps = (NSInteger)floor(log(spread / _pinchFrom) / log(kPinchStep) + 0.5);
    while (_pinchSteps < steps) { vesper_horizon_scroll(1); _pinchSteps++; }
    while (_pinchSteps > steps) { vesper_horizon_scroll(-1); _pinchSteps--; }
}

- (void)end:(UITouch *)t cancelled:(BOOL)cancelled {
    VHTouch *s = [_touches objectForKey:t];
    if (!s) return;
    [s.holdTimer invalidate];
    switch (s.role) {
        case VHRoleButton:
            if (!s.button.toggle || _fly || s.momentary) [self perform:s.button.action down:NO];
            [self paint:s.button down:NO];
            if ([s.button.action isEqualToString:@"edit"] && !cancelled) {
                [_touches removeObjectForKey:t];
                [self openEditor];
                return;
            }
            break;
        case VHRoleStick:
            [self setStickKeys:[NSSet set]];
            _stickKnob.center = _stickBase.center;
            break;
        case VHRoleLook:
            if (s.holding) {
                vesper_horizon_mouse_button(s.holdButton, false);
            } else if (_gestures && _captured && !cancelled && t.timestamp - s.began < kTap && hypot(s.last.x - s.start.x, s.last.y - s.start.y) <= kTapMove) {
                // A quick tap, as on phone Minecraft: hit a mob, use or place on anything else.
                unsigned button = vesper_horizon_target() == 2 ? VHLeft : VHRight;
                vesper_horizon_mouse_button(button, true);
                [self after:0.05 do:^{ vesper_horizon_mouse_button(button, false); }];
            }
            break;
        case VHRolePinch:
            // One finger up ends the pinch: the zoom key goes up, and the other finger does nothing
            // more until it is lifted (so it can't turn the view or tap).
            vesper_horizon_key(VHKeyC, false);
            for (UITouch *o in _touches) {
                VHTouch *os = [_touches objectForKey:o];
                if (os != s && os.role == VHRolePinch) os.role = VHRoleNone;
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
    for (UITouch *t in touches) {
        if (!_captured && t.type == UITouchTypeIndirectPointer && ![_touches objectForKey:t]) [self keyboardAgainAt:[t locationInView:self]];
        [self end:t cancelled:NO];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) [self end:t cancelled:YES];
}

@end
