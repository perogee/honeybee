// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <string>
#include <vector>
#import <UIKit/UIKit.h>
#import "honeybee/ios/fonts.h"
#import "honeybee/ios/rows_controller.h"

/// The honeycomb's fonts and the phone's, to choose one. It goes back once one is chosen.
@interface FontList : RowsController
- (instancetype)initWithFonts:(const std::vector<std::string>&)own
                      current:(const std::string&)current;

@property(nonatomic, copy) void (^chosen)(const std::string& font);
/// How one of the honeycomb's fonts looks
@property(nonatomic, copy) UIFont* (^fontOf)(const std::string& font, CGFloat size);
/// Adds a font to the honeycomb. False if there's no room for it.
@property(nonatomic, copy) bool (^imported)(const FontFile& file);
@end
