#import <UIKit/UIKit.h>

// Voice chat on servers with Simple Voice Chat (ios/horizon/vesper-voice): the microphone's permission, the
// app's sound while it is on, and the keyboard for its menu.

// What the voice chat says (phone.rs).
enum {
    VesperVoiceHere = 1,   // the server has voice chat
    VesperVoiceTalk = 2,   // the microphone is on
    VesperVoiceMic = 4,    // it wants the microphone
    VesperVoiceTyping = 8, // a text box of its menu has the focus
};

extern void vesper_voice_talk(bool on);
extern void vesper_voice_menu(void);

// Called a few times a second while the game runs, on the main thread; the voice chat's state now.
uint32_t VesperVoiceUpdate(UIView *game);
