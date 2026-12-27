#import "VesperMouseKeys.h"
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import "VesperControlsLayout.h"

// ios/horizon/vesper-horizon/lib.rs
extern void vesper_horizon_key(unsigned key, bool pressed);
extern void vesper_horizon_mouse_button(unsigned button, bool pressed);
extern void vesper_horizon_look(double dx, double dy);
extern void vesper_horizon_scroll(float lines);
extern bool vesper_horizon_text_focused(void);

static BOOL gStarted, gPlaying, gOff, gLocked;
static CFAbsoluteTime gMouseUsed, gTouched, gClicked;
static __weak UIView *gGame;
static BOOL gKeys[256];   // held keys the game was told of, by HID usage
static BOOL gButtons[3];  // held mouse buttons the game was told of
static dispatch_queue_t gQueue;
static void *kTaken = &kTaken;

// The game runs inside the main run loop, where the main queue may not get a turn (see
// VesperHorizonControls' after:do:), so the handlers run on a queue of their own and pass on here.
static void OnMain(void (^block)(void)) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, block);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

#pragma mark - keys

// The W3C name (VesperControlKeyIndex) of a USB HID usage, which is what a GCKeyCode is.
static NSString *KeyName(long usage) {
    if (usage >= 4 && usage <= 29) return [NSString stringWithFormat:@"Key%c", (char)('A' + usage - 4)];
    if (usage >= 30 && usage <= 39) return [NSString stringWithFormat:@"Digit%ld", (usage - 29) % 10];
    if (usage >= 58 && usage <= 69) return [NSString stringWithFormat:@"F%ld", usage - 57];
    if (usage >= 89 && usage <= 98) return [NSString stringWithFormat:@"Digit%ld", (usage - 88) % 10]; // keypad
    switch (usage) {
        case 40: case 88: return @"Enter";
        case 41: return @"Escape";
        case 42: return @"Backspace";
        case 43: return @"Tab";
        case 44: return @"Space";
        case 45: case 86: return @"Minus";
        case 46: return @"Equal";
        case 47: return @"BracketLeft";
        case 48: return @"BracketRight";
        case 49: case 50: case 100: return @"Backslash";
        case 51: return @"Semicolon";
        case 52: return @"Quote";
        case 53: return @"Backquote";
        case 54: return @"Comma";
        case 55: case 99: return @"Period";
        case 56: case 84: return @"Slash";
        case 57: return @"CapsLock";
        case 73: return @"Insert";
        case 74: return @"Home";
        case 75: return @"PageUp";
        case 76: return @"Delete";
        case 77: return @"End";
        case 78: return @"PageDown";
        case 79: return @"ArrowRight";
        case 80: return @"ArrowLeft";
        case 81: return @"ArrowDown";
        case 82: return @"ArrowUp";
        case 224: case 228: case 227: case 231: return @"ControlLeft"; // Command too: Command-C is Control-C
        case 225: case 229: return @"ShiftLeft";
        case 226: case 230: return @"AltLeft";
    }
    return nil;
}

// Keys iOS's own typing sends while a text box has the focus (winit's insertText and deleteBackward).
static BOOL Types(long usage) {
    return (usage >= 4 && usage <= 40) || usage == 42 || (usage >= 44 && usage <= 56) || (usage >= 84 && usage <= 100);
}

// Another held key that is the same one to the game (left and right Shift).
static BOOL TwinHeld(long usage, NSInteger index) {
    for (long i = 0; i < 256; i++) {
        if (i != usage && gKeys[i] && VesperControlKeyIndex(KeyName(i)) == index) return YES;
    }
    return NO;
}

static void Key(long usage, BOOL pressed) {
    if (usage < 0 || usage > 255) return;
    NSInteger index = VesperControlKeyIndex(KeyName(usage));
    if (index < 0) return;
    if (!pressed) {
        // Only what the game was told is down, whatever has the focus by now.
        if (!gKeys[usage]) return;
        gKeys[usage] = NO;
        if (!TwinHeld(usage, index)) vesper_horizon_key((unsigned)index, false);
        return;
    }
    if (gOff || gKeys[usage]) return;
    BOOL control = gKeys[224] || gKeys[228] || gKeys[227] || gKeys[231];
    if (!gPlaying && vesper_horizon_text_focused() && Types(usage) && !control) return;
    BOOL twin = TwinHeld(usage, index);
    gKeys[usage] = YES;
    if (!twin) vesper_horizon_key((unsigned)index, true);
}

#pragma mark - the mouse

static BOOL Phone(void) { return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone; }

static void Button(unsigned button, BOOL pressed) {
    if (!pressed) {
        if (!gButtons[button]) return;
        gButtons[button] = NO;
        vesper_horizon_mouse_button(button, false);
        return;
    }
    if (gOff) return;
    // An iPhone's pointer is AssistiveTouch's: in a menu its click is a touch, at the place it points.
    if (Phone() && !gPlaying && button == 0) return;
    gClicked = gMouseUsed = CFAbsoluteTimeGetCurrent();
    gButtons[button] = YES;
    vesper_horizon_mouse_button(button, true);
}

// Movement and scrolling since the last turn of the run loop: a mouse reports up to a thousand times a second.
static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static double gDX, gDY, gLines;
static BOOL gQueued;

static void Flush(void) {
    os_unfair_lock_lock(&gLock);
    double dx = gDX, dy = gDY, lines = gLines;
    gDX = gDY = gLines = 0;
    gQueued = NO;
    os_unfair_lock_unlock(&gLock);
    if (gOff) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    // A finger on the screen moves nothing here; a mouse nudged while one is down doesn't take over.
    if (now - gTouched > 0.5) gMouseUsed = now;
    if (gPlaying && (dx || dy)) vesper_horizon_look(dx, dy);
    static double left;
    static CFAbsoluteTime last;
    if (!lines) return;
    // Whole lines, and at least one for a wheel's first notch, however little iOS says it turned.
    if (now - last > 0.25 || left * lines < 0) left = 0;
    BOOL first = now - last > 0.25;
    last = now;
    left += lines;
    double whole = trunc(left);
    if (whole == 0 && first) { whole = lines > 0 ? 1 : -1; left = 0; } else left -= whole;
    if (whole != 0) vesper_horizon_scroll((float)MAX(-4, MIN(4, whole)));
}

static void Moved(double dx, double dy, double lines) {
    os_unfair_lock_lock(&gLock);
    gDX += dx;
    gDY += dy;
    gLines += lines;
    BOOL queue = !gQueued;
    gQueued = YES;
    os_unfair_lock_unlock(&gLock);
    if (queue) OnMain(^{ Flush(); });
}

#pragma mark - connecting

API_AVAILABLE(ios(14.0))
static void TakeMouse(GCMouse *mouse) {
    GCMouseInput *input = mouse.mouseInput;
    if (!input || objc_getAssociatedObject(mouse, kTaken)) return;
    objc_setAssociatedObject(mouse, kTaken, @YES, OBJC_ASSOCIATION_RETAIN);
    mouse.handlerQueue = gQueue;
    // GameController has up positive, the game down.
    input.mouseMovedHandler = ^(GCMouseInput *m, float dx, float dy) { Moved(dx, -dy, 0); };
    input.scroll.valueChangedHandler = ^(GCControllerDirectionPad *pad, float x, float y) { if (y) Moved(0, 0, y); };
    input.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL down) { OnMain(^{ Button(0, down); }); };
    input.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL down) { OnMain(^{ Button(1, down); }); };
    input.middleButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL down) { OnMain(^{ Button(2, down); }); };
}

API_AVAILABLE(ios(14.0))
static void TakeKeyboard(GCKeyboard *keyboard) {
    GCKeyboardInput *input = keyboard.keyboardInput;
    if (!input || objc_getAssociatedObject(keyboard, kTaken)) return;
    objc_setAssociatedObject(keyboard, kTaken, @YES, OBJC_ASSOCIATION_RETAIN);
    keyboard.handlerQueue = gQueue;
    input.keyChangedHandler = ^(GCKeyboardInput *k, GCControllerButtonInput *key, GCKeyCode code, BOOL down) {
        long usage = (long)code;
        OnMain(^{ Key(usage, down); });
    };
}

static void ReleaseAll(void) {
    for (long i = 0; i < 256; i++) if (gKeys[i]) Key(i, NO);
    for (unsigned b = 0; b < 3; b++) Button(b, NO);
}

// iOS asks the window's view controller (winit's) whether to hide the pointer and keep it still.
static BOOL PrefersLocked(id self, SEL _cmd) { return gLocked; }

void VesperMouseKeysStart(void) {
    if (gStarted) return;
    gStarted = YES;
    gQueue = dispatch_queue_create("xyz.playvesper.mousekeys", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) { ReleaseAll(); }];
}

void VesperMouseKeysUpdate(BOOL playing, BOOL off, UIView *game) {
    if (!gStarted) return;
    if (off && !gOff) ReleaseAll();
    gPlaying = playing;
    gOff = off;
    gGame = game;
    if (@available(iOS 14.0, *)) {
        // Looked for each time rather than on their notifications, which come on the main queue.
        for (GCMouse *mouse in GCMouse.mice) TakeMouse(mouse);
        GCKeyboard *keyboard = GCKeyboard.coalescedKeyboard;
        if (keyboard) TakeKeyboard(keyboard);
        // With a keyboard connected a text box always takes its typing (Return lets the on-screen one go).
        if (keyboard && !playing && !off && vesper_horizon_text_focused() && game && !game.isFirstResponder) [game becomeFirstResponder];
        BOOL lock = playing && !off && VesperMouseInUse();
        UIViewController *controller = game.window.rootViewController;
        if (lock != gLocked && controller) {
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                class_addMethod(controller.class, @selector(prefersPointerLocked), (IMP)PrefersLocked, "B@:");
            });
            gLocked = lock;
            [controller setNeedsUpdateOfPrefersPointerLocked];
        }
    }
}

BOOL VesperMouseConnected(void) {
    if (@available(iOS 14.0, *)) return GCMouse.mice.count > 0;
    return NO;
}

BOOL VesperMouseInUse(void) { return gMouseUsed > gTouched && VesperMouseConnected(); }
BOOL VesperMouseJustClicked(void) { return CFAbsoluteTimeGetCurrent() - gClicked < 0.15 || gButtons[0] || gButtons[1]; }
void VesperMouseTouched(void) { gTouched = CFAbsoluteTimeGetCurrent(); }
