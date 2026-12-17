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

/// The default honeycomb for a way of showing the screens
NSString* DefaultHoneycomb(Honeybee::Arrangement arrangement);

/// The saved ones that a game can use. The default ones aren't in it.
NSArray<HoneycombEntry*>* HoneycombsFor(u64 game);

/// A name that a new honeycomb for the game can have, like "Honeycomb 2"
NSString* NewHoneycombName(NSString* game_file);

/// Returns nothing if that's not possible, and why in `error`.
std::optional<Honeybee::Honeycomb> LoadHoneycomb(NSString* identifier, std::string& error);

/// Saves a new honeycomb for the game. Returns its ID, or nil if that failed.
NSString* SaveNewHoneycomb(const Honeybee::Honeycomb& honeycomb, NSString* game_file);

/// The default ones can't be changed.
bool IsDefaultHoneycomb(NSString* identifier);

/// Returns whether that worked.
bool SaveHoneycomb(const Honeybee::Honeycomb& honeycomb, NSString* identifier);

/// A name that no other honeycomb of the game has, like "Mine 2" if there's a "Mine" already.
NSString* UniqueHoneycombName(NSString* name, u64 game, NSString* except);

/// Saves a honeycomb from somewhere else for the game, with a name of its own. Returns its ID.
NSString* ImportHoneycomb(Honeybee::Honeycomb honeycomb, NSString* game_file);

/// A file to share, with the honeycomb's name. Nil if it couldn't be written.
NSURL* ExportHoneycomb(const Honeybee::Honeycomb& honeycomb);

/// Gives a saved honeycomb another name, which may be changed to make it unique. Returns it, or
/// nil.
NSString* RenameHoneycomb(NSString* identifier, NSString* name);

/// Default ones can't be deleted. Returns whether that worked.
bool DeleteHoneycomb(NSString* identifier);

/// The one that a game was played with last.
NSString* RememberedHoneycomb(NSString* game_file);
void RememberHoneycomb(NSString* identifier, NSString* game_file);
