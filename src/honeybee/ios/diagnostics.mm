// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <atomic>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <exception>
#include <initializer_list>
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <unistd.h>
#import "honeybee/ios/diagnostics.h"

namespace {

NSString* g_directory;
char g_crash_path[1024];
std::atomic_bool g_crashing{};

void Write(int file, const char* text) {
    (void)!write(file, text, std::strlen(text));
}

void WriteCrash(const char* reason, const void* address) {
    const int file = open(g_crash_path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (file < 0) {
        return;
    }
    char line[512];
    Dl_info own{};
    dladdr(reinterpret_cast<const void*>(&WriteCrash), &own);
    snprintf(line, sizeof(line), "\n%s at %p, time %lld, Honeybee loaded at %p\n", reason, address,
             static_cast<long long>(std::time(nullptr)), own.dli_fbase);
    Write(file, line);
    void* frames[64];
    backtrace_symbols_fd(frames, backtrace(frames, 64), file);
    close(file);
}

void OnSignal(int signal, siginfo_t* info, void*) {
    if (!g_crashing.exchange(true)) {
        const char* name = "Crash";
        switch (signal) {
        case SIGSEGV:
            name = "SIGSEGV";
            break;
        case SIGBUS:
            name = "SIGBUS";
            break;
        case SIGILL:
            name = "SIGILL";
            break;
        case SIGTRAP:
            name = "SIGTRAP";
            break;
        case SIGFPE:
            name = "SIGFPE";
            break;
        case SIGABRT:
            name = "SIGABRT";
            break;
        default:
            break;
        }
        WriteCrash(name, info ? info->si_addr : nullptr);
        usleep(300'000); // The log is written on another thread. Let it finish.
    }
    std::signal(signal, SIG_DFL);
    raise(signal);
}

void OnTerminate() {
    if (const auto exception = std::current_exception()) {
        try {
            std::rethrow_exception(exception);
        } catch (const std::exception& e) {
            WriteCrash(e.what(), nullptr);
        } catch (...) {
            WriteCrash("Unknown exception", nullptr);
        }
    }
    std::abort();
}

void OnNSException(NSException* exception) {
    WriteCrash([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason].UTF8String,
               nullptr);
}

/// Keeps what the last run wrote as <name>.old.<extension>.
NSString* Rotate(NSString* name) {
    NSFileManager* files = NSFileManager.defaultManager;
    NSString* path = [g_directory stringByAppendingPathComponent:name];
    NSString* old = [[path.stringByDeletingPathExtension stringByAppendingString:@".old."]
        stringByAppendingString:path.pathExtension];
    [files removeItemAtPath:old error:nil];
    [files moveItemAtPath:path toPath:old error:nil];
    return path;
}

} // Anonymous namespace

void StartDiagnostics(NSString* log_dir) {
    g_directory = log_dir;
    [NSFileManager.defaultManager createDirectoryAtPath:g_directory
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];

    strlcpy(g_crash_path, Rotate(@"crash.txt").fileSystemRepresentation, sizeof(g_crash_path));
    // MoltenVK reports problems here.
    std::freopen(Rotate(@"driver.txt").fileSystemRepresentation, "w", stderr);
    std::setvbuf(stderr, nullptr, _IOLBF, 0);
    setenv("HONEYBEE_PERF_LOG", Rotate(@"frames.csv").fileSystemRepresentation, 1);

    // A stack of its own, or running out of stack couldn't be reported.
    static char handler_stack[64 * 1024];
    const stack_t stack{.ss_sp = handler_stack, .ss_size = sizeof(handler_stack), .ss_flags = 0};
    sigaltstack(&stack, nullptr);

    struct sigaction action{};
    action.sa_sigaction = &OnSignal;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    for (const int signal : {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT}) {
        sigaction(signal, &action, nullptr);
    }
    std::set_terminate(&OnTerminate);
    NSSetUncaughtExceptionHandler(&OnNSException);
}

void ShareLogs(UIViewController* from, UIView* source) {
    NSMutableArray<NSURL*>* found = [NSMutableArray array];
    NSFileManager* files = NSFileManager.defaultManager;
    for (NSString* name in [files contentsOfDirectoryAtPath:g_directory error:nil]) {
        NSString* path = [g_directory stringByAppendingPathComponent:name];
        if ([files attributesOfItemAtPath:path error:nil].fileSize > 0) {
            [found addObject:[NSURL fileURLWithPath:path]];
        }
    }
    if (found.count == 0) {
        return;
    }
    UIActivityViewController* sheet = [[UIActivityViewController alloc] initWithActivityItems:found
                                                                        applicationActivities:nil];
    sheet.popoverPresentationController.sourceView = source;
    sheet.popoverPresentationController.sourceRect = source.bounds;
    [from presentViewController:sheet animated:YES completion:nil];
}

unsigned MemoryUsed() {
    task_vm_info_data_t info{};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) !=
        KERN_SUCCESS) {
        return 0;
    }
    return static_cast<unsigned>(info.phys_footprint >> 20);
}

NSString* HeatName() {
    switch (NSProcessInfo.processInfo.thermalState) {
    case NSProcessInfoThermalStateNominal:
        return @"normal";
    case NSProcessInfoThermalStateFair:
        return @"warm";
    case NSProcessInfoThermalStateSerious:
        return @"hot";
    case NSProcessInfoThermalStateCritical:
        return @"too hot";
    }
    return @"?";
}
