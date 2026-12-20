#import "VesperGamepad.h"
#import <GameController/GameController.h>

// ios/horizon/vesper-horizon/lib.rs
extern void vesper_horizon_pad(uint32_t buttons, float lx, float ly, float rx, float ry, float lt, float rt);
extern void vesper_horizon_pad_connected(bool connected, uint8_t family);

// Horizon's Button bits (horizon-client-input gamepad.rs), by position on the pad: South is Xbox A,
// PlayStation Cross. The triggers go as their analog values, not as bits.
enum {
    VGSouth = 1 << 0, VGEast = 1 << 1, VGWest = 1 << 2, VGNorth = 1 << 3,
    VGLeftBumper = 1 << 4, VGRightBumper = 1 << 5,
    VGSelect = 1 << 8, VGStart = 1 << 9, VGLeftStick = 1 << 10, VGRightStick = 1 << 11,
    VGUp = 1 << 12, VGDown = 1 << 13, VGLeft = 1 << 14, VGRight = 1 << 15,
};

typedef struct { uint32_t buttons; float lx, ly, rx, ry, lt, rt; } VGState;

static BOOL gStarted;
static VGState gLast;
static CFAbsoluteTime gPadUsed, gTouched;

// The button glyphs Horizon shows: 0 unknown, 1 Xbox, 2 PlayStation, 3 Nintendo.
static uint8_t Family(GCController *c) {
    NSString *kind = c.productCategory ?: @"";
    if ([kind containsString:@"Xbox"]) return 1;
    if ([kind containsString:@"DualShock"] || [kind containsString:@"DualSense"]) return 2;
    if ([kind containsString:@"Switch"] || [kind containsString:@"Joy-Con"] || [kind containsString:@"Nintendo"]) return 3;
    if (@available(iOS 14.0, *)) {
        if ([c.extendedGamepad isKindOfClass:GCXboxGamepad.class]) return 1;
        if ([c.extendedGamepad isKindOfClass:GCDualShockGamepad.class]) return 2;
    }
    if (@available(iOS 14.5, *)) {
        if ([c.extendedGamepad isKindOfClass:GCDualSenseGamepad.class]) return 2;
    }
    return 0;
}

// Menu and Options go to the game (pause, the radial menu) rather than to iOS's own gestures on them.
static void TakeButtons(GCController *c) {
    if (@available(iOS 14.0, *)) {
        GCExtendedGamepad *pad = c.extendedGamepad;
        pad.buttonMenu.preferredSystemGestureState = GCSystemGestureStateDisabled;
        pad.buttonOptions.preferredSystemGestureState = GCSystemGestureStateDisabled;
    }
}

static GCController *Current(void) {
    if (@available(iOS 14.0, *)) {
        GCController *c = GCController.current;
        if (c.extendedGamepad) return c;
    }
    for (GCController *c in GCController.controllers) if (c.extendedGamepad) return c;
    return nil;
}

static VGState Read(GCController *c) {
    VGState s = {0};
    GCExtendedGamepad *pad = c.extendedGamepad;
    if (!pad) return s;
    struct { GCControllerButtonInput *input; uint32_t bit; } buttons[] = {
        {pad.buttonA, VGSouth}, {pad.buttonB, VGEast}, {pad.buttonX, VGWest}, {pad.buttonY, VGNorth},
        {pad.leftShoulder, VGLeftBumper}, {pad.rightShoulder, VGRightBumper},
        {pad.buttonOptions, VGSelect}, {pad.buttonMenu, VGStart},
        {pad.leftThumbstickButton, VGLeftStick}, {pad.rightThumbstickButton, VGRightStick},
        {pad.dpad.up, VGUp}, {pad.dpad.down, VGDown}, {pad.dpad.left, VGLeft}, {pad.dpad.right, VGRight},
    };
    for (size_t i = 0; i < sizeof buttons / sizeof *buttons; i++) {
        if (buttons[i].input.isPressed) s.buttons |= buttons[i].bit;
    }
    // GameController's sticks already have up positive, as Horizon's.
    s.lx = pad.leftThumbstick.xAxis.value;
    s.ly = pad.leftThumbstick.yAxis.value;
    s.rx = pad.rightThumbstick.xAxis.value;
    s.ry = pad.rightThumbstick.yAxis.value;
    s.lt = pad.leftTrigger.value;
    s.rt = pad.rightTrigger.value;
    return s;
}

// Moved past a little rest, so a stick that doesn't quite centre doesn't keep the pad "in use".
static BOOL Active(VGState s) {
    const float rest = 0.25f;
    return s.buttons || fabsf(s.lx) > rest || fabsf(s.ly) > rest || fabsf(s.rx) > rest || fabsf(s.ry) > rest ||
           s.lt > rest || s.rt > rest;
}

static void Poll(void) {
    GCController *c = Current();
    VGState s = c ? Read(c) : (VGState){0};
    if (memcmp(&s, &gLast, sizeof s) == 0) return;
    gLast = s;
    if (Active(s)) gPadUsed = CFAbsoluteTimeGetCurrent();
    vesper_horizon_pad(s.buttons, s.lx, s.ly, s.rx, s.ry, s.lt, s.rt);
}

void VesperGamepadStart(void) {
    if (gStarted) return;
    gStarted = YES;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:GCControllerDidConnectNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
        GCController *c = note.object;
        if (!c.extendedGamepad) return; // a Siri Remote or a micro gamepad: not a game controller
        TakeButtons(c);
        vesper_horizon_pad_connected(true, Family(c));
    }];
    [center addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
        GCController *c = note.object;
        if (!c.extendedGamepad) return;
        vesper_horizon_pad_connected(false, 0);
        // The touch controls come back once no controller is left.
        if (!Current()) gPadUsed = 0;
    }];
    // Those already connected when the game starts.
    for (GCController *c in GCController.controllers) {
        if (!c.extendedGamepad) continue;
        TakeButtons(c);
        vesper_horizon_pad_connected(true, Family(c));
    }
    // Read each frame: a run loop timer, so it fires inside the game's run loop (as the touch
    // controls' timers do). Common modes: it keeps reading while something scrolls.
    NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 / 120 repeats:YES block:^(NSTimer *t) { Poll(); }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

BOOL VesperGamepadInUse(void) {
    return gPadUsed > gTouched && Current() != nil;
}

void VesperGamepadTouched(void) {
    gTouched = CFAbsoluteTimeGetCurrent();
}
