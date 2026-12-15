// Copyright 2025-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include "common/detached_tasks.h"
#include "common/scope_exit.h"
#include "honeybee_room/honeybee_room.h"

int main(int argc, char* argv[]) {
    Common::DetachedTasks detached_tasks;
    SCOPE_EXIT({ detached_tasks.WaitForAllTasks(); });

    LaunchRoom(argc, argv, false);
}
