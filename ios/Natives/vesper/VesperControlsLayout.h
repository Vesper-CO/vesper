#import <UIKit/UIKit.h>

// The touch controls' layout, which the editor (VesperControlsEditor) changes. The same file and
// format as Vesper on Android, so a layout can be copied between the two:
//   Documents/Horizon/controls-layout.json
//   {"version":1,"controls":[{"id","kind","x","y","size","opacity","toggle","look","key","label","slot"}]}
// x and y are the control's centre as a fraction of the screen's width and height; size multiplies
// the control's own size (and the Touch controls size setting); opacity 0.1 to 1; toggle (sneak,
// sprint, attack, use, a key button) keeps it down until tapped again; key and label only for kind "key", key a W3C
// KeyboardEvent.code name ("KeyF", "Digit0", "F3", "Space"...); look only for a mouse button (attack, use; true when
// missing): a finger sliding on it turns the camera. Without the
// hotbar a tap on it is a tap on the world.
// Kind "slot" is a hotbar slot button: "slot" 0 to 8 (missing: 0); the game draws that slot's item in
// it, with its count and durability, and a tap selects the slot.
// Later additions, all optional, the same on Android: "w" and "h", a button's width and height on top of
// size (1 when missing); "action", what it presses instead of its kind's own (a W3C code name, or mouse:0
// left, mouse:1 right, mouse:2 middle), with a label then too; "placed", the hotbar only: true when the
// player put it at x, y and size (the game draws it there), else it is where the game always has it.
// A missing or broken file is the default layout: the controls as they were before the editor.
// Top level, "screenGestures" (true when missing): a tap on the world uses or hits, a hold breaks;
// false leaves that to the Attack and Use buttons, and a touch on the world only looks around.

/// Posted on the main thread after the layout or the size setting changed.
extern NSString *const VesperControlsLayoutChanged;

@interface VesperControl : NSObject <NSCopying>
@property(nonatomic, copy) NSString *ident, *kind;
@property(nonatomic, copy) NSString *key, *label; // kind "key" only
@property(nonatomic) CGFloat x, y, size, opacity;
@property(nonatomic) CGFloat w, h; // width and height on top of size
@property(nonatomic, copy) NSString *action; // pressed instead of the kind's own, or nil
@property(nonatomic) BOOL placed; // the hotbar only
@property(nonatomic) BOOL toggle;
@property(nonatomic) BOOL look; // attack and use only: sliding on it turns the camera
@property(nonatomic) NSInteger slot; // kind "slot" only: 0 to 8
+ (instancetype)kind:(NSString *)kind x:(CGFloat)x y:(CGFloat)y;
@end

/// Every kind, in the editor's Add order.
NSArray<NSString *> *VesperControlKinds(void);
NSString *VesperControlName(NSString *kind);
/// Its glyph in VesperControlArt ("" for a key button, which shows its label).
NSString *VesperControlGlyph(NSString *kind);
BOOL VesperControlCanToggle(NSString *kind);
/// The joystick and the hotbar: one of each at most.
BOOL VesperControlSingle(NSString *kind);
/// Its side in points at size 1 before the size setting (the joystick: its base's width).
CGFloat VesperControlBase(NSString *kind);
/// What it presses: "key:<n>" (lib.rs KEYS), "mouse:<n>", "slot:<n>", or "" (the joystick, the hotbar).
NSString *VesperControlAction(VesperControl *c);
/// Whether what it presses can be chosen: every key and mouse button.
BOOL VesperControlAssignable(VesperControl *c);
/// Whether it presses something else than its kind does.
BOOL VesperControlAssigned(VesperControl *c);
/// What its kind presses itself: a W3C code name or "mouse:<n>"; nil for a key button and the rest.
NSString *VesperControlOwnKey(NSString *kind);
/// Whether it can be a toggle, and whether sliding on it can turn the camera (it presses a mouse button).
BOOL VesperControlToggles(VesperControl *c);
BOOL VesperControlLooks(VesperControl *c);
/// Shown as text: a key button, or one that presses something else than its picture says.
BOOL VesperControlShowsText(VesperControl *c);
/// Whether its width and height can differ (the joystick and the hotbar keep their shape).
BOOL VesperControlStretches(VesperControl *c);
/// How far they go.
extern const CGFloat VesperControlMinStretch, VesperControlMaxStretch;
/// Where it is on a screen this size (points, at this many pixels a point).
CGRect VesperControlFrame(VesperControl *c, CGSize screen, CGFloat scale);
/// The text on a key button: its label, or the key's short name; on a slot button its number.
NSString *VesperControlText(VesperControl *c);

/// The keys a custom button can press, W3C code names, in the editor's order.
NSArray<NSString *> *VesperControlKeyNames(void);
/// The mouse buttons one can press: "mouse:0" left, "mouse:1" right, "mouse:2" middle.
NSArray<NSString *> *VesperControlMouseNames(void);
/// The key's index in lib.rs KEYS, or -1.
NSInteger VesperControlKeyIndex(NSString *name);
/// A short name that fits a button: "F", "F3", "SPC", "UP".
NSString *VesperControlKeyShort(NSString *name);

/// The Touch controls size setting, 0.6 to 1.6, and the points per point of control it gives
/// (a little larger on an iPad).
double VesperHorizonControlsSize(void);
void VesperHorizonSetControlsSize(double size);
CGFloat VesperControlsUnit(void);

/// Where the game draws its hotbar on a screen this size (points, at this many pixels a point).
CGRect VesperControlsHotbarRect(CGSize screen, CGFloat scale);

NSString *VesperControlsLayoutPath(void);
/// The saved layout, or nil (none, or it can't be read).
NSArray<VesperControl *> *VesperControlsLoad(void);
/// A layout from a file's bytes (as VesperControlsLoad reads it), or nil; its screenGestures too.
NSArray<VesperControl *> *VesperControlsParse(NSData *data, BOOL *screenGestures);
/// The file's bytes for a layout.
NSData *VesperControlsJSON(NSArray<VesperControl *> *controls, BOOL screenGestures, BOOL pretty);
/// A layout as a code to share: "VCL1:" and the file (without spaces) zlib-compressed, in URL-safe
/// base64 without padding. The same on Android, so a code copied on one works on the other.
NSString *VesperControlsShareCode(NSArray<VesperControl *> *controls, BOOL screenGestures);
/// The file's bytes from a share code (found anywhere in the text, as in a pasted message), or from
/// the file's own text pasted; nil if it is neither.
NSData *VesperControlsDecodeShare(NSString *text);
/// The file's "screenGestures": tap and hold the screen to use and attack (YES without a file).
BOOL VesperControlsScreenGestures(void);
/// Saves a layout; nil deletes the file, so the default is used (screen gestures on). Posts
/// VesperControlsLayoutChanged.
BOOL VesperControlsSave(NSArray<VesperControl *> *controls, BOOL screenGestures);
/// The controls as they were before the editor, for a screen this size.
NSArray<VesperControl *> *VesperControlsDefault(CGSize screen, UIEdgeInsets safe, CGFloat scale);
/// The file's modification time (0 if there is none), to see a change made elsewhere.
NSTimeInterval VesperControlsLayoutStamp(void);

/// The art, pixels drawn 1:1 to be scaled up without smoothing: a 16 x 16 button with a glyph, or
/// with text (up to 6 characters, in two lines past 3) when glyph is nil; the joystick's base and knob.
CGImageRef VesperControlArt(NSString *glyph, NSString *text, BOOL lit);
CGImageRef VesperStickArt(BOOL knob);
/// The same for a button of another shape (its width and height in any unit): more pixels on its longer
/// side, so its edges and glyph aren't stretched.
CGImageRef VesperControlArtShaped(NSString *glyph, NSString *text, BOOL lit, CGFloat w, CGFloat h);
CGImageRef VesperSlotArtShaped(NSString *number, BOOL selected, BOOL lit, CGFloat w, CGFloat h);
/// A hotbar slot button: a frame round a nearly clear middle where the game draws the item; white
/// when its slot is selected, and the slot's number (1 to 9) in it when number isn't nil.
CGImageRef VesperSlotArt(NSString *number, BOOL selected, BOOL lit);
/// The hotbar the editor shows: 182 x 22 pixels, nine empty slots.
CGImageRef VesperHotbarArt(void);
/// Text in Vesper's 3 x 5 pixel font, one pixel a font pixel (upper case).
UIImage *VesperPixelText(NSString *text, UIColor *color);
