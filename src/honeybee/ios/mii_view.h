// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#include "honeybee/mii_figure.h"
#include "honeybee/own_mii.h"

// Miis in the menus: flat colors with an outline. Games draw them their own way. Without the
// player's Mii data, there's nothing to see.

/// Gets ready to draw Miis, in the background, so that the first one doesn't have to wait.
void PrepareMiis();

/// A Mii from head to toe that breathes and blinks, and turns when it's dragged
@interface MiiFigureView : UIView
@property(nonatomic) Honeybee::MiiLook look;
@property(nonatomic) Honeybee::MiiMood mood;
/// Where the chin is, and how many points one of the Mii's units has. Moves there softly.
- (void)placeChin:(CGPoint)chin unit:(CGFloat)unit;
/// Comes up from below the view, spinning, as soon as the Mii is there
- (void)spinIn;
- (void)turnBy:(float)radians;
@end

/// A photo of a Mii's head and shoulders
@interface MiiFaceView : UIView
@property(nonatomic) Honeybee::MiiLook look;
@end

/// A square picture from the front, `half` of the Mii's units above and below the height `middle`.
/// It takes a moment, so it isn't for the main thread. Nil without the Mii data.
UIImage* MiiPicture(const Honeybee::MiiLook& look, float middle, float half, int pixels,
                    UIColor* outline);
