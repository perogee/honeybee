// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <iterator>
#include <optional>
#include <string>
#include <utility>
#include <vector>
#import <QuartzCore/QuartzCore.h>
#include "honeybee/editor.h"
#import "honeybee/ios/cell_settings.h"
#import "honeybee/ios/fonts.h"

using Honeybee::Cell;
using Honeybee::CellType;
using Honeybee::InteractionKind;
using Honeybee::Root;
using Honeybee::RootKind;
using Honeybee::Step;

using Honeybee::FindMacro;
using Honeybee::FindRoots;
using Honeybee::SetPressed;
using Honeybee::SetRoots;

namespace {

NSString* NameOf(InteractionKind kind) {
    switch (kind) {
    case InteractionKind::Press:
        return @"Press";
    case InteractionKind::Toggle:
        return @"Toggle";
    case InteractionKind::Tap:
        return @"Tap";
    case InteractionKind::DoubleTap:
        return @"Double Tap";
    case InteractionKind::TripleTap:
        return @"Triple Tap";
    case InteractionKind::Hold:
        return @"Hold";
    case InteractionKind::SwipeUp:
        return @"Swipe Up";
    case InteractionKind::SwipeDown:
        return @"Swipe Down";
    case InteractionKind::SwipeLeft:
        return @"Swipe Left";
    case InteractionKind::SwipeRight:
        return @"Swipe Right";
    default:
        return @"Drag";
    }
}

/// Whether one of them presses the lower screen
bool HasTouch(const std::vector<Root>& roots) {
    return std::ranges::any_of(roots, [](const Root& root) {
        return root.kind == RootKind::Touch || root.kind == RootKind::Shown;
    });
}

/// Whether one of them presses buttons
bool HasButtons(const std::vector<Root>& roots) {
    return std::ranges::any_of(roots,
                               [](const Root& root) { return root.kind == RootKind::Button; });
}

bool HasMacro(const std::vector<Root>& roots) {
    return std::ranges::find(roots, RootKind::Macro, &Root::kind) != roots.end();
}

/// Like 0.1 s
NSString* SecondsOf(float seconds) {
    return [NSString stringWithFormat:@"%g s", std::round(seconds * 100) / 100];
}

UIAction* MakeMenuAction(NSString* title, NSString* symbol, void (^then)(void)) {
    return [UIAction actionWithTitle:title
                               image:symbol ? [UIImage systemImageNamed:symbol] : nil
                          identifier:nil
                             handler:^(UIAction*) {
                               then();
                             }];
}

/// The squares of a touch menu
UIView* MakeGrid(const Cell& menu, std::size_t chosen, void (^then)(std::size_t square)) {
    constexpr CGFloat biggest = 52;
    constexpr CGFloat gap = 4;
    UIStackView* const grid = [[UIStackView alloc] init];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = gap;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    UIView* first = nil;
    for (int row = 0; row < menu.rows; ++row) {
        UIStackView* const line = [[UIStackView alloc] init];
        line.spacing = gap;
        [grid addArrangedSubview:line];
        for (int column = 0; column < menu.columns; ++column) {
            const auto square = static_cast<std::size_t>(row * menu.columns + column);
            UIButton* const button = [UIButton buttonWithType:UIButtonTypeCustom];
            [button setTitle:[NSString stringWithFormat:@"%d,%d", column + 1, row + 1]
                    forState:UIControlStateNormal];
            button.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:14
                                                                      weight:UIFontWeightSemibold];
            button.titleLabel.adjustsFontSizeToFitWidth = YES;
            const bool is_chosen = square == chosen;
            const bool has_trigger = !menu.squares[square].checks.empty();
            [button setTitleColor:is_chosen ? UIColor.blackColor : UIColor.labelColor
                         forState:UIControlStateNormal];
            button.backgroundColor =
                is_chosen ? GetMarkColor() : UIColor.tertiarySystemFillColor;
            button.layer.cornerRadius = 6;
            button.layer.borderColor = GetMarkColor().CGColor;
            button.layer.borderWidth = has_trigger ? 2 : 0;
            [button addAction:[UIAction actionWithHandler:^(UIAction*) {
                      then(square);
                    }]
                forControlEvents:UIControlEventTouchUpInside];
            [line addArrangedSubview:button];
            [button.heightAnchor constraintEqualToAnchor:button.widthAnchor].active = YES;
            if (first) {
                [button.widthAnchor constraintEqualToAnchor:first.widthAnchor].active = YES;
            } else {
                first = button;
            }
        }
    }
    [first.widthAnchor constraintLessThanOrEqualToConstant:biggest].active = YES;
    NSLayoutConstraint* const wide = [first.widthAnchor constraintEqualToConstant:biggest];
    wide.priority = UILayoutPriorityDefaultHigh;
    wide.active = YES;
    return grid;
}

} // Anonymous namespace

// ---------------------------------------------------------------------------------------------

@implementation CellSettings {
    Cell _cell;
    bool _onlyOpacity;
    bool _toggles; ///< For a button that doesn't press anything yet
    std::optional<InteractionKind> _newTap;
    std::vector<Honeybee::Interaction> _pressed;    ///< What it did before it became a toggle
    std::vector<Honeybee::Trigger> _triggersBefore; ///< When it was a toggle
}

/// A piece of the bottom screen (what a mirror shows, or where a touch region touches), as big as
/// it fits
- (UITableViewCell*)previewOf:(const Honeybee::Rect&)piece {
    UIImage* const screen = self.bottomScreen ? self.bottomScreen() : nil;
    const CGRect rect =
        CGRectIntersection(CGRectIntegral(CGRectMake(piece.x, piece.y, piece.width, piece.height)),
                           CGRectMake(0, 0, 320, 240));
    UIImage* image = nil;
    if (screen.CGImage && !CGRectIsEmpty(rect)) {
        CGImageRef const part = CGImageCreateWithImageInRect(screen.CGImage, rect);
        image = [UIImage imageWithCGImage:part];
        CGImageRelease(part);
    }
    return [self previewWith:image shape:piece];
}

- (UITableViewCell*)previewWith:(UIImage*)image shape:(const Honeybee::Rect&)piece {
    static constexpr CGFloat height = 150;
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    UIImageView* preview = [[UIImageView alloc] init];
    preview.contentMode = UIViewContentModeScaleAspectFit;
    preview.layer.magnificationFilter = kCAFilterNearest; // The 3DS's pixels stay sharp.
    preview.translatesAutoresizingMaskIntoConstraints = NO;
    preview.image = image;
    // The shape of the mirror, also without a picture
    UIView* const frame = [[UIView alloc] init];
    frame.backgroundColor = UIColor.blackColor;
    frame.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:frame];
    [frame addSubview:preview];
    const CGFloat aspect = piece.height > 0 ? piece.width / piece.height : 4.0 / 3;
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    NSLayoutConstraint* const wide = [frame.widthAnchor constraintEqualToConstant:height * aspect];
    wide.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [frame.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [frame.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
        [frame.centerXAnchor constraintEqualToAnchor:margins.centerXAnchor],
        [frame.widthAnchor constraintLessThanOrEqualToAnchor:margins.widthAnchor],
        [frame.heightAnchor constraintEqualToAnchor:frame.widthAnchor multiplier:1 / aspect],
        [frame.heightAnchor constraintLessThanOrEqualToConstant:height],
        wide,
        [preview.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor],
        [preview.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor],
        [preview.topAnchor constraintEqualToAnchor:frame.topAnchor],
        [preview.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor],
    ]];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (instancetype)initWithCell:(const Cell&)cell {
    self = [super init];
    _cell = cell;
    _toggles = FindRoots(cell, InteractionKind::Toggle) != nullptr;
    self.title = cell.type == CellType::Button && cell.invisible ? @"Invisible Button"
                                                                 : @(Honeybee::NameOf(cell.type));
    return self;
}

- (instancetype)initWithOpacity:(float)opacity title:(NSString*)title {
    self = [super init];
    _cell.place.opacity = opacity;
    _onlyOpacity = true;
    self.title = title;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self addDoneButton];
}

- (Honeybee::Triggers)triggers {
    Honeybee::Triggers triggers{_cell.hook, _cell.triggers};
    if (_square < _cell.squares.size()) {
        triggers.square = _cell.squares[_square];
    }
    return triggers;
}

- (void)setTriggers:(const Honeybee::Triggers&)triggers {
    const Honeybee::Triggers changed = triggers;
    const std::size_t square = _square;
    [self
           change:^(Cell& cell) {
             cell.hook = changed.show;
             cell.triggers = changed.toggles;
             if (changed.square && square < cell.squares.size()) {
                 cell.squares[square] = *changed.square;
             }
           }
        otherRows:true];
}

- (bool)isToggle {
    return FindRoots(_cell, InteractionKind::Toggle) != nullptr;
}

/// @param other_rows Whether that changes which rows there are, or what they say
- (void)change:(void (^)(Cell& cell))change otherRows:(bool)other_rows {
    change(_cell);
    if (_onlyOpacity) {
        self.opacityChanged(_cell.place.opacity);
    } else {
        self.cellChanged(_cell);
    }
    if (other_rows) {
        [self rebuild];
    }
}

- (void)fill {
    const CellType type = _cell.type;
    const bool has_text = type == CellType::Button || type == CellType::Text;
    if (!_onlyOpacity) {
        __weak CellSettings* weak_cell = self;
        [self addTextFieldTo:[self addSection:nil footer:nil]
                        text:@"Name"
                       value:_cell.named ? (@(_cell.name.c_str()) ?: @"") : @""
                     changed:^(NSString* value) {
                       [weak_cell
                              change:^(Cell& cell) {
                                const std::string name = value.UTF8String ?: "";
                                cell.named = !name.empty();
                                if (cell.named) {
                                    cell.name = name;
                                }
                              }
                           otherRows:false];
                     }];
        [self fillInteractions];
        [self addTriggers];
    }
    __weak CellSettings* weak_self = self;
    if (((type == CellType::Button && _cell.invisible) || type == CellType::TouchMenu) &&
        !_onlyOpacity) {
        return; // Nothing of it can be seen.
    }

    const bool button = type == CellType::Button && !_onlyOpacity;
    RowsSection* look = [self addSection:button ? @"Button Customization" : nil footer:nil];
    if (has_text && !_onlyOpacity) {
        [self addTextFieldTo:look
                        text:button ? @"Button Text" : @"Text"
                       value:@(_cell.text.c_str())
                     changed:^(NSString* value) {
                       [weak_self
                              change:^(Cell& cell) {
                                cell.text = value.UTF8String ?: "";
                              }
                           otherRows:false];
                     }];
        UITableViewCell* const font = [self cellWithText:@"Font" detail:NameOfFont(_cell.font)];
        font.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [self addRowTo:look
                  cell:font
                tapped:^{
                  CellSettings* const settings = weak_self;
                  if (settings && settings.pickFont) {
                      settings.pickFont(settings->_cell.font, ^(const std::string& chosen) {
                        const std::string name = chosen;
                        [weak_self
                               change:^(Cell& cell) {
                                 cell.font = name;
                               }
                            otherRows:true];
                      });
                  }
                }];
        [self addSliderTo:look
                     text:@"Text Size"
                    value:_cell.text_size
                     from:8
                       to:60
                  changed:^(float value) {
                    [weak_self
                           change:^(Cell& cell) {
                             cell.text_size = value;
                           }
                        otherRows:false];
                  }];
    }
    [self addSliderTo:look
                 text:@"Opacity"
                value:_cell.place.opacity
                 from:0
                   to:1
              changed:^(float value) {
                [weak_self
                       change:^(Cell& cell) {
                         cell.place.opacity = value;
                       }
                    otherRows:false];
              }];
    if (_onlyOpacity) {
        return;
    }
    if (type == CellType::SmartJoystick) {
        [self addSliderTo:look
                     text:@"Joystick Size"
                    value:_cell.joystick_size
                     from:60
                       to:240
                  changed:^(float value) {
                    [weak_self
                           change:^(Cell& cell) {
                             cell.joystick_size = value;
                           }
                        otherRows:false];
                  }];
    }
    if (button) {
        [self addSwitchTo:look
                     text:@"No Background"
                       on:_cell.no_background
                  changed:^(bool on) {
                    [weak_self
                           change:^(Cell& cell) {
                             cell.no_background = on;
                           }
                        otherRows:false];
                  }];
    }
    if (button || type == CellType::Mirror) {
        [self addSwitchTo:look
                     text:@"Round"
                       on:_cell.round
                  changed:^(bool on) {
                    [weak_self
                           change:^(Cell& cell) {
                             cell.round = on;
                           }
                        otherRows:false];
                  }];
    }
    if (type == CellType::Mirror && !_onlyOpacity) {
        [self addSliderTo:look
                     text:@"Edge Softness"
                    value:_cell.softness
                     from:0
                       to:1
                  changed:^(float value) {
                    [weak_self
                           change:^(Cell& cell) {
                             cell.softness = value;
                           }
                        otherRows:false];
                  }];
        [self addSliderTo:look
                     text:@"Edge Fade"
                    value:_cell.fade
                     from:0
                       to:1
                  changed:^(float value) {
                    [weak_self
                           change:^(Cell& cell) {
                             cell.fade = value;
                           }
                        otherRows:false];
                  }];
        [self addSwitchTo:look
                     text:@"Image Mask"
                       on:!_cell.mask.empty()
                  changed:^(bool on) {
                    if (on) {
                        weak_self.pickImage();
                        return;
                    }
                    [weak_self
                           change:^(Cell& cell) {
                             cell.mask.clear();
                           }
                        otherRows:false];
                  }];
    }
    if (button || type == CellType::Image) {
        UITableViewCell* choose = [self cellWithText:@"Choose Image…" detail:nil];
        choose.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [self addRowTo:look
                  cell:choose
                tapped:^{
                  weak_self.pickImage();
                }];
    }
    if (button && !_cell.image.empty()) {
        [self addRowTo:look
                  cell:[self cellWithText:@"Remove Image" detail:nil]
                tapped:^{
                  [weak_self
                         change:^(Cell& cell) {
                           cell.image.clear();
                         }
                      otherRows:true];
                }];
    }
}

- (void)fillInteractions {
    using Kind = InteractionKind;
    const CellType type = _cell.type;
    __weak CellSettings* weak_self = self;

    if (type == CellType::Stick || type == CellType::SmartJoystick ||
        type == CellType::TrackpadJoystick) {
        const std::vector<Root>* const roots = FindRoots(_cell, Kind::Drag);
        RowsSection* stick = [self addSection:@"Behavior" footer:nil];
        [self addChoiceTo:stick
                  choices:@[ @"Circle Pad", @"C-Stick" ]
                   chosen:roots && (*roots)[0].kind == RootKind::CStick ? 1 : 0
                  changed:^(NSInteger chosen) {
                    [weak_self
                           change:^(Cell& cell) {
                             Root root;
                             root.kind = chosen == 1 ? RootKind::CStick : RootKind::CirclePad;
                             SetRoots(cell, Kind::Drag, {root});
                           }
                        otherRows:false];
                  }];
        // Linear, gentle near the middle, or quickly far
        static constexpr float curves[] = {1, 2, 0.5f};
        NSInteger curve = UISegmentedControlNoSegment;
        for (NSInteger i = 0; i < 3; ++i) {
            curve = std::abs(_cell.curve - curves[i]) < 0.01f ? i : curve;
        }
        RowsSection* response = [self addSection:@"Response Curve" footer:nil];
        [self addChoiceTo:response
                  choices:@[ @"Linear", @"Gentle", @"Sharp" ]
                   chosen:curve
                  changed:^(NSInteger chosen) {
                    [weak_self
                           change:^(Cell& cell) {
                             cell.curve = curves[chosen];
                           }
                        otherRows:false];
                  }];
        if (type == CellType::TrackpadJoystick) {
            RowsSection* ball = [self addSection:@"Trackball" footer:nil];
            // Twice or half as sensitive are the same step.
            [self addSliderTo:ball
                         text:@"Sensitivity"
                        value:std::log2(_cell.sensitivity)
                         from:-2
                           to:2
                      changed:^(float value) {
                        [weak_self
                               change:^(Cell& cell) {
                                 cell.sensitivity = std::exp2(value);
                               }
                            otherRows:false];
                      }];
            [self addSliderTo:ball
                         text:@"Inertia Bleed-Off"
                        value:_cell.bleed_off
                         from:0
                           to:2
                      changed:^(float value) {
                        [weak_self
                               change:^(Cell& cell) {
                                 cell.bleed_off = value;
                               }
                            otherRows:false];
                      }];
            [self fillTapAndHold];
        }
        if (type != CellType::TrackpadJoystick) {
            [self fillOnTouch];
        }
        return;
    }
    if (type == CellType::TouchRegion) {
        RowsSection* section = [self addSection:@"Selected Touch Region" footer:nil];
        const std::vector<Root>* const roots = FindRoots(_cell, Kind::Drag);
        const Honeybee::Rect current = roots ? (*roots)[0].touch : Honeybee::Rect{0, 0, 320, 240};
        [self addRowTo:section cell:[self previewOf:current] tapped:nil];
        UITableViewCell* edit = [self cellWithText:@"Edit Crop" detail:nil];
        edit.textLabel.textColor = self.view.tintColor;
        [self
            addRowTo:section
                cell:edit
              tapped:^{
                weak_self.pickSection(@"Edit Crop", current, ^(Cell& cell, Honeybee::Rect picked) {
                  Root root;
                  root.kind = RootKind::Touch;
                  root.touch = picked;
                  SetRoots(cell, Kind::Drag, {root});
                });
              }];
        [self fillTapAndHold];
        return;
    }

    if (type == CellType::AssetMirror) {
        [self fillAsset];
        return;
    }
    if (type == CellType::TouchMenu) {
        [self fillGrid];
        return;
    }

    bool rows = type == CellType::Button || type == CellType::Gestures;
    if (type == CellType::Mirror) {
        UITableViewCell* about = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                        reuseIdentifier:nil];
        about.textLabel.text = @"Mirror selected section of the touchscreen, interactable in "
                               @"multiple ways";
        about.textLabel.numberOfLines = 0;
        [self addRowTo:[self addSection:nil footer:nil] cell:about tapped:nil];

        RowsSection* shows = [self addSection:@"Current Mirror Preview" footer:nil];
        [self addRowTo:shows cell:[self previewOf:_cell.shows] tapped:nil];
        UITableViewCell* edit = [self cellWithText:@"Edit Crop" detail:nil];
        edit.textLabel.textColor = self.view.tintColor;
        const Honeybee::Rect current = _cell.shows;
        [self
            addRowTo:shows
                cell:edit
              tapped:^{
                weak_self.pickSection(@"Edit Crop", current, ^(Cell& cell, Honeybee::Rect picked) {
                  cell.shows = picked;
                });
              }];

        const bool touches = FindRoots(_cell, Kind::Drag) != nullptr;
        rows = !touches && !_cell.interactions.empty();
        RowsSection* mode = [self addSection:@"Behavior" footer:nil];
        [self addChoiceTo:mode
                  choices:@[ @"Picture", @"Button", @"Touchscreen" ]
                   chosen:touches ? 2
                          : rows  ? 1
                                  : 0
                  changed:^(NSInteger chosen) {
                    [weak_self forgetToggle];
                    [weak_self
                           change:^(Cell& cell) {
                             cell.interactions.clear();
                             cell.triggers.clear();
                             if (chosen == 1) {
                                 SetRoots(cell, Kind::Press, {Root{}});
                             } else if (chosen == 2) {
                                 Root root;
                                 root.kind = RootKind::Shown;
                                 SetRoots(cell, Kind::Drag, {root});
                             }
                           }
                        otherRows:true];
                  }];
    }
    if (!rows) {
        return;
    }

    if (type == CellType::Gestures) {
        [self fillGestures];
    } else {
        [self fillPress:type == CellType::Mirror ? nil : @"Behavior"];
    }
}

- (void)fillAsset {
    __weak CellSettings* weak_self = self;
    const Honeybee::GameThing* const asset =
        _cell.asset.empty() ? nullptr : Honeybee::FindGameThing(self.honeycomb(), _cell.asset);
    RowsSection* const section = [self addSection:@"Preview Asset" footer:nil];
    if (asset) {
        UIImage* picture = self.assetPicture ? self.assetPicture(_cell.asset) : nil;
        if (!picture && !asset->pixels.empty()) {
            picture = MakePicture(*asset);
        }
        [self addRowTo:section cell:[self previewWith:picture shape:_cell.shows] tapped:nil];
    }
    UITableViewCell* const pick = [self cellWithText:asset ? @"Replace Asset" : @"Select Asset"
                                              detail:nil];
    pick.textLabel.textColor = self.view.tintColor;
    [self addRowTo:section
              cell:pick
            tapped:^{
              CellSettings* const settings = weak_self;
              if (settings.pickAsset) {
                  settings.pickAsset();
              }
            }];
}

- (void)fillGrid {
    __weak CellSettings* weak_self = self;
    if (_square >= _cell.squares.size()) {
        _square = 0;
    }
    const auto resize = ^(int columns, int rows) {
      CellSettings* const settings = weak_self;
      if (!settings) {
          return;
      }
      // The same square stays chosen, if there still is one.
      const auto before = static_cast<std::size_t>(settings->_cell.columns);
      const std::size_t column = settings->_square % before;
      const std::size_t row = settings->_square / before;
      const auto width = static_cast<std::size_t>(columns);
      const bool stays = column < width && row < static_cast<std::size_t>(rows);
      settings->_square = stays ? row * width + column : 0;
      settings.squareChosen(settings->_square);
      [settings
             change:^(Cell& cell) {
               Honeybee::SetGrid(cell, columns, rows);
             }
          otherRows:true];
    };
    const int columns = _cell.columns;
    const int rows = _cell.rows;
    RowsSection* const size = [self addSection:nil footer:nil];
    [self addStepperTo:size
                  text:@"Columns"
                 value:columns
                  from:1
                    to:Honeybee::MaxSquares
               changed:^(int value) {
                 resize(value, rows);
               }];
    [self addStepperTo:size
                  text:@"Rows"
                 value:rows
                  from:1
                    to:Honeybee::MaxSquares
               changed:^(int value) {
                 resize(columns, value);
               }];

    UIView* const grid = MakeGrid(_cell, _square, ^(std::size_t square) {
      CellSettings* const settings = weak_self;
      if (settings) {
          settings->_square = square;
          settings.squareChosen(square);
          [settings rebuild];
      }
    });
    UITableViewCell* const cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    [cell.contentView addSubview:grid];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [grid.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [grid.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
        [grid.centerXAnchor constraintEqualToAnchor:margins.centerXAnchor],
        [grid.widthAnchor constraintLessThanOrEqualToAnchor:margins.widthAnchor],
    ]];
    [self addRowTo:size cell:cell tapped:nil];
    [self addSquareTrigger];
}

/// The one tap modifier of a touch region or trackpad: the second touch of a double tap also
/// presses buttons while it's held or switches them, or touching it presses them (on-touch).
- (void)fillTapAndHold {
    using Kind = InteractionKind;
    __weak CellSettings* weak_self = self;
    const std::optional<Kind> tap = FindRoots(_cell, Kind::Press)       ? Kind::Press
                                    : FindRoots(_cell, Kind::Toggle)    ? Kind::Toggle
                                    : FindRoots(_cell, Kind::DoubleTap) ? Kind::DoubleTap
                                                                        : _newTap;
    if (!tap) {
        UITableViewCell* add = [self cellWithText:@"Tap Modifier" detail:nil];
        add.imageView.image = [UIImage systemImageNamed:@"plus"];
        __weak UITableViewCell* weak_add = add;
        [self addRowTo:[self addSection:nil footer:nil]
                  cell:add
                tapped:^{
                  [weak_self ask:@[ @"Tap and Hold", @"On-Touch" ]
                            from:weak_add
                            then:^(NSUInteger chosen) {
                              [weak_self showNewTap:chosen == 1 ? Kind::Press : Kind::DoubleTap];
                            }];
                }];
        return;
    }
    const Kind kind = *tap;
    if (kind == Kind::Press) {
        [self addOnTouch];
        return;
    }
    RowsSection* section = [self addSection:@"Tap and Hold" footer:nil];
    [self addChoiceTo:section
              choices:@[ @"Press", @"Toggle" ]
               chosen:kind == Kind::Toggle ? 1 : 0
              changed:^(NSInteger chosen) {
                [weak_self setTapKind:chosen == 1 ? Kind::Toggle : Kind::DoubleTap from:kind];
              }];
    std::vector<Root> buttons;
    if (const std::vector<Root>* const roots = FindRoots(_cell, kind)) {
        std::ranges::copy_if(*roots, std::back_inserter(buttons),
                             [](const Root& root) { return root.kind == RootKind::Button; });
    }
    UITableViewCell* row =
        [self cellWithText:@"Buttons"
                    detail:buttons.empty() ? nil : @(Honeybee::Describe(buttons).c_str())];
    row.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    [self addRowTo:section
              cell:row
            tapped:^{
              [weak_self chooseButtons:kind title:@"Tap and Hold"];
            }];
    UITableViewCell* remove = [self cellWithText:@"Remove" detail:nil];
    remove.textLabel.textColor = UIColor.systemRedColor;
    [self addRowTo:section
              cell:remove
            tapped:^{
              [weak_self removeInteraction:kind];
            }];
}

/// A smart or static joystick's one tap modifier: on-touch
- (void)fillOnTouch {
    using Kind = InteractionKind;
    __weak CellSettings* weak_self = self;
    if (!FindRoots(_cell, Kind::Press) && _newTap != Kind::Press) {
        UITableViewCell* add = [self cellWithText:@"Tap Modifier" detail:nil];
        add.imageView.image = [UIImage systemImageNamed:@"plus"];
        [self addRowTo:[self addSection:nil footer:nil]
                  cell:add
                tapped:^{
                  [weak_self showNewTap:Kind::Press];
                }];
        return;
    }
    [self addOnTouch];
}

/// Buttons or a macro that go off the moment the cell is touched
- (void)addOnTouch {
    using Kind = InteractionKind;
    __weak CellSettings* weak_self = self;
    RowsSection* section = [self addSection:@"On-Touch" footer:nil];
    [self addInputsTo:section kind:Kind::Press];
    UITableViewCell* remove = [self cellWithText:@"Remove" detail:nil];
    remove.textLabel.textColor = UIColor.systemRedColor;
    [self addRowTo:section
              cell:remove
            tapped:^{
              [weak_self removeInteraction:Kind::Press];
            }];
}

/// Between pressing and switching, keeping what it presses
- (void)setTapKind:(InteractionKind)kind from:(InteractionKind)old {
    if (kind == old) {
        return;
    }
    const std::vector<Root>* const roots = FindRoots(_cell, old);
    if (!roots) { // Nothing chosen yet
        _newTap = kind;
        [self rebuild];
        return;
    }
    const std::vector<Root> kept = *roots;
    _newTap.reset();
    [self
           change:^(Cell& cell) {
             SetRoots(cell, old, {});
             SetRoots(cell, kind, kept);
           }
        otherRows:true];
}

/// What a button does. It's either pressed or switched on and off.
- (void)fillPress:(NSString*)title {
    using Kind = InteractionKind;
    __weak CellSettings* weak_self = self;
    const Kind kind = _toggles ? Kind::Toggle : Kind::Press;
    RowsSection* main = [self addSection:title footer:nil];
    [self addChoiceTo:main
              choices:@[ @"Press", @"Toggle" ]
               chosen:_toggles ? 1 : 0
              changed:^(NSInteger chosen) {
                [weak_self setToggles:chosen == 1];
              }];
    [self addInputsTo:main kind:kind];
    if (_toggles) {
        return;
    }

    std::vector<Kind> missing;
    for (const Kind tap : {Kind::DoubleTap, Kind::TripleTap}) {
        if (!FindRoots(_cell, tap) && _newTap != tap) {
            missing.push_back(tap);
            continue;
        }
        RowsSection* section = [self addSection:NameOf(tap) footer:nil];
        [self addInputsTo:section kind:tap];
        UITableViewCell* remove = [self cellWithText:@"Remove" detail:nil];
        remove.textLabel.textColor = UIColor.systemRedColor;
        [self addRowTo:section
                  cell:remove
                tapped:^{
                  [weak_self removeInteraction:tap];
                }];
    }
    if (missing.empty() || !FindRoots(_cell, Kind::Press)) {
        return;
    }
    RowsSection* more = [self addSection:nil footer:nil];
    UITableViewCell* add = [self cellWithText:@"Tap Modifier" detail:nil];
    add.imageView.image = [UIImage systemImageNamed:@"plus"];
    [self addRowTo:more
              cell:add
            tapped:^{
              [weak_self addTap:missing from:add];
            }];
}

/// A spot on the touchscreen, buttons, a macro or nothing, and which
- (void)addInputsTo:(RowsSection*)section kind:(InteractionKind)kind {
    __weak CellSettings* weak_self = self;
    const std::vector<Root>* const found = FindRoots(_cell, kind);
    const std::vector<Root> roots = found ? *found : std::vector<Root>{};
    const bool macro = HasMacro(roots);
    const bool buttons = !macro && HasButtons(roots);
    const bool touch = !macro && !buttons && HasTouch(roots);
    // A joystick, touch region or trackpad that presses on touch is already being touched.
    const bool on_touch = kind == InteractionKind::Press && Honeybee::KeepsDrag(_cell.type);
    NSString* const title = on_touch ? @"On-Touch" : NameOf(kind);
    const bool main =
        !on_touch && (kind == InteractionKind::Press || kind == InteractionKind::Toggle);
    const bool none = std::ranges::find(roots, RootKind::Itself, &Root::kind) != roots.end();
    // A toggle can't play a macro, because it doesn't end.
    NSMutableArray<NSString*>* choices = on_touch
                                             ? [NSMutableArray arrayWithObject:@"Controller"]
                                             : [NSMutableArray arrayWithObjects:@"Touchscreen",
                                                                                @"Controller", nil];
    if (kind != InteractionKind::Toggle) {
        [choices addObject:@"Macro"];
    }
    if (main) {
        [choices addObject:@"None"];
    }
    NSString* const chosen = touch          ? @"Touchscreen"
                             : buttons      ? @"Controller"
                             : macro        ? @"Macro"
                             : main && none ? @"None"
                                            : nil;
    const NSUInteger place = chosen ? [choices indexOfObject:chosen] : NSNotFound;
    [self addChoiceTo:section
              choices:choices
               chosen:place != NSNotFound ? static_cast<NSInteger>(place)
                                          : UISegmentedControlNoSegment
              changed:^(NSInteger index) {
                NSString* const choice = choices[static_cast<NSUInteger>(index)];
                if ([choice isEqualToString:@"Touchscreen"]) {
                    [weak_self chooseSpot:kind];
                } else if ([choice isEqualToString:@"Controller"]) {
                    [weak_self chooseButtons:kind title:title];
                } else {
                    const bool is_macro = [choice isEqualToString:@"Macro"];
                    [weak_self
                           change:^(Cell& cell) {
                             if (is_macro) {
                                 Honeybee::MakeMacro(cell, kind);
                             } else {
                                 SetPressed(cell, kind, {});
                             }
                           }
                        otherRows:true];
                }
              }];
    if (macro) {
        [self addMacroTo:section kind:kind];
        return;
    }
    if (!touch && !buttons) {
        return;
    }
    UITableViewCell* row = touch ? [self cellWithText:@"Location" detail:nil]
                                 : [self cellWithText:@"Buttons"
                                               detail:@(Honeybee::Describe(roots).c_str())];
    row.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    [self addRowTo:section
              cell:row
            tapped:^{
              if (touch) {
                  [weak_self chooseSpot:kind];
              } else {
                  [weak_self chooseButtons:kind title:title];
              }
            }];
}

// Macros --------------------------------------------------------------------------------------

/// One line of words, like those of the triggers: "A for 0.1 s then Wait 0.2 s then ..."
- (void)addMacroTo:(RowsSection*)section kind:(InteractionKind)kind {
    __weak CellSettings* weak_self = self;
    const std::vector<Step>* const steps = FindMacro(_cell, kind);
    if (!steps) {
        return;
    }
    NSMutableArray<UIView*>* words = [NSMutableArray array];
    for (std::size_t i = 0; i < steps->size(); ++i) {
        const Step& step = (*steps)[i];
        if (i > 0) {
            [words addObject:MakeLineLabel(@"then")];
        }
        const bool waits = step.roots.empty();
        UIButton* what =
            MakeLineWord(waits ? @"Wait" : @(Honeybee::Describe(step.roots).c_str()), true);
        what.menu = [UIMenu menuWithTitle:@"" children:[self menuForStep:i of:*steps kind:kind]];
        what.showsMenuAsPrimaryAction = YES;
        [words addObject:what];
        if (!waits) {
            [words addObject:MakeLineLabel(@"for")];
        }
        UIButton* time = MakeLineWord(SecondsOf(step.seconds), true);
        [time addAction:[UIAction actionWithHandler:^(UIAction*) {
                [weak_self askTimeOfStep:i kind:kind];
              }]
            forControlEvents:UIControlEventTouchUpInside];
        [words addObject:time];
    }
    if (steps->size() < Honeybee::MaxMacroSteps) {
        UIButton* more = MakeLineWord(@"+", false);
        more.accessibilityLabel = @"Add a step";
        more.menu = [UIMenu menuWithTitle:@"" children:[self newStepsAt:steps->size() kind:kind]];
        more.showsMenuAsPrimaryAction = YES;
        [words addObject:more];
    }
    [self addRowTo:section cell:[[LineCell alloc] initWithWords:words boxes:@[]] tapped:nil];
}

/// What a new step can be
- (NSArray<UIMenuElement*>*)newStepsAt:(std::size_t)place kind:(InteractionKind)kind {
    __weak CellSettings* weak_self = self;
    const auto add = [weak_self, place, kind](bool waits) {
        [weak_self changeMacro:kind
                          with:^(std::vector<Step>& steps) {
                            Step step;
                            step.seconds = waits ? 0.2f : 0.1f;
                            if (!waits) {
                                step.roots.emplace_back(); // A, until something else is chosen
                            }
                            steps.insert(steps.begin() + static_cast<std::ptrdiff_t>(
                                                             std::min(place, steps.size())),
                                         std::move(step));
                          }];
    };
    return @[
        MakeMenuAction(@"Controller", @"gamecontroller",
                       ^{
                         add(false);
                         [weak_self chooseButtonsOfStep:place kind:kind];
                       }),
        MakeMenuAction(@"Touchscreen", @"hand.tap",
                       ^{
                         add(false);
                         [weak_self chooseSpotOfStep:place kind:kind];
                       }),
        MakeMenuAction(@"Wait", @"clock",
                       ^{
                         add(true);
                       }),
    ];
}

- (NSArray<UIMenuElement*>*)menuForStep:(std::size_t)number
                                     of:(const std::vector<Step>&)steps
                                   kind:(InteractionKind)kind {
    __weak CellSettings* weak_self = self;
    NSMutableArray<UIMenuElement*>* items = [NSMutableArray array];
    [items addObject:MakeMenuAction(@"Controller", @"gamecontroller", ^{
             [weak_self chooseButtonsOfStep:number kind:kind];
           })];
    [items addObject:MakeMenuAction(@"Touchscreen", @"hand.tap", ^{
             [weak_self chooseSpotOfStep:number kind:kind];
           })];
    if (!steps[number].roots.empty()) {
        [items addObject:MakeMenuAction(@"Wait", @"clock", ^{
                 [weak_self changeMacro:kind
                                   with:^(std::vector<Step>& changed) {
                                     changed[number].roots.clear();
                                   }];
               })];
    }
    if (steps.size() < Honeybee::MaxMacroSteps) {
        [items addObject:[UIMenu menuWithTitle:@"Add Step Before"
                                         image:[UIImage systemImageNamed:@"plus"]
                                    identifier:nil
                                       options:0
                                      children:[self newStepsAt:number kind:kind]]];
    }
    if (steps.size() > 1) {
        UIAction* remove = MakeMenuAction(@"Remove", @"trash", ^{
          [weak_self changeMacro:kind
                            with:^(std::vector<Step>& changed) {
                              changed.erase(changed.begin() + static_cast<std::ptrdiff_t>(number));
                            }];
        });
        remove.attributes = UIMenuElementAttributesDestructive;
        [items addObject:remove];
    }
    return items;
}

- (void)changeMacro:(InteractionKind)kind with:(void (^)(std::vector<Step>& steps))change {
    [self
           change:^(Cell& cell) {
             if (std::vector<Step>* const steps = FindMacro(cell, kind)) {
                 change(*steps);
             }
           }
        otherRows:true];
}

- (void)askTimeOfStep:(std::size_t)number kind:(InteractionKind)kind {
    const std::vector<Step>* const steps = FindMacro(_cell, kind);
    if (!steps || number >= steps->size()) {
        return;
    }
    const bool waits = (*steps)[number].roots.empty();
    __weak CellSettings* weak_self = self;
    [self askForText:waits ? @"Wait" : @"Hold For"
                text:[NSString stringWithFormat:@"%g", (*steps)[number].seconds]
                unit:@"s"
                then:^bool(NSString* text) {
                  NSString* const dot = [text stringByReplacingOccurrencesOfString:@","
                                                                        withString:@"."];
                  const double seconds = dot.doubleValue;
                  if (dot.length == 0 || seconds < (waits ? 0 : 0.02) || seconds > 60) {
                      return false;
                  }
                  [weak_self changeMacro:kind
                                    with:^(std::vector<Step>& changed) {
                                      changed[number].seconds = static_cast<float>(seconds);
                                    }];
                  return true;
                }
            canceled:nil];
}

- (void)chooseButtonsOfStep:(std::size_t)number kind:(InteractionKind)kind {
    std::vector<Honeybee::Button> current;
    if (const std::vector<Step>* const steps = FindMacro(_cell, kind);
        steps && number < steps->size()) {
        for (const Root& root : (*steps)[number].roots) {
            if (root.kind == RootKind::Button) {
                current.push_back(root.button);
            }
        }
    }
    self.pickButtons(@"Step", current, ^(Cell& cell, const std::vector<Honeybee::Button>& buttons) {
      std::vector<Step>* const steps = FindMacro(cell, kind);
      if (!steps || number >= steps->size()) {
          return;
      }
      Step& step = (*steps)[number];
      step.roots.clear();
      for (const Honeybee::Button button : buttons) {
          step.roots.emplace_back().button = button;
      }
      step.seconds = step.seconds > 0 ? step.seconds : 0.1f;
    });
}

- (void)chooseSpotOfStep:(std::size_t)number kind:(InteractionKind)kind {
    std::optional<Honeybee::Rect> current;
    if (const std::vector<Step>* const steps = FindMacro(_cell, kind);
        steps && number < steps->size()) {
        const auto& roots = (*steps)[number].roots;
        if (const auto it = std::ranges::find(roots, RootKind::Touch, &Root::kind);
            it != roots.end()) {
            current = it->touch;
        }
    }
    self.pickSpot(@"Step", current, ^(Cell& cell, Honeybee::Rect spot) {
      std::vector<Step>* const steps = FindMacro(cell, kind);
      if (!steps || number >= steps->size()) {
          return;
      }
      Step& step = (*steps)[number];
      Root root;
      root.kind = RootKind::Touch;
      root.touch = spot;
      step.roots = {root};
      step.seconds = step.seconds > 0 ? step.seconds : 0.1f;
    });
}

- (void)forgetToggle {
    _toggles = false;
    _newTap.reset();
    _pressed.clear();
    _triggersBefore.clear();
}

- (void)setToggles:(bool)toggles {
    using Kind = InteractionKind;
    if (toggles == _toggles) {
        return;
    }
    _toggles = toggles;
    _newTap.reset();
    const std::vector<Honeybee::Interaction> before = std::exchange(_pressed, _cell.interactions);
    const std::vector<Honeybee::Trigger> triggers = std::exchange(_triggersBefore, _cell.triggers);
    [self
           change:^(Cell& cell) {
             const std::vector<Root>* const old =
                 FindRoots(cell, toggles ? Kind::Press : Kind::Toggle);
             if (old && !HasMacro(*old)) { // A toggle can't play one.
                 SetRoots(cell, toggles ? Kind::Toggle : Kind::Press, std::vector<Root>{*old});
             } else {
                 cell.interactions.clear();
             }
             cell.triggers =
                 FindRoots(cell, Kind::Toggle) ? triggers : std::vector<Honeybee::Trigger>{};
             if (!toggles) {
                 for (const Honeybee::Interaction& interaction : before) {
                     if (interaction.kind != Kind::Press) {
                         SetRoots(cell, interaction.kind, interaction.roots);
                     }
                 }
             }
           }
        otherRows:true];
}

- (void)addTap:(std::vector<InteractionKind>)missing from:(UIView*)row {
    if (missing.size() == 1) {
        [self showNewTap:missing[0]];
        return;
    }
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    for (const InteractionKind tap : missing) {
        [names addObject:NameOf(tap)];
    }
    __weak CellSettings* weak_self = self;
    [self ask:names
         from:row
         then:^(NSUInteger chosen) {
           [weak_self showNewTap:missing[chosen]];
         }];
}

- (void)ask:(NSArray<NSString*>*)options from:(UIView*)row then:(void (^)(NSUInteger chosen))then {
    UIAlertController* question =
        [UIAlertController alertControllerWithTitle:nil
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSUInteger i = 0; i < options.count; ++i) {
        [question addAction:[UIAlertAction actionWithTitle:options[i]
                                                     style:UIAlertActionStyleDefault
                                                   handler:^(UIAlertAction*) {
                                                     then(i);
                                                   }]];
    }
    [question addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                 style:UIAlertActionStyleCancel
                                               handler:nil]];
    question.popoverPresentationController.sourceView = row; // iPads need to know.
    question.popoverPresentationController.sourceRect = row.bounds;
    [self presentViewController:question animated:YES completion:nil];
}

/// It only becomes part of the cell once it's clear what it presses.
- (void)showNewTap:(InteractionKind)tap {
    _newTap = tap;
    [self rebuild];
}

- (void)removeInteraction:(InteractionKind)kind {
    if (_newTap == kind) {
        _newTap.reset();
    }
    [self
           change:^(Cell& cell) {
             SetRoots(cell, kind, {});
           }
        otherRows:true];
}

- (void)chooseSpot:(InteractionKind)kind {
    std::optional<Honeybee::Rect> current;
    if (const std::vector<Root>* const roots = FindRoots(_cell, kind)) {
        const auto it = std::ranges::find(*roots, RootKind::Touch, &Root::kind);
        if (it != roots->end()) {
            current = it->touch;
        }
    }
    self.pickSpot(NameOf(kind), current, ^(Cell& cell, Honeybee::Rect spot) {
      Root root;
      root.kind = RootKind::Touch;
      root.touch = spot;
      SetPressed(cell, kind, {root});
    });
}

- (void)chooseButtons:(InteractionKind)kind {
    [self chooseButtons:kind title:NameOf(kind)];
}

- (void)chooseButtons:(InteractionKind)kind title:(NSString*)title {
    std::vector<Honeybee::Button> current;
    if (const std::vector<Root>* const roots = FindRoots(_cell, kind)) {
        for (const Root& root : *roots) {
            if (root.kind == RootKind::Button) {
                current.push_back(root.button);
            }
        }
    }
    self.pickButtons(title, current,
                     ^(Cell& cell, const std::vector<Honeybee::Button>& buttons) {
                       std::vector<Root> roots;
                       for (const Honeybee::Button button : buttons) {
                           Root root;
                           root.button = button;
                           roots.push_back(std::move(root));
                       }
                       SetPressed(cell, kind, std::move(roots));
                     });
}

- (void)fillGestures {
    using Kind = InteractionKind;
    __weak CellSettings* weak_self = self;
    RowsSection* section = [self addSection:@"Behavior" footer:nil];
    for (const Kind kind : {Kind::SwipeUp, Kind::SwipeDown, Kind::SwipeLeft, Kind::SwipeRight,
                            Kind::Tap, Kind::DoubleTap, Kind::TripleTap, Kind::Hold}) {
        const std::vector<Root>* const roots = FindRoots(_cell, kind);
        UITableViewCell* row =
            [self cellWithText:NameOf(kind)
                        detail:roots ? @(Honeybee::Describe(*roots).c_str()) : @"Nothing"];
        row.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [self addRowTo:section
                  cell:row
                tapped:^{
                  [weak_self openGesture:kind from:row];
                }];
    }
    for (const Kind kind : {Kind::SwipeUp, Kind::SwipeDown, Kind::SwipeLeft, Kind::SwipeRight,
                            Kind::Tap, Kind::DoubleTap, Kind::TripleTap, Kind::Hold}) {
        if (FindMacro(_cell, kind)) {
            [self addMacroTo:[self addSection:NameOf(kind) footer:nil] kind:kind];
        }
    }
}

- (void)openGesture:(InteractionKind)kind from:(UIView*)row {
    NSMutableArray<NSString*>* options =
        [NSMutableArray arrayWithObjects:@"Touchscreen", @"Controller", @"Macro", nil];
    if (FindRoots(_cell, kind)) {
        [options addObject:@"Remove"];
    }
    __weak CellSettings* weak_self = self;
    [self ask:options
         from:row
         then:^(NSUInteger chosen) {
           if (chosen == 0) {
               [weak_self chooseSpot:kind];
           } else if (chosen == 1) {
               [weak_self chooseButtons:kind];
           } else if (chosen == 2) {
               [weak_self
                      change:^(Cell& cell) {
                        if (!FindMacro(cell, kind)) {
                            Honeybee::MakeMacro(cell, kind);
                        }
                      }
                   otherRows:true];
           } else {
               [weak_self removeInteraction:kind];
           }
         }];
}

@end
