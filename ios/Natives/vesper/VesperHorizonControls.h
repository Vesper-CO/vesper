#import <UIKit/UIKit.h>

// On-screen controls for Horizon, drawn over its view. They send the keyboard and mouse input a
// desktop sends (ios/horizon/vesper-horizon/lib.rs, through the patched winit):
//   playing (the game holds the pointer): a joystick for W/A/S/D (pushed to the edge: sprint);
//     view, chat and pause at the top in the middle; jump and sneak (toggle) bottom right; tap a
//     hotbar slot to pick it, hold it to drop, "…" beside the hotbar for the inventory; drag
//     anywhere else to look, tap to use, place or hit, hold to break.
//   a menu open: touch to point and click, drag with two fingers to scroll; a back button.
// The size of the touch controls, 0.6 to 1.6 (1 by default), kept in the app's settings: the
// next game start uses it.
double VesperHorizonControlsSize(void);
void VesperHorizonSetControlsSize(double size);

@interface VesperHorizonControls : UIView
// Puts the controls over Horizon's window as soon as it exists.
+ (void)attachWhenReady;
@end
