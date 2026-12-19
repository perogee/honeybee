// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include "core/hle/applets/applet.h"
#include "core/hle/kernel/shared_memory.h"

namespace HLE::Applets {

/**
 * Stands in for the Circle Pad Pro calibration applet. It closes right away, as if the player had
 * finished: the emulated Circle Pad Pro sends its calibration itself (see ExtraHID).
 */
class Extrapad final : public Applet {
public:
    explicit Extrapad(Core::System& system, Service::APT::AppletId id,
                      Service::APT::AppletId parent, bool preload,
                      std::weak_ptr<Service::APT::AppletManager> manager)
        : Applet(system, id, parent, preload, std::move(manager)) {}

    Result ReceiveParameterImpl(const Service::APT::MessageParameter& parameter) override;
    Result Start(const Service::APT::MessageParameter& parameter) override;
    Result Finalize() override;
    void Update() override;

private:
    /// For the screen capture the game hands over, like with the other library applets
    std::shared_ptr<Kernel::SharedMemory> framebuffer_memory;
};

} // namespace HLE::Applets
