// The simulator check (ios-jdk.yml): "Build on this iPhone" without the app around it. Runs Horizon's preparer as the
// app does (vesper_prepare, its Java steps in the Zero VM through VesperJava.m) and reports the time and the process's
// peak memory footprint, the figure iOS limits an app by.
//   vesper-simtest <preparer's folder> <server.jar> <minecraft dir> <output>
#import <Foundation/Foundation.h>
#include <mach/mach.h>

extern char *vesper_prepare(const char *root, const char *serverJar, const char *minecraft, const char *output,
                            void (*report)(double fraction, const char *line));

static NSDate *started;

static void Report(double fraction, const char *line) {
    if (line && *line) printf("[%5.0f s] %s\n", -started.timeIntervalSinceNow, line);
    fflush(stdout);
}

static uint64_t Footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) == KERN_SUCCESS ? info.phys_footprint : 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 5) { fprintf(stderr, "usage: %s root server.jar minecraft output\n", argv[0]); return 2; }
        started = NSDate.date;
        __block char *error = NULL;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        NSThread *thread = [[NSThread alloc] initWithBlock:^{
            error = vesper_prepare(argv[1], argv[2], argv[3], argv[4], Report);
            dispatch_semaphore_signal(done);
        }];
        thread.stackSize = 64 << 20;
        [thread start];
        uint64_t peak = 0;
        while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC))) peak = MAX(peak, Footprint());
        peak = MAX(peak, Footprint());
        printf("%s in %.0f s, peak memory footprint %llu MB\n", error ? error : "Prepared", -started.timeIntervalSinceNow, peak >> 20);
        return error ? 1 : 0;
    }
}
