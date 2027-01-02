// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <thread>
#include <vector>
#include <fmt/format.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include "common/alignment.h"
#include "common/assert.h"
#include "common/literals.h"
#include "common/logging/log.h"
#include "common/zstd_compression.h"
#include "video_core/perf_counters.h"
#include "video_core/renderer_metal/mtl_common.h"
#include "video_core/renderer_metal/mtl_libraries.h"
#include "video_core/renderer_metal/mtl_pass_timer.h"

namespace Metal {

std::string DescribeMemory() {
    task_vm_info_data_t info{};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) !=
        KERN_SUCCESS) {
        return "unknown memory";
    }
    malloc_statistics_t heap{};
    malloc_zone_statistics(nullptr, &heap);
    return fmt::format("{} MB ({} graphics, {} heap, {} compressed)", info.phys_footprint >> 20,
                       info.ledger_tag_graphics_footprint >> 20, heap.size_in_use >> 20,
                       info.compressed >> 20);
}

namespace {
std::vector<u8> ReadAll(NSString* path) {
    NSData* data = [NSData dataWithContentsOfFile:path];
    const u8* const bytes = static_cast<const u8*>(data.bytes);
    return bytes ? std::vector<u8>(bytes, bytes + data.length) : std::vector<u8>{};
}

/// Text of a file without what's around it, nil if there's none
NSString* ReadText(NSString* path) {
    return [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

NSString* CachesFolder() {
    return NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES)
        .firstObject;
}

/// Writes the libraries that tools/metal-libraries/build.sh put into one file to a folder.
bool UnpackLibraries(NSString* packed, NSString* folder) {
    const std::vector<u8> all = Common::Compression::DecompressDataZSTD(ReadAll(packed));
    std::size_t at = 0;
    const auto number = [&] {
        u32 value = 0;
        if (all.size() - at >= sizeof(value)) {
            std::memcpy(&value, all.data() + at, sizeof(value));
            at += sizeof(value);
        }
        return value;
    };
    struct File {
        std::string name;
        std::size_t size;
    };
    constexpr u32 Most = 10000;
    std::vector<File> list(std::min(number(), Most));
    for (File& file : list) {
        const std::size_t length = number();
        file.size = number();
        if (length == 0 || length > all.size() - at) {
            return false;
        }
        file.name.assign(reinterpret_cast<const char*>(all.data() + at), length);
        at += length;
    }
    for (const File& file : list) {
        if (file.size > all.size() - at || file.name.find('/') != std::string::npos) {
            return false;
        }
        NSData* data = [NSData dataWithBytesNoCopy:const_cast<u8*>(all.data() + at)
                                            length:file.size
                                      freeWhenDone:NO];
        if (![data writeToFile:[folder stringByAppendingPathComponent:@(file.name.c_str())]
                    atomically:NO]) {
            return false;
        }
        at += file.size;
    }
    NSString* count = [NSString stringWithFormat:@"%zu", list.size()];
    return !list.empty() && at == all.size() &&
           [count writeToFile:[folder stringByAppendingPathComponent:@"count"]
                   atomically:NO
                     encoding:NSUTF8StringEncoding
                        error:nil];
}

/// Whether a folder has as many files as it had when it was unpacked. iOS can take some away.
bool HasAllFiles(NSString* folder) {
    NSString* count = ReadText([folder stringByAppendingPathComponent:@"count"]);
    NSArray<NSString*>* names =
        [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil];
    return count.length && static_cast<NSUInteger>(count.integerValue) + 1 == names.count;
}

/// Where the prebuilt libraries are. They're unpacked once for each set of them.
NSString* LibrariesFolder() {
    static NSString* const found = [] {
        @autoreleasepool {
            NSString* own =
                [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"metal"];
            NSString* key = ReadText([own stringByAppendingPathComponent:@"libraries.key"]);
            if (!key.length) {
                return own; // Not packed
            }
            NSFileManager* files = NSFileManager.defaultManager;
            NSString* caches = CachesFolder();
            NSString* name = [@"libraries-" stringByAppendingString:key];
            NSString* folder = [caches stringByAppendingPathComponent:name];
            if (HasAllFiles(folder)) {
                return folder;
            }
            const auto start = std::chrono::steady_clock::now();
            for (NSString* old in [files contentsOfDirectoryAtPath:caches error:nil]) {
                if ([old hasPrefix:@"libraries-"]) {
                    // Another version's, or one that wasn't finished
                    [files removeItemAtPath:[caches stringByAppendingPathComponent:old] error:nil];
                }
            }
            // It only gets its name once everything is there.
            NSString* part = [folder stringByAppendingString:@".part"];
            NSError* error = nil;
            if (![files createDirectoryAtPath:part
                    withIntermediateDirectories:YES
                                     attributes:nil
                                          error:&error] ||
                !UnpackLibraries([own stringByAppendingPathComponent:@"libraries.zst"], part) ||
                ![files moveItemAtPath:part toPath:folder error:&error]) {
                LOG_ERROR(Render, "Metal: the prebuilt libraries can't be unpacked: {}",
                          error ? error.localizedDescription.UTF8String : "");
                [files removeItemAtPath:part error:nil];
                return own;
            }
            LOG_INFO(Render, "Metal: prebuilt libraries unpacked in {:.0f} ms",
                     std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                               start)
                         .count());
            return folder;
        }
    }();
    return found;
}
} // Anonymous namespace

id<MTLLibrary> PrebuiltLibrary(id<MTLDevice> device, const std::string& name,
                               const std::string& source) {
    @autoreleasepool {
        NSString* base = [LibrariesFolder() stringByAppendingPathComponent:@(name.c_str())];
        NSString* hash = [NSString stringWithContentsOfFile:[base stringByAppendingString:@".hash"]
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (!hash || fmt::format("{:016x}", Libraries::SourceHash(source)) != hash.UTF8String) {
            return nil; // Not there, or made from another source
        }
        NSError* error = nil;
        id<MTLLibrary> library = [device
            newLibraryWithURL:[NSURL fileURLWithPath:[base stringByAppendingString:@".metallib"]]
                        error:&error];
        if (!library) {
            LOG_ERROR(Render, "Metal: prebuilt {} didn't load: {}", name,
                      error ? error.localizedDescription.UTF8String : "");
        }
        return library;
    }
}

namespace {
/// A file for one GPU as it's written for several (a Mach-O header with only that one)
std::vector<u8> AsUniversal(const std::vector<u8>& code) {
    constexpr u32 Start = 32;
    if (code.size() < 12) {
        return {};
    }
    std::vector<u8> out(Start);
    std::array<u32, 2> type{};
    std::memcpy(type.data(), code.data() + 4, sizeof(type));
    const std::array<u32, 7> header{0xCBFEBABE, 1,     type[0], type[1],
                                    Start,      static_cast<u32>(code.size()), 4};
    for (std::size_t i = 0; i < header.size(); ++i) {
        const u32 value = CFSwapInt32HostToBig(header[i]);
        std::memcpy(out.data() + i * sizeof(u32), &value, sizeof(u32));
    }
    out.insert(out.end(), code.begin(), code.end());
    return out;
}
} // Anonymous namespace

namespace {
NSString* FinishedFolder() {
    return [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"metal/finished"];
}

NSString* FinishedText(NSString* name) {
    return ReadText([FinishedFolder() stringByAppendingPathComponent:name]);
}

/// In the order of Libraries::FinishedGroups, each with what changes when its shaders do
NSArray<NSString*>* FinishedGroups() {
    return [FinishedText(@"groups") componentsSeparatedByString:@"\n"];
}

/// The device's own, made by PipelineCache::PrepareEverything
id<MTL4Archive> OwnPipelines(id<MTLDevice> device) {
    NSString* path = OwnPipelinesPath();
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        return nil;
    }
    NSError* error = nil;
    id<MTL4Archive> archive = [device newArchiveWithURL:[NSURL fileURLWithPath:path] error:&error];
    if (!archive) {
        LOG_ERROR(Render, "Metal: the pipelines made earlier can't be used: {}",
                  error ? error.localizedDescription.UTF8String : "");
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
    return archive;
}
} // Anonymous namespace

bool HasFinishedPipelines(id<MTLDevice> device) {
    // For tests: HONEYBEE_FINISHED=0 is a GPU the app has none for.
    if (const char* value = std::getenv("HONEYBEE_FINISHED"); value && *value == '0') {
        return false;
    }
    @autoreleasepool {
        NSArray<NSString*>* groups = FinishedGroups();
        if (groups.count != Libraries::FinishedGroups.size() || !FinishedText(@"bases").length) {
            return false;
        }
        NSString* name = [NSString
            stringWithFormat:@"%@-%@.zst", groups.firstObject, device.architecture.name];
        return [NSFileManager.defaultManager
            fileExistsAtPath:[FinishedFolder() stringByAppendingPathComponent:name]];
    }
}

NSString* FinishedKey() {
    NSString* key = FinishedText(@"key");
    return key.length ? key : [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
}

NSString* OwnPipelinesPath() {
    // Not with the caches, which iOS can empty: making them again would take minutes.
    NSString* folder = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                           NSUserDomainMask, YES)
                           .firstObject;
    NSString* name = [NSString stringWithFormat:@"pipelines-%@.metallib", FinishedKey()];
    return [folder stringByAppendingPathComponent:name];
}

namespace {
/// For each GPU, the one that its files are patches for (build.sh)
using Bases = std::map<std::string, std::string>;

Bases FinishedBases() {
    Bases out;
    for (NSString* line in [FinishedText(@"bases") componentsSeparatedByString:@"\n"]) {
        NSArray<NSString*>* names = [line componentsSeparatedByString:@" "];
        if (names.count == 2) {
            out.emplace(names[0].UTF8String, names[1].UTF8String);
        }
    }
    return out;
}

/// Unpacks a group's file for a GPU, after those that it's a patch for.
std::vector<u8> UnpackFinished(NSString* group, const std::string& gpu, const Bases& bases) {
    using namespace Common::Compression;
    constexpr std::size_t Most = 8;
    std::vector<std::string> chain{gpu};
    for (auto base = bases.find(gpu); base != bases.end() && chain.size() < Most;
         base = bases.find(chain.back())) {
        chain.push_back(base->second);
    }
    std::vector<u8> out;
    for (auto name = chain.rbegin(); name != chain.rend(); ++name) {
        NSString* file = [NSString stringWithFormat:@"%@-%s.zst", group, name->c_str()];
        const std::vector<u8> packed =
            ReadAll([FinishedFolder() stringByAppendingPathComponent:file]);
        out = out.empty() ? DecompressDataZSTD(packed) : DecompressPatchZSTD(packed, out);
        if (out.empty()) {
            break;
        }
    }
    return out;
}

/// One group's, unpacked if it isn't yet
id<MTL4Archive> FinishedGroup(id<MTLDevice> device, NSString* group, const Bases& bases,
                              NSString* path) {
    @autoreleasepool {
        const auto start = std::chrono::steady_clock::now();
        NSFileManager* files = NSFileManager.defaultManager;
        const auto open = [&](NSError** error) {
            return [device newArchiveWithURL:[NSURL fileURLWithPath:path] error:error];
        };
        if ([files fileExistsAtPath:path]) {
            if (id<MTL4Archive> archive = open(nil)) {
                return archive;
            }
        }
        NSString* gpu = device.architecture.name;
        const std::vector<u8> code = UnpackFinished(group, gpu.UTF8String, bases);
        NSError* error = nil;
        for (const bool universal : {false, true}) {
            const std::vector<u8> file = universal ? AsUniversal(code) : std::vector<u8>{};
            const std::vector<u8>& bytes = universal ? file : code;
            NSData* data = [NSData dataWithBytesNoCopy:const_cast<u8*>(bytes.data())
                                                length:bytes.size()
                                          freeWhenDone:NO];
            if (bytes.empty() ||
                ![data writeToFile:path options:NSDataWritingAtomic error:&error]) {
                break;
            }
            if (id<MTL4Archive> archive = open(&error)) {
                LOG_INFO(Render, "Metal: {} MB of finished pipelines unpacked in {:.0f} ms{}: {}",
                         bytes.size() >> 20,
                         std::chrono::duration<double, std::milli>(
                             std::chrono::steady_clock::now() - start)
                             .count(),
                         universal ? ", as a universal file" : "", group.UTF8String);
                return archive;
            }
        }
        [files removeItemAtPath:path error:nil];
        LOG_ERROR(Render, "Metal: the finished pipelines for {} can't be used: {}, {}",
                  gpu.UTF8String, group.UTF8String,
                  error ? error.localizedDescription.UTF8String : "they're damaged");
        return nil;
    }
}
} // Anonymous namespace

Archives FinishedPipelines(id<MTLDevice> device) {
    Archives out{};
    if (!HasFinishedPipelines(device)) {
        LOG_WARNING(Render, "Metal: no finished pipelines for {}",
                    device.architecture.name.UTF8String);
        out.fill(OwnPipelines(device));
        return out;
    }
    @autoreleasepool {
        NSArray<NSString*>* groups = FinishedGroups();
        const Bases bases = FinishedBases();
        const Bases* const all_bases = &bases; // Outlives the blocks
        NSString* caches = CachesFolder();
        const auto name = [](NSString* group) {
            return [NSString stringWithFormat:@"pipelines-%@.metallib", group];
        };
        NSMutableSet<NSString*>* wanted = [NSMutableSet set];
        for (NSString* group in groups) {
            [wanted addObject:name(group)];
        }
        NSFileManager* files = NSFileManager.defaultManager;
        for (NSString* old in [files contentsOfDirectoryAtPath:caches error:nil]) {
            if ([old hasPrefix:@"pipelines-"] && ![wanted containsObject:old]) {
                // Another version's
                [files removeItemAtPath:[caches stringByAppendingPathComponent:old] error:nil];
            }
        }
        id<MTL4Archive> __strong* const archives = out.data();
        const std::size_t count = std::min<std::size_t>(groups.count, out.size());
        dispatch_apply(count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                       ^(std::size_t i) {
                         archives[i] = FinishedGroup(
                             device, groups[i], *all_bases,
                             [caches stringByAppendingPathComponent:name(groups[i])]);
                       });
    }
    return out;
}

id<MTLLibrary> MakeLibrary(id<MTLDevice> device, const std::string& name,
                           const std::string& source) {
    if (id<MTLLibrary> library = PrebuiltLibrary(device, name, source)) {
        return library;
    }
    @autoreleasepool {
        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@(source.c_str())
                                                      options:nil
                                                        error:&error];
        if (!library) {
            LOG_ERROR(Render, "Metal: {} didn't compile: {}", name,
                      error ? error.localizedDescription.UTF8String : "");
        }
        return library;
    }
}

// Device -------------------------------------------------------------------------------------

Device::Device() {
    @autoreleasepool {
        device = MTLCreateSystemDefaultDevice();
        queue = [device newCommandQueueWithMaxCommandBufferCount:64];
        queue.label = @"Honeybee";
    }

    using VideoCore::PixelFormat;
    const auto set = [this](PixelFormat format, MTLPixelFormat native, bool conversion, u32 bytes) {
        FormatTraits& traits = format_table[static_cast<std::size_t>(format)];
        traits.native = native;
        traits.needs_conversion = conversion;
        traits.bytes_per_pixel = bytes;
    };
    // RGBA8 is flipped, RGB8 widened, and the 16-bit formats are kept as they are.
    set(PixelFormat::RGBA8, MTLPixelFormatRGBA8Unorm, true, 4);
    set(PixelFormat::RGB8, MTLPixelFormatRGBA8Unorm, true, 4);
    set(PixelFormat::RGB5A1, MTLPixelFormatA1BGR5Unorm, false, 2);
    set(PixelFormat::RGB565, MTLPixelFormatB5G6R5Unorm, false, 2);
    set(PixelFormat::RGBA4, MTLPixelFormatABGR4Unorm, false, 2);
    // The texture formats are decoded to RGBA8.
    for (u32 format = static_cast<u32>(PixelFormat::IA8);
         format <= static_cast<u32>(PixelFormat::ETC1A4); ++format) {
        set(static_cast<PixelFormat>(format), MTLPixelFormatRGBA8Unorm, false, 4);
    }
    set(PixelFormat::D16, MTLPixelFormatDepth16Unorm, false, 2);
    set(PixelFormat::D24, MTLPixelFormatDepth32Float, true, 4);
    set(PixelFormat::D24S8, MTLPixelFormatDepth32Float_Stencil8, true, 4);
    for (const PixelFormat format : {PixelFormat::D16, PixelFormat::D24, PixelFormat::D24S8}) {
        format_table[static_cast<std::size_t>(format)].is_depth = true;
    }
    format_table[static_cast<std::size_t>(PixelFormat::D24S8)].has_stencil = true;

    using VideoCore::CustomPixelFormat;
    const auto set_custom = [this](CustomPixelFormat format, MTLPixelFormat native) {
        FormatTraits& traits = custom_table[static_cast<std::size_t>(format)];
        traits.native = native;
        traits.bytes_per_pixel = 4;
    };
    set_custom(CustomPixelFormat::RGBA8, MTLPixelFormatRGBA8Unorm);
    set_custom(CustomPixelFormat::ASTC4, MTLPixelFormatASTC_4x4_LDR);
    set_custom(CustomPixelFormat::ASTC6, MTLPixelFormatASTC_6x6_LDR);
    set_custom(CustomPixelFormat::ASTC8, MTLPixelFormatASTC_8x8_LDR);
    if ([device supportsBCTextureCompression]) {
        set_custom(CustomPixelFormat::BC1, MTLPixelFormatBC1_RGBA);
        set_custom(CustomPixelFormat::BC3, MTLPixelFormatBC3_RGBA);
        set_custom(CustomPixelFormat::BC5, MTLPixelFormatBC5_RGUnorm);
        set_custom(CustomPixelFormat::BC7, MTLPixelFormatBC7_RGBAUnorm);
    }
}

Device::~Device() = default;

const FormatTraits& Device::GetTraits(VideoCore::PixelFormat format) const {
    const auto index = static_cast<std::size_t>(format);
    return index < format_table.size() ? format_table[index] : null_traits;
}

const FormatTraits& Device::GetTraits(VideoCore::CustomPixelFormat format) const {
    const auto index = static_cast<std::size_t>(format);
    return index < custom_table.size() ? custom_table[index] : null_traits;
}

// Scheduler ----------------------------------------------------------------------------------

Scheduler::Scheduler(Device& device_)
    : device{device_}, timer{PassTimer::Make(device_.Get())} {}

Scheduler::~Scheduler() {
    Finish();
}

namespace {
/// Counts the time of a finished command buffer, in seconds. They can overlap on the GPU: only
/// what isn't counted yet. Handlers of one queue run in order, on one thread at a time.
double CountGpuTime(id<MTLCommandBuffer> buffer) {
    static double last_end = 0.0;
    const double time = buffer.GPUEndTime - std::max(buffer.GPUStartTime, last_end);
    if (time <= 0.0) {
        return 0.0;
    }
    VideoCore::Bump(VideoCore::g_perf_counters.gpu_us, static_cast<u64>(time * 1e6));
    last_end = buffer.GPUEndTime;
    return time;
}
} // Anonymous namespace

id<MTLCommandBuffer> Scheduler::CommandBuffer() {
    if (!command_buffer) {
        @autoreleasepool {
            command_buffer = [device.Queue() commandBuffer];
            const u64 tick = current_tick;
            std::atomic<u64>* const done = &gpu_tick;
            std::atomic<double>* const time = &gpu_times[tick % KeptTimes];
            [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
              time->store(CountGpuTime(buffer) * 1e3, std::memory_order_relaxed);
              // Command buffers on one queue finish in order.
              u64 known = done->load(std::memory_order_relaxed);
              while (known < tick &&
                     !done->compare_exchange_weak(known, tick, std::memory_order_release)) {
              }
              if (buffer.status == MTLCommandBufferStatusError) {
                  LOG_ERROR(Render, "Metal: GPU work failed: {}",
                            buffer.error.localizedDescription.UTF8String);
              }
            }];
        }
    }
    return command_buffer;
}

void Scheduler::EndEncoding() {
    if (render_encoder) {
        if (on_end_render) {
            on_end_render();
        }
        [render_encoder endEncoding];
        render_encoder = nil;
    }
    if (blit_encoder) {
        [blit_encoder endEncoding];
        blit_encoder = nil;
    }
    if (compute_encoder) {
        [compute_encoder endEncoding];
        compute_encoder = nil;
    }
}

void Scheduler::ClearLater(const Clear& clear) {
    MarkWritten(clear.texture);
    if (clear.whole) {
        // What was to be cleared before is cleared again.
        std::erase_if(pending_clears,
                      [&](const Clear& other) { return other.texture == clear.texture; });
    }
    pending_clears.push_back(clear);
}

std::vector<Scheduler::Clear> Scheduler::EncodePendingClears(MTLRenderPassDescriptor* except) {
    std::vector<Clear> in_pass;
    if (pending_clears.empty()) {
        return in_pass;
    }
    const auto attached = [except](const Clear& clear) {
        if (!except) {
            return false;
        }
        MTLRenderPassAttachmentDescriptor* attachment =
            clear.depth ? static_cast<MTLRenderPassAttachmentDescriptor*>(except.depthAttachment)
                        : except.colorAttachments[0];
        return attachment.texture == clear.texture && attachment.level == 0 &&
               attachment.slice == 0;
    };
    std::vector<Clear> clears;
    clears.swap(pending_clears);
    for (const Clear& clear : clears) {
        if (attached(clear) && !clear.whole) {
            in_pass.push_back(clear); // Drawn as the pass begins
            const auto& [left, top, right, bottom] = clear.rect;
            if (std::min(left, right) == 0 && std::min(top, bottom) == 0 &&
                except.renderTargetWidth != 0 && except.renderTargetHeight != 0 &&
                std::max(left, right) >= except.renderTargetWidth &&
                std::max(top, bottom) >= except.renderTargetHeight) {
                // Over everything the pass covers: what was there needn't be loaded.
                const auto skip = [](MTLRenderPassAttachmentDescriptor* attachment) {
                    if (attachment.loadAction == MTLLoadActionLoad) {
                        attachment.loadAction = MTLLoadActionDontCare;
                    }
                };
                if (!clear.depth) {
                    skip(except.colorAttachments[0]);
                } else if (clear.stencil == (except.stencilAttachment.texture != nil)) {
                    skip(except.depthAttachment);
                    if (clear.stencil) {
                        skip(except.stencilAttachment);
                    }
                }
            }
            continue;
        }
        if (attached(clear)) {
            // The pass clears it as it starts, unless it overwrites it all anyway.
            if (clear.depth) {
                if (except.depthAttachment.loadAction == MTLLoadActionLoad) {
                    except.depthAttachment.loadAction = MTLLoadActionClear;
                    except.depthAttachment.clearDepth = clear.depth_value;
                }
                if (clear.stencil && except.stencilAttachment.texture == clear.texture &&
                    except.stencilAttachment.loadAction == MTLLoadActionLoad) {
                    except.stencilAttachment.loadAction = MTLLoadActionClear;
                    except.stencilAttachment.clearStencil = clear.stencil_value;
                }
            } else if (except.colorAttachments[0].loadAction == MTLLoadActionLoad) {
                except.colorAttachments[0].loadAction = MTLLoadActionClear;
                except.colorAttachments[0].clearColor = clear.color;
            }
            continue;
        }
        @autoreleasepool {
            // A pass of its own: all of it cleared as the load action, part of it drawn.
            const MTLLoadAction load = clear.whole ? MTLLoadActionClear : MTLLoadActionLoad;
            MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
            if (clear.depth) {
                pass.depthAttachment.texture = clear.texture;
                pass.depthAttachment.loadAction = load;
                pass.depthAttachment.storeAction = MTLStoreActionStore;
                pass.depthAttachment.clearDepth = clear.depth_value;
                if (clear.stencil) {
                    pass.stencilAttachment.texture = clear.texture;
                    pass.stencilAttachment.loadAction = load;
                    pass.stencilAttachment.storeAction = MTLStoreActionStore;
                    pass.stencilAttachment.clearStencil = clear.stencil_value;
                }
            } else {
                pass.colorAttachments[0].texture = clear.texture;
                pass.colorAttachments[0].loadAction = load;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                pass.colorAttachments[0].clearColor = clear.color;
            }
            MarkWritten(clear.texture);
            if (timer) {
                timer->Time(pass, Where::current());
            }
            id<MTLRenderCommandEncoder> encoder =
                [CommandBuffer() renderCommandEncoderWithDescriptor:pass];
            if (!clear.whole && clear_drawer) {
                clear_drawer(encoder, pass, clear);
            }
            [encoder endEncoding];
        }
    }
    return in_pass;
}

id<MTLBlitCommandEncoder> Scheduler::BlitEncoder(const Where& where) {
    if (before_encoder) {
        before_encoder(nil);
    }
    return UploadEncoder(where);
}

id<MTLBlitCommandEncoder> Scheduler::UploadEncoder(const Where& where) {
    if (!blit_encoder) {
        EndEncoding();
        EncodePendingClears();
        @autoreleasepool {
            MTLBlitPassDescriptor* pass = [MTLBlitPassDescriptor blitPassDescriptor];
            if (timer) {
                timer->Time(pass, where);
            }
            blit_encoder = [CommandBuffer() blitCommandEncoderWithDescriptor:pass];
        }
    }
    return blit_encoder;
}

id<MTLBlitCommandEncoder> Scheduler::EarlyEncoder(const Where& where) {
    if (!early_encoder) {
        @autoreleasepool {
            early_buffer = [device.Queue() commandBuffer];
            [early_buffer addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
              CountGpuTime(buffer);
              if (buffer.status == MTLCommandBufferStatusError) {
                  LOG_ERROR(Render, "Metal: uploads failed: {}",
                            buffer.error.localizedDescription.UTF8String);
              }
            }];
            MTLBlitPassDescriptor* pass = [MTLBlitPassDescriptor blitPassDescriptor];
            if (timer) {
                timer->Time(pass, where);
            }
            early_encoder = [early_buffer blitCommandEncoderWithDescriptor:pass];
        }
    }
    VideoCore::Bump(VideoCore::g_perf_counters.uploads_ahead);
    return early_encoder;
}

id<MTLComputeCommandEncoder> Scheduler::ComputeEncoder(const Where& where) {
    if (!compute_encoder) {
        if (before_encoder) {
            before_encoder(nil);
        }
        EndEncoding();
        EncodePendingClears();
        @autoreleasepool {
            MTLComputePassDescriptor* pass = [MTLComputePassDescriptor computePassDescriptor];
            if (timer) {
                timer->Time(pass, where);
            }
            compute_encoder = [CommandBuffer() computeCommandEncoderWithDescriptor:pass];
        }
    }
    return compute_encoder;
}

id<MTLRenderCommandEncoder> Scheduler::BeginRender(MTLRenderPassDescriptor* pass,
                                                   const Where& where) {
    if (before_encoder) {
        before_encoder(pass);
    }
    VideoCore::Bump(VideoCore::g_perf_counters.render_passes);
    ++num_passes;
    EndEncoding();
    for (u32 i = 0; i < 4; ++i) {
        MarkWritten(pass.colorAttachments[i].texture);
    }
    MarkWritten(pass.depthAttachment.texture);
    MarkWritten(pass.stencilAttachment.texture);
    const std::vector<Clear> in_pass = EncodePendingClears(pass);
    if (timer) {
        timer->Time(pass, where);
    }
    @autoreleasepool {
        render_encoder = [CommandBuffer() renderCommandEncoderWithDescriptor:pass];
    }
    for (const Clear& clear : in_pass) {
        if (clear_drawer) {
            clear_drawer(render_encoder, pass, clear);
        }
    }
    return render_encoder;
}

void Scheduler::Flush() {
    EndEncoding();
    EncodePendingClears();
    if (!command_buffer) {
        // Nothing recorded: the tick is done as soon as everything before it is.
        CommandBuffer();
    }
    if (early_buffer) { // (What draws with its textures waits for them: Metal keeps track.)
        [early_encoder endEncoding];
        [early_buffer commit];
        early_encoder = nil;
        early_buffer = nil;
    }
    @autoreleasepool {
        for (const auto& callback : on_submit) {
            callback(command_buffer);
        }
        if (timer) {
            timer->Submit(command_buffer);
        }
        [command_buffer commit];
    }
    last_committed = command_buffer;
    command_buffer = nil;
    used.clear();
    last_sent.store(current_tick, std::memory_order_relaxed);
    ++current_tick;
}

void Scheduler::Finish() {
    Flush();
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.vk_wait_us};
    @autoreleasepool {
        [last_committed waitUntilCompleted];
    }
}

void Scheduler::Wait(u64 tick) {
    if (IsFree(tick)) {
        return;
    }
    if (tick >= current_tick) {
        Flush();
    }
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.vk_wait_us};
    // Ends with the last buffer handed over, which is at least this one.
    while (!IsFree(tick)) {
        @autoreleasepool {
            [last_committed waitUntilCompleted];
        }
        if (!IsFree(tick)) {
            std::this_thread::yield();
        }
    }
}

void Scheduler::WaitWhile(u64 tick, const std::function<void()>& meanwhile) {
    if (IsFree(tick)) {
        return;
    }
    if (tick >= current_tick) {
        Flush();
    }
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.vk_wait_us};
    while (!IsFree(tick)) {
        meanwhile();
        std::this_thread::sleep_for(std::chrono::microseconds{500});
    }
}

// StreamBuffer -------------------------------------------------------------------------------

StreamBuffer::StreamBuffer(Device& device_, Scheduler& scheduler_, u32 size,
                           std::string_view label_, bool grows_)
    : device{device_}, scheduler{scheduler_}, label{label_}, grows{grows_} {
    Allocate(size);
}

StreamBuffer::~StreamBuffer() = default;

void StreamBuffer::Allocate(u32 size) {
    @autoreleasepool {
        // (The GPU's work keeps the one before for as long as it needs it.)
        buffer = [device.Get() newBufferWithLength:size options:MTLResourceStorageModeShared];
        buffer.label = [NSString stringWithUTF8String:label.c_str()];
        data = static_cast<u8*>(buffer.contents);
    }
    total_size = size;
    region_size = size / NumRegions;
    region_ticks = {};
    region_laps = {};
    cursor = 0;
}

bool StreamBuffer::IsInUse(u32 offset, u32 size, u64 for_lap) const {
    const u32 first = offset / region_size;
    const u32 last = std::min((offset + std::max(size, 1U) - 1) / region_size, NumRegions - 1);
    for (u32 region = first; region <= last; ++region) {
        if (region_laps[region] != for_lap && region_ticks[region] != 0 &&
            !scheduler.IsFree(region_ticks[region])) {
            return true;
        }
    }
    return false;
}

StreamBuffer::Mapping StreamBuffer::Map(u32 size, u32 alignment) {
    u32 offset = alignment > 1 ? Common::AlignUp(cursor, alignment) : cursor;
    bool invalidate = false;
    if (grows) {
        using namespace Common::Literals;
        constexpr u32 MostToAvoidWaits = 64_MiB;
        const bool starts_over = offset + size > total_size;
        const bool is_too_small = size > total_size;
        if (is_too_small || (total_size < MostToAvoidWaits &&
                             IsInUse(starts_over ? 0 : offset, size, lap + starts_over))) {
            Allocate(is_too_small ? Common::AlignUp(size, static_cast<u32>(1_MiB))
                                  : total_size * 2);
            offset = 0;
            invalidate = true;
            ++lap;
        }
    }
    ASSERT_MSG(size <= total_size, "Stream buffer request too big");
    if (offset + size > total_size) {
        offset = 0;
        invalidate = true;
        ++lap;
    }
    // Waits for the GPU to be done with what it read from these regions in the last lap.
    const u32 first = offset / region_size;
    const u32 last = std::min((offset + std::max(size, 1U) - 1) / region_size, NumRegions - 1);
    for (u32 region = first; region <= last; ++region) {
        if (region_laps[region] != lap) {
            if (region_ticks[region] != 0 && !scheduler.IsFree(region_ticks[region])) {
                scheduler.Wait(region_ticks[region]);
            }
            region_laps[region] = lap;
        }
    }
    cursor = offset;
    mapped_offset = offset;
    return {data + offset, offset, invalidate};
}

void StreamBuffer::Commit(u32 size) {
    if (size == 0) {
        return;
    }
    const u32 first = mapped_offset / region_size;
    const u32 last = std::min((mapped_offset + size - 1) / region_size, NumRegions - 1);
    const u64 tick = scheduler.CurrentTick();
    for (u32 region = first; region <= last; ++region) {
        region_ticks[region] = tick;
    }
    cursor = mapped_offset + size;
}

bool StreamBuffer::Reuse(u32 offset, u32 size, u64 written_lap) {
    // Not what is written over next: that would have to wait for the GPU then.
    const u32 ahead = offset >= cursor ? offset - cursor : offset + total_size - cursor;
    if (size == 0 || ahead < total_size / 4) {
        return false;
    }
    const u32 first = offset / region_size;
    const u32 last = std::min((offset + size - 1) / region_size, NumRegions - 1);
    for (u32 region = first; region <= last; ++region) {
        if (region_laps[region] != written_lap) {
            return false;
        }
    }
    const u64 tick = scheduler.CurrentTick();
    for (u32 region = first; region <= last; ++region) {
        region_ticks[region] = tick;
    }
    return true;
}

} // namespace Metal
