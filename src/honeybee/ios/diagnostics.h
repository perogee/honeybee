// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>

/**
 * Writes what happened to crash.txt if the app crashes. `log_dir` is also where the driver's
 * messages go until a game starts.
 */
void StartDiagnostics(NSString* log_dir);

/// The version, the system and the phone's memory, for the top of a log
NSString* DescribeApp();

/// From now on everything is logged for this game (its file name). The last 3 runs are kept.
void StartGameLogs(NSString* game);

bool HasGameLogs(NSString* game);

void DeleteGameLogs(NSString* game);

/// Lets the user send the game's logs, packed in one zip file.
void ShareGameLogs(UIViewController* from, UIView* source, NSString* game);

/// Memory iOS counts against the app, in MB.
unsigned MemoryUsed();

/// The most memory iOS lets the app have on this device, in MB, or 0 if it doesn't say.
unsigned MemoryAllowed();

/// "normal", "warm", "hot" or "too hot".
NSString* HeatName();
