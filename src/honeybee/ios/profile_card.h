// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#include "honeybee/game_files.h"

/// The region of the 3DS that the player chose, for games that run in every region. At first the
/// one the phone is set to.
Honeybee::GameRegion ChosenRegion();

/// A flag as text, or nil
NSString* FlagOf(Honeybee::GameRegion region);
NSString* NameOfRegion(Honeybee::GameRegion region);

/**
 * The player's card, with their Mii, name, birthday and region, which can be changed on it. It's
 * as wide as the screen, and has its own height.
 */
@interface ProfileCard : UIView
- (instancetype)initWithWidth:(CGFloat)screen_width;
/// Called when the name changes
@property(nonatomic, copy) void (^changed)(void);
/// Whether there's a name
@property(nonatomic, readonly) bool complete;
/// Whether something on it isn't saved
@property(nonatomic, readonly) bool edited;
/// Shows the Mii as it's saved.
- (void)showMii;
/// Returns whether it could be saved. If not, `page` tells about it.
- (bool)saveOn:(UIViewController*)page;
/// Slides in from the bottom left, in an arc.
- (void)slideIn;
@end

/// The card alone, to change it later. `done` runs after it's saved.
@interface ProfilePage : UIViewController
- (instancetype)initWithDone:(void (^)(void))done;
@end
