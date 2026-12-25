// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>

/// Whether the first setup was done
bool SetupDone();

/**
 * The first setup: a welcome, importing, the player's Mii and profile, and the question about
 * online features. It covers the screen, and `done` runs once, at its end.
 */
UIViewController* MakeSetup(void (^done)(void));

/// Only its welcome, for every later start. `menu` is painted over it then, and has to be there
/// already.
void WelcomeTo(UIView* menu, void (^done)(void));

/// Only its last page, for when there are new online features to ask about
UIViewController* MakeOnlineQuestion(void (^done)(void));
