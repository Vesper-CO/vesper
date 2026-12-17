// The Java runtime of "Build on this iPhone" (VesperJava.m). horizon-prepare (vesper_java.rs) calls the
// vesper_java_* functions; the app reads these.
#import <Foundation/Foundation.h>

/// Library/Java: the JVM's working directory and its log (jvm.log).
NSString *VesperJavaWorkDirectory(void);
/// Where Java's files are: lib/ (java.home, with Vesper's part in lib/vesper-host) and horizon-prepare-root/. The app
/// carries them as java.zip and unpacks them into Library/Java/files (VesperJavaBuild.m); the simulator check names its
/// folder with VESPER_JAVA_FILES; otherwise they're beside the executable.
NSString *VesperJavaFiles(void);
/// Whether a program stopped the JVM (System.exit): nothing more runs in it until Vesper starts again.
BOOL VesperJavaUsedUp(void);
/// Whether the JVM started in this run of the app (it then has Java's files open).
BOOL VesperJavaStarted(void);

/// The JVM's -Xmx in MB: fixed the first time it's asked (sized from the memory iOS still allows then).
long long VesperJavaHeapMegabytes(void);
/// A full collection in the JVM, if it runs (when iOS says memory is low).
void VesperJavaCollect(void);
/// The app's memory footprint in bytes, and "N MB used, M MB left" (left: before iOS ends the app).
unsigned long long VesperMemoryUsed(void);
NSString *VesperMemoryLine(void);
/// The biggest range of addresses the app can still reserve, in MB.
long long VesperLargestReservable(void);
/// Where Java's start, its own messages and an abort are written as lines (the build's log), or nil.
void VesperJavaSetLog(void (^log)(NSString *line));
/// Whether the app's signature carries this entitlement (true booleans only).
BOOL VesperHasEntitlement(NSString *name);

char *vesper_java_run(const char *args, const char *cwd, const char *log, int *code);
char *vesper_java_worker_start(const char *classes, const char *classpath, const char *cwd, const char *log, int *id);
char *vesper_java_worker_task(int id, const char *cwd, const char *log, const char *main, const char *args);
void vesper_java_worker_end(int id);
void vesper_java_free(char *text);
