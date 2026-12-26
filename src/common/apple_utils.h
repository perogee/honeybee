// Copyright 2025-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

namespace AppleUtils {

float GetRefreshRate();
int IsLowPowerModeEnabled();
bool IsRunningFromTerminal();
/// How hot the device is: 0 (normal), 1 (warm), 2 (hot) or 3 (too hot).
int HeatLevel();

} // namespace AppleUtils
