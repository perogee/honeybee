// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <atomic>
#include <functional>
#include <map>
#include <mutex>
#include <vector>
#include "video_core/renderer_metal/mtl_common.h"
#include "video_core/shader/generator/msl_pollen.h"
#include "video_core/shader/generator/profile.h"

namespace Metal {

/**
 * Pollen's blocks (Pollen::Blocks). They come with the app compiled halfway, which is all it takes
 * to join them. To be called, this device's GPU needs them finished. That's done once, while no
 * game runs, and kept in files of a few hundred blocks. A game that starts before that gets those
 * its draws need made on the spot.
 *
 * All of it can be used from any thread.
 */
class BlockStore {
public:
    static BlockStore& Get();

    /// Loads what there is, unless that's done. Can take a while.
    void Load(id<MTLDevice> device, const Pica::Shader::Profile& profile);
    bool IsLoaded() const {
        return loaded;
    }

    /// A block, or what goes between them where they're joined
    id<MTLFunction> Function(NSString* name) const;
    /// The library with the shader that calls them, by its place in Pollen::Frames; nil if there's
    /// none
    id<MTLLibrary> Caller(u32 frame) const;

    /// A finished block by its place in Pollen::Blocks. Makes it if it isn't there. nil if that
    /// fails.
    id<MTL4BinaryFunction> Take(u32 block, id<MTL4Compiler> compiler);

    /// The finished pipelines of the callers, nil if this device hasn't made them yet
    id<MTL4Archive> Callers();
    /// Makes and keeps those, then every block that's missing. Leaves off when stop says so.
    void Finish(NSArray<MTL4RenderPipelineDescriptor*>* callers, std::size_t threads,
                const std::function<bool()>& stop);
    /// Whether there's nothing left to do for that
    bool IsFinished() const {
        return finished;
    }

private:
    BlockStore() = default;

    /// The files, in the order they're made: the blocks that draws need most come first.
    static constexpr std::size_t BlocksPerFile = 500;

    NSString* PathOf(NSString* what) const;
    MTL4BinaryFunctionDescriptor* Describe(u32 block) const;
    /// Has something made by several threads at once and writes it to a file.
    /// @param make Makes one of them, with a compiler that notes what it makes
    /// @returns The file, opened. nil if it was stopped or something failed.
    id<MTL4Archive> MakeFile(NSString* what, std::size_t count, std::size_t threads,
                             const std::function<bool()>& stop,
                             const std::function<void(id<MTL4Compiler>, std::size_t)>& make);

    std::mutex load_mutex;
    std::atomic_bool loaded{};
    std::atomic_bool finished{};
    id<MTLDevice> device;
    NSString* folder;
    NSString* key; ///< Different for other blocks, another GPU or version of iOS
    std::array<id<MTLLibrary>, Pica::Shader::Generator::MSL::Pollen::NumBlockParts> libraries;
    std::vector<id<MTLLibrary>> callers;
    std::vector<u32> order;       ///< The blocks as the files have them
    std::vector<u32> places;      ///< Each block's place in that

    std::mutex mutex; ///< For what's below
    std::vector<id<MTL4Archive>> files; ///< nil: not there yet
    id<MTL4Archive> caller_file;
    std::map<u32, id<MTL4BinaryFunction>> taken;
};

} // namespace Metal
