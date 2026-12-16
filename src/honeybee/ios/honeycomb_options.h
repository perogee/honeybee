// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <array>
#include "honeybee/honeycomb.h"
#import "honeybee/ios/rows_controller.h"

using Arrangements = std::array<Honeybee::Honeycomb, Honeybee::NumArrangements>;

/// The options of the editor. Choosing something closes them.
@interface HoneycombOptions : RowsController
/**
 * @param models The default honeycomb of each arrangement, for its picture
 * @param locked Only switching is possible.
 */
- (instancetype)initWithModels:(const Arrangements&)models
                        chosen:(Honeybee::Arrangement)chosen
                     canSwitch:(bool)can_switch
                        locked:(bool)locked;
@property(nonatomic, copy) void (^arrangementChosen)(Honeybee::Arrangement arrangement);
@property(nonatomic, copy) void (^switchTapped)(void);
@property(nonatomic, copy) void (^resetLayoutTapped)(void);
@property(nonatomic, copy) void (^resetTapped)(void);
@end
