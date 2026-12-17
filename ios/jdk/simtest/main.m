// The simulator check (ios-jdk.yml): "Build on this iPhone" without the app around it. Runs Horizon's preparer as the
// app does (vesper_prepare, its Java steps in the Zero VM through VesperJava.m) and reports the time and the process's
// peak memory footprint, the figure iOS limits an app by.
//   vesper-simtest <preparer's folder> <server.jar> <minecraft dir> <output>
#import <Foundation/Foundation.h>
#import "VesperJava.h"
#include <mach/mach.h>
#include <sys/mman.h>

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

static long long Largest(void) {
    long long low = 0, high = 1LL << 27;  // MB: the Mac's address space is far bigger than a phone's
    while (high - low > 16) {
        long long mid = (low + high) / 2;
        void *p = mmap(NULL, (size_t)mid << 20, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (p == MAP_FAILED) high = mid;
        else { munmap(p, (size_t)mid << 20); low = mid; }
    }
    return low;
}

// VESPER_SIM_ADDRESS_MB: an iPhone without the extended-virtual-addressing entitlement, roughly. Takes (reserves, as
// PROT_NONE: no memory) every range of addresses bigger than that, so no free range left is bigger.
static void ShrinkAddressSpace(void) {
    long long most = atoll(getenv("VESPER_SIM_ADDRESS_MB") ?: "0");
    if (most <= 0) return;
    for (int i = 0; i < 4096; i++) {
        long long largest = Largest();
        if (largest <= most) break;
        if (mmap(NULL, (size_t)largest << 20, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0) == MAP_FAILED) break;
    }
    printf("Address space: no free range over %lld MB (biggest now %lld MB)\n", most, Largest());
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 5) { fprintf(stderr, "usage: %s root server.jar minecraft output\n", argv[0]); return 2; }
        ShrinkAddressSpace();
        started = NSDate.date;
        VesperJavaSetLog(^(NSString *line) { printf("[%5.0f s] %s\n", -started.timeIntervalSinceNow, line.UTF8String); fflush(stdout); });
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
