// Copyright 2025 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <TargetConditionals.h>
#import <Foundation/Foundation.h>
#if !TARGET_OS_IPHONE
#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#endif

namespace AppleUtils {

#if TARGET_OS_IPHONE

// Apps get 60 frames per second, also in low power mode.
float GetRefreshRate() {
    return 60;
}

int IsLowPowerModeEnabled() {
    return 0;
}

#else

float GetRefreshRate() { // TODO: How does this handle multi-monitor? -OS
    NSScreen* screen = [NSScreen mainScreen];
    if (screen) {
        NSDictionary* screenInfo = [screen deviceDescription];
        CGDirectDisplayID displayID =
            (CGDirectDisplayID)[screenInfo[@"NSScreenNumber"] unsignedIntValue];
        CGDisplayModeRef displayMode = CGDisplayCopyDisplayMode(displayID);
        if (displayMode) {
            CGFloat refreshRate = CGDisplayModeGetRefreshRate(displayMode);
            CFRelease(displayMode);
            return refreshRate;
        }
    }

    return 60; // Something went wrong, so just return a generic value
}

int IsLowPowerModeEnabled() {
    return (int)[NSProcessInfo processInfo].lowPowerModeEnabled;
}

#endif

int HeatLevel() {
    return static_cast<int>(NSProcessInfo.processInfo.thermalState);
}

} // namespace AppleUtils
