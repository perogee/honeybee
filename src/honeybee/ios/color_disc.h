// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#include "honeybee/honeycomb.h"

/**
 * A circle that shows which colors count as `color` at that precision: the color itself in the
 * middle, lighter ones toward the top, darker ones toward the bottom, other hues to the sides.
 * The farthest that count are at the edge. Made once for each color, precision and size.
 */
UIImage* MakeColorDisc(const Honeybee::Color& color, int precision, CGFloat size);
