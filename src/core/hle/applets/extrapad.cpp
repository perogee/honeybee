// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstring>
#include "core/core.h"
#include "core/hle/applets/extrapad.h"
#include "core/hle/service/apt/apt.h"

namespace HLE::Applets {

Result Extrapad::ReceiveParameterImpl(const Service::APT::MessageParameter& parameter) {
    if (parameter.signal != Service::APT::SignalType::Request) {
        LOG_ERROR(Service_APT, "unsupported signal {}", parameter.signal);
        return ResultUnknown;
    }

    Service::APT::CaptureBufferInfo capture_info{};
    std::memcpy(&capture_info, parameter.buffer.data(),
                std::min(parameter.buffer.size(), sizeof(capture_info)));

    using Kernel::MemoryPermission;
    framebuffer_memory = system.Kernel().CreateSharedMemoryForApplet(
        0, capture_info.size, MemoryPermission::ReadWrite, MemoryPermission::ReadWrite,
        "Extrapad Memory");

    SendParameter({
        .sender_id = id,
        .destination_id = parent,
        .signal = Service::APT::SignalType::Response,
        .object = framebuffer_memory,
    });
    return ResultSuccess;
}

Result Extrapad::Start(const Service::APT::MessageParameter&) {
    // It takes no input and gives nothing back but closing.
    LOG_INFO(Service_APT, "Circle Pad Pro calibration skipped");
    return Finalize();
}

Result Extrapad::Finalize() {
    CloseApplet(nullptr, {});
    return ResultSuccess;
}

void Extrapad::Update() {}

} // namespace HLE::Applets
