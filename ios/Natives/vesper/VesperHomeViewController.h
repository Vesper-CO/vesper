#import <UIKit/UIKit.h>

// Vesper's main screen: the Vesper mobile UI (Bedrock packs) in a WKWebView, with a native
// UITabBar (Liquid Glass on iOS 26) and a small native bridge in place of Tauri's invoke.
// Java Edition mode is a placeholder until Horizon (Minecraft rewritten in Rust) runs here.
@interface VesperHomeViewController : UIViewController

+ (instancetype)shared;

@end
