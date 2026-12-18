// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <vector>
#import <UIKit/UIKit.h>
#include "honeybee/session.h"

/// "10:31 PM, Dec 15, 2026", or without the year
NSString* DescribeSavedAt(s64 seconds, bool with_year);

/// "10 hours", "25 minutes"
NSString* DescribePlayTime(u64 seconds);

/**
 * The menu of a paused game: the latest quick save on one half (the top when upright, the left
 * when sideways), what to do on the other.
 */
@interface PauseMenuView : UIView
@property(nonatomic, copy) void (^continueTapped)(void);
@property(nonatomic, copy) void (^saveStatesTapped)(void);
@property(nonatomic, copy) void (^editTapped)(void);
@property(nonatomic, copy) void (^quitTapped)(void);
@property(nonatomic, copy) void (^quickSaveTapped)(void);
@property(nonatomic, copy) void (^quickLoadTapped)(void);
@property(nonatomic) UIEdgeInsets insets; ///< What the phone covers
- (void)showStates:(const std::vector<Honeybee::SavedState>&)states;
- (void)setBusy:(BOOL)busy; ///< While it saves
@end

/// Every save state of the game, the quick saves first.
@interface SaveStatesView : UIView
@property(nonatomic, copy) void (^slotTapped)(unsigned slot, bool filled);
@property(nonatomic, copy) void (^deleteTapped)(unsigned slot);
@property(nonatomic, copy) void (^exitTapped)(void);
@property(nonatomic) UIEdgeInsets insets;
- (void)showStates:(const std::vector<Honeybee::SavedState>&)states;
- (void)setBusy:(BOOL)busy;
@end

/// The newest quick save, if there is one
const Honeybee::SavedState* LatestQuickSave(const std::vector<Honeybee::SavedState>& states);

/// Where the next quick save goes: an empty quick slot, or the oldest one
unsigned NextQuickSlot(const std::vector<Honeybee::SavedState>& states);
