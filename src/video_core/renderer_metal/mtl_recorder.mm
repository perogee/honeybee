// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include "common/logging/log.h"
#include "video_core/renderer_metal/mtl_recorder.h"

namespace Metal {

namespace {

constexpr int FramesPerSecond = 60;
constexpr int BitsPerSecond = 60'000'000;
/// Pictures on their way to the video at once
constexpr int MaxWaiting = 12;

/// Adds up a mix of every pixel's color and place, in two ways: the order doesn't matter.
constexpr const char* HashSource = R"(
#include <metal_stdlib>
using namespace metal;

uint stir(uint value) {
    value ^= value >> 16;
    value *= 0x85EBCA6Bu;
    value ^= value >> 13;
    value *= 0xC2B2AE35u;
    return value ^ (value >> 16);
}

kernel void picture_hash(texture2d<float> picture [[texture(0)]],
                         device atomic_uint* sums [[buffer(0)]],
                         uint2 at [[thread_position_in_grid]]) {
    const uint pixel = pack_float_to_unorm4x8(picture.read(at));
    const uint place = at.y * picture.get_width() + at.x + 1;
    const uint a = simd_sum(stir(pixel + stir(place)));
    const uint b = simd_sum(stir(pixel ^ stir(place * 0x9E3779B1u)));
    if (simd_is_first()) {
        atomic_fetch_add_explicit(&sums[0], a, memory_order_relaxed);
        atomic_fetch_add_explicit(&sums[1], b, memory_order_relaxed);
    }
}
)";

bool WaitsForEncoder() {
    static const bool waits = [] {
        const char* sync = std::getenv("HONEYBEE_METAL_SYNC");
        return sync && *sync == '1';
    }();
    return waits;
}

} // namespace

/// The files. Its queue writes them, one picture after another.
struct Recorder::Output {
    ~Output() {
        if (cache) {
            CFRelease(cache);
        }
        if (hashes) {
            std::fclose(hashes);
        }
    }

    void Write(CVPixelBufferRef pixels, u64 frame, id<MTLBuffer> sums) {
        while (!input.readyForMoreMediaData && writer.status == AVAssetWriterStatusWriting) {
            std::this_thread::sleep_for(std::chrono::milliseconds{1});
        }
        const CMTime time = CMTimeMake(static_cast<int64_t>(frame), FramesPerSecond);
        if (!started) {
            started = true;
            [writer startSessionAtSourceTime:kCMTimeZero];
        }
        if (writer.status != AVAssetWriterStatusWriting ||
            ![adaptor appendPixelBuffer:pixels withPresentationTime:time]) {
            if (!failed) {
                failed = true;
                LOG_ERROR(Render, "The recording stopped at frame {}: {}", frame,
                          writer.error ? writer.error.localizedDescription.UTF8String : "?");
            }
            return;
        }
        const u32* const sum = static_cast<const u32*>(sums.contents);
        std::fprintf(hashes, "%llu,%08x%08x\n", static_cast<unsigned long long>(frame), sum[0],
                     sum[1]);
        if (++written % FramesPerSecond == 0) {
            std::fflush(hashes);
        }
    }

    AVAssetWriter* writer;
    AVAssetWriterInput* input;
    AVAssetWriterInputPixelBufferAdaptor* adaptor;
    dispatch_queue_t queue;
    CVMetalTextureCacheRef cache = nullptr;
    std::FILE* hashes = nullptr;
    std::atomic<int> waiting{0};
    u64 written = 0;
    u64 left_out = 0; ///< Only the drawing thread's
    bool started = false;
    std::atomic<bool> failed{false};
};

Recorder::Recorder(Device& device_, Scheduler& scheduler_)
    : device{device_}, scheduler{scheduler_}, output{std::make_shared<Output>()} {}

std::unique_ptr<Recorder> Recorder::Create(Device& device, Scheduler& scheduler, u32 width,
                                           u32 height) {
    const char* const path = std::getenv("HONEYBEE_RECORD");
    if (!path || !*path) {
        return nullptr;
    }
    std::unique_ptr<Recorder> recorder{new Recorder(device, scheduler)};
    Output& out = *recorder->output;

    NSError* error = nil;
    id<MTLLibrary> library = [device.Get() newLibraryWithSource:@(HashSource)
                                                        options:nil
                                                          error:&error];
    id<MTLFunction> function = [library newFunctionWithName:@"picture_hash"];
    if (function) {
        recorder->hash_pipeline = [device.Get() newComputePipelineStateWithFunction:function
                                                                              error:&error];
    }
    if (!recorder->hash_pipeline) {
        LOG_ERROR(Render, "No recording, its shader failed: {}",
                  error ? error.localizedDescription.UTF8String : "?");
        return nullptr;
    }

    NSString* const base = @(path);
    NSURL* const url = [NSURL fileURLWithPath:[base stringByAppendingPathExtension:@"mov"]];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    out.writer = [AVAssetWriter assetWriterWithURL:url
                                          fileType:AVFileTypeQuickTimeMovie
                                             error:&error];
    out.hashes = std::fopen([base stringByAppendingPathExtension:@"csv"].UTF8String, "w");
    if (!out.writer || !out.hashes ||
        CVMetalTextureCacheCreate(nullptr, nullptr, device.Get(), nullptr, &out.cache) !=
            kCVReturnSuccess) {
        LOG_ERROR(Render, "Can't record to {}: {}", path,
                  error ? error.localizedDescription.UTF8String : "?");
        return nullptr;
    }
    std::fputs("frame,picture_hash\n", out.hashes);
    // The video can be played up to its last whole second even if the app is closed meanwhile.
    out.writer.movieFragmentInterval = CMTimeMake(1, 1);
    NSDictionary* const compression = @{
        AVVideoAverageBitRateKey : @(BitsPerSecond),
        AVVideoMaxKeyFrameIntervalKey : @1, // Every picture stands alone.
        AVVideoAllowFrameReorderingKey : @NO,
        AVVideoExpectedSourceFrameRateKey : @(FramesPerSecond),
    };
    out.input = [AVAssetWriterInput
        assetWriterInputWithMediaType:AVMediaTypeVideo
                       outputSettings:@{
                           AVVideoCodecKey : AVVideoCodecTypeHEVC,
                           AVVideoWidthKey : @(width),
                           AVVideoHeightKey : @(height),
                           AVVideoCompressionPropertiesKey : compression,
                           AVVideoColorPropertiesKey : @{
                               AVVideoColorPrimariesKey : AVVideoColorPrimaries_ITU_R_709_2,
                               AVVideoTransferFunctionKey : AVVideoTransferFunction_ITU_R_709_2,
                               AVVideoYCbCrMatrixKey : AVVideoYCbCrMatrix_ITU_R_709_2,
                           },
                       }];
    out.input.expectsMediaDataInRealTime = YES;
    out.input.mediaTimeScale = FramesPerSecond;
    out.adaptor = [AVAssetWriterInputPixelBufferAdaptor
        assetWriterInputPixelBufferAdaptorWithAssetWriterInput:out.input
                                   sourcePixelBufferAttributes:@{
                                       (id)kCVPixelBufferPixelFormatTypeKey :
                                           @(kCVPixelFormatType_32BGRA),
                                       (id)kCVPixelBufferWidthKey : @(width),
                                       (id)kCVPixelBufferHeightKey : @(height),
                                       (id)kCVPixelBufferMetalCompatibilityKey : @YES,
                                       (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
                                   }];
    if (![out.writer canAddInput:out.input]) {
        LOG_ERROR(Render, "Can't record {}x{} video", width, height);
        return nullptr;
    }
    [out.writer addInput:out.input];
    if (![out.writer startWriting]) {
        LOG_ERROR(Render, "Can't start the recording: {}",
                  out.writer.error ? out.writer.error.localizedDescription.UTF8String : "?");
        return nullptr;
    }
    out.queue = dispatch_queue_create("honeybee.recorder", DISPATCH_QUEUE_SERIAL);
    LOG_INFO(Render, "Recording {}x{} to {}.mov", width, height, path);
    return recorder;
}

Recorder::~Recorder() {
    if (!output->queue) {
        return;
    }
    // The GPU is done, so every picture is in the queue by now.
    dispatch_sync(output->queue, ^{
    });
    if (output->writer.status == AVAssetWriterStatusWriting) {
        [output->input markAsFinished];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [output->writer finishWritingWithCompletionHandler:^{
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }
    LOG_INFO(Render, "Recorded {} pictures, left out {}", output->written, output->left_out);
}

id<MTLTexture> Recorder::Begin() {
    Output& out = *output;
    while (WaitsForEncoder() && out.waiting >= MaxWaiting && !out.failed) {
        std::this_thread::sleep_for(std::chrono::milliseconds{1});
    }
    CVPixelBufferPoolRef pool = out.adaptor.pixelBufferPool;
    if (out.failed || out.waiting >= MaxWaiting || !pool) {
        ++out.left_out;
        return nil;
    }
    CVPixelBufferRef buffer = nullptr;
    if (CVPixelBufferPoolCreatePixelBuffer(nullptr, pool, &buffer) != kCVReturnSuccess) {
        ++out.left_out;
        return nil;
    }
    NSDictionary* const attributes = @{
        (id)kCVMetalTextureUsage : @(MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead)
    };
    CVMetalTextureRef metal = nullptr;
    if (CVMetalTextureCacheCreateTextureFromImage(
            nullptr, out.cache, buffer, (__bridge CFDictionaryRef)attributes,
            MTLPixelFormatBGRA8Unorm, CVPixelBufferGetWidth(buffer),
            CVPixelBufferGetHeight(buffer), 0, &metal) != kCVReturnSuccess) {
        CVPixelBufferRelease(buffer);
        ++out.left_out;
        return nil;
    }
    pixels = buffer;
    cache_texture = metal;
    texture = CVMetalTextureGetTexture(metal);
    return texture;
}

void Recorder::End(u64 frame) {
    id<MTLBuffer> sums = [device.Get() newBufferWithLength:2 * sizeof(u32)
                                                   options:MTLResourceStorageModeShared];
    id<MTLComputeCommandEncoder> encoder = scheduler.ComputeEncoder();
    [encoder setComputePipelineState:hash_pipeline];
    [encoder setTexture:texture atIndex:0];
    [encoder setBuffer:sums offset:0 atIndex:0];
    const NSUInteger width = hash_pipeline.threadExecutionWidth;
    [encoder dispatchThreads:MTLSizeMake(texture.width, texture.height, 1)
        threadsPerThreadgroup:MTLSizeMake(
                                  width, hash_pipeline.maxTotalThreadsPerThreadgroup / width, 1)];
    scheduler.EndEncoding();

    ++output->waiting;
    const CVPixelBufferRef buffer = static_cast<CVPixelBufferRef>(pixels);
    const CVMetalTextureRef metal = static_cast<CVMetalTextureRef>(cache_texture);
    const std::shared_ptr<Output> out = output;
    [scheduler.CommandBuffer() addCompletedHandler:^(id<MTLCommandBuffer>) {
        CFRelease(metal);
        dispatch_async(out->queue, ^{
            @autoreleasepool {
                out->Write(buffer, frame, sums);
            }
            CVPixelBufferRelease(buffer);
            --out->waiting;
        });
    }];
    texture = nil;
    pixels = nullptr;
    cache_texture = nullptr;
}

} // namespace Metal
