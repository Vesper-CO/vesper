#import <UIKit/UIKit.h>

// The touch controls editor: a screen of its own, in landscape, with the controls over a dim game
// (the game itself when opened from a menu in the game, a drawn one from the Java tab). Drag a
// control to move it (it snaps to the middle lines), tap it to change its size and opacity, hold
// or toggle, its key and label, or remove it (or drag it to the bin). Add puts in any control,
// "Tap + hold screen" turns the world's tap to use and hold to break on or off (for people who use
// the Attack and Use buttons), Reset goes back to the default layout, Done saves (VesperControlsLayout) and the game uses it
// at once, Cancel leaves the layout as it was.
@interface VesperControlsEditor : UIView
/// overGame: drawn over the game, which shows through; otherwise over a drawn landscape.
- (instancetype)initWithFrame:(CGRect)frame overGame:(BOOL)overGame;
/// After Done or Cancel, once the editor has removed itself.
@property(nonatomic, copy) void (^onClose)(void);
@end

// The editor as a screen of its own, for the Java tab: full screen, landscape only.
@interface VesperControlsEditorController : UIViewController
@end
