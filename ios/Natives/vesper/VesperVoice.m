#import "VesperVoice.h"
#import <AVFoundation/AVFoundation.h>

// ios/horizon/vesper-horizon/lib.rs
extern uint32_t vesper_voice_state(void);
extern void vesper_voice_mic(uint8_t answer); // 1 allowed and ready, 2 not allowed, 0 not known
extern bool vesper_horizon_text_focused(void);

// The app's sound before the microphone, given back once the server is left.
static BOOL gRecording;
static AVAudioSessionCategory gCategory;
static AVAudioSessionCategoryOptions gOptions;

static void OpenMicrophone(void) {
    static BOOL asked;
    AVAudioSession *session = AVAudioSession.sharedInstance;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // its successor is iOS 17's
    AVAudioSessionRecordPermission may = session.recordPermission;
    if (may == AVAudioSessionRecordPermissionUndetermined) {
        // iOS asks the player; the answer is read here the next time round.
        if (!asked) [session requestRecordPermission:^(BOOL granted) {}];
        asked = YES;
        return;
    }
#pragma clang diagnostic pop
    if (may != AVAudioSessionRecordPermissionGranted) {
        vesper_voice_mic(2);
        return;
    }
    AVAudioSessionCategory category = session.category;
    AVAudioSessionCategoryOptions options = session.categoryOptions;
    NSError *error = nil;
    // Out of the speaker, not the earpiece, and through Bluetooth headphones at full quality.
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord
                         mode:AVAudioSessionModeDefault
                      options:AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetoothA2DP
                              | AVAudioSessionCategoryOptionMixWithOthers
                        error:&error] ||
        ![session setActive:YES error:&error]) {
        static BOOL said;
        if (!said) NSLog(@"Vesper: the microphone isn't ready: %@", error);
        said = YES;
        return; // tried again the next time round
    }
    gCategory = category;
    gOptions = options;
    gRecording = YES;
    vesper_voice_mic(1);
}

uint32_t VesperVoiceUpdate(UIView *game) {
    uint32_t state = vesper_voice_state();
    if ((state & VesperVoiceMic) && !gRecording) {
        OpenMicrophone();
    } else if (gRecording && !(state & (VesperVoiceHere | VesperVoiceMic))) {
        // Kept until the server is left: each change makes the game's sound skip.
        gRecording = NO;
        vesper_voice_mic(0);
        [AVAudioSession.sharedInstance setCategory:gCategory mode:AVAudioSessionModeDefault options:gOptions error:nil];
    }

    // The keyboard: the game brings it up for its own text boxes, not for a mod's.
    static BOOL typing;
    BOOL types = (state & VesperVoiceTyping) != 0;
    if (types != typing) {
        typing = types;
        if (types) [game becomeFirstResponder];
        else if (!vesper_horizon_text_focused()) [game resignFirstResponder];
    }
    return state;
}
