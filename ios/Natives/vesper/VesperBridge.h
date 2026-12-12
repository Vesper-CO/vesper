#import <UIKit/UIKit.h>
#import "VesperHomeViewController.h"

// The page calls native code with window.webkit.messageHandlers.vesper.postMessage({id, cmd, args});
// each command answers once through a VesperReply.

typedef void (^VesperReply)(id result, NSString *error);

@interface VesperHomeViewController (Bridge)
/// Sends an event to the page (bridge.js: listen(event, fn)).
- (void)emit:(NSString *)event payload:(id)payload;
@end
