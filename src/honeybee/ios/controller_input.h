// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <Foundation/Foundation.h>

// Game controllers, and the motion sensors of the controller or the phone. A controller with a
// touchpad moves a cursor on the bottom screen with it, and pressing the touchpad touches there.
@interface ControllerInput : NSObject
/// A controller was connected or disconnected.
@property(nonatomic, copy) void (^connectionChanged)(bool connected);
/// Position on the bottom screen, 0 to 1 from the top left.
@property(nonatomic, copy) void (^cursorChanged)(bool visible, bool pressed, float x, float y);

/// How many quarter turns to the left the phone is held, 0 to 3. Only asked on the main thread.
@property(nonatomic, copy) int (^quarterTurns)(void);

/// Whether a controller is there now, before the game starts
+ (bool)anyConnected;

/// Only while this is on, the game gets anything.
- (void)setActive:(bool)active;
@end
