// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstdint>
#include <optional>
#include <string>
#import <Foundation/Foundation.h>
#include "common/common_types.h"
#include "honeybee/honeycomb.h"

// Where the honeycombs are: the default ones in the app, the others as files in the app's
// Honeycombs folder. An ID says which one is meant.

@interface HoneycombEntry : NSObject
@property(nonatomic, copy) NSString* identifier;
@property(nonatomic, copy) NSString* name;
@end

/// The default honeycomb for a way to hold the phone. One screen is only there for landscape.
NSString* DefaultHoneycomb(bool landscape, bool one_screen);

/// All that a game can use, the default ones first.
NSArray<HoneycombEntry*>* HoneycombsFor(u64 game);

/// Returns nothing if that's not possible, and why in `error`.
std::optional<Honeybee::Honeycomb> LoadHoneycomb(NSString* identifier, std::string& error);

/// Saves a new honeycomb for the game and gives it a name. Returns its ID, or nil if that failed.
NSString* SaveNewHoneycomb(Honeybee::Honeycomb& honeycomb, NSString* game_file);

/// The default ones can't be changed.
bool IsDefaultHoneycomb(NSString* identifier);

/// Returns whether that worked.
bool SaveHoneycomb(const Honeybee::Honeycomb& honeycomb, NSString* identifier);

/// The one that a game was played with last.
NSString* RememberedHoneycomb(NSString* game_file);
void RememberHoneycomb(NSString* identifier, NSString* game_file);
