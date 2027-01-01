// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#include "common/common_types.h"

/// The cheats of a game, which can be turned on, written, imported and deleted
@interface CheatList : UIViewController
- (instancetype)initWithGame:(u64)game;
@end
