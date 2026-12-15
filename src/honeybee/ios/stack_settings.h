// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <string>
#include <vector>
#import "honeybee/ios/trigger_settings.h"

/// The settings of a stack. Everything is applied right away.
@interface StackSettings : TriggerSettings
/// @param order What's in it, the one on top first
- (instancetype)initWithStack:(const Honeybee::Stack&)stack
                        order:(const std::vector<std::string>&)order;

/// Returns how it is now, because the name can be different from what was typed.
@property(nonatomic, copy) Honeybee::Stack (^stackChanged)(const Honeybee::Stack& stack);
@property(nonatomic, copy) void (^orderChanged)(std::size_t from, std::size_t to);
@end
