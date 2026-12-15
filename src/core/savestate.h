// Copyright 2020-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <string>
#include <vector>
#include "common/common_types.h"

namespace Core {

struct SaveStateInfo {
    u32 slot;
    u64 time;
    enum class ValidationStatus {
        OK,
        RevisionMismatch,
        BuildMismatch,
    } status;
    std::string build_name;
    std::string build_version;
};

constexpr u32 SaveStateSlotCount = 11; // Maximum count of savestate slots

std::vector<SaveStateInfo> ListSaveStates(u64 program_id, u64 movie_id);

SaveStateInfo GetSaveStateInfo(u64 program_id, u64 movie_id, u32 slot);

/// Returns the path of the save state file for the given slot.
std::string GetSaveStatePath(u64 program_id, u64 movie_id, u32 slot);

/**
 * Completion record of the save state operations requested through System::SendSignal, which
 * run asynchronously on the emulation thread. Used by automation tooling (the RPC server) to
 * wait for a requested operation to finish.
 */
struct SaveStateOpStatus {
    u64 count;    ///< Number of finished (successful or failed) save/load operations
    bool success; ///< Whether the most recent operation succeeded
};

SaveStateOpStatus GetSaveStateOpStatus();

void ReportSaveStateOp(bool success);

} // namespace Core
