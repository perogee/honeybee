// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <numeric>
#include <string>
#include <fmt/format.h>
#include "common/logging/log.h"
#include "video_core/renderer_metal/mtl_blocks.h"
#include "video_core/renderer_metal/mtl_libraries.h"

namespace Metal {

namespace {
namespace Pollen = Pica::Shader::Generator::MSL::Pollen;

double MsSince(std::chrono::steady_clock::time_point start) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
        .count();
}

const char* Text(NSError* error) {
    return error ? error.localizedDescription.UTF8String : "";
}

NSString* FileName(std::size_t file) {
    return [NSString stringWithFormat:@"%02zu", file];
}

NSString* CallerFileName(bool rare) {
    return rare ? @"callers-rare" : @"callers";
}

/// Single steps that aren't wide are in the most shaders, then runs. There are thousands of wide
/// steps, each of them rare.
u32 RankOf(const Pollen::Mini& block) {
    return block.count > 1 ? 1 : block.steps[0].wide ? 2 : 0;
}

/// Whether it's what Metal was writing when the app was closed: it gives such files random names
/// until they're whole.
bool IsAbandoned(NSString* path) {
    constexpr NSTimeInterval LongestWrite = 600;
    if (![path.pathExtension isEqualToString:@"metallib"] ||
        ![[NSUUID alloc]
            initWithUUIDString:path.lastPathComponent.stringByDeletingPathExtension]) {
        return false;
    }
    NSDate* changed =
        [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
    return changed && -changed.timeIntervalSinceNow > LongestWrite;
}
} // Anonymous namespace

BlockStore& BlockStore::Get() {
    static BlockStore store;
    return store;
}

NSString* BlockStore::PathOf(NSString* what) const {
    NSString* name = [NSString stringWithFormat:@"blocks-%@-%@.metallib", key, what];
    return [folder stringByAppendingPathComponent:name];
}

void BlockStore::Load(id<MTLDevice> device_, const Pica::Shader::Profile& profile) {
    std::scoped_lock load_lock{load_mutex};
    if (loaded || device) {
        return; // Done, or it can't be
    }
    @autoreleasepool {
        const auto start = std::chrono::steady_clock::now();
        device = device_;
        std::string all_keys{device.architecture.name.UTF8String};
        all_keys += NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String;
        for (u32 i = 0; i < libraries.size(); ++i) {
            const std::string source = Pollen::BlocksKey(profile, i);
            libraries[i] = PrebuiltLibrary(device, fmt::format("blocks_{}", i), source);
            if (!libraries[i]) {
                LOG_ERROR(Render, "Metal: Pollen's blocks aren't there");
                finished = true;
                return;
            }
            all_keys += source;
        }
        const auto& frames = Pollen::Frames();
        for (u32 i = 0; i < frames.size(); ++i) {
            if (frames[i].shadow) {
                callers.push_back(nil);
                continue;
            }
            const std::string source = Pollen::GenerateCaller(profile, frames[i]);
            callers.push_back(PrebuiltLibrary(device, fmt::format("caller_{}", i), source));
            all_keys += source;
        }
        key = @(fmt::format("{:016x}", Libraries::SourceHash(all_keys)).c_str());

        const auto& blocks = Pollen::Blocks();
        order.resize(blocks.size());
        std::iota(order.begin(), order.end(), 0u);
        std::ranges::stable_sort(order, {}, [&](u32 block) { return RankOf(blocks[block]); });
        places.resize(order.size());
        for (u32 i = 0; i < order.size(); ++i) {
            places[order[i]] = i;
        }

        // Not with the caches, which iOS can empty
        folder = OwnPipelinesPath().stringByDeletingLastPathComponent;
        NSFileManager* names = NSFileManager.defaultManager;
        NSString* mine = [NSString stringWithFormat:@"blocks-%@-", key];
        for (NSString* old in [names contentsOfDirectoryAtPath:folder error:nil]) {
            NSString* path = [folder stringByAppendingPathComponent:old];
            if (([old hasPrefix:@"blocks-"] && ![old hasPrefix:mine]) || IsAbandoned(path)) {
                [names removeItemAtPath:path error:nil];
            }
        }
        const auto open = [&](NSString* what) -> id<MTL4Archive> {
            NSString* path = PathOf(what);
            if (![names fileExistsAtPath:path]) {
                return nil;
            }
            NSError* error = nil;
            id<MTL4Archive> file = [device newArchiveWithURL:[NSURL fileURLWithPath:path]
                                                       error:&error];
            if (!file) {
                LOG_ERROR(Render, "Metal: a file of blocks can't be used: {}", Text(error));
                [names removeItemAtPath:path error:nil];
            }
            return file;
        };
        std::size_t found = 0;
        {
            std::scoped_lock lock{mutex};
            files.resize((order.size() + BlocksPerFile - 1) / BlocksPerFile);
            for (std::size_t i = 0; i < files.size(); ++i) {
                files[i] = open(FileName(i));
                found += files[i] != nil;
            }
            caller_files = {open(CallerFileName(false)), open(CallerFileName(true))};
            finished = found == files.size() && caller_files[0] && caller_files[1];
        }
        LOG_INFO(Render,
                 "Metal: {} of {} files with Pollen's blocks are here, callers {}, {:.0f} ms",
                 found, files.size(), (caller_files[0] != nil) + (caller_files[1] != nil),
                 MsSince(start));
        loaded = true;
    }
}

id<MTLFunction> BlockStore::Function(NSString* name) const {
    for (id<MTLLibrary> library : libraries) {
        if (id<MTLFunction> function = [library newFunctionWithName:name]) {
            return function;
        }
    }
    return nil;
}

id<MTLLibrary> BlockStore::Caller(u32 frame) const {
    return loaded && frame < callers.size() ? callers[frame] : nil;
}

MTL4BinaryFunctionDescriptor* BlockStore::Describe(u32 block) const {
    MTL4LibraryFunctionDescriptor* function = [MTL4LibraryFunctionDescriptor new];
    function.library = libraries[block % libraries.size()];
    function.name = @(Pollen::BlockName(Pollen::Blocks()[block]).c_str());
    MTL4BinaryFunctionDescriptor* desc = [MTL4BinaryFunctionDescriptor new];
    desc.name = function.name;
    desc.functionDescriptor = function;
    return desc;
}

id<MTL4BinaryFunction> BlockStore::Take(u32 block, id<MTL4Compiler> compiler) {
    id<MTL4Archive> file = nil;
    {
        std::scoped_lock lock{mutex};
        if (const auto it = taken.find(block); it != taken.end()) {
            return it->second;
        }
        file = files[places[block] / BlocksPerFile];
    }
    MTL4BinaryFunctionDescriptor* desc = Describe(block);
    id<MTL4BinaryFunction> made = [file newBinaryFunctionWithDescriptor:desc error:nil];
    if (!made && !compiler) {
        return nil;
    }
    if (!made) {
        NSError* error = nil;
        made = [compiler newBinaryFunctionWithDescriptor:desc
                                     compilerTaskOptions:nil
                                                   error:&error];
        if (!made) {
            LOG_ERROR(Render, "Metal: {} couldn't be made: {}", desc.name.UTF8String, Text(error));
        } else if (file) {
            LOG_WARNING(Render, "Metal: {} wasn't in its file", desc.name.UTF8String);
        }
    }
    std::scoped_lock lock{mutex};
    return taken.try_emplace(block, made).first->second;
}

id<MTL4Archive> BlockStore::Callers(bool rare) {
    std::scoped_lock lock{mutex};
    return caller_files[rare];
}

id<MTL4Archive> BlockStore::MakeFile(
    NSString* what, std::size_t count, std::size_t threads, const std::function<bool()>& stop,
    const std::function<void(id<MTL4Compiler>, std::size_t)>& make) {
    @autoreleasepool {
        MTL4PipelineDataSetSerializerDescriptor* noting =
            [MTL4PipelineDataSetSerializerDescriptor new];
        noting.configuration = MTL4PipelineDataSetSerializerConfigurationCaptureBinaries;
        id<MTL4PipelineDataSetSerializer> kept =
            [device newPipelineDataSetSerializerWithDescriptor:noting];
        MTL4CompilerDescriptor* compiling = [MTL4CompilerDescriptor new];
        compiling.pipelineDataSetSerializer = kept;
        NSMutableArray<id<MTL4Compiler>>* compilers = [NSMutableArray array];
        for (std::size_t i = 0; i < threads; ++i) {
            if (id<MTL4Compiler> compiler = [device newCompilerWithDescriptor:compiling
                                                                        error:nil]) {
                [compilers addObject:compiler];
            }
        }
        if (compilers.count == 0) {
            return nil;
        }
        std::atomic_size_t next{0};
        auto* const next_one = &next;
        const auto* const stops = &stop;
        const auto* const makes = &make;
        // (Comes back when all are done.)
        dispatch_apply(compilers.count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                       ^(std::size_t thread) {
                         while (!(*stops)()) {
                             const std::size_t i = (*next_one)++;
                             if (i >= count) {
                                 break;
                             }
                             @autoreleasepool {
                                 (*makes)(compilers[thread], i);
                             }
                         }
                       });
        if (stop()) {
            return nil;
        }
        [NSFileManager.defaultManager createDirectoryAtPath:folder
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:nil];
        // It only gets its name once it's whole.
        NSURL* url = [NSURL fileURLWithPath:PathOf(what)];
        NSURL* part = [NSURL fileURLWithPath:PathOf([what stringByAppendingString:@"-part"])];
        NSError* error = nil;
        [NSFileManager.defaultManager removeItemAtURL:part error:nil];
        if (![kept serializeAsArchiveAndFlushToURL:part error:&error] ||
            ![NSFileManager.defaultManager moveItemAtURL:part toURL:url error:&error]) {
            LOG_ERROR(Render, "Metal: blocks {} couldn't be kept: {}", what.UTF8String,
                      Text(error));
            [NSFileManager.defaultManager removeItemAtURL:part error:nil];
            return nil;
        }
        [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        id<MTL4Archive> file = [device newArchiveWithURL:url error:&error];
        if (!file) {
            LOG_ERROR(Render, "Metal: blocks {} can't be used: {}", what.UTF8String, Text(error));
        }
        return file;
    }
}

namespace {
/// The caller at this place, counted without an output first, then with each
MTL4RenderPipelineDescriptor* WithOutput(NSArray<MTL4RenderPipelineDescriptor*>* callers,
                                         NSArray<MTL4RenderPipelineDescriptor*>* outputs,
                                         std::size_t place) {
    MTL4RenderPipelineDescriptor* caller = callers[place % callers.count];
    if (place < callers.count) {
        return caller;
    }
    MTL4RenderPipelineDescriptor* out = [caller copy];
    out.colorAttachments[0] = outputs[place / callers.count - 1].colorAttachments[0];
    return out;
}

/// As a caller is linked: which blocks it gets isn't part of what's kept.
MTL4RenderPipelineDynamicLinkingDescriptor* CallerLinking() {
    MTL4RenderPipelineDynamicLinkingDescriptor* linking =
        [MTL4RenderPipelineDynamicLinkingDescriptor new];
    linking.fragmentLinkingDescriptor.maxCallStackDepth = 1;
    return linking;
}
} // Anonymous namespace

void BlockStore::WarmUp(NSArray<MTL4RenderPipelineDescriptor*>* all_callers,
                        NSArray<MTL4RenderPipelineDescriptor*>* outputs) {
    const auto start = std::chrono::steady_clock::now();
    std::size_t blocks = 0;
    for (std::size_t i = 0; i < std::min(BlocksPerFile, order.size()); ++i) {
        @autoreleasepool {
            blocks += Take(order[i], nil) != nil;
        }
    }
    const double taken = MsSince(start);
    id<MTL4Archive> file = Callers();
    const std::size_t count = all_callers.count * (1 + outputs.count);
    NSMutableArray<id<MTLRenderPipelineState>>* found = [NSMutableArray array];
    for (std::size_t i = 0; i < count; ++i) {
        @autoreleasepool {
            id<MTLRenderPipelineState> state =
                [file newRenderPipelineStateWithDescriptor:WithOutput(all_callers, outputs, i)
                                  dynamicLinkingDescriptor:CallerLinking()
                                                     error:nil];
            if (state) {
                [found addObject:state];
            }
        }
    }
    warm_callers = found;
    LOG_INFO(Render,
             "Metal: {} blocks ready to be called after {:.0f} ms, {} of {} callers after {:.0f}, "
             "{}",
             blocks, taken, static_cast<std::size_t>(found.count), count, MsSince(start),
             DescribeMemory());
}

void BlockStore::Finish(NSArray<MTL4RenderPipelineDescriptor*>* all_callers,
                        const std::array<NSArray<MTL4RenderPipelineDescriptor*>*, 2>& outputs,
                        std::size_t threads, const std::function<bool()>& stop) {
    if (!loaded || finished) {
        return;
    }
    const auto start = std::chrono::steady_clock::now();
    std::size_t made = 0;
    const auto make_callers = [&](bool rare) {
        if (Callers(rare)) {
            return;
        }
        const auto began = std::chrono::steady_clock::now();
        NSArray<MTL4RenderPipelineDescriptor*>* mine = outputs[rare];
        // Those without an output are in the first file only.
        const std::size_t skipped = rare ? all_callers.count : 0;
        const std::size_t count = all_callers.count * (1 + mine.count) - skipped;
        id<MTL4Archive> file = MakeFile(
            CallerFileName(rare), count, threads, stop,
            [all_callers, mine, skipped](id<MTL4Compiler> compiler, std::size_t i) {
                NSError* error = nil;
                if (![compiler newRenderPipelineStateWithDescriptor:WithOutput(all_callers, mine,
                                                                               skipped + i)
                                           dynamicLinkingDescriptor:CallerLinking()
                                                compilerTaskOptions:nil
                                                              error:&error]) {
                    LOG_ERROR(Render, "Metal: a caller of blocks couldn't be made: {}",
                              Text(error));
                }
            });
        if (file) {
            LOG_INFO(Render, "Metal: {} callers of Pollen's blocks made in {:.0f} ms", count,
                     MsSince(began));
            std::scoped_lock lock{mutex};
            caller_files[rare] = file;
        }
    };
    make_callers(false);
    if (stop()) {
        return;
    }
    for (std::size_t i = 0; i < files.size(); ++i) {
        {
            std::scoped_lock lock{mutex};
            if (files[i]) {
                continue;
            }
        }
        const std::size_t first = i * BlocksPerFile;
        id<MTL4Archive> file = MakeFile(
            FileName(i), std::min(BlocksPerFile, order.size() - first), threads, stop,
            [&](id<MTL4Compiler> compiler, std::size_t at) {
                NSError* error = nil;
                if (![compiler newBinaryFunctionWithDescriptor:Describe(order[first + at])
                                           compilerTaskOptions:nil
                                                         error:&error]) {
                    LOG_ERROR(Render, "Metal: a block couldn't be made: {}", Text(error));
                }
            });
        if (!file) {
            break; // Stopped, or the others won't work either
        }
        ++made;
        std::scoped_lock lock{mutex};
        files[i] = file;
    }
    if (!stop()) {
        make_callers(true);
    }
    std::size_t missing = 0;
    {
        std::scoped_lock lock{mutex};
        missing = std::ranges::count_if(files, [](id<MTL4Archive> file) { return !file; });
        // Without a file, blocks are made when a draw needs them. There's no use in trying again.
        finished = !stop() || (missing == 0 && caller_files[1]);
    }
    LOG_INFO(Render, "Metal: {} files with blocks made in {:.1f} s, {} missing", made,
             MsSince(start) / 1000.0, missing);
}

} // namespace Metal
