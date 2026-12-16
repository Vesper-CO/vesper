#import <UIKit/UIKit.h>
#import "VesperControlsLayout.h"

// On-screen controls for Horizon, drawn over its view. They send the keyboard and mouse input a
// desktop sends (ios/horizon/vesper-horizon/lib.rs, through the patched winit):
//   playing (the game holds the pointer): the controls of the layout (VesperControlsLayout.h; by
//     default a joystick for W/A/S/D, pushed to the edge: sprint; view, chat and pause at the top
//     in the middle; jump and sneak (toggle) bottom right; "…" beside the hotbar for the
//     inventory); tap a hotbar slot to pick it, hold it to drop; drag anywhere else to look, tap
//     to use, place or hit, hold to break.
//   a menu open: touch to point and click, drag with two fingers to scroll; a back button and,
//     beside it, one that opens the layout editor (VesperControlsEditor) over the game.
// The Touch controls size setting and the layout apply at once.

@interface VesperHorizonControls : UIView
// Puts the controls over Horizon's window as soon as it exists.
+ (void)attachWhenReady;
// Sets the game's size again from its view: done by itself each time the app comes back to the
// front (iOS turns a backgrounded app to portrait for its snapshot, and the game could keep that).
+ (void)refreshGameSize;
@end
