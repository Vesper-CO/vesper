// The Java runtime of "Build on this iPhone" (VesperJava.m). horizon-prepare (vesper_java.rs) calls the
// vesper_java_* functions; the app reads these.
#import <Foundation/Foundation.h>

/// Library/Java: the JVM's working directory and its log (jvm.log).
NSString *VesperJavaWorkDirectory(void);
/// Whether a program stopped the JVM (System.exit): nothing more runs in it until Vesper starts again.
BOOL VesperJavaUsedUp(void);

char *vesper_java_run(const char *args, const char *cwd, const char *log, int *code);
char *vesper_java_worker_start(const char *classes, const char *classpath, const char *cwd, const char *log, int *id);
char *vesper_java_worker_task(int id, const char *cwd, const char *log, const char *main, const char *args);
void vesper_java_worker_end(int id);
void vesper_java_free(char *text);
