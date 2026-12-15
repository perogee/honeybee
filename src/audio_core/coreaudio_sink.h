// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <vector>
#include "audio_core/sink.h"

namespace AudioCore {

/// Plays sound through iOS's RemoteIO unit.
class CoreAudioSink final : public Sink {
public:
    explicit CoreAudioSink(std::string_view device_id);
    ~CoreAudioSink() override;

    unsigned int GetNativeSampleRate() const override;
    void SetCallback(std::function<void(s16*, std::size_t)> cb) override;

private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};

std::vector<std::string> ListCoreAudioSinkDevices();

/// iOS stops the sound for phone calls and other apps. Call this when Honeybee is back.
void RestartCoreAudio();

} // namespace AudioCore
