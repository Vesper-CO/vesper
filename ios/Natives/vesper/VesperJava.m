// The Java "Build on this iPhone" runs: OpenJDK's Zero VM (an interpreter; iOS lets an app generate no code), linked
// into the app (ios/jdk/build.sh). One JVM for the app's life, started the first time a step needs it; Host.java runs
// in it each program horizon-prepare would start as a `java` process on a computer (vesper_java.rs calls these).
#import <Foundation/Foundation.h>
#include <jni.h>
#include <stdarg.h>
#include <unistd.h>
#include <dlfcn.h>
#include <os/proc.h>
#include <mach/mach.h>
#include <sys/mman.h>
#include <setjmp.h>
#include "VesperJava.h"

static JavaVM *vm;
static jclass host;
static NSString *startError;
static FILE *vmLog;

NSString *VesperJavaWorkDirectory(void) {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject
        stringByAppendingPathComponent:@"Java"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

NSString *VesperJavaFiles(void) {
    NSString *given = NSProcessInfo.processInfo.environment[@"VESPER_JAVA_FILES"];
    if (given.length) return given;
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    if ([NSFileManager.defaultManager fileExistsAtPath:[bundle stringByAppendingPathComponent:@"java.zip"]]) {
        return [VesperJavaWorkDirectory() stringByAppendingPathComponent:@"files"];
    }
    return bundle;
}

static void (^logLine)(NSString *);
void VesperJavaSetLog(void (^log)(NSString *)) {
    logLine = log;
}
static void Say(NSString *line) {
    void (^log)(NSString *) = logLine;
    if (log) log(line);
}

// What the VM itself prints (its warnings, a crash's first lines) goes to Library/Java/jvm.log, and line by line to
// the build's log: when Java takes the app down, the build's log is the file the player sends.
static NSMutableString *printed;
static NSString *lastPrinted;  // Java's last line, for the error when it can't start
static NSObject *printLock;
static jint VMPrint(FILE *stream, const char *format, va_list args) {
    va_list copy;
    va_copy(copy, args);
    jint n = vmLog ? vfprintf(vmLog, format, args) : 0;
    char *text = NULL;
    if (vasprintf(&text, format, copy) >= 0 && text) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ printLock = [NSObject new]; printed = [NSMutableString string]; });
        @synchronized (printLock) {
            [printed appendString:@(text) ?: @""];
            NSRange end;
            while ((end = [printed rangeOfString:@"\n"]).location != NSNotFound) {
                NSString *line = [printed substringToIndex:end.location];
                [printed deleteCharactersInRange:NSMakeRange(0, end.location + 1)];
                if (line.length) { lastPrinted = line; Say([@"Java: " stringByAppendingString:line]); }
            }
        }
        free(text);
    }
    va_end(copy);
    return n;
}

// While Java starts, its exit (it can't reserve its heap, say) comes back here instead of ending the app: the VM then
// stays half made, so Java is out until Vesper starts again, but the build says why instead of the app vanishing.
static jmp_buf startJump;
static volatile BOOL starting;

static void VMExit(jint code) {
    if (vmLog) { fprintf(vmLog, "The JVM exited (%d)\n", code); fflush(vmLog); }
    Say([NSString stringWithFormat:@"Java exited (%d)", code]);
    if (starting) longjmp(startJump, 1);
}

static void VMAbort(void) {
    if (vmLog) { fputs("The JVM aborted\n", vmLog); fflush(vmLog); }
    Say([NSString stringWithFormat:@"Java aborted (%@); its log: Library/Java/jvm.log, hs_err.log", VesperMemoryLine()]);
    if (starting) longjmp(startJump, 1);  // a failed start (no room for the heap) ends in abort, not exit
}

// The biggest range of addresses the app can still reserve, in MB: Java reserves its whole heap as one range at the
// start. Without the extended-virtual-addressing entitlement an iOS app has a small address space, far under the
// device's memory. Reserved and given back at once, as PROT_NONE: it costs no memory.
long long VesperLargestReservable(void) {
    long long low = 0, high = 32768;  // MB
    while (high - low > 32) {
        long long mid = (low + high) / 2;
        void *p = mmap(NULL, (size_t)mid << 20, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (p == MAP_FAILED) high = mid;
        else { munmap(p, (size_t)mid << 20); low = mid; }
    }
    return low;
}

unsigned long long VesperMemoryUsed(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) == KERN_SUCCESS ? info.phys_footprint : 0;
}

NSString *VesperMemoryLine(void) {
    return [NSString stringWithFormat:@"%llu MB used, %zu MB left", VesperMemoryUsed() >> 20, os_proc_available_memory() >> 20];
}

// Whether the signature gave the app an entitlement. Sideloading tools re-sign the app with their own profile, and
// many (eSign with a shared certificate, for one) drop the memory ones. SecTask is in Security but not in iOS's headers.
BOOL VesperHasEntitlement(NSString *name) {
    void *(*create)(CFAllocatorRef) = dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
    CFTypeRef (*copy)(void *, CFStringRef, CFErrorRef *) = dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
    if (!create || !copy) return NO;
    void *task = create(NULL);
    if (!task) return NO;
    CFTypeRef value = copy(task, (__bridge CFStringRef)name, NULL);
    CFRelease(task);
    BOOL yes = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
    if (value) CFRelease(value);
    return yes;
}

// The heap: a third of the device's memory, from 1 to 3 GB (a 6 GB iPhone gets 2 GB), and no more than 55% of what
// iOS still lets the app use when Java starts. iOS ends the app without a word past that limit, which without the
// increased-memory-limit entitlement is far under the device's memory: the rest is the classes, the interpreter and
// the preparer. A smaller heap means more collecting, or Java's OutOfMemoryError, which the build reports.
static long long heapMegabytes;
static long long HeapMegabytes(void) {
    if (heapMegabytes) return heapMegabytes;
    long long total = (long long)(NSProcessInfo.processInfo.physicalMemory >> 20);
    long long heap = MAX(1024, MIN(3072, total / 3));
    long long left = (long long)(os_proc_available_memory() >> 20);  // 0 where there is no limit (the simulator)
    if (left > 0) heap = MAX(768, MIN(heap, left * 55 / 100));
    // And half the biggest range of addresses: the rest is for the class space, the threads and the preparer.
    long long range = VesperLargestReservable();
    if (range > 0) heap = MAX(512, MIN(heap, range / 2));
    return heapMegabytes = heap;
}

long long VesperJavaHeapMegabytes(void) {
    return HeapMegabytes();
}

// A full collection, when iOS says memory is low: the serial collector then gives back what the heap doesn't need.
void VesperJavaCollect(void) {
    if (!vm) return;
    JNIEnv *env = NULL;
    BOOL attached = NO;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_21) == JNI_EDETACHED) {
        JavaVMAttachArgs attach = {.version = JNI_VERSION_21, .name = "vesper-collect", .group = NULL};
        if ((*vm)->AttachCurrentThreadAsDaemon(vm, (void **)&env, &attach) != JNI_OK) return;
        attached = YES;
    }
    jclass system = (*env)->FindClass(env, "java/lang/System");
    jmethodID gc = system ? (*env)->GetStaticMethodID(env, system, "gc", "()V") : NULL;
    if (gc) (*env)->CallStaticVoidMethod(env, system, gc);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    if (system) (*env)->DeleteLocalRef(env, system);
    if (attached) (*vm)->DetachCurrentThread(vm);
}

static BOOL Start(void) {
    if (vm) return YES;
    if (startError) return NO;
    NSString *work = VesperJavaWorkDirectory();
    vmLog = fopen([work stringByAppendingPathComponent:@"jvm.log"].fileSystemRepresentation, "w");
    if (vmLog) setvbuf(vmLog, NULL, _IOLBF, 0);
    // One working directory for every program (the preparer names their files by full path): Java keeps the one it
    // starts in as user.dir.
    chdir(work.fileSystemRepresentation);
    // java.home: the VM reads JAVA_HOME on iOS (ios/jdk/java-home.patch), as the classes can't be in the bundle
    NSString *home = [VesperJavaFiles() stringByAppendingPathComponent:@"lib"];
    setenv("JAVA_HOME", home.fileSystemRepresentation, 1);
    NSMutableArray<NSString *> *options = [@[
        [@"-Djava.class.path=" stringByAppendingString:[home stringByAppendingPathComponent:@"vesper-host"]],
        [NSString stringWithFormat:@"-Xmx%lldm", HeapMegabytes()],
        // The classes' own space is reserved whole as well: 1 GB unless told, the build needs about a tenth
        @"-XX:CompressedClassSpaceSize=384m",
        @"-Xss16m",
        @"-XX:+UseSerialGC",
        @"-XX:-UsePerfData",
        @"-Xshare:off",
        // Minecraft's classes come from jars checked against Mojang's sha1s: verifying their bytecode again costs a
        // sixth of the build without a JIT (the simulator check: 723 s with it, 610 s without)
        @"-XX:+UnlockDiagnosticVMOptions",
        @"-XX:-BytecodeVerificationRemote",
        @"-Xrs",
        [@"-XX:ErrorFile=" stringByAppendingString:[work stringByAppendingPathComponent:@"hs_err.log"]],
        [@"-Djava.io.tmpdir=" stringByAppendingString:NSTemporaryDirectory()],
        [@"-Duser.home=" stringByAppendingString:work],
        @"-Dfile.encoding=UTF-8",
        @"-Dstdout.encoding=UTF-8",
        @"-Dstderr.encoding=UTF-8",
        @"-Dsun.misc.unsafe.memory.access=allow",
        @"-Dlog4j2.disableJmx=true",
        @"-Dlog4j.skipJansi=true",
        @"-Djava.awt.headless=true",
    ] mutableCopy];
    // More options for a measurement (the simulator check sets VESPER_JAVA_OPTIONS), separated by spaces or |
    NSString *more = NSProcessInfo.processInfo.environment[@"VESPER_JAVA_OPTIONS"];
    for (NSString *option in [more componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" |"]]) {
        if (option.length) [options addObject:option];
    }
    NSUInteger n = options.count + 3;
    JavaVMOption *opts = calloc(n, sizeof(JavaVMOption));
    for (NSUInteger i = 0; i < options.count; i++) opts[i].optionString = strdup(options[i].UTF8String);
    opts[n - 3].optionString = "vfprintf";
    opts[n - 3].extraInfo = (void *)VMPrint;
    opts[n - 2].optionString = "exit";
    opts[n - 2].extraInfo = (void *)VMExit;
    opts[n - 1].optionString = "abort";
    opts[n - 1].extraInfo = (void *)VMAbort;
    JavaVMInitArgs args = {.version = JNI_VERSION_21, .nOptions = (jint)n, .options = opts, .ignoreUnrecognized = JNI_TRUE};
    JNIEnv *env = NULL;
    NSDate *began = NSDate.date;
    Say([NSString stringWithFormat:@"Starting Java: heap %lld MB; %@; biggest free address range %lld MB",
         HeapMegabytes(), VesperMemoryLine(), VesperLargestReservable()]);
    if (setjmp(startJump)) {
        starting = NO;
        vm = NULL;
        startError = [NSString stringWithFormat:@"Java couldn't start (%@). Close Vesper fully and try again.",
                      lastPrinted ?: @"see Library/Java/jvm.log"];
        NSLog(@"Vesper: %@", startError);
        return NO;
    }
    starting = YES;
    jint result = JNI_CreateJavaVM(&vm, (void **)&env, &args);
    starting = NO;
    if (result != JNI_OK) {
        vm = NULL;
        startError = [NSString stringWithFormat:@"Java didn't start (%d); see Library/Java/jvm.log", result];
        NSLog(@"Vesper: %@", startError);
        return NO;
    }
    jclass found = (*env)->FindClass(env, "xyz/playvesper/java/Host");
    if (!found || (*env)->ExceptionCheck(env)) {
        (*env)->ExceptionDescribe(env);
        (*env)->ExceptionClear(env);
        startError = @"Java started without Vesper's part (lib/vesper-host)";
        return NO;
    }
    host = (*env)->NewGlobalRef(env, found);
    NSLog(@"Vesper: Java started in %.1f s (heap %lld MB, %@)", -began.timeIntervalSinceNow, HeapMegabytes(), VesperMemoryLine());
    Say([NSString stringWithFormat:@"Java started in %.1f s (%@)", -began.timeIntervalSinceNow, VesperMemoryLine()]);
    return YES;
}

static JNIEnv *Env(void) {
    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_21) == JNI_EDETACHED) {
        JavaVMAttachArgs attach = {.version = JNI_VERSION_21, .name = "vesper-prepare", .group = NULL};
        (*vm)->AttachCurrentThreadAsDaemon(vm, (void **)&env, &attach);
    }
    return env;
}

static char *Copy(NSString *text) {
    return strdup((text ?: @"").UTF8String);
}

// The pending exception as text (cleared), or nil.
static NSString *Failure(JNIEnv *env) {
    jthrowable thrown = (*env)->ExceptionOccurred(env);
    if (!thrown) return nil;
    (*env)->ExceptionClear(env);
    jclass object = (*env)->FindClass(env, "java/lang/Object");
    jmethodID toString = (*env)->GetMethodID(env, object, "toString", "()Ljava/lang/String;");
    jstring text = (*env)->CallObjectMethod(env, thrown, toString);
    NSString *message = @"Java failed";
    if (text && !(*env)->ExceptionCheck(env)) {
        const char *chars = (*env)->GetStringUTFChars(env, text, NULL);
        message = @(chars);
        (*env)->ReleaseStringUTFChars(env, text, chars);
    }
    (*env)->ExceptionClear(env);
    return message;
}

static jobjectArray Strings(JNIEnv *env, const char *json) {
    NSArray *list = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
    if (![list isKindOfClass:NSArray.class]) list = @[];
    jobjectArray array = (*env)->NewObjectArray(env, (jsize)list.count, (*env)->FindClass(env, "java/lang/String"), NULL);
    for (NSUInteger i = 0; i < list.count; i++) {
        jstring s = (*env)->NewStringUTF(env, [list[i] description].UTF8String);
        (*env)->SetObjectArrayElement(env, array, (jsize)i, s);
        (*env)->DeleteLocalRef(env, s);
    }
    return array;
}

static jstring Str(JNIEnv *env, const char *text) {
    return (*env)->NewStringUTF(env, text ?: "");
}

char *vesper_java_run(const char *args, const char *cwd, const char *log, int *code) {
    @autoreleasepool {
        if (!Start()) return Copy(startError);
        JNIEnv *env = Env();
        (*env)->PushLocalFrame(env, 64);
        chdir(VesperJavaWorkDirectory().fileSystemRepresentation);
        jmethodID run = (*env)->GetStaticMethodID(env, host, "run", "([Ljava/lang/String;Ljava/lang/String;)I");
        *code = (*env)->CallStaticIntMethod(env, host, run, Strings(env, args), Str(env, log));
        NSString *failed = Failure(env);
        (*env)->PopLocalFrame(env, NULL);
        return failed ? Copy(failed) : NULL;
    }
}

char *vesper_java_worker_start(const char *classes, const char *classpath, const char *cwd, const char *log, int *id) {
    @autoreleasepool {
        if (!Start()) return Copy(startError);
        JNIEnv *env = Env();
        (*env)->PushLocalFrame(env, 16);
        chdir(VesperJavaWorkDirectory().fileSystemRepresentation);
        jmethodID start = (*env)->GetStaticMethodID(env, host, "workerStart",
            "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)I");
        *id = (*env)->CallStaticIntMethod(env, host, start, Str(env, classes), Str(env, classpath), Str(env, log));
        NSString *failed = Failure(env);
        (*env)->PopLocalFrame(env, NULL);
        return failed ? Copy(failed) : NULL;
    }
}

char *vesper_java_worker_task(int id, const char *cwd, const char *log, const char *main, const char *args) {
    @autoreleasepool {
        if (!Start()) return Copy(startError);
        JNIEnv *env = Env();
        (*env)->PushLocalFrame(env, 64);
        chdir(VesperJavaWorkDirectory().fileSystemRepresentation);
        jmethodID task = (*env)->GetStaticMethodID(env, host, "workerTask",
            "(ILjava/lang/String;Ljava/lang/String;[Ljava/lang/String;)Ljava/lang/String;");
        jstring reply = (*env)->CallStaticObjectMethod(env, host, task, (jint)id, Str(env, log), Str(env, main), Strings(env, args));
        NSString *failed = Failure(env);
        if (!failed && reply) {
            const char *chars = (*env)->GetStringUTFChars(env, reply, NULL);
            if (chars[0]) failed = @(chars);
            (*env)->ReleaseStringUTFChars(env, reply, chars);
        }
        (*env)->PopLocalFrame(env, NULL);
        return failed ? Copy(failed) : NULL;
    }
}

void vesper_java_worker_end(int id) {
    if (!vm || !host) return;
    JNIEnv *env = Env();
    jmethodID end = (*env)->GetStaticMethodID(env, host, "workerEnd", "(I)V");
    (*env)->CallStaticVoidMethod(env, host, end, (jint)id);
    (*env)->ExceptionClear(env);
}

void vesper_java_free(char *text) {
    free(text);
}

BOOL VesperJavaStarted(void) {
    return vm != NULL;
}

BOOL VesperJavaUsedUp(void) {
    if (!vm || !host) return NO;
    JNIEnv *env = Env();
    jmethodID used = (*env)->GetStaticMethodID(env, host, "usedUp", "()Z");
    BOOL result = (*env)->CallStaticBooleanMethod(env, host, used);
    (*env)->ExceptionClear(env);
    return result;
}
