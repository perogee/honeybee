// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <optional>
#include <string>
#import <UIKit/UIKit.h>
#include "honeybee/honeycomb.h"

/**
 * The font of a cell's text. `font` is one of the honeycomb's fonts, or a family the phone has, or
 * empty for the phone's own. What can't be found is the phone's own too.
 */
UIFont* FontOf(const Honeybee::Honeycomb& honeycomb, const std::string& font, CGFloat size);

struct FontFile {
    std::string name;   ///< To refer to it
    std::string base64; ///< The file
};
/// Nothing if it isn't a font.
std::optional<FontFile> ReadFontFile(NSData* data);

/// What a font is called in lists
NSString* NameOfFont(const std::string& font);
