#import <UIKit/UIKit.h>

// On-screen controls for Horizon, drawn over its view. They send the keyboard and mouse input a
// desktop sends (ios/horizon/vesper-horizon/lib.rs, through the patched winit):
//   playing (the game holds the pointer): a joystick for W/A/S/D (pushed to the edge: sprint),
//     buttons for jump, sneak (toggle), attack, inventory, drop, hotbar, view, chat and pause;
//     drag anywhere else to look, tap to use or place, hold to break.
//   a menu open: touch to point and click, drag with two fingers to scroll; a back button.
@interface VesperHorizonControls : UIView
// Puts the controls over Horizon's window as soon as it exists.
+ (void)attachWhenReady;
@end
