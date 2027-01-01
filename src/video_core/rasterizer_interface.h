// Copyright 2015-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <atomic>
#include <functional>
#include "common/common_types.h"

namespace Pica {
struct OutputVertex;
}

namespace Pica {
struct DisplayTransferConfig;
struct MemoryFillConfig;
struct RegsInternal;
} // namespace Pica

namespace VideoCore {

enum class LoadCallbackStage {
    Prepare,
    Preload,
    Decompile,
    Build,
    CompileCode, ///< Compiling the game's CPU code ahead of time (value: percent of 100).
    DecodeCode,  ///< The same for the interpreter, which decodes it.
    Complete,
};
using DiskResourceLoadCallback =
    std::function<void(LoadCallbackStage, std::size_t, std::size_t, const std::string&)>;

class RasterizerInterface {
public:
    virtual ~RasterizerInterface() = default;

    /// Queues the primitive formed by the given vertices for rendering
    virtual void AddTriangle(const Pica::OutputVertex& v0, const Pica::OutputVertex& v1,
                             const Pica::OutputVertex& v2) = 0;

    /// Draw the current batch of triangles
    virtual void DrawTriangles() = 0;

    /// Notify rasterizer that all caches should be flushed to 3DS memory
    virtual void FlushAll() = 0;

    /// Notify rasterizer that any caches of the specified region should be flushed to 3DS memory
    virtual void FlushRegion(PAddr addr, u32 size) = 0;

    /// Whether the GPU drew something in the specified region that isn't in 3DS memory yet
    virtual bool IsRegionDirty(PAddr addr, u32 size) const {
        return false;
    }

    /// Notify rasterizer that any caches of the specified region should be invalidated
    virtual void InvalidateRegion(PAddr addr, u32 size) = 0;

    /// Notify rasterizer that any caches of the specified region should be flushed to 3DS memory
    /// and invalidated
    virtual void FlushAndInvalidateRegion(PAddr addr, u32 size) = 0;

    /// Removes as much state as possible from the rasterizer in preparation for a save/load state
    virtual void ClearAll(bool flush) = 0;

    /// Attempt to use a faster method to perform a display transfer with is_texture_copy = 0
    virtual bool AccelerateDisplayTransfer(const Pica::DisplayTransferConfig&) {
        return false;
    }

    /// Attempt to use a faster method to perform a display transfer with is_texture_copy = 1
    virtual bool AccelerateTextureCopy(const Pica::DisplayTransferConfig&) {
        return false;
    }

    /// Attempt to use a faster method to fill a region
    virtual bool AccelerateFill(const Pica::MemoryFillConfig&) {
        return false;
    }

    /// The next draws only have to reach these rows of the framebuffer, up to the last one
    /// without it, counted as in the viewport. Drawing more is fine.
    virtual void LimitRows([[maybe_unused]] u32 first, [[maybe_unused]] u32 last) {}

    /// Copies a row of a texture over another one next to it, only for how it looks: nothing has to
    /// know. Rows are in memory order.
    virtual void StretchTextureRow([[maybe_unused]] u32 unit, [[maybe_unused]] u32 row,
                                   [[maybe_unused]] u32 to) {}

    /// Whether every pixel of the next draw reads its own place in the picture it's drawn to, as
    /// texture unit 0, and is drawn once.
    virtual void ReadsInPlace([[maybe_unused]] bool in_place) {}

    /// Looks at a draw's registers when the game sends it, which is before it's drawn. That's on
    /// the thread that sends it. Returns whether there's something for PrepareSent.
    virtual bool SeeSent([[maybe_unused]] const Pica::RegsInternal& regs,
                         [[maybe_unused]] bool arrays) {
        return false;
    }
    /// On the drawing thread, between draws: makes what draws that were sent will need.
    virtual void PrepareSent() {}

    /// Attempt to draw using hardware shaders
    virtual bool AccelerateDrawBatch([[maybe_unused]] bool is_indexed) {
        return false;
    }

    /// Attempt to run a draw's vertex and geometry shaders on the GPU
    virtual bool AccelerateGeometryDraw([[maybe_unused]] bool is_indexed) {
        return false;
    }

    virtual void LoadDefaultDiskResources(
        [[maybe_unused]] const std::atomic_bool& stop_loading,
        [[maybe_unused]] const DiskResourceLoadCallback& callback) {}

    virtual void SwitchDiskResources([[maybe_unused]] u64 title_id) {}

    /// Waits, while the game loads, for work the renderer started in the background that the
    /// first scenes need (Metal: its ubershader pipelines, and the shaders of a list).
    virtual void FinishStartupWork([[maybe_unused]] const std::atomic_bool& stop_loading,
                                   [[maybe_unused]] const DiskResourceLoadCallback& callback) {}

    /// Notes the shaders the game draws with from now on.
    virtual void StartShaderList() {}
    /// Waits until they're all made, and writes them to a file. When it's stopped, what there is.
    virtual void SaveShaderList([[maybe_unused]] const std::string& path,
                                [[maybe_unused]] const std::atomic_bool& stop) {}
    /// Starts making the shaders in such a file, if it's there; FinishStartupWork waits for them.
    virtual void LoadShaderList([[maybe_unused]] const std::string& path) {}

    static void SetSwitchDiskResourcesCallback(const DiskResourceLoadCallback& callback) {
        switch_disk_resources_callback = callback;
    }

    void SetAccurateMul(bool accurate_mul_) {
        accurate_mul = accurate_mul_;
    }

protected:
    bool accurate_mul = false;

    // Rasterizer gets destroyed on reboot, so make the callback
    // static until a better solution is found.
    static DiskResourceLoadCallback switch_disk_resources_callback;
};
} // namespace VideoCore
