#import <Foundation/Foundation.h>

// "Build on this iPhone": Java Edition's resources made on the phone instead of on a computer. Vesper downloads the
// pinned Minecraft version from Mojang (after Microsoft sign-in), then runs Horizon's preparer (linked into the app)
// with its Java steps in the app's own JVM (VesperJava.m). Takes a while: Zero interprets Java.

NS_ASSUME_NONNULL_BEGIN

/// {available: this build can, running, stage, fraction (0-1), message, detail: the downloads beside it}
NSDictionary *VesperJavaBuildStatus(void);

/// Starts building (nothing when it already runs). `progress` gets {stage, fraction, message} on the main thread,
/// `done` the error (nil when the resources are ready), also on the main thread.
void VesperJavaBuildStart(void (^progress)(NSDictionary *update), void (^done)(NSString *_Nullable error));

/// Downloads what a build left for later (the music, the other languages) into the resources, in the background;
/// nothing when it's all there, nobody is signed in, or it already ran in this launch.
void VesperJavaBuildFetchLater(void);

/// Whether a build or the later downloads are writing to the resources now.
BOOL VesperJavaBuildBusy(void);
/// What building on this iPhone keeps in Library/Java (Java's unpacked files, the preparer's copy, downloads a stopped
/// build left): its size in bytes, 0 when there's nothing. Walks the folders: call it off the main thread.
unsigned long long VesperJavaBuildFilesSize(void);
/// Deletes them; the next build unpacks and downloads again. Returns an error, or nil.
NSString *_Nullable VesperJavaBuildDeleteFiles(void);

NS_ASSUME_NONNULL_END
