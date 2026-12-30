// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <Foundation/Foundation.h>

// Games that were just added are scouted (see honeybee/scout.h), one after the other, while the
// app is in front, nothing is imported and no game runs. All of it on the main thread.

/// From the app's start on: goes on with the games that are left.
void StartScouting();
/// Adds a game, by its file's name.
void ScoutGame(NSString* game);
/// It's gone, or someone plays it themselves.
void DontScout(NSString* game);
/// While something else needs the device. Each hold needs its own end.
void HoldScouting(bool hold);
/// Goes on, if there's nothing in the way anymore.
void GoOnScouting();
