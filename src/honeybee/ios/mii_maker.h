// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#include "honeybee/own_mii.h"

/// A drawing of a Mii, made here. Games draw it their own way.
@interface MiiFaceView : UIView
@property(nonatomic) Honeybee::MiiLook look;
@end

/// Makes or changes how the player's Mii looks. `done` runs after it's saved.
@interface MiiMaker : UIViewController
- (instancetype)initWithMii:(const Honeybee::MiiLook&)mii done:(void (^)(void))done;
@end
