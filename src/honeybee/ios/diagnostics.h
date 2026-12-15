// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>

/**
 * Writes what happened to crash.txt if the app crashes. `log_dir` is also where the driver's
 * messages and the time every frame took go.
 */
void StartDiagnostics(NSString* log_dir);

/// Lets the user send everything in the log folder.
void ShareLogs(UIViewController* from, UIView* source);

/// Memory iOS counts against the app, in MB.
unsigned MemoryUsed();

/// "normal", "warm", "hot" or "too hot".
NSString* HeatName();
