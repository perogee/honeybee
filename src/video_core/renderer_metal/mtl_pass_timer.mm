// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include "video_core/renderer_metal/mtl_pass_timer.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <mutex>
#include <string_view>
#include <fmt/format.h>
#include "common/logging/log.h"
#include "video_core/perf_counters.h"

namespace Metal {

namespace {
constexpr u32 TimesPerPass = 4; // Vertices begin and end, pixels begin and end
constexpr u32 PassesPerBuffer = 1024;
constexpr u64 FramesPerReport = 300;

const char* Name(MTLLoadAction action) {
    return action == MTLLoadActionLoad ? "load" : action == MTLLoadActionClear ? "clear" : "any";
}

std::string Name(MTLRenderPassAttachmentDescriptor* attachment) {
    id<MTLTexture> texture = attachment.texture;
    if (!texture) {
        return "-";
    }
    return fmt::format("{}x{} f{} {}{}", texture.width, texture.height,
                       static_cast<u32>(texture.pixelFormat), Name(attachment.loadAction),
                       attachment.storeAction == MTLStoreActionStore ? " store" : "");
}

std::string Name(const PassTimer::Where& where) {
    // Only the function: "void Metal::A::B(int)" -> "A::B"
    std::string_view name = where.function_name();
    name = name.substr(0, name.find('('));
    if (const auto space = name.rfind(' '); space != name.npos) {
        name.remove_prefix(space + 1);
    }
    if (const auto space = name.find("Metal::"); space != name.npos) {
        name.remove_prefix(space + 7);
    }
    return fmt::format("{}:{}", name, where.line());
}
} // Anonymous namespace

struct PassTimer::Shared {
    id<MTLDevice> device;
    id<MTLCounterSet> set;
    std::mutex mutex;
    std::vector<id<MTLCounterSampleBuffer>> free;
    struct Total {
        u64 passes = 0;
        double vertex = 0.0; ///< GPU ticks
        double pixel = 0.0;
    };
    std::map<std::string, Total> totals;
    double busy_ms = 0.0; ///< Of whole command buffers
    u64 first_frame = 0;
    MTLTimestamp cpu_start = 0, gpu_start = 0;
    std::chrono::steady_clock::time_point clock_start;
    std::FILE* file = nullptr;
    u64 buffers = 0;

    void Done(id<MTLCounterSampleBuffer> buffer, const std::vector<std::string>& kinds,
              double buffer_ms, u64 submitted_frame) {
        NSData* data = [buffer resolveCounterRange:NSMakeRange(0, kinds.size() * TimesPerPass)];
        const auto* times = static_cast<const MTLCounterResultTimestamp*>(data.bytes);
        std::scoped_lock lock{mutex};
        free.push_back(buffer);
        busy_ms += buffer_ms;
        ++buffers;
        for (std::size_t i = 0; times && i < kinds.size(); ++i) {
            const auto length = [&](std::size_t first) {
                const u64 begin = times[i * TimesPerPass + first].timestamp;
                const u64 end = times[i * TimesPerPass + first + 1].timestamp;
                const bool timed = begin != 0 && begin != MTLCounterErrorValue &&
                                   end != MTLCounterErrorValue && end > begin;
                return timed ? static_cast<double>(end - begin) : 0.0;
            };
            if (file) {
                // Frame, command buffer, when its vertices and pixels began and ended, kind
                const auto* time = times + i * TimesPerPass;
                std::fprintf(file, "%llu;%llu;%llu;%llu;%llu;%llu;%s\n", submitted_frame, buffers,
                             time[0].timestamp, time[1].timestamp, time[2].timestamp,
                             time[3].timestamp, kinds[i].c_str());
            }
            Total& total = totals[kinds[i]];
            ++total.passes;
            total.vertex += length(0);
            total.pixel += length(2);
        }
        const u64 frame = VideoCore::g_perf_counters.frames_presented.load();
        if (frame >= first_frame + FramesPerReport) {
            Report(frame);
        }
    }

    void Report(u64 frame) {
        MTLTimestamp cpu_now = 0, gpu_now = 0;
        [device sampleTimestamps:&cpu_now gpuTimestamp:&gpu_now];
        const double ns = std::chrono::duration<double, std::nano>(
                              std::chrono::steady_clock::now() - clock_start)
                              .count();
        const double frames = static_cast<double>(frame - first_frame);
        const double us = gpu_now > gpu_start ? ns / 1e3 / (gpu_now - gpu_start) / frames : 0.0;

        std::vector<std::pair<std::string, Total>> sorted{totals.begin(), totals.end()};
        std::ranges::sort(sorted, [](const auto& a, const auto& b) {
            return a.second.vertex + a.second.pixel > b.second.vertex + b.second.pixel;
        });
        LOG_INFO(Render, "Pass times, frames {}-{}: {:.2f} ms of GPU per frame", first_frame, frame,
                 busy_ms / frames);
        for (const auto& [kind, total] : sorted) {
            LOG_INFO(Render, "Pass times: {:7.1f} us pixels {:7.1f} us vertices {:5.2f} passes: {}",
                     total.pixel * us, total.vertex * us, total.passes / frames, kind);
        }
        totals.clear();
        busy_ms = 0.0;
        first_frame = frame;
    }
};

std::unique_ptr<PassTimer> PassTimer::Make(id<MTLDevice> device) {
    const char* on = std::getenv("HONEYBEE_METAL_PASS_TIMES");
    if (!on || *on == '0' || *on == '\0' ||
        ![device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) {
        return nullptr;
    }
    for (id<MTLCounterSet> set in device.counterSets) {
        if ([set.name isEqualToString:MTLCommonCounterSetTimestamp]) {
            return std::make_unique<PassTimer>(device, set);
        }
    }
    return nullptr;
}

PassTimer::PassTimer(id<MTLDevice> device, id<MTLCounterSet> set)
    : shared{std::make_shared<Shared>()} {
    shared->device = device;
    shared->set = set;
    [device sampleTimestamps:&shared->cpu_start gpuTimestamp:&shared->gpu_start];
    shared->clock_start = std::chrono::steady_clock::now();
    const char* const on = std::getenv("HONEYBEE_METAL_PASS_TIMES");
    if (on && *on != '1') {
        shared->file = std::fopen(on, "w");
    }
}

PassTimer::~PassTimer() = default;

u32 PassTimer::Take(std::string kind) {
    if (!samples) {
        std::scoped_lock lock{shared->mutex};
        if (!shared->free.empty()) {
            samples = shared->free.back();
            shared->free.pop_back();
        } else {
            MTLCounterSampleBufferDescriptor* desc = [MTLCounterSampleBufferDescriptor new];
            desc.counterSet = shared->set;
            desc.storageMode = MTLStorageModeShared;
            desc.sampleCount = PassesPerBuffer * TimesPerPass;
            samples = [shared->device newCounterSampleBufferWithDescriptor:desc error:nil];
        }
    }
    if (!samples || kinds.size() >= PassesPerBuffer) {
        return ~0u;
    }
    kinds.push_back(std::move(kind));
    return static_cast<u32>(kinds.size() - 1) * TimesPerPass;
}

void PassTimer::Time(MTLRenderPassDescriptor* pass, const Where& where) {
    const std::string area =
        pass.renderTargetWidth != 0
            ? fmt::format(", area {}x{}", pass.renderTargetWidth, pass.renderTargetHeight)
            : "";
    const u32 first =
        Take(fmt::format("{}, color {}, depth {}{}", Name(where), Name(pass.colorAttachments[0]),
                         Name(pass.depthAttachment), area));
    if (first == ~0u) {
        return;
    }
    MTLRenderPassSampleBufferAttachmentDescriptor* times = pass.sampleBufferAttachments[0];
    times.sampleBuffer = samples;
    times.startOfVertexSampleIndex = first;
    times.endOfVertexSampleIndex = first + 1;
    times.startOfFragmentSampleIndex = first + 2;
    times.endOfFragmentSampleIndex = first + 3;
}

void PassTimer::Time(MTLBlitPassDescriptor* pass, const Where& where) {
    const u32 first = Take(fmt::format("copy, {}", Name(where)));
    if (first != ~0u) {
        pass.sampleBufferAttachments[0].sampleBuffer = samples;
        pass.sampleBufferAttachments[0].startOfEncoderSampleIndex = first + 2;
        pass.sampleBufferAttachments[0].endOfEncoderSampleIndex = first + 3;
    }
}

void PassTimer::Time(MTLComputePassDescriptor* pass, const Where& where) {
    const u32 first = Take(fmt::format("compute, {}", Name(where)));
    if (first != ~0u) {
        pass.sampleBufferAttachments[0].sampleBuffer = samples;
        pass.sampleBufferAttachments[0].startOfEncoderSampleIndex = first + 2;
        pass.sampleBufferAttachments[0].endOfEncoderSampleIndex = first + 3;
    }
}

void PassTimer::Submit(id<MTLCommandBuffer> buffer) {
    if (!samples) {
        return;
    }
    std::shared_ptr<Shared> state = shared;
    id<MTLCounterSampleBuffer> times = samples;
    const std::vector<std::string> timed = std::move(kinds);
    kinds.clear();
    samples = nil;
    const u64 frame = VideoCore::g_perf_counters.frames_presented.load() + 1;
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
      state->Done(times, timed, (done.GPUEndTime - done.GPUStartTime) * 1e3, frame);
    }];
}

} // namespace Metal
