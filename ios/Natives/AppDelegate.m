#import "AppDelegate.h"
#import <AVFoundation/AVFoundation.h>

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    // The game's sound plays over the player's own music (Spotify, a podcast) and still follows the silent
    // switch. iOS's own default stops the other app as soon as the game makes a sound. Voice chat asks for its
    // own while the microphone is on, which mixes too (VesperVoice.m), and gives this one back.
    NSError *error = nil;
    if (![AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryAmbient error:&error]) {
        NSLog(@"Vesper: other apps' music will stop: %@", error);
    }
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}

@end
