// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <array>
#include <atomic>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <exception>
#include <initializer_list>
#include <string>
#include <vector>
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <sys/ucontext.h>
#include <unistd.h>
#include "honeybee/archive.h"
#import "honeybee/ios/diagnostics.h"
#include "honeybee/session.h"

namespace {

NSString* g_directory;
char g_crash_path[1024];
std::atomic_bool g_crashing{};

void Write(int file, const char* text) {
    (void)!write(file, text, std::strlen(text));
}

/// Writes "<function>+<offset>" for a code address.
void WriteWhere(int file, const char* label, const void* address) {
    char line[512];
    Dl_info info{};
    if (dladdr(address, &info) && info.dli_sname) {
        snprintf(line, sizeof(line), "%s %p %s+%ld\n", label, address, info.dli_sname,
                 static_cast<long>(static_cast<const char*>(address) -
                                   static_cast<const char*>(info.dli_saddr)));
    } else {
        snprintf(line, sizeof(line), "%s %p\n", label, address);
    }
    Write(file, line);
}

void WriteCrash(const char* reason, const void* address, const void* context = nullptr) {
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
#if defined(__arm64__)
    if (context) {
        const auto& state = static_cast<const ucontext_t*>(context)->uc_mcontext->__ss;
        WriteWhere(file, "Stopped in",
                   reinterpret_cast<const void*>(arm_thread_state64_get_pc(state)));
        WriteWhere(file, "Return to",
                   reinterpret_cast<const void*>(arm_thread_state64_get_lr(state)));
        for (int i = 0; i < 29; i += 4) {
            int used = 0;
            for (int j = i; j < i + 4 && j < 29; ++j) {
                used += snprintf(line + used, sizeof(line) - used, "x%-2d %016llx  ", j,
                                 static_cast<unsigned long long>(state.__x[j]));
            }
            snprintf(line + used, sizeof(line) - used, "\n");
            Write(file, line);
        }
    }
#endif
    std::array<u32, 16> regs{};
    if (Honeybee::ReadGameRegisters(regs)) {
        Write(file, "Game:\n");
        for (int i = 0; i < 16; i += 4) {
            snprintf(line, sizeof(line), "r%-2d %08x  r%-2d %08x  r%-2d %08x  r%-2d %08x\n", i,
                     regs[i], i + 1, regs[i + 1], i + 2, regs[i + 2], i + 3, regs[i + 3]);
            Write(file, line);
        }
    }
    void* frames[64];
    backtrace_symbols_fd(frames, backtrace(frames, 64), file);
    close(file);
}

void OnSignal(int signal, siginfo_t* info, void* context) {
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
        WriteCrash(name, info ? info->si_addr : nullptr, context);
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
    // Metal and iOS report problems here.
    std::freopen(Rotate(@"driver.txt").fileSystemRepresentation, "w", stderr);
    std::setvbuf(stderr, nullptr, _IOLBF, 0);
    // Each game writes its own (StartGameLogs).
    NSFileManager* files = NSFileManager.defaultManager;
    for (NSString* name in @[ @"frames.csv", @"frames.old.csv" ]) {
        [files removeItemAtPath:[g_directory stringByAppendingPathComponent:name] error:nil];
    }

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

NSString* DescribeApp() {
    UIDevice* device = UIDevice.currentDevice;
    return [NSString
        stringWithFormat:@"Version %@ on %@ %@, %llu MB of memory, "
                         @"%u MB of it for the app",
                         [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"],
                         device.systemName, device.systemVersion,
                         NSProcessInfo.processInfo.physicalMemory >> 20, MemoryAllowed()];
}

namespace {

constexpr int GameLogRuns = 3;

NSString* GameLogFolder(NSString* game) {
    return
        [[g_directory stringByAppendingPathComponent:@"games"] stringByAppendingPathComponent:game];
}

/// 1 is the latest.
NSString* RunFolder(NSString* game, int run) {
    return [GameLogFolder(game) stringByAppendingPathComponent:@(run).stringValue];
}

/// The files of a folder that have something in them, read
void AddLogs(std::vector<Honeybee::ArchiveFile>& files, NSString* folder, NSString* name) {
    NSFileManager* manager = NSFileManager.defaultManager;
    for (NSString* file in [manager contentsOfDirectoryAtPath:folder error:nil]) {
        NSData* data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:file]];
        BOOL directory = NO;
        if (data.length == 0 ||
            ([manager fileExistsAtPath:[folder stringByAppendingPathComponent:file]
                           isDirectory:&directory] &&
             directory)) {
            continue;
        }
        files.push_back({[name stringByAppendingPathComponent:file].UTF8String,
                         std::string(static_cast<const char*>(data.bytes), data.length)});
    }
}

} // Anonymous namespace

void StartGameLogs(NSString* game) {
    NSFileManager* files = NSFileManager.defaultManager;
    [files removeItemAtPath:RunFolder(game, GameLogRuns) error:nil];
    for (int run = GameLogRuns - 1; run >= 1; --run) {
        [files moveItemAtPath:RunFolder(game, run) toPath:RunFolder(game, run + 1) error:nil];
    }
    NSString* folder = RunFolder(game, 1);
    [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];

    strlcpy(g_crash_path,
            [folder stringByAppendingPathComponent:@"crash.txt"].fileSystemRepresentation,
            sizeof(g_crash_path));
    std::fflush(stderr);
    std::freopen([folder stringByAppendingPathComponent:@"driver.txt"].fileSystemRepresentation,
                 "w", stderr);
    std::setvbuf(stderr, nullptr, _IOLBF, 0);
    Honeybee::SetLogFolder([folder stringByAppendingString:@"/"].fileSystemRepresentation);
    Honeybee::Log(DescribeApp().UTF8String);
}

bool HasGameLogs(NSString* game) {
    return [NSFileManager.defaultManager fileExistsAtPath:RunFolder(game, 1)];
}

void DeleteGameLogs(NSString* game) {
    [NSFileManager.defaultManager removeItemAtPath:GameLogFolder(game) error:nil];
}

void ShareGameLogs(UIViewController* from, UIView* source, NSString* game) {
    NSString* zip = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[game.stringByDeletingPathExtension
                                           stringByAppendingString:@" logs.zip"]];
    __weak UIViewController* weak_from = from;
    __weak UIView* weak_source = source;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      std::vector<Honeybee::ArchiveFile> files;
      NSArray<NSString*>* names = @[ @"latest", @"previous", @"earlier" ];
      for (int run = 1; run <= GameLogRuns; ++run) {
          AddLogs(files, RunFolder(game, run), names[run - 1]);
      }
      AddLogs(files, g_directory, @"app"); // From before any game started
      const std::string bytes = Honeybee::WriteArchive(files);
      const bool written = !files.empty() && [[NSData dataWithBytes:bytes.data()
                                                             length:bytes.size()] writeToFile:zip
                                                                                   atomically:YES];
      dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController* const strong_from = weak_from;
        UIView* const strong_source = weak_source;
        if (!written || !strong_from || !strong_source || strong_from.presentedViewController) {
            return;
        }
        UIActivityViewController* sheet =
            [[UIActivityViewController alloc] initWithActivityItems:@[ [NSURL fileURLWithPath:zip] ]
                                              applicationActivities:nil];
        sheet.popoverPresentationController.sourceView = strong_source;
        sheet.popoverPresentationController.sourceRect = strong_source.bounds;
        [strong_from presentViewController:sheet animated:YES completion:nil];
      });
    });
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

unsigned MemoryAllowed() {
    if (const char* limit = std::getenv("HONEYBEE_MEMORY_LIMIT")) {
        return static_cast<unsigned>(std::atoi(limit));
    }
    const std::size_t left = os_proc_available_memory();
    return left ? static_cast<unsigned>(left >> 20) + MemoryUsed() : 0;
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
