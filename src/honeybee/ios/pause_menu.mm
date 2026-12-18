// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#import "honeybee/ios/pause_menu.h"

using Honeybee::SavedState;

/// A label with some room around its text
@interface StripLabel : UILabel
@end

@implementation StripLabel

constexpr UIEdgeInsets StripInsets{8, 12, 8, 12};

- (void)drawTextInRect:(CGRect)rect {
    [super drawTextInRect:UIEdgeInsetsInsetRect(rect, StripInsets)];
}

- (CGSize)sizeThatFits:(CGSize)size {
    const CGSize text = [super sizeThatFits:CGSizeMake(size.width - StripInsets.left -
                                                           StripInsets.right,
                                                       size.height)];
    return CGSizeMake(text.width + StripInsets.left + StripInsets.right,
                      text.height + StripInsets.top + StripInsets.bottom);
}

@end

namespace {

constexpr CGFloat Gap = 24;

UIColor* HoneyColor() {
    return [UIColor colorWithRed:0.94 green:0.62 blue:0.15 alpha:1];
}

UIColor* HoneyTextColor() {
    return [UIColor colorWithRed:0.25 green:0.14 blue:0.01 alpha:1];
}

UIColor* ButtonColor() {
    return [UIColor colorWithWhite:0.17 alpha:1];
}

UIImage* PictureOf(const SavedState& state) {
    if (state.picture.empty()) {
        return nil;
    }
    return [UIImage imageWithData:[NSData dataWithBytes:state.picture.data()
                                                 length:state.picture.size()]];
}

const SavedState* StateIn(const std::vector<SavedState>& states, unsigned slot) {
    const auto found = std::ranges::find(states, slot, &SavedState::slot);
    return found == states.end() ? nullptr : &*found;
}

UIButton* MakeMenuButton(NSString* title, UIColor* color) {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    button.tintColor = color;
    button.backgroundColor = ButtonColor();
    button.layer.cornerRadius = 12;
    return button;
}

/// The dark strip at the bottom of a picture, with what's known about the state
UILabel* MakeStrip(CGFloat size) {
    UILabel* strip = [[StripLabel alloc] init];
    strip.numberOfLines = 0;
    strip.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    strip.font = [UIFont systemFontOfSize:size];
    strip.textColor = UIColor.whiteColor;
    return strip;
}

/// A dashed outline around a view, for an empty slot
CAShapeLayer* MakeDashes() {
    CAShapeLayer* dashes = [CAShapeLayer layer];
    dashes.fillColor = nil;
    dashes.strokeColor = [UIColor colorWithWhite:0.45 alpha:1].CGColor;
    dashes.lineWidth = 2;
    dashes.lineDashPattern = @[ @8, @6 ];
    return dashes;
}

void PlaceDashes(CAShapeLayer* dashes, CGRect bounds, CGFloat radius) {
    dashes.frame = bounds;
    dashes.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 1, 1)
                                             cornerRadius:radius]
                      .CGPath;
}

NSAttributedString* StripText(NSString* heading, NSArray<NSString*>* lines, NSString* tag,
                              CGFloat size) {
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc] init];
    NSDictionary* plain = @{NSFontAttributeName : [UIFont systemFontOfSize:size]};
    if (heading) {
        [text appendAttributedString:[[NSAttributedString alloc]
                                         initWithString:heading
                                             attributes:@{
                                                 NSFontAttributeName :
                                                     [UIFont boldSystemFontOfSize:size]
                                             }]];
    }
    for (NSString* line in lines) {
        [text appendAttributedString:[[NSAttributedString alloc]
                                         initWithString:[(text.length ? @"\n" : @"")
                                                            stringByAppendingString:line]
                                             attributes:plain]];
    }
    if (tag) {
        [text appendAttributedString:[[NSAttributedString alloc]
                                         initWithString:[@"\n" stringByAppendingString:tag]
                                             attributes:@{
                                                 NSFontAttributeName :
                                                     [UIFont systemFontOfSize:size],
                                                 NSForegroundColorAttributeName : HoneyColor()
                                             }]];
    }
    return text;
}

} // Anonymous namespace

NSString* DescribeSavedAt(s64 seconds, bool with_year) {
    NSDateFormatter* formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = with_year ? @"h:mm a, MMM d, yyyy" : @"h:mm a, MMM d";
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:seconds]];
}

NSString* DescribePlayTime(u64 seconds) {
    const u64 hours = seconds / 3600;
    if (hours > 0) {
        return hours == 1 ? @"1 hour" : [NSString stringWithFormat:@"%llu hours", hours];
    }
    const u64 minutes = seconds / 60;
    return minutes == 1 ? @"1 minute" : [NSString stringWithFormat:@"%llu minutes", minutes];
}

const SavedState* LatestQuickSave(const std::vector<SavedState>& states) {
    const SavedState* latest = nullptr;
    for (const SavedState& state : states) {
        if (state.slot <= Honeybee::QuickSlots && (!latest || state.saved_at > latest->saved_at)) {
            latest = &state;
        }
    }
    return latest;
}

unsigned NextQuickSlot(const std::vector<SavedState>& states) {
    unsigned oldest = 1;
    s64 oldest_time = 0;
    for (unsigned slot = 1; slot <= Honeybee::QuickSlots; ++slot) {
        const SavedState* state = StateIn(states, slot);
        if (!state) {
            return slot;
        }
        if (slot == 1 || state->saved_at < oldest_time) {
            oldest = slot;
            oldest_time = state->saved_at;
        }
    }
    return oldest;
}

// -----------------------------------------------------------------------------------------------

@implementation PauseMenuView {
    UIView* _square;
    UIImageView* _picture;
    UILabel* _strip;
    CAShapeLayer* _dashes;
    UIButton* _quickSave;
    UIView* _menu;
    bool _filled;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) {
        return nil;
    }
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];

    _square = [[UIView alloc] init];
    _square.layer.cornerRadius = 20;
    _square.clipsToBounds = YES;
    [_square addGestureRecognizer:[[UITapGestureRecognizer alloc]
                                      initWithTarget:self
                                              action:@selector(tapSquare)]];
    _picture = [[UIImageView alloc] init];
    _picture.contentMode = UIViewContentModeScaleAspectFill;
    _picture.layer.magnificationFilter = kCAFilterNearest; // The 3DS's own pixels
    [_square addSubview:_picture];
    _strip = MakeStrip(14);
    [_square addSubview:_strip];
    _dashes = MakeDashes();
    [_square.layer addSublayer:_dashes];

    _quickSave = [UIButton buttonWithType:UIButtonTypeSystem];
    [_quickSave setTitle:@"Create Quick Save" forState:UIControlStateNormal];
    _quickSave.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _quickSave.tintColor = HoneyTextColor();
    _quickSave.backgroundColor = HoneyColor();
    _quickSave.layer.cornerRadius = 14;
    _quickSave.contentEdgeInsets = UIEdgeInsetsMake(12, 18, 12, 18);
    [_quickSave addTarget:self
                   action:@selector(tapQuickSave)
         forControlEvents:UIControlEventTouchUpInside];
    [_square addSubview:_quickSave];
    [self addSubview:_square];

    UILabel* title = [[UILabel alloc] init];
    title.text = @"Paused";
    title.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    title.textColor = UIColor.whiteColor;
    title.textAlignment = NSTextAlignmentCenter;
    NSMutableArray<UIView*>* rows = [NSMutableArray arrayWithObject:title];
    const struct {
        NSString* title;
        SEL action;
        UIColor* color;
    } buttons[] = {
        {@"Continue", @selector(tapContinue), UIColor.whiteColor},
        {@"Save States", @selector(tapSaveStates), UIColor.whiteColor},
        {@"Edit Honeycomb", @selector(tapEdit), UIColor.whiteColor},
        {@"Quit Game", @selector(tapQuit), [UIColor colorWithRed:1 green:0.45 blue:0.42 alpha:1]},
    };
    for (const auto& button : buttons) {
        UIButton* made = MakeMenuButton(button.title, button.color);
        [made addTarget:self action:button.action forControlEvents:UIControlEventTouchUpInside];
        [rows addObject:made];
    }
    _menu = [[UIView alloc] init];
    for (UIView* row in rows) {
        [_menu addSubview:row];
    }
    [self addSubview:_menu];
    [self showStates:{}];
    return self;
}

- (void)setInsets:(UIEdgeInsets)insets {
    _insets = insets;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGRect area = UIEdgeInsetsInsetRect(self.bounds, _insets);
    const bool upright = area.size.height >= area.size.width;
    CGRect square_half;
    CGRect menu_half;
    CGRectDivide(area, &square_half, &menu_half,
                 (upright ? area.size.height : area.size.width) / 2,
                 upright ? CGRectMinYEdge : CGRectMinXEdge);

    const CGRect inside = CGRectInset(square_half, Gap, Gap);
    const CGFloat side = MAX(MIN(inside.size.width, inside.size.height), 1);
    _square.frame = CGRectMake(CGRectGetMidX(inside) - side / 2, CGRectGetMidY(inside) - side / 2,
                               side, side);
    _picture.frame = _square.bounds;
    const CGFloat strip = [_strip sizeThatFits:CGSizeMake(side, CGFLOAT_MAX)].height;
    _strip.frame = CGRectMake(0, side - strip, side, strip);
    PlaceDashes(_dashes, _square.bounds, 20);
    [_quickSave sizeToFit];
    const CGSize button = _quickSave.bounds.size;
    _quickSave.frame = _filled ? CGRectMake(12, 12, button.width, button.height)
                               : CGRectMake((side - button.width) / 2, (side - button.height) / 2,
                                            button.width, button.height);

    const CGFloat width = MIN(menu_half.size.width - 2 * Gap, 340);
    constexpr CGFloat Row = 50;
    constexpr CGFloat Space = 10;
    const NSArray<UIView*>* rows = _menu.subviews;
    const CGFloat height = rows.count * Row + (rows.count - 1) * Space;
    _menu.frame = CGRectMake(CGRectGetMidX(menu_half) - width / 2,
                             CGRectGetMidY(menu_half) - height / 2, width, height);
    CGFloat y = 0;
    for (UIView* row in rows) {
        row.frame = CGRectMake(0, y, width, Row);
        y += Row + Space;
    }
}

- (void)showStates:(const std::vector<SavedState>&)states {
    const SavedState* latest = LatestQuickSave(states);
    _filled = latest != nullptr;
    _picture.image = latest ? PictureOf(*latest) : nil;
    _picture.backgroundColor = latest ? UIColor.blackColor : UIColor.clearColor;
    _picture.hidden = !_filled;
    _strip.hidden = !_filled;
    _dashes.hidden = _filled;
    if (latest) {
        _strip.attributedText = StripText(
            @"Latest Quick Save",
            @[
                [@"Saved at: " stringByAppendingString:DescribeSavedAt(latest->saved_at, true)],
                [@"Total Playtime: " stringByAppendingString:DescribePlayTime(latest->play_seconds)]
            ],
            nil, 14);
    }
    [self setNeedsLayout];
}

- (void)setBusy:(BOOL)busy {
    _quickSave.enabled = !busy;
    [_quickSave setTitle:busy ? @"Saving..." : @"Create Quick Save" forState:UIControlStateNormal];
    [self setNeedsLayout];
}

- (void)tapSquare {
    if (_filled && self.quickLoadTapped) {
        self.quickLoadTapped();
    }
}

- (void)tapQuickSave {
    if (self.quickSaveTapped) {
        self.quickSaveTapped();
    }
}

- (void)tapContinue {
    if (self.continueTapped) {
        self.continueTapped();
    }
}

- (void)tapSaveStates {
    if (self.saveStatesTapped) {
        self.saveStatesTapped();
    }
}

- (void)tapEdit {
    if (self.editTapped) {
        self.editTapped();
    }
}

- (void)tapQuit {
    if (self.quitTapped) {
        self.quitTapped();
    }
}

@end

// -----------------------------------------------------------------------------------------------

/// One slot of SaveStatesView
@interface StateTile : UIView
@property(nonatomic) unsigned slot;
@property(nonatomic) bool filled;
@property(nonatomic, strong) UIButton* deleteButton;
@end

@implementation StateTile {
    UIImageView* _picture;
    UILabel* _strip;
    UILabel* _empty;
    CAShapeLayer* _dashes;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) {
        return nil;
    }
    self.layer.cornerRadius = 14;
    self.clipsToBounds = YES;
    _picture = [[UIImageView alloc] init];
    _picture.contentMode = UIViewContentModeScaleAspectFill;
    _picture.backgroundColor = UIColor.blackColor;
    _picture.layer.magnificationFilter = kCAFilterNearest;
    [self addSubview:_picture];
    _strip = MakeStrip(12);
    [self addSubview:_strip];
    _empty = [[UILabel alloc] init];
    _empty.text = @"Empty";
    _empty.font = [UIFont systemFontOfSize:14];
    _empty.textColor = [UIColor colorWithWhite:0.6 alpha:1];
    _empty.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_empty];
    _dashes = MakeDashes();
    [self.layer addSublayer:_dashes];
    _deleteButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_deleteButton setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    _deleteButton.tintColor = UIColor.whiteColor;
    _deleteButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    _deleteButton.layer.cornerRadius = 15;
    _deleteButton.accessibilityLabel = @"Delete";
    [self addSubview:_deleteButton];
    return self;
}

- (void)showState:(const SavedState*)state {
    _filled = state != nullptr;
    const bool quick = _slot <= Honeybee::QuickSlots;
    _picture.hidden = !_filled;
    _strip.hidden = !_filled;
    _deleteButton.hidden = !_filled;
    _empty.hidden = _filled;
    _dashes.hidden = _filled;
    self.layer.borderWidth = _filled && quick ? 3 : 0;
    self.layer.borderColor = HoneyColor().CGColor;
    if (state) {
        _picture.image = PictureOf(*state);
        _strip.attributedText = StripText(
            nil,
            @[
                DescribeSavedAt(state->saved_at, false), DescribePlayTime(state->play_seconds)
            ],
            quick ? @"Quick Save" : nil, 12);
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGSize size = self.bounds.size;
    _picture.frame = self.bounds;
    _empty.frame = self.bounds;
    PlaceDashes(_dashes, self.bounds, 14);
    const CGFloat height = [_strip sizeThatFits:CGSizeMake(size.width, CGFLOAT_MAX)].height;
    _strip.frame = CGRectMake(0, size.height - height, size.width, height);
    _deleteButton.frame = CGRectMake(size.width - 36, 6, 30, 30);
}

@end

@implementation SaveStatesView {
    NSArray<StateTile*>* _tiles;
    UIView* _bar;
    UIButton* _exit;
    bool _busy;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) {
        return nil;
    }
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.85];
    NSMutableArray<StateTile*>* tiles = [NSMutableArray array];
    for (unsigned slot = 1; slot <= Honeybee::StateSlots; ++slot) {
        StateTile* tile = [[StateTile alloc] init];
        tile.slot = slot;
        [tile addGestureRecognizer:[[UITapGestureRecognizer alloc]
                                       initWithTarget:self
                                               action:@selector(tapTile:)]];
        [tile.deleteButton addTarget:self
                              action:@selector(tapDelete:)
                    forControlEvents:UIControlEventTouchUpInside];
        tile.deleteButton.tag = slot;
        [self addSubview:tile];
        [tiles addObject:tile];
    }
    _tiles = tiles;

    _bar = [[UIView alloc] init];
    _bar.backgroundColor = [UIColor colorWithWhite:0.13 alpha:0.96];
    _bar.layer.cornerRadius = 12;
    _exit = [UIButton buttonWithType:UIButtonTypeSystem];
    [_exit setTitle:@"Exit" forState:UIControlStateNormal];
    _exit.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _exit.tintColor = UIColor.whiteColor;
    [_exit addTarget:self action:@selector(tapExit) forControlEvents:UIControlEventTouchUpInside];
    [_bar addSubview:_exit];
    [self addSubview:_bar];
    return self;
}

- (void)setInsets:(UIEdgeInsets)insets {
    _insets = insets;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGRect area = CGRectInset(UIEdgeInsetsInsetRect(self.bounds, _insets), Gap, Gap / 2);
    constexpr CGFloat BarHeight = 44;
    const CGRect grid = CGRectMake(area.origin.x, area.origin.y, area.size.width,
                                   area.size.height - BarHeight - Gap);
    // Upright the quick saves are the first row of two, sideways the first two of three.
    const bool upright = grid.size.height >= grid.size.width;
    const NSUInteger columns = upright ? 2 : 3;
    const NSUInteger rows = (_tiles.count + columns - 1) / columns;
    const CGFloat side = MAX(MIN((grid.size.width - (columns - 1) * Gap) / columns,
                                 (grid.size.height - (rows - 1) * Gap) / rows),
                             1);
    const CGFloat left = CGRectGetMidX(grid) - (columns * side + (columns - 1) * Gap) / 2;
    const CGFloat top = CGRectGetMidY(grid) - (rows * side + (rows - 1) * Gap) / 2;
    for (NSUInteger i = 0; i < _tiles.count; ++i) {
        _tiles[i].frame = CGRectMake(left + (i % columns) * (side + Gap),
                                     top + (i / columns) * (side + Gap), side, side);
    }
    _bar.frame = CGRectMake(CGRectGetMidX(area) - 60, CGRectGetMaxY(area) - BarHeight, 120,
                            BarHeight);
    _exit.frame = _bar.bounds;
}

- (void)showStates:(const std::vector<SavedState>&)states {
    for (StateTile* tile in _tiles) {
        [tile showState:StateIn(states, tile.slot)];
    }
}

- (void)setBusy:(BOOL)busy {
    _busy = busy;
    self.userInteractionEnabled = !busy;
    self.alpha = busy ? 0.6 : 1;
}

- (void)tapTile:(UITapGestureRecognizer*)tap {
    StateTile* tile = static_cast<StateTile*>(tap.view);
    if (!_busy && self.slotTapped) {
        self.slotTapped(tile.slot, tile.filled);
    }
}

- (void)tapDelete:(UIButton*)button {
    if (!_busy && self.deleteTapped) {
        self.deleteTapped(static_cast<unsigned>(button.tag));
    }
}

- (void)tapExit {
    if (!_busy && self.exitTapped) {
        self.exitTapped();
    }
}

@end
