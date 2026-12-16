// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#import "honeybee/ios/honeycomb_options.h"

namespace {

/// The phone with the 3DS's screens on it, the way the honeycomb shows them
UIImage* PictureOf(const Honeybee::Honeycomb& honeycomb) {
    static constexpr CGFloat Size = 34; // The long side of the phone
    const CGFloat ratio = honeycomb.width > 0 && honeycomb.height > 0
                              ? std::min(honeycomb.width, honeycomb.height) /
                                    std::max(honeycomb.width, honeycomb.height)
                              : 0.5;
    const CGSize phone =
        honeycomb.landscape ? CGSizeMake(Size, Size * ratio) : CGSizeMake(Size * ratio, Size);
    const CGSize canvas = CGSizeMake(Size + 4, Size + 4);
    const CGRect outline =
        CGRectMake((canvas.width - phone.width) / 2, (canvas.height - phone.height) / 2,
                   phone.width, phone.height);
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:canvas];
    UIImage* picture = [renderer imageWithActions:^(UIGraphicsImageRendererContext*) {
      UIBezierPath* body = [UIBezierPath bezierPathWithRoundedRect:outline cornerRadius:4];
      body.lineWidth = 1.5;
      [UIColor.blackColor setStroke];
      [body stroke];
      const CGFloat scale_x = phone.width / std::max(honeycomb.width, 1.0f);
      const CGFloat scale_y = phone.height / std::max(honeycomb.height, 1.0f);
      [UIColor.blackColor setFill];
      for (const auto& screen : {honeycomb.top_screen, honeycomb.bottom_screen}) {
          if (!screen) {
              continue;
          }
          const Honeybee::Rect& rect = screen->rect;
          const CGRect place =
              CGRectMake(outline.origin.x + rect.x * scale_x, outline.origin.y + rect.y * scale_y,
                         rect.width * scale_x, rect.height * scale_y);
          UIRectFill(CGRectInset(place, 1.5, 1.5));
      }
    }];
    return [picture imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

NSString* LabelOf(Honeybee::Arrangement arrangement) {
    switch (arrangement) {
    case Honeybee::Arrangement::Portrait:
        return @"Portrait";
    case Honeybee::Arrangement::OneScreen:
        return @"Landscape, one screen";
    case Honeybee::Arrangement::SideBySide:
        return @"Landscape, side by side";
    case Honeybee::Arrangement::Stacked:
        return @"Landscape, big top screen over a small bottom screen";
    }
    return nil;
}

} // Anonymous namespace

@implementation HoneycombOptions {
    NSArray<UIImage*>* _pictures;
    Honeybee::Arrangement _chosen;
    bool _canSwitch;
    bool _locked;
}

- (instancetype)initWithModels:(const Arrangements&)models
                        chosen:(Honeybee::Arrangement)chosen
                     canSwitch:(bool)can_switch
                        locked:(bool)locked {
    self = [super init];
    NSMutableArray<UIImage*>* pictures = [NSMutableArray array];
    for (std::size_t i = 0; i < models.size(); ++i) {
        UIImage* picture = PictureOf(models[i]);
        picture.accessibilityLabel = LabelOf(static_cast<Honeybee::Arrangement>(i));
        [pictures addObject:picture];
    }
    _pictures = pictures;
    _chosen = chosen;
    _canSwitch = can_switch;
    _locked = locked;
    self.title = @"Options";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self addDoneButton];
}

- (void)fill {
    UISegmentedControl* choice = [[UISegmentedControl alloc] initWithItems:_pictures];
    choice.selectedSegmentIndex = static_cast<NSInteger>(_chosen);
    choice.enabled = !_locked;
    __weak HoneycombOptions* weak_self = self;
    [choice addAction:[UIAction actionWithHandler:^(UIAction* action) {
              const auto index =
                  static_cast<UISegmentedControl*>(action.sender).selectedSegmentIndex;
              [weak_self choose:static_cast<Honeybee::Arrangement>(index)];
            }]
        forControlEvents:UIControlEventValueChanged];
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    choice.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:choice];
    [NSLayoutConstraint activateConstraints:@[
        [choice.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [choice.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [choice.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [choice.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
        [choice.heightAnchor constraintEqualToConstant:48],
    ]];
    [self addRowTo:[self addSection:nil footer:nil] cell:cell tapped:nil];

    RowsSection* const section = [self addSection:nil footer:nil];
    UITableViewCell* switch_row = [self cellWithText:@"Switch Honeycomb" detail:nil];
    switch_row.textLabel.enabled = _canSwitch;
    void (^switch_tapped)(void) = nil;
    if (_canSwitch) {
        switch_tapped = ^{
          [weak_self close:weak_self.switchTapped];
        };
    }
    [self addRowTo:section cell:switch_row tapped:switch_tapped];
    const bool locked = _locked;
    const auto add_reset = [&](NSString* text, void (^tapped)(void)) {
        UITableViewCell* reset = [self cellWithText:text detail:nil];
        reset.textLabel.textColor = locked ? UIColor.secondaryLabelColor : UIColor.systemRedColor;
        if (locked) {
            tapped = nil;
        }
        [self addRowTo:section cell:reset tapped:tapped];
    };
    add_reset(@"Reset Current Layout", ^{
      [weak_self close:weak_self.resetLayoutTapped];
    });
    add_reset(@"Reset Honeycomb", ^{
      [weak_self close:weak_self.resetTapped];
    });
}

- (void)choose:(Honeybee::Arrangement)arrangement {
    void (^const chosen)(Honeybee::Arrangement) = self.arrangementChosen;
    [self close:^{
      chosen(arrangement);
    }];
}

/// Closes, then does that.
- (void)close:(void (^)(void))then {
    void (^const after)(void) = [then copy];
    [self.presentingViewController dismissViewControllerAnimated:YES completion:after];
}

@end
