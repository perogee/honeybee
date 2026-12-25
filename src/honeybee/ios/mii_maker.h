// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#include "honeybee/own_mii.h"

/// Makes or changes how the player's Mii looks. `done` runs after it's saved. After the page that
/// asks for a Mii, that page's title slides up to become this one's.
@interface MiiMaker : UIViewController
- (instancetype)initWithMii:(const Honeybee::MiiLook&)mii
                  afterPage:(bool)after_page
                       done:(void (^)(void))done;
@end
