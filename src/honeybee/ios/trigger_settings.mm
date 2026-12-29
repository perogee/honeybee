// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <string>
#include <utility>
#include <vector>
#import <QuartzCore/QuartzCore.h>
#include "common/common_types.h"
#import "honeybee/ios/color_disc.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/trigger_settings.h"
#include "honeybee/session.h"

using Honeybee::Check;
using Honeybee::CheckKind;
using Honeybee::Hook;
using Honeybee::Triggers;

namespace {

/// What a line does. The order is that of the menus.
enum class Action { Show, ToggleOn, ToggleOff, Selected };

/// The number of the line that says when something is there. All others are toggles.
constexpr NSInteger ShowLine = -1;
/// The one of a touch menu's chosen square
constexpr NSInteger SquareLine = -2;

constexpr CGFloat WordHeight = 28;
constexpr double ScanTime = 0.5; ///< At least, so it doesn't just flicker

NSString* NameOf(Action action) {
    switch (action) {
    case Action::Show:
        return @"Show";
    case Action::ToggleOn:
        return @"Toggle On";
    case Action::Selected:
        return @"Selected";
    default:
        return @"Toggle Off";
    }
}

NSString* NameOf(CheckKind kind) {
    switch (kind) {
    case CheckKind::IsThere:
        return @"Is There";
    case CheckKind::IsNotThere:
        return @"Isn't There";
    case CheckKind::IsPressed:
        return @"Is Pressed";
    case CheckKind::IsOn:
        return @"Is On";
    case CheckKind::IsOff:
        return @"Is Off";
    case CheckKind::LooksTheSame:
        return @"Looks Like This";
    case CheckKind::LooksDifferent:
        return @"Looks Different";
    case CheckKind::NumberIs:
        return @"Is";
    case CheckKind::AmountIs:
        return @"Amount Is";
    case CheckKind::AmountIsAbove:
        return @"Amount Is Above";
    case CheckKind::AmountIsBelow:
        return @"Amount Is Below";
    case CheckKind::NumberIsAbove:
    case CheckKind::BarIsAbove:
        return @"Is Above";
    default:
        return @"Is Below";
    }
}

/// For something that a check is about. Pixels have a color or not.
NSString* NameOf(CheckKind kind, const Honeybee::GameThing* thing) {
    if (thing && thing->is_pixel) {
        return kind == CheckKind::IsNotThere ? @"Isn't This Color" : @"Is This Color";
    }
    return NameOf(kind);
}

/// The title of the menu that it's in, or nil
NSString* GroupOf(CheckKind kind) {
    if (!Honeybee::NeedsNumber(kind)) {
        return nil;
    }
    if (kind >= CheckKind::BarIsAbove) {
        return @"Bar";
    }
    return kind >= CheckKind::AmountIs ? @"Amount" : @"Number";
}

/// For the number that a check compares with
int GetMaximum(CheckKind kind) {
    return kind >= CheckKind::BarIsAbove ? 100 : Honeybee::MaxNumber;
}

NSInteger FirstLine(const Triggers& triggers) {
    return triggers.square ? SquareLine : ShowLine;
}

Hook& HookOf(Triggers& triggers, NSInteger line) {
    if (line == SquareLine) {
        return *triggers.square;
    }
    return line == ShowLine ? triggers.show : triggers.toggles[static_cast<std::size_t>(line)].hook;
}

Action ActionOf(const Triggers& triggers, NSInteger line) {
    if (line == SquareLine) {
        return Action::Selected;
    }
    if (line == ShowLine) {
        return Action::Show;
    }
    return triggers.toggles[static_cast<std::size_t>(line)].on ? Action::ToggleOn
                                                               : Action::ToggleOff;
}

void RemoveLine(Triggers& triggers, NSInteger line) {
    if (line == ShowLine) {
        triggers.show = {};
    } else if (line == SquareLine) {
        triggers.square = Hook{};
    } else {
        triggers.toggles.erase(triggers.toggles.begin() + line);
    }
}

/// Puts a line at the end, or in the one place for Show.
void AddLine(Triggers& triggers, Action action, Hook hook) {
    if (action == Action::Show) {
        triggers.show = std::move(hook);
    } else if (action == Action::Selected) {
        triggers.square = std::move(hook);
    } else {
        triggers.toggles.push_back({action == Action::ToggleOn, std::move(hook)});
    }
}

UIColor* WordColor() {
    return [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:1];
}

UIButton* MakeWord(NSString* text, UIColor* color, UIColor* background) {
    UIButton* word = [UIButton buttonWithType:UIButtonTypeSystem];
    [word setTitle:text forState:UIControlStateNormal];
    word.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    word.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    word.tintColor = color;
    word.backgroundColor = background;
    word.layer.cornerRadius = 9;
    return word;
}

UIButton* MakeWord(NSString* text) {
    return MakeWord(text, WordColor(), [WordColor() colorWithAlphaComponent:0.2]);
}

UIAction* MakeChoice(NSString* title, bool chosen, void (^then)(void)) {
    UIAction* action = [UIAction actionWithTitle:title
                                           image:nil
                                      identifier:nil
                                         handler:^(UIAction*) {
                                           then();
                                         }];
    action.state = chosen ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

UIAction* MakeRemove(void (^then)(void)) {
    UIAction* action = MakeChoice(@"Remove", false, then);
    action.attributes = UIMenuElementAttributesDestructive;
    return action;
}

} // Anonymous namespace

UIColor* GetMarkColor() {
    return WordColor();
}

UIImage* MakePicture(const Honeybee::GameThing& thing) {
    NSMutableData* const pixels = [NSMutableData dataWithLength:thing.pixels.size() / 3 * 4];
    auto* to = static_cast<char*>(pixels.mutableBytes);
    for (std::size_t i = 0; i + 2 < thing.pixels.size(); i += 3, to += 4) {
        std::copy_n(thing.pixels.data() + i, 3, to);
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGColorSpaceRef colors = CGColorSpaceCreateDeviceRGB();
    CGImageRef image =
        CGImageCreate(thing.picture_width, thing.picture_height, 8, 32, thing.picture_width * 4,
                      colors, static_cast<CGBitmapInfo>(kCGImageAlphaNoneSkipLast), provider,
                      nullptr, true, kCGRenderingIntentDefault);
    UIImage* const result = [UIImage imageWithCGImage:image];
    CGImageRelease(image);
    CGColorSpaceRelease(colors);
    CGDataProviderRelease(provider);
    return result;
}

// A word that's a picture of something in the game
@interface PictureWord : UIButton
@property(nonatomic) CGFloat width;
/// A light goes across it.
@property(nonatomic) bool scanning;
@end

@implementation PictureWord {
    CAGradientLayer* _light;
}

- (void)setScanning:(bool)scanning {
    _scanning = scanning;
    [_light removeFromSuperlayer];
    _light = nil;
    if (!scanning) {
        return;
    }
    _light = [CAGradientLayer layer];
    _light.startPoint = CGPointMake(0, 0.4);
    _light.endPoint = CGPointMake(1, 0.6);
    id const clear = static_cast<id>([UIColor colorWithWhite:1 alpha:0].CGColor);
    id const bright = static_cast<id>([UIColor colorWithWhite:1 alpha:0.75].CGColor);
    _light.colors = @[ clear, bright, clear ];
    _light.locations = @[ @1, @1.3, @1.6 ];
    _light.frame = self.bounds;
    [self.layer addSublayer:_light];
    CABasicAnimation* move = [CABasicAnimation animationWithKeyPath:@"locations"];
    move.fromValue = @[ @-0.6, @-0.3, @0 ];
    move.toValue = @[ @1, @1.3, @1.6 ];
    move.duration = ScanTime;
    move.repeatCount = HUGE_VALF;
    move.timingFunction =
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_light addAnimation:move forKey:@"move"];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _light.frame = self.bounds;
}
@end

// A row with words, which go on below if there isn't enough room
UIButton* MakeLineWord(NSString* text, bool main) {
    return main ? MakeWord(text)
                : MakeWord(text, UIColor.labelColor, UIColor.tertiarySystemFillColor);
}

UILabel* MakeLineLabel(NSString* text) {
    UILabel* label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:15];
    label.textColor = UIColor.secondaryLabelColor;
    return label;
}

@implementation LineCell {
    NSArray<UIView*>* _words;
    NSArray<NSValue*>* _boxes;
    NSMutableArray<UIView*>* _boxViews;
}

- (instancetype)initWithWords:(NSArray<UIView*>*)words boxes:(NSArray<NSValue*>*)boxes {
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    _words = words;
    _boxes = boxes;
    _boxViews = [NSMutableArray array];
    for (UIView* word in words) {
        [self.contentView addSubview:word];
    }
    return self;
}

/// Returns the height for that.
- (CGFloat)placeWordsFrom:(CGFloat)left to:(CGFloat)right {
    static constexpr CGFloat height = WordHeight;
    static constexpr CGFloat space = 8;
    CGFloat x = left;
    CGFloat y = space;
    for (UIView* word in _words) {
        const bool button = [word isKindOfClass:UIButton.class];
        const CGFloat wanted =
            [word isKindOfClass:PictureWord.class]
                ? static_cast<PictureWord*>(word).width
                : std::ceil([word sizeThatFits:CGSizeMake(CGFLOAT_MAX, height)].width) +
                      (button ? 22 : 0);
        const CGFloat width = MIN(MAX(wanted, button ? height : 0), right - left);
        if (x > left && x + width > right) {
            x = left;
            y += height + space;
        }
        word.frame = CGRectMake(x, y, width, height);
        x += width + space;
    }
    return y + height + space;
}

- (CGSize)systemLayoutSizeFittingSize:(CGSize)size
        withHorizontalFittingPriority:(UILayoutPriority)horizontal
              verticalFittingPriority:(UILayoutPriority)vertical {
    const CGFloat margin = MAX(self.contentView.layoutMargins.left, 20);
    return CGSizeMake(size.width, [self placeWordsFrom:margin to:size.width - margin]);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const UIEdgeInsets margins = self.contentView.layoutMargins;
    [self placeWordsFrom:margins.left to:self.contentView.bounds.size.width - margins.right];
    for (UIView* box in _boxViews) {
        [box removeFromSuperview];
    }
    [_boxViews removeAllObjects];
    for (NSValue* value in _boxes) {
        const NSRange range = value.rangeValue;
        CGRect row = CGRectNull;
        for (NSUInteger i = range.location; i < NSMaxRange(range) && i < _words.count; ++i) {
            const CGRect frame = _words[i].frame;
            if (!CGRectIsNull(row) && frame.origin.y != row.origin.y) {
                [self addBox:row]; // It goes on in the next row.
                row = CGRectNull;
            }
            row = CGRectUnion(row, frame);
        }
        if (!CGRectIsNull(row)) {
            [self addBox:row];
        }
    }
}

- (void)addBox:(CGRect)around {
    UIView* box = [[UIView alloc] initWithFrame:CGRectInset(around, -4, -4)];
    box.backgroundColor = UIColor.tertiarySystemFillColor;
    box.layer.cornerRadius = 13;
    box.layer.borderWidth = 1;
    box.layer.borderColor = UIColor.separatorColor.CGColor;
    box.userInteractionEnabled = NO;
    [self.contentView insertSubview:box atIndex:0];
    [_boxViews addObject:box];
}

@end

// ---------------------------------------------------------------------------------------------

// How close a pixel's color has to be
@interface ColorPrecision : RowsController
- (instancetype)initWithColor:(const Honeybee::Color&)color precision:(int)precision;
/// When the finger lifts
@property(nonatomic, copy) void (^changed)(int precision);
@property(nonatomic, copy) void (^another)(void);
@end

@implementation ColorPrecision {
    Honeybee::Color _color;
    int _precision;
    UIImageView* _disc;
    UILabel* _percent;
}

- (instancetype)initWithColor:(const Honeybee::Color&)color precision:(int)precision {
    self = [super init];
    _color = color;
    _precision = precision;
    self.title = @"Color";
    return self;
}

- (void)fill {
    constexpr CGFloat disc = 88;
    UITableViewCell* const cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                         reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    _disc = [[UIImageView alloc] initWithImage:MakeColorDisc(_color, _precision, disc)];
    UILabel* const title = [[UILabel alloc] init];
    title.text = @"Color Precision Threshold";
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    title.adjustsFontSizeToFitWidth = YES;
    UISlider* const slider = [[UISlider alloc] init];
    slider.minimumValue = Honeybee::MinPrecision;
    slider.maximumValue = 100;
    slider.value = _precision;
    [slider addTarget:self action:@selector(slide:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self
                  action:@selector(let:)
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                         UIControlEventTouchCancel];
    _percent = [[UILabel alloc] init];
    _percent.font = [UIFont monospacedDigitSystemFontOfSize:17 weight:UIFontWeightSemibold];
    _percent.textAlignment = NSTextAlignmentRight;
    _percent.text = [NSString stringWithFormat:@"%d%%", _precision];
    UIStackView* const row = [[UIStackView alloc] initWithArrangedSubviews:@[ slider, _percent ]];
    row.spacing = 8;
    UIStackView* const right = [[UIStackView alloc] initWithArrangedSubviews:@[ title, row ]];
    right.axis = UILayoutConstraintAxisVertical;
    right.spacing = 6;
    UIStackView* const all = [[UIStackView alloc] initWithArrangedSubviews:@[ _disc, right ]];
    all.spacing = 16;
    all.alignment = UIStackViewAlignmentCenter;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:all];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_disc.widthAnchor constraintEqualToConstant:disc],
        [_disc.heightAnchor constraintEqualToConstant:disc],
        [_percent.widthAnchor constraintEqualToConstant:52],
        [all.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [all.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [all.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [all.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
    ]];
    [self addRowTo:[self addSection:nil footer:nil] cell:cell tapped:nil];

    __weak ColorPrecision* weak_self = self;
    [self addRowTo:[self addSection:nil footer:nil]
              cell:[self cellWithText:@"Choose Another Pixel" detail:nil]
            tapped:^{
              ColorPrecision* const shown = weak_self;
              if (shown && shown.another) {
                  shown.another();
              }
            }];
}

- (void)slide:(UISlider*)slider {
    const int precision = static_cast<int>(std::lround(slider.value));
    if (precision == _precision) {
        return;
    }
    _precision = precision;
    _percent.text = [NSString stringWithFormat:@"%d%%", precision];
    _disc.image = MakeColorDisc(_color, precision, _disc.bounds.size.width ?: 88);
}

- (void)let:(UISlider*)slider {
    [self slide:slider];
    if (self.changed) {
        self.changed(_precision);
    }
}

@end

@implementation TriggerSettings {
    std::string _scanned;       ///< The name of the number that's searched for
    __weak PictureWord* _light; ///< Its picture
}

- (Triggers)triggers {
    return {};
}

- (void)setTriggers:(const Triggers&)triggers {
}

- (bool)isToggle {
    return false;
}

- (void)changeTriggers:(void (^)(Triggers& triggers))change {
    Triggers triggers = self.triggers;
    change(triggers);
    [self setTriggers:triggers];
}

- (void)addSquareTrigger {
    const Triggers triggers = self.triggers;
    RowsSection* const section = [self addSection:@"Square Position Trigger" footer:nil];
    if (triggers.square && !triggers.square->checks.empty()) {
        NSMutableArray<NSValue*>* const boxes = [NSMutableArray array];
        NSArray<UIView*>* const words = [self wordsOf:triggers line:SquareLine boxes:boxes];
        [self addRowTo:section
                  cell:[[LineCell alloc] initWithWords:words boxes:boxes]
                tapped:nil];
        return;
    }
    UITableViewCell* const add = [self cellWithText:@"Trigger" detail:nil];
    add.imageView.image = [UIImage systemImageNamed:@"plus"];
    __weak TriggerSettings* weak_self = self;
    [self addRowTo:section
              cell:add
            tapped:^{
              [weak_self startLine:Action::Selected];
            }];
}

- (void)addTriggers {
    const Triggers triggers = self.triggers;
    const auto toggles = static_cast<NSInteger>(triggers.toggles.size());
    NSMutableArray<UIAction*>* missing = [NSMutableArray array];
    __weak TriggerSettings* weak_self = self;
    for (const Action action : {Action::Show, Action::ToggleOn, Action::ToggleOff}) {
        const bool possible = action == Action::Show ? triggers.show.checks.empty()
                                                     : self.isToggle && triggers.toggles.size() <
                                                                            Honeybee::MaxTriggers;
        if (possible) {
            [missing addObject:MakeChoice(NameOf(action), false, ^{
                       [weak_self startLine:action];
                     })];
        }
    }

    RowsSection* section = [self addSection:@"Behavior Triggers" footer:nil];
    for (NSInteger line = ShowLine; line < toggles; ++line) {
        if (line != ShowLine || !triggers.show.checks.empty()) {
            NSMutableArray<NSValue*>* boxes = [NSMutableArray array];
            NSArray<UIView*>* words = [self wordsOf:triggers line:line boxes:boxes];
            [self addRowTo:section
                      cell:[[LineCell alloc] initWithWords:words boxes:boxes]
                    tapped:nil];
        }
    }
    if (missing.count > 0) {
        [self addMenuTo:section text:@"Trigger" symbol:@"plus" actions:missing];
    }
}

/// A line always has a check, so this asks for that first.
- (void)startLine:(Action)action {
    const bool there = action == Action::Show || action == Action::Selected;
    self.pickThing(there, {}, ^(Triggers& triggers, const Check& check) {
      AddLine(triggers, action, {{check}});
    });
}

/// @param boxes Gets the words of the checks that go together with "or", as ranges.
- (NSArray<UIView*>*)wordsOf:(const Triggers&)triggers
                        line:(NSInteger)line
                       boxes:(NSMutableArray<NSValue*>*)boxes {
    __weak TriggerSettings* weak_self = self;
    Triggers copy = triggers;
    const Hook hook = HookOf(copy, line);

    UIButton* action = MakeWord(NameOf(ActionOf(triggers, line)), UIColor.blackColor, WordColor());
    action.menu = [UIMenu menuWithTitle:@"" children:[self actionsFor:triggers line:line]];
    action.showsMenuAsPrimaryAction = YES;
    UILabel* when = MakeLineLabel(@"when");
    NSMutableArray<UIView*>* words = [NSMutableArray arrayWithObjects:action, when, nil];

    NSUInteger box_start = 0;
    const auto close_box = [&](std::size_t next) {
        const bool goes_on = next < hook.checks.size() && hook.checks[next].or_before;
        const bool had_or = next > 0 && hook.checks[next - 1].or_before;
        if (!goes_on && had_or && words.count > box_start) {
            [boxes
                addObject:[NSValue valueWithRange:NSMakeRange(box_start, words.count - box_start)]];
        }
    };
    for (std::size_t i = 0; i < hook.checks.size(); ++i) {
        if (i > 0) {
            UIButton* link = MakeWord(hook.checks[i].or_before ? @"or" : @"and", UIColor.labelColor,
                                      UIColor.tertiarySystemFillColor);
            [link addAction:[UIAction actionWithHandler:^(UIAction*) {
                    [weak_self changeTriggers:^(Triggers& mine) {
                      Check& changed = HookOf(mine, line).checks[i];
                      changed.or_before = !changed.or_before;
                    }];
                  }]
                forControlEvents:UIControlEventTouchUpInside];
            [words addObject:link];
        }
        if (i == 0 || !hook.checks[i].or_before) {
            box_start = words.count;
        }
        UIButton* name = [self wordFor:hook.checks[i].thing];
        if (!name) {
            continue;
        }
        const Honeybee::GameThing* const game_thing =
            Honeybee::FindGameThing(self.honeycomb(), hook.checks[i].thing);
        if (game_thing && game_thing->is_pixel) {
            const std::string pixel = game_thing->name;
            [name addAction:[UIAction actionWithHandler:^(UIAction*) {
                    [weak_self showColorOf:pixel check:i line:line];
                  }]
                forControlEvents:UIControlEventTouchUpInside];
        } else if (const Honeybee::GameThing* const thing = game_thing; thing && thing->in_memory) {
            const std::string told = thing->name;
            name.menu =
                [UIMenu menuWithTitle:@""
                             children:@[
                                 [UIAction actionWithTitle:@"It's Now…"
                                                     image:[UIImage systemImageNamed:@"number"]
                                                identifier:nil
                                                   handler:^(UIAction*) {
                                                     [weak_self tellNumberOf:told
                                                                      number:std::nullopt
                                                                        line:line];
                                                   }],
                                 [UIAction actionWithTitle:@"Choose Something Else"
                                                     image:[UIImage systemImageNamed:@"scope"]
                                                identifier:nil
                                                   handler:^(UIAction*) {
                                                     [weak_self pickCheck:i ofLine:line];
                                                   }],
                             ]];
            name.showsMenuAsPrimaryAction = YES;
        } else {
            [name addAction:[UIAction actionWithHandler:^(UIAction*) {
                    [weak_self pickCheck:i ofLine:line];
                  }]
                forControlEvents:UIControlEventTouchUpInside];
        }
        [words addObject:name];

        UIButton* kind = MakeWord(NameOf(hook.checks[i].kind, game_thing).lowercaseString);
        kind.menu = [UIMenu menuWithTitle:@""
                                 children:[self checksFor:hook.checks[i] number:i line:line]];
        kind.showsMenuAsPrimaryAction = YES;
        [words addObject:kind];
        if (Honeybee::NeedsNumber(hook.checks[i].kind)) {
            const bool percent = hook.checks[i].kind >= CheckKind::BarIsAbove;
            UIButton* number = MakeWord(
                [NSString stringWithFormat:percent ? @"%d%%" : @"%d", hook.checks[i].number]);
            [number addAction:[UIAction actionWithHandler:^(UIAction*) {
                      [weak_self askForNumberOf:i line:line];
                    }]
                forControlEvents:UIControlEventTouchUpInside];
            [words addObject:number];
        }
        close_box(i + 1);
    }
    if (hook.checks.size() < Honeybee::MaxRoots) {
        UIButton* more = MakeWord(@"+", WordColor(), UIColor.tertiarySystemFillColor);
        more.accessibilityLabel = @"Add a condition";
        [more addAction:[UIAction actionWithHandler:^(UIAction*) {
                [weak_self pickCheck:hook.checks.size() ofLine:line];
              }]
            forControlEvents:UIControlEventTouchUpInside];
        [words addObject:more];
    }
    return words;
}

/// Returns nil if there's nothing with that name.
- (UIButton*)wordFor:(const std::string&)name {
    if (const auto thing = Honeybee::FindThing(self.honeycomb(), name)) {
        return MakeWord(@(Honeybee::GetLabel(self.honeycomb(), *thing).c_str()) ?: @"Cell");
    }
    const Honeybee::GameThing* const thing = Honeybee::FindGameThing(self.honeycomb(), name);
    if (!thing) {
        return nil;
    }
    if (thing->in_memory) {
        // Its name, and what it is now if that's known
        std::optional<int> now;
        for (const Honeybee::FoundNumber& found : Honeybee::GetFoundNumbers()) {
            now = found.id == Honeybee::GetNumberIdOf(*thing) ? found.number : now;
        }
        NSString* const text =
            now ? [NSString stringWithFormat:@"%s: %d", thing->name.c_str(), *now]
                : [NSString stringWithFormat:@"%s: ?", thing->name.c_str()];
        PictureWord* word = [PictureWord buttonWithType:UIButtonTypeSystem];
        [word setTitle:text forState:UIControlStateNormal];
        word.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        word.tintColor = WordColor();
        word.backgroundColor = [WordColor() colorWithAlphaComponent:0.2];
        word.layer.cornerRadius = 9;
        word.clipsToBounds = YES;
        word.width = std::ceil([word sizeThatFits:CGSizeMake(CGFLOAT_MAX, WordHeight)].width) + 20;
        if (name == _scanned) {
            word.scanning = true;
            _light = word;
        }
        return word;
    }
    if (thing->is_pixel) {
        PictureWord* word = [PictureWord buttonWithType:UIButtonTypeCustom];
        word.width = WordHeight;
        [word setImage:MakeColorDisc(thing->color, thing->precision, WordHeight)
              forState:UIControlStateNormal];
        word.accessibilityLabel = @"Color";
        return word;
    }
    PictureWord* word = [PictureWord buttonWithType:UIButtonTypeCustom];
    const CGFloat width = WordHeight * thing->picture_width / std::max(thing->picture_height, 1u);
    word.width = MAX(MIN(width, 160), WordHeight);
    word.layer.cornerRadius = 9;
    word.clipsToBounds = YES;
    word.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
    word.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
    word.imageView.contentMode = UIViewContentModeScaleAspectFill;
    [word setImage:MakePicture(*thing) forState:UIControlStateNormal];
    word.accessibilityLabel = @"Picture";
    if (name == _scanned) {
        word.scanning = true;
        _light = word;
    }
    return word;
}

/// What the first word can be changed to
- (NSArray<UIAction*>*)actionsFor:(const Triggers&)triggers line:(NSInteger)line {
    __weak TriggerSettings* weak_self = self;
    Triggers copy = triggers;
    const Hook hook = HookOf(copy, line);
    const Action current = ActionOf(triggers, line);
    const bool can_show =
        triggers.show.checks.empty() && std::ranges::all_of(hook.checks, [&](const Check& check) {
            const auto kinds =
                Honeybee::GetChecksByName(self.honeycomb(), _owner, true, check.thing);
            return std::ranges::find(kinds, check.kind) != kinds.end();
        });
    NSMutableArray<UIAction*>* actions = [NSMutableArray array];
    for (const Action action : {Action::Show, Action::ToggleOn, Action::ToggleOff}) {
        if (line == SquareLine) {
            break; // It can only be removed.
        }
        if (action != current && !(action == Action::Show ? can_show : self.isToggle)) {
            continue;
        }
        [actions addObject:MakeChoice(NameOf(action), action == current, ^{
                   if (action == current) {
                       return;
                   }
                   [weak_self changeTriggers:^(Triggers& mine) {
                     if (action != Action::Show && line != ShowLine) {
                         mine.toggles[static_cast<std::size_t>(line)].on =
                             action == Action::ToggleOn;
                     } else {
                         RemoveLine(mine, line);
                         AddLine(mine, action, hook);
                     }
                   }];
                 })];
    }
    [actions addObject:MakeRemove(^{
               [weak_self changeTriggers:^(Triggers& mine) {
                 RemoveLine(mine, line);
               }];
             })];
    return actions;
}

- (NSArray<UIMenuElement*>*)checksFor:(const Check&)current
                               number:(std::size_t)number
                                 line:(NSInteger)line {
    __weak TriggerSettings* weak_self = self;
    NSMutableArray<UIMenuElement*>* actions = [NSMutableArray array];
    NSMutableArray<UIMenuElement*>* group = nil;
    NSString* title = nil;
    const auto close_group = [&] {
        if (group) {
            [actions addObject:[UIMenu menuWithTitle:title children:group]];
        }
        group = nil;
    };
    const Honeybee::GameThing* const thing =
        Honeybee::FindGameThing(self.honeycomb(), current.thing);
    for (const CheckKind kind :
         Honeybee::GetChecksByName(self.honeycomb(), _owner, line < 0, current.thing)) {
        UIAction* action = MakeChoice(NameOf(kind, thing), kind == current.kind, ^{
          [weak_self changeCheck:number ofLine:line to:kind];
        });
        NSString* const wanted = GroupOf(kind);
        if (!wanted || ![wanted isEqualToString:title]) {
            close_group();
            title = wanted;
        }
        if (!wanted) {
            [actions addObject:action];
            continue;
        }
        group = group ?: [NSMutableArray array];
        [group addObject:action];
    }
    close_group();
    [actions addObject:MakeRemove(^{
               [weak_self changeTriggers:^(Triggers& mine) {
                 Hook& hook = HookOf(mine, line);
                 Honeybee::RemoveCheck(hook, number);
                 if (hook.checks.empty()) {
                     RemoveLine(mine, line);
                 }
               }];
             })];
    return actions;
}

- (void)changeCheck:(std::size_t)number ofLine:(NSInteger)line to:(CheckKind)kind {
    __weak TriggerSettings* weak_self = self;
    [self changeTriggers:^(Triggers& mine) {
      Check& check = HookOf(mine, line).checks[number];
      const bool same_group = GroupOf(kind) && [GroupOf(kind) isEqualToString:GroupOf(check.kind)];
      check.kind = kind;
      if (!same_group) {
          check.number = Honeybee::ChooseNumber(weak_self.honeycomb(), check);
      }
    }];
    [self askWhatsMissing];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self askWhatsMissing];
}

/// Asks what only someone who sees the game knows, if a check needs that.
- (void)askWhatsMissing {
    Triggers triggers = self.triggers;
    if (const std::string name = std::exchange(_newMemory, {}); !name.empty()) {
        for (NSInteger line = FirstLine(triggers);
             line < static_cast<NSInteger>(triggers.toggles.size()); ++line) {
            const std::vector<Check>& checks = HookOf(triggers, line).checks;
            for (std::size_t i = 0; i < checks.size(); ++i) {
                if (checks[i].thing == name) {
                    [self tellNumberOf:name number:i line:line];
                    return;
                }
            }
        }
    }
    for (NSInteger line = FirstLine(triggers);
         line < static_cast<NSInteger>(triggers.toggles.size()); ++line) {
        const std::vector<Check>& checks = HookOf(triggers, line).checks;
        for (std::size_t i = 0; i < checks.size(); ++i) {
            const Honeybee::Question question = Honeybee::WhatToAsk(self.honeycomb(), checks[i]);
            if (question != Honeybee::Question::Nothing) {
                [self ask:question about:checks[i] number:i line:line];
                return;
            }
        }
    }
}

- (void)ask:(Honeybee::Question)question
      about:(const Check&)check
     number:(std::size_t)number
       line:(NSInteger)line {
    __weak TriggerSettings* weak_self = self;
    const std::string thing = check.thing;
    const bool is_number = question == Honeybee::Question::Number;
    [self askForText:is_number ? @"Which number is it now?" : @"How full is it now?"
        text:is_number ? @"" : @"100"
        unit:is_number ? nil : @"%"
        then:^bool(NSString* text) {
          const NSInteger percent = text.integerValue;
          if (is_number ? !weak_self.learnNumber(thing, text.UTF8String)
                        : percent < 1 || percent > 100) {
              return false;
          }
          if (!is_number) {
              weak_self.learnBar(thing, static_cast<float>(percent) / 100);
          }
          if (is_number) {
              [weak_self showScanOf:thing];
          }
          [weak_self changeTriggers:^(Triggers& mine) {
            Check& changed = HookOf(mine, line).checks[number];
            if (changed.number == 0) {
                changed.number = Honeybee::ChooseNumber(weak_self.honeycomb(), changed);
            }
          }];
          return true;
        }
        canceled:^{
          [weak_self changeTriggers:^(Triggers& mine) {
            HookOf(mine, line).checks[number].kind = CheckKind::IsThere;
          }];
        }];
}

/// For a number that's on no screen. `number`: the check that gets it too, for a new one.
- (void)tellNumberOf:(const std::string&)name
              number:(std::optional<std::size_t>)number
                line:(NSInteger)line {
    __weak TriggerSettings* weak_self = self;
    [self askForText:@"Which number is it now?"
                text:@""
                unit:nil
                then:^bool(NSString* text) {
                  const NSInteger value = text.integerValue;
                  const Honeybee::GameThing* const thing =
                      Honeybee::FindGameThing(weak_self.honeycomb(), name);
                  if (!thing || text.length == 0 || value < 0 || value > Honeybee::MaxNumber) {
                      return false;
                  }
                  Honeybee::TellNumber(
                      {Honeybee::GetNumberIdOf(*thing), thing->value_places, {}, true},
                      static_cast<int>(value));
                  if (number) {
                      [weak_self changeTriggers:^(Triggers& mine) {
                        HookOf(mine, line).checks[*number].number = static_cast<int>(value);
                      }];
                  }
                  [weak_self showScanOf:name];
                  [weak_self rebuild];
                  return true;
                }
            canceled:nil];
}

/// As long as the memory is searched for the number
- (void)showScanOf:(const std::string&)name {
    _scanned = name;
    [self finishScanAfter:ScanTime];
}

- (void)finishScanAfter:(double)seconds {
    __weak TriggerSettings* weak_self = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<s64>(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     [weak_self finishScan];
                   });
}

- (void)finishScan {
    if (Honeybee::IsSearchingNumber()) {
        [self finishScanAfter:ScanTime];
        return;
    }
    const std::string name = std::exchange(_scanned, {});
    _light.scanning = false;
    if (!self.view.window) {
        return;
    }
    const Honeybee::GameThing* const thing = Honeybee::FindGameThing(self.honeycomb(), name);
    if (thing && thing->in_memory) {
        [self rebuild]; // For what it is now
    } else {
        [self showDigitsOf:name];
    }
}

/// Says so if not all digits can be read yet. Otherwise the check would seem to be broken.
- (void)showDigitsOf:(const std::string&)name {
    const Honeybee::GameThing* const thing = Honeybee::FindGameThing(self.honeycomb(), name);
    const std::string digits = thing ? Honeybee::GetKnownDigits(*thing) : std::string{};
    if (digits.empty() || digits.size() == 10) {
        return;
    }
    NSMutableArray<NSString*>* known = [NSMutableArray array];
    for (const char digit : digits) {
        [known addObject:[NSString stringWithFormat:@"%c", digit]];
    }
    UIAlertController* alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:@"Digits known so far: %@",
                                                            [known componentsJoinedByString:@", "]]
                         message:@"Choose the number again when it shows others."
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)askForNumberOf:(std::size_t)number line:(NSInteger)line {
    Triggers triggers = self.triggers;
    const Check check = HookOf(triggers, line).checks[number];
    __weak TriggerSettings* weak_self = self;
    [self askForText:NameOf(check.kind)
                text:[NSString stringWithFormat:@"%d", check.number]
                unit:check.kind >= CheckKind::BarIsAbove ? @"%" : nil
                then:^bool(NSString* text) {
                  const NSInteger value = text.integerValue;
                  if (text.length == 0 || value < 0 || value > GetMaximum(check.kind)) {
                      return false;
                  }
                  [weak_self changeTriggers:^(Triggers& mine) {
                    HookOf(mine, line).checks[number].number = static_cast<int>(value);
                  }];
                  return true;
                }
            canceled:nil];
}

/// Asks again as long as `then` returns false.
- (void)askForText:(NSString*)title
              text:(NSString*)text
              unit:(NSString*)unit
              then:(bool (^)(NSString* text))then
          canceled:(void (^)(void))canceled {
    if (NeedsOwnKeyboard(self.view)) {
        // iOS would show its keyboard on its side.
        __weak TriggerSettings* weak_self = self;
        AskWithOwnKeyboard(
            self.view.window, title, nil, text, nil, unit, OwnKeyboardNumber, @"Done",
            ^(NSString* answer) {
              if (!then(answer)) {
                  [weak_self askForText:title text:text unit:unit then:then canceled:canceled];
              }
            },
            ^{
              if (canceled) {
                  canceled();
              }
            });
        return;
    }
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
      field.text = text;
      field.textAlignment = NSTextAlignmentCenter;
      field.keyboardType = [unit isEqualToString:@"s"] ? UIKeyboardTypeDecimalPad
                           : text.length > 0           ? UIKeyboardTypeNumberPad
                                                       : UIKeyboardTypeNumbersAndPunctuation;
      if (unit) {
          UILabel* label = [[UILabel alloc] init];
          label.text = unit;
          label.font = field.font;
          [label sizeToFit];
          field.rightView = label;
          field.rightViewMode = UITextFieldViewModeAlways;
      }
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction*) {
                                              if (canceled) {
                                                  canceled();
                                              }
                                            }]];
    __weak TriggerSettings* weak_self = self;
    __weak UIAlertController* weak_alert = alert;
    UIAlertAction* done = [UIAlertAction
        actionWithTitle:@"Done"
                  style:UIAlertActionStyleDefault
                handler:^(UIAlertAction*) {
                  NSString* const answer = weak_alert.textFields.firstObject.text;
                  if (!then(answer ?: @"")) {
                      [weak_self askForText:title text:text unit:unit then:then canceled:canceled];
                  }
                }];
    [alert addAction:done];
    alert.preferredAction = done;
    [self presentViewController:alert animated:YES completion:nil];
}

/// The precision of a pixel's color, over these settings
- (void)showColorOf:(const std::string&)name check:(std::size_t)number line:(NSInteger)line {
    const Honeybee::GameThing* const thing = Honeybee::FindGameThing(self.honeycomb(), name);
    if (!thing || !self.navigationController) {
        return;
    }
    __weak TriggerSettings* weak_self = self;
    ColorPrecision* const shown = [[ColorPrecision alloc] initWithColor:thing->color
                                                              precision:thing->precision];
    const std::string changed = name;
    shown.changed = ^(int precision) {
      TriggerSettings* const settings = weak_self;
      if (settings && settings.setPrecision) {
          settings.setPrecision(changed, precision);
      }
    };
    shown.another = ^{
      [weak_self.navigationController popViewControllerAnimated:NO];
      [weak_self pickCheck:number ofLine:line];
    };
    [self.navigationController pushViewController:shown animated:YES];
}

/// @param number If there's none with that number yet, it's a new one.
- (void)pickCheck:(std::size_t)number ofLine:(NSInteger)line {
    Triggers triggers = self.triggers;
    const std::vector<Check>& checks = HookOf(triggers, line).checks;
    const std::string current = number < checks.size() ? checks[number].thing : std::string{};
    // Picking closes these settings, so the answer can't ask them for anything.
    const Honeybee::Honeycomb& (^const honeycomb)(void) = self.honeycomb;
    const Honeybee::Thing owner = self.owner;
    self.pickThing(line < 0, current, ^(Triggers& mine, const Check& check) {
      std::vector<Check>& changed = HookOf(mine, line).checks;
      if (number >= changed.size()) {
          changed.push_back(check);
          // Like the link before it
          changed.back().or_before = changed.size() > 2 && changed[changed.size() - 2].or_before;
      } else if (changed[number].thing != check.thing) {
          // The same question about something else, if that's possible
          const auto kinds =
              Honeybee::GetChecksByName(honeycomb(), owner, line < 0, check.thing);
          const bool fits = std::ranges::find(kinds, changed[number].kind) != kinds.end();
          changed[number].thing = check.thing;
          changed[number].kind = fits ? changed[number].kind : check.kind;
      }
    });
}

@end
