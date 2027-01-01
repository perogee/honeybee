// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <optional>
#include <string>
#include <vector>
#import <UIKit/UIKit.h>
#include "honeybee/honeycomb.h"
#import "honeybee/ios/trigger_settings.h"

/// The settings of one cell. Everything is applied right away.
@interface CellSettings : TriggerSettings
/// For the menu button and the speed, which only have an opacity.
- (instancetype)initWithOpacity:(float)opacity title:(NSString*)title;
- (instancetype)initWithCell:(const Honeybee::Cell&)cell;

@property(nonatomic, copy) void (^cellChanged)(const Honeybee::Cell& cell);
@property(nonatomic, copy) void (^opacityChanged)(float opacity);
// These ask for something on the whole screen. That closes the settings, and they have to be opened
// again with the cell that `then` changes.

/// A piece of the bottom screen
@property(nonatomic, copy) void (^pickSection)
    (NSString* title, Honeybee::Rect current,
     void (^then)(Honeybee::Cell& cell, Honeybee::Rect section));
/// What the bottom screen shows now, 320 x 240. Can be nil.
@property(nonatomic, copy) UIImage* (^bottomScreen)(void);
/// A spot on the bottom screen. There's no current one if it's new.
@property(nonatomic, copy) void (^pickSpot)(NSString* title, std::optional<Honeybee::Rect> current,
                                            void (^then)(Honeybee::Cell& cell, Honeybee::Rect spot))
    ;
/// Buttons of the 3DS, at least one
@property(nonatomic, copy) void (^pickButtons)
    (NSString* title, const std::vector<Honeybee::Button>& current,
     void (^then)(Honeybee::Cell& cell, const std::vector<Honeybee::Button>& buttons));
/// What an asset mirror shows. Can be nil.
@property(nonatomic, copy) UIImage* (^assetPicture)(const std::string& name);
/// Asks for something the game draws, for an asset mirror.
@property(nonatomic, copy) void (^pickAsset)(void);
/// The square of a touch menu whose trigger is shown
@property(nonatomic) std::size_t square;
@property(nonatomic, copy) void (^squareChosen)(std::size_t square);
/// Asks for a picture for this cell.
@property(nonatomic, copy) void (^pickImage)(void);
/// Shows a list of fonts, over these settings. `chosen` gets the new one.
@property(nonatomic, copy) void (^pickFont)
    (const std::string& current, void (^chosen)(const std::string& font));
@end
