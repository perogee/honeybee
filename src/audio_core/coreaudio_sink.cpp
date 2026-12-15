// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstring>
#include <mutex>
#include <AudioToolbox/AudioToolbox.h>
#include "audio_core/audio_types.h"
#include "audio_core/coreaudio_sink.h"
#include "common/logging/log.h"

namespace AudioCore {

namespace {
std::mutex current_mutex;
AudioUnit current_unit{};
} // Anonymous namespace

struct CoreAudioSink::Impl {
    AudioUnit unit{};
    std::mutex callback_mutex;
    std::function<void(s16*, std::size_t)> callback;

    static OSStatus Render(void* data, AudioUnitRenderActionFlags*, const AudioTimeStamp*, UInt32,
                           UInt32 frames, AudioBufferList* buffers) {
        auto& self = *static_cast<Impl*>(data);
        AudioBuffer& buffer = buffers->mBuffers[0];
        std::unique_lock lock{self.callback_mutex, std::try_to_lock};
        if (lock && self.callback) {
            self.callback(static_cast<s16*>(buffer.mData), frames);
        } else {
            std::memset(buffer.mData, 0, buffer.mDataByteSize);
        }
        return noErr;
    }
};

CoreAudioSink::CoreAudioSink(std::string_view) : impl{std::make_unique<Impl>()} {
    const auto report = [](OSStatus status, const char* what) {
        if (status != noErr) {
            LOG_ERROR(Audio_Sink, "{} failed with error {}", what, static_cast<int>(status));
        }
        return status == noErr;
    };

    const AudioComponentDescription description{
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_RemoteIO,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    const AudioComponent component = AudioComponentFindNext(nullptr, &description);
    if (!component || !report(AudioComponentInstanceNew(component, &impl->unit), "Creating")) {
        impl->unit = nullptr;
        return;
    }

    // The unit converts from the 3DS's sample rate to the phone's.
    const AudioStreamBasicDescription format{
        .mSampleRate = native_sample_rate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 4,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = 4,
        .mChannelsPerFrame = 2,
        .mBitsPerChannel = 16,
    };
    const AURenderCallbackStruct render{&Impl::Render, impl.get()};
    report(AudioUnitSetProperty(impl->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                0, &format, sizeof(format)),
           "Setting the format");
    report(AudioUnitSetProperty(impl->unit, kAudioUnitProperty_SetRenderCallback,
                                kAudioUnitScope_Input, 0, &render, sizeof(render)),
           "Setting the callback");
    report(AudioUnitInitialize(impl->unit), "Initializing");
    report(AudioOutputUnitStart(impl->unit), "Starting");

    std::scoped_lock lock{current_mutex};
    current_unit = impl->unit;
}

CoreAudioSink::~CoreAudioSink() {
    if (!impl->unit) {
        return;
    }
    {
        std::scoped_lock lock{current_mutex};
        if (current_unit == impl->unit) {
            current_unit = nullptr;
        }
    }
    AudioOutputUnitStop(impl->unit);
    AudioUnitUninitialize(impl->unit);
    AudioComponentInstanceDispose(impl->unit);
}

unsigned int CoreAudioSink::GetNativeSampleRate() const {
    return native_sample_rate;
}

void CoreAudioSink::SetCallback(std::function<void(s16*, std::size_t)> cb) {
    std::scoped_lock lock{impl->callback_mutex};
    impl->callback = std::move(cb);
}

std::vector<std::string> ListCoreAudioSinkDevices() {
    return {auto_device_name};
}

void RestartCoreAudio() {
    std::scoped_lock lock{current_mutex};
    if (current_unit) {
        AudioOutputUnitStop(current_unit);
        AudioOutputUnitStart(current_unit);
    }
}

} // namespace AudioCore
