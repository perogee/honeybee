// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <optional>
#include <vector>
#import <UIKit/UIKit.h>
#include "honeybee/honeycomb.h"
#include "honeybee/session.h"

// Draws the cells of a honeycomb over the game and passes fingers on to them.
@interface ControlsView : UIView
@property(nonatomic, copy) void (^menuTapped)(void);
@property(nonatomic, readonly) UILabel* statsLabel;
/// Called when a mirror appears, goes away or shows another place.
@property(nonatomic, copy) void (^mirrorsChanged)(void);
/// Called when things in the game can be read better from now on.
@property(nonatomic, copy) void (^thingsLearned)(const std::vector<Honeybee::GameThing>& things);
/// Whether the game runs. Cells only work while it does.
@property(nonatomic) BOOL playing;
/// While a honeycomb is edited: the cells are there, but nothing can be pressed.
@property(nonatomic) BOOL editing;
/// While one is edited: everything that isn't in this stack is faint.
@property(nonatomic) std::optional<std::size_t> openStack;
/// While one is edited: what isn't there at the moment is faint, instead of hidden.
@property(nonatomic) BOOL picking;
/// While one is edited: cells that are there even though their triggers say they aren't
@property(nonatomic) std::vector<bool> shownAnyway;
/// Where the 3DS's bottom screen is. Touches there go to it, unless there's a cell.
@property(nonatomic) CGRect touchScreen;

/// What the triggers hide at the moment
- (std::vector<bool>)hiddenCells;
- (std::vector<bool>)hiddenStacks;
/// What an asset mirror shows, with nothing behind it. Nil if it isn't known.
- (UIImage*)pictureOfAsset:(const std::string&)name;
/// Where asset mirrors find what they show
- (const std::vector<Honeybee::GameReading>&)readings;
/// Whether the game should draw a mirror at the moment
- (BOOL)showsMirror:(std::size_t)cell;
/// Only for places, sizes and opacities that are different now, while a finger drags them
- (void)moveHoneycomb:(const Honeybee::Honeycomb&)honeycomb sheet:(const Honeybee::Sheet&)sheet;
/// Otherwise the next honeycomb starts with everything on that has the same name.
- (void)forgetSwitches;
- (void)showHoneycomb:(const Honeybee::Honeycomb&)honeycomb sheet:(const Honeybee::Sheet&)sheet;
/// Decides what's there from this, while the game is paused.
- (void)lookAt:(const Honeybee::GameScreens&)screens;
@end
