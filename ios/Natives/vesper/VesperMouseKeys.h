#import <UIKit/UIKit.h>

// A real mouse and keyboard for Vesper Rust on the iPad and iPhone, read with Apple's GameController
// and sent to Horizon as the desktop's are (VesperHorizonControls has the touch controls).
//
// Playing, the mouse looks around and its buttons hit and use; on an iPad iOS hides its pointer and
// keeps it still (pointer lock). In a menu the pointer points and clicks. Keys press the game's keys,
// except while a text box has the focus: then the letters come through iOS's own typing.
//
// While the mouse is what was used last the touch controls step aside; a touch brings them back.
// An iPhone has a mouse only with AssistiveTouch on, whose clicks in menus arrive as touches.

// Starts reading them (main thread; once is enough, again does nothing).
void VesperMouseKeysStart(void);
// Every so often (VesperHorizonControls' refreshMode): `playing` when the game holds the pointer,
// `off` while Vesper's own page or editor is over the game, `game` the game's view.
void VesperMouseKeysUpdate(BOOL playing, BOOL off, UIView *game);
// The mouse was used more recently than the screen was touched.
BOOL VesperMouseInUse(void);
// A mouse is connected, whose buttons come from here rather than from its pointer's touches.
BOOL VesperMouseConnected(void);
// The mouse clicked just now: a touch at the same moment is AssistiveTouch's for that click.
BOOL VesperMouseJustClicked(void);
// The screen was touched by a finger.
void VesperMouseTouched(void);
