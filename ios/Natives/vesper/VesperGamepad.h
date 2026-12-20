#import <Foundation/Foundation.h>

// Game controllers for Vesper Rust: Xbox, PlayStation, Switch Pro and MFi pads, read with Apple's
// GameController and handed to Horizon's own controller support (bindings, the menu cursor, the
// radial menu, button glyphs; ios/horizon/prepare.py, vesper-target). Horizon's own reader has no
// iOS backend, so this is its pad on the iPhone and iPad.
//
// While a controller is what was used last, the touch controls step aside (VesperHorizonControls);
// a touch on the screen brings them back.

// Starts reading controllers (main thread; once is enough, again does nothing).
void VesperGamepadStart(void);
// A controller was used more recently than the screen was touched.
BOOL VesperGamepadInUse(void);
// The screen was touched: the touch controls are back in use.
void VesperGamepadTouched(void);
