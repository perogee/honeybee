// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <string>
#import <UIKit/UIKit.h>
#include "honeybee/editor.h"
#import "honeybee/ios/rows_controller.h"

/// A row of words that wrap, like a line of a trigger
@interface LineCell : UITableViewCell
/// @param boxes Ranges of words that are drawn on a box together
- (instancetype)initWithWords:(NSArray<UIView*>*)words boxes:(NSArray<NSValue*>*)boxes;
@end

/// A word that can be tapped. `main` ones are the color of what's chosen.
UIButton* MakeLineWord(NSString* text, bool main);
/// One that can't
UILabel* MakeLineLabel(NSString* text);
/// The color of what's chosen
UIColor* GetMarkColor();
/// What it looked like when it was chosen
UIImage* MakePicture(const Honeybee::GameThing& thing);

/**
 * Settings of something that has behavior triggers: lines like "Show when Items is on". Every word
 * of them can be tapped.
 */
@interface TriggerSettings : RowsController
/// What the settings are for, and the honeycomb that it's in
@property(nonatomic) Honeybee::Thing owner;
@property(nonatomic, copy) const Honeybee::Honeycomb& (^honeycomb)(void);
/**
 * Asks for a cell, a stack or something in the game on the whole screen. `current` is the name of
 * what it was, or empty. That closes the settings, and they have to be
 * opened again with the triggers that `then` changes. `show`: for a line that says when it's
 * there.
 */
@property(nonatomic, copy) void (^pickThing)
    (bool show, std::string current,
     void (^then)(Honeybee::Triggers& triggers, const Honeybee::Check& check));

/// Answers for Honeybee::WhatToAsk. The first one returns false if it can't be that number.
@property(nonatomic, copy) bool (^learnNumber)(std::string name, std::string text);
@property(nonatomic, copy) void (^learnBar)(std::string name, float part);
/// Of a game thing that's a pixel's color
@property(nonatomic, copy) void (^setPrecision)(std::string name, int precision);
/// A number that's on no screen, which was just chosen. It's asked what it is.
@property(nonatomic) std::string newMemory;

/// Adds the section. It needs the three methods below, which subclasses have.
- (void)addTriggers;
/// The same for when a touch menu's chosen square is selected
- (void)addSquareTrigger;
- (Honeybee::Triggers)triggers;
- (void)setTriggers:(const Honeybee::Triggers&)triggers;
/// Whether it can be switched on and off
- (bool)isToggle;
/// Asks again as long as `then` returns false.
- (void)askForText:(NSString*)title
              text:(NSString*)text
              unit:(NSString*)unit
              then:(bool (^)(NSString* text))then
          canceled:(void (^)(void))canceled;
@end
