// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <vector>
#import "honeybee/ios/app_settings.h"
#import "honeybee/ios/banner_view.h"
#import "honeybee/ios/game_options.h"
#import "honeybee/ios/game_view_controller.h"
#import "honeybee/ios/import_view.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/main_screen.h"
#import "honeybee/ios/menu_pad.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/pause_menu.h"
#import "honeybee/ios/profile_card.h"
#import "honeybee/ios/setup.h"
#import "honeybee/ios/sounds.h"
#include "honeybee/game_files.h"
#include "honeybee/session.h"

/// A game in the list
@interface GameEntry : NSObject
@property(nonatomic, copy) NSString* file;
@property(nonatomic, copy) NSString* title;
@property(nonatomic) UIImage* icon; ///< Can be missing
@property(nonatomic) u64 identifier;
@property(nonatomic) Honeybee::GameRegion region;
@end

@implementation GameEntry
@end

namespace {

constexpr NSInteger LeastColumns = 3, MostColumns = 8;
constexpr NSInteger LeastRows = 4;

/// Sizes in the design, in points
constexpr CGFloat PanelWidth = 1088.0 / 3;
constexpr CGFloat PanelCorner = 45;
constexpr CGFloat ColumnPitch = 95.7;
constexpr CGFloat RowPitch = 319.0 / 3;
constexpr CGFloat IconSize = 68;
constexpr CGFloat RingSize = 83;
constexpr CGFloat GearSize = 60;

UIColor* EmptyTileColor() {
    return [NightColor() colorWithAlphaComponent:0.41];
}

/// Bigger than the 3DS's icon, without hard steps between its pixels
UIImage* MakeIcon(const Honeybee::GameInfo& info) {
    constexpr unsigned Size = Honeybee::GameInfo::IconSize;
    if (info.icon.size() != Size * Size * 4) {
        return nil;
    }
    NSData* const data = [NSData dataWithBytes:info.icon.data() length:info.icon.size()];
    CGDataProviderRef const provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef const space = CGColorSpaceCreateDeviceRGB();
    CGImageRef const small = CGImageCreate(
        Size, Size, 8, 32, Size * 4, space,
        static_cast<CGBitmapInfo>(kCGBitmapByteOrderDefault) | kCGImageAlphaNoneSkipLast, provider,
        nullptr, true, kCGRenderingIntentDefault);
    constexpr CGFloat Side = Size * 8;
    UIGraphicsImageRendererFormat* const format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    UIGraphicsImageRenderer* const renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(Side, Side) format:format];
    UIImage* const icon = [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
      CGContextSetInterpolationQuality(context.CGContext, kCGInterpolationHigh);
      [[UIImage imageWithCGImage:small] drawInRect:CGRectMake(0, 0, Side, Side)];
    }];
    CGImageRelease(small);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return icon;
}

/// The icon as a few soft spots of color
UIImage* MakeGlow(UIImage* icon) {
    constexpr CGFloat Side = 5;
    UIGraphicsImageRendererFormat* const format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    UIGraphicsImageRenderer* const renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(Side, Side) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
      CGContextSetInterpolationQuality(context.CGContext, kCGInterpolationHigh);
      [icon drawInRect:CGRectMake(0, 0, Side, Side)];
    }];
}

GameEntry* ReadEntry(NSString* file) {
    GameEntry* const entry = [[GameEntry alloc] init];
    entry.file = file;
    entry.title = file.stringByDeletingPathExtension;
    entry.region = Honeybee::GameRegion::Unknown;
    const auto info = Honeybee::ReadGameInfo(
        [GamesFolder() stringByAppendingPathComponent:file].fileSystemRepresentation);
    if (info) {
        if (!info->title.empty()) {
            entry.title = @(info->title.c_str()) ?: entry.title;
        }
        entry.identifier = info->id;
        entry.region = info->region;
        entry.icon = MakeIcon(*info);
    }
    return entry;
}

double PlaySecondsOf(NSString* file) {
    return [NSUserDefaults.standardUserDefaults
        doubleForKey:[@"play seconds " stringByAppendingString:file]];
}

/// The newest save state of any kind, or 0
unsigned LatestSlot(u64 game) {
    if (game == 0) {
        return 0;
    }
    const std::vector<Honeybee::SavedState> states = Honeybee::ListStates(game, false);
    const auto latest = std::ranges::max_element(states, {}, &Honeybee::SavedState::saved_at);
    return latest == states.end() ? 0 : latest->slot;
}

} // Anonymous namespace

// The tiles --------------------------------------------------------------------------------------

/// A game, the plus, or a place where there's nothing
@interface TileCell : UICollectionViewCell
@property(nonatomic) CGFloat scale;
/// Where a controller is. It isn't chosen yet.
@property(nonatomic) bool aimed;
- (void)showGame:(GameEntry*)game;
- (void)showPlus;
- (void)showNothing;
@end

@implementation TileCell {
    UIView* _tile;
    UIImageView* _icon;
    UILabel* _name; ///< For a game without an icon
    UILabel* _flag; ///< On the corner, of games that are for one region
    CAShapeLayer* _plus;
    DashedRing* _ring;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    _scale = 1;
    _tile = [[UIView alloc] init];
    _tile.layer.borderColor = AmberColor().CGColor;
    _icon = [[UIImageView alloc] init];
    _icon.clipsToBounds = YES;
    _name = MakeLabel(nil, 11, LookMedium, CreamColor());
    _name.translatesAutoresizingMaskIntoConstraints = YES;
    _name.numberOfLines = 4;
    _plus = [CAShapeLayer layer];
    _plus.fillColor = nil;
    _plus.strokeColor = [CreamColor() colorWithAlphaComponent:0.35].CGColor;
    _plus.lineWidth = 1.7;
    [_tile addSubview:_icon];
    [_tile addSubview:_name];
    [_tile.layer addSublayer:_plus];
    [self.contentView addSubview:_tile];
    _flag = [[UILabel alloc] init];
    _flag.layer.shadowOpacity = 0.6;
    _flag.layer.shadowRadius = 1.5;
    _flag.layer.shadowOffset = CGSizeMake(0, 0.5);
    [self.contentView addSubview:_flag];
    self.isAccessibilityElement = YES;
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGFloat side = IconSize * _scale;
    const CGPoint middle = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    _tile.bounds = CGRectMake(0, 0, side, side);
    _tile.center = middle;
    _tile.layer.cornerRadius = 11 * _scale;
    _icon.frame = _tile.bounds;
    _icon.layer.cornerRadius = 11 * _scale;
    _name.frame = CGRectInset(_tile.bounds, 4, 4);
    _flag.font = [UIFont systemFontOfSize:18 * _scale];
    [_flag sizeToFit];
    _flag.center = CGPointMake(middle.x + side / 2 - 5 * _scale, middle.y + side / 2 - 4 * _scale);
    const CGFloat ring = RingSize * _scale;
    _ring.bounds = CGRectMake(0, 0, ring, ring);
    _ring.center = middle;

    // The outline of a plus, as wide as a third of its arms
    const CGFloat arm = side * 0.265, half = arm / 3;
    UIBezierPath* const path = [UIBezierPath bezierPath];
    const CGPoint corners[] = {{-half, -arm}, {half, -arm}, {half, -half}, {arm, -half},
                               {arm, half},   {half, half}, {half, arm},   {-half, arm},
                               {-half, half}, {-arm, half}, {-arm, -half}, {-half, -half}};
    [path moveToPoint:corners[0]];
    for (const CGPoint corner : corners) {
        [path addLineToPoint:corner];
    }
    [path closePath];
    _plus.path = path.CGPath;
    _plus.position = CGPointMake(side / 2, side / 2);
}

- (void)show:(UIImage*)icon name:(NSString*)name plus:(bool)plus label:(NSString*)label {
    _icon.image = icon;
    _name.text = name;
    _flag.text = nil;
    _plus.hidden = !plus;
    _tile.backgroundColor = EmptyTileColor();
    self.accessibilityLabel = label;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.isAccessibilityElement = label != nil;
    [self setNeedsLayout];
}

- (void)showGame:(GameEntry*)game {
    [self show:game.icon name:game.icon ? nil : game.title plus:false label:game.title];
    NSString* const flag = FlagOf(game.region);
    if (flag && game.region != Honeybee::GameRegion::Everywhere) {
        _flag.text = flag;
        self.accessibilityLabel =
            [NSString stringWithFormat:@"%@, %@", game.title, NameOfRegion(game.region)];
    }
}

- (void)showPlus {
    [self show:nil name:nil plus:true label:@"Import"];
}

- (void)showNothing {
    [self show:nil name:nil plus:false label:nil];
}

- (void)showBorder {
    _tile.layer.borderWidth = _aimed ? 2.4 : self.selected ? 1.6 : 0;
}

- (void)setAimed:(bool)aimed {
    _aimed = aimed;
    [self showBorder];
}

- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    [self showBorder];
    if (selected && !_ring) {
        _ring = [[DashedRing alloc] initWithFrame:CGRectZero];
        _ring.corner = 17 * _scale;
        _ring.lineWidth = 1.2;
        [self.contentView insertSubview:_ring belowSubview:_flag];
        [self setNeedsLayout];
        _ring.transform = CGAffineTransformMakeScale(0.8, 0.8);
        [UIView animateWithDuration:0.4
                              delay:0
             usingSpringWithDamping:0.5
              initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                           self->_ring.transform = CGAffineTransformIdentity;
                         }
                         completion:nil];
    } else if (!selected) {
        [_ring removeFromSuperview];
        _ring = nil;
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (!self.isAccessibilityElement) {
        return; // There's nothing here.
    }
    [UIView animateWithDuration:highlighted ? 0.08 : 0.35
                          delay:0
         usingSpringWithDamping:highlighted ? 1 : 0.45
          initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                       self->_tile.transform = highlighted ? CGAffineTransformMakeScale(0.9, 0.9)
                                                           : CGAffineTransformIdentity;
                     }
                     completion:nil];
}

@end

// The chosen game --------------------------------------------------------------------------------

/// Its picture, title and what can be done with it. As high as it's told to be.
@interface GameInfoView : UIView
@property(nonatomic) CGFloat scale;
@property(nonatomic, copy) void (^continueTapped)(void);
@property(nonatomic, copy) void (^playTapped)(void);
@property(nonatomic, copy) void (^optionsTapped)(void);
- (void)showGame:(GameEntry*)game canContinue:(bool)can_continue;
/// For a controller: highlights the button that goes on, or nothing.
- (void)aim:(bool)aims;
/// To the next button. False if there's none.
- (bool)aimNext:(NSInteger)step;
- (void)pressAimed;
@end

@implementation GameInfoView {
    UIImageView* _glow;
    CAGradientLayer* _round; ///< Lets the glow end softly
    BannerView* _banner;
    NSString* _file;   ///< The game that's shown
    UIView* _floating; ///< The icon, for games without a 3D one
    UIImageView* _icon;
    UILabel* _title;
    UILabel* _more;
    LookButton* _continue;
    LookButton* _play;
    LookButton* _options;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    _scale = 1;
    _glow = [[UIImageView alloc] init];
    _glow.alpha = 0.5;
    _glow.layer.magnificationFilter = kCAFilterLinear;
    _round = [CAGradientLayer layer];
    _round.type = kCAGradientLayerRadial;
    _round.colors = @[ (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor ];
    _round.startPoint = CGPointMake(0.5, 0.5);
    _round.endPoint = CGPointMake(1, 1);
    _glow.layer.mask = _round;
    _banner = [[BannerView alloc] init];
    _floating = [[UIView alloc] init];
    _floating.alpha = 0;
    _floating.layer.shadowColor = UIColor.blackColor.CGColor;
    _floating.layer.shadowOpacity = 0.5;
    _floating.layer.shadowRadius = 14;
    _floating.layer.shadowOffset = CGSizeMake(0, 8);
    _icon = [[UIImageView alloc] init];
    _icon.clipsToBounds = YES;
    [_floating addSubview:_icon];
    _title = MakeLabel(nil, 29, LookRegular, CreamColor());
    _title.numberOfLines = 1;
    _title.adjustsFontSizeToFitWidth = YES;
    _title.minimumScaleFactor = 0.5;
    _more = MakeLabel(nil, 14, LookRegular, CreamColor());
    // The 3D icon can reach behind them.
    for (UILabel* label in @[ _title, _more ]) {
        label.layer.shadowOpacity = 0.9;
        label.layer.shadowRadius = 5;
        label.layer.shadowOffset = CGSizeMake(0, 1);
    }
    __weak GameInfoView* const weak_self = self;
    _continue = [[LookButton alloc] initWithTitle:@"Continue"
                                             main:true
                                             size:18
                                           tapped:^{
                                             weak_self.continueTapped();
                                           }];
    _play = [[LookButton alloc] initWithTitle:@"Play"
                                         main:false
                                         size:18
                                       tapped:^{
                                         weak_self.playTapped();
                                       }];
    _options = [[LookButton alloc] initWithTitle:@"Options"
                                            main:false
                                            size:18
                                          tapped:^{
                                            weak_self.optionsTapped();
                                          }];
    NSArray<UIView*>* const views =
        @[ _glow, _banner, _floating, _title, _more, _continue, _play, _options ];
    for (UIView* view in views) {
        view.translatesAutoresizingMaskIntoConstraints = YES;
        [self addSubview:view];
    }
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        CABasicAnimation* const hover =
            [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        hover.fromValue = @(-3);
        hover.toValue = @4;
        hover.duration = 2.2;
        hover.autoreverses = YES;
        hover.repeatCount = HUGE_VALF;
        hover.removedOnCompletion = NO;
        hover.timingFunction =
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_floating.layer addAnimation:hover forKey:@"hover"];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGSize size = self.bounds.size;
    const CGFloat s = _scale, middle = size.width / 2;
    const CGFloat button_height = 44 * s;
    const CGFloat buttons = size.height - 14 * s - button_height;
    // The widths in the design, with its gaps between them
    const CGFloat left = middle - 196 * s;
    _continue.frame = CGRectMake(left, buttons, 145 * s, button_height);
    _play.frame = CGRectMake(left + 148 * s, buttons, 145 * s, button_height);
    _options.frame = CGRectMake(left + 306 * s, buttons, 86 * s, button_height);
    _more.frame = CGRectMake(20, buttons - 30 * s, size.width - 40, 22 * s);
    _title.frame = CGRectMake(24, CGRectGetMinY(_more.frame) - 38 * s, size.width - 48, 38 * s);

    const CGFloat room = CGRectGetMinY(_title.frame) - 12 * s;
    const CGFloat side = std::clamp<CGFloat>(room - 6 * s, 40, 190 * s);
    _floating.bounds = CGRectMake(0, 0, side, side);
    _floating.center = CGPointMake(middle, room / 2);
    _icon.frame = _floating.bounds;
    _icon.layer.cornerRadius = side * 0.16;
    _floating.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:_floating.bounds cornerRadius:side * 0.16].CGPath;
    // Things that move out of the 3D icon's place are seen up to the top of the screen.
    const CGFloat above = CGRectGetMinY(self.frame);
    _banner.frame = CGRectMake(0, -above, size.width, above + buttons - 6 * s);
    // In more room than a phone's, it's as high as it can be, so it ends above the title.
    const bool wide = size.width > 500 * s;
    const CGFloat end = wide ? CGRectGetMinY(_title.frame) : CGRectGetMaxY(_title.frame) - 6 * s;
    _banner.room = CGRectMake(14 * s, above - 4 * s, size.width - 28 * s, end);
    const CGFloat glow = 380 * s;
    _glow.bounds = CGRectMake(0, 0, glow, glow);
    _glow.center = _floating.center;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _round.frame = _glow.bounds;
    [CATransaction commit];
}

- (void)showGame:(GameEntry*)game canContinue:(bool)can_continue {
    if (_icon.image != game.icon) {
        _icon.image = game.icon;
        _glow.image = game.icon ? MakeGlow(game.icon) : nil;
    }
    if (![_file isEqualToString:game.file]) {
        _file = [game.file copy];
        [_floating.layer removeAnimationForKey:@"opacity"];
        _floating.alpha = 0;
        _banner.alpha = 0;
        __weak GameInfoView* const weak_self = self;
        [_banner showGame:[GamesFolder() stringByAppendingPathComponent:game.file]
                     done:^(bool has_scene) {
                       [weak_self showIcon:!has_scene && game.icon];
                     }];
    }
    _title.text = game.title;
    const double seconds = PlaySecondsOf(game.file);
    NSString* const played =
        seconds < 60 ? (seconds > 0 ? @"Less than a minute" : @"Not played yet")
                     : DescribePlayTime(static_cast<u64>(seconds));
    NSString* const flag = FlagOf(game.region);
    _more.text = flag ? [NSString stringWithFormat:@"%@   |   %@", flag, played] : played;
    _more.accessibilityLabel =
        [NSString stringWithFormat:@"%@, %@", NameOfRegion(game.region), played];
    _continue.enabled = can_continue;
    _continue.detail = can_continue ? @"Load Latest Save State" : @"No Save State";
}

- (NSArray<LookButton*>*)buttons {
    return @[ _continue, _play, _options ];
}

- (void)aim:(bool)aims {
    LookButton* const first = _continue.enabled ? _continue : _play;
    for (LookButton* button in self.buttons) {
        button.aimed = aims && button == first;
    }
}

- (bool)aimNext:(NSInteger)step {
    NSArray<LookButton*>* const buttons = self.buttons;
    const auto count = static_cast<NSInteger>(buttons.count);
    for (NSInteger i = 0; i < count; ++i) {
        if (!buttons[static_cast<NSUInteger>(i)].aimed) {
            continue;
        }
        const NSInteger next = i + step;
        if (next < 0 || next >= count || !buttons[static_cast<NSUInteger>(next)].enabled) {
            return false;
        }
        buttons[static_cast<NSUInteger>(i)].aimed = false;
        buttons[static_cast<NSUInteger>(next)].aimed = true;
        return true;
    }
    return false;
}

- (void)pressAimed {
    for (LookButton* button in self.buttons) {
        if (button.aimed && button.enabled) {
            [button sendActionsForControlEvents:UIControlEventTouchUpInside];
            return;
        }
    }
}

- (void)showIcon:(bool)shown {
    [UIView animateWithDuration:0.35
                          delay:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                       self->_floating.alpha = shown ? 1 : 0;
                     }
                     completion:nil];
}

@end

// The screen -------------------------------------------------------------------------------------

@interface MainScreen () <UICollectionViewDataSource, UICollectionViewDelegate,
                          UIGestureRecognizerDelegate, PadPage>
@end

@implementation MainScreen {
    NSArray<GameEntry*>* _games;
    NSMutableDictionary<NSString*, GameEntry*>* _read; ///< By file, size and date
    bool _reading;
    bool _changed; ///< There may be other games since the reading began.
    NSString* _chosen;                                 ///< The file of the chosen game
    bool _importing;

    HoneycombBackground* _background;
    UILabel* _heading;
    UIButton* _gear;
    GameInfoView* _info;
    UIView* _panel;
    UICollectionView* _tiles;
    NSInteger _columns;
    CGFloat _tileScale;
    UIControl* _nothing; ///< Instead of the tiles while there are no games
    BottomFade* _fade;
    UIView* _cover; ///< Until the welcome or the first setup is there
    bool _welcomed;
    NSInteger _aimed;  ///< The tile where a controller is, or below 0
    bool _onButtons;   ///< It's at the chosen game's buttons instead.
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return Upright();
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    WatchSystemKeyboard();
    self.title = @"Honeybee"; // Read out on the button that goes back here
    self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
    _games = @[];
    _aimed = -1;
    _read = [NSMutableDictionary dictionary];

    _background = [[HoneycombBackground alloc] init];
    [self.view addSubview:_background];
    UITapGestureRecognizer* const outside =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tappedOutside)];
    outside.delegate = self;
    [self.view addGestureRecognizer:outside];

    __weak MainScreen* const weak_self = self;
    _info = [[GameInfoView alloc] init];
    _info.alpha = 0;
    _info.hidden = YES;
    _info.continueTapped = ^{
      [weak_self continueChosen];
    };
    _info.playTapped = ^{
      [weak_self playChosen];
    };
    _info.optionsTapped = ^{
      [weak_self openOptions];
    };
    [self.view addSubview:_info];

    _panel = [[UIView alloc] init];
    _panel.clipsToBounds = YES;
    [self.view addSubview:_panel];
    UICollectionViewFlowLayout* const layout = [[UICollectionViewFlowLayout alloc] init];
    layout.minimumInteritemSpacing = 0;
    layout.minimumLineSpacing = 0;
    _tiles = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    _tiles.backgroundColor = UIColor.clearColor;
    _tiles.showsVerticalScrollIndicator = NO;
    _tiles.alwaysBounceVertical = YES;
    _tiles.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _tiles.dataSource = self;
    _tiles.delegate = self;
    [_tiles registerClass:TileCell.class forCellWithReuseIdentifier:@"tile"];
    [_panel addSubview:_tiles];

    _nothing = [[UIControl alloc] init];
    UILabel* const none = MakeLabel(@"No Games", 34, LookRegular, CreamColor());
    UILabel* const touch =
        MakeLabel(@"Touch here to start importing!", 14, LookRegular, AmberColor());
    UIStackView* const texts = [[UIStackView alloc] initWithArrangedSubviews:@[ none, touch ]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 4;
    texts.userInteractionEnabled = NO;
    texts.translatesAutoresizingMaskIntoConstraints = NO;
    [_nothing addSubview:texts];
    [NSLayoutConstraint activateConstraints:@[
        [texts.centerXAnchor constraintEqualToAnchor:_nothing.centerXAnchor],
        [texts.widthAnchor constraintLessThanOrEqualToAnchor:_nothing.widthAnchor constant:-32],
        [texts.topAnchor constraintEqualToAnchor:_nothing.topAnchor constant:180],
    ]];
    _nothing.isAccessibilityElement = YES;
    _nothing.accessibilityTraits = UIAccessibilityTraitButton;
    _nothing.accessibilityLabel = @"No games. Touch here to start importing!";
    [_nothing addAction:[UIAction actionWithHandler:^(UIAction*) {
                PlaySound(SoundTap);
                [weak_self pickFiles];
              }]
        forControlEvents:UIControlEventTouchUpInside];
    [_panel addSubview:_nothing];

    _fade = [[BottomFade alloc] init];
    [self.view addSubview:_fade];

    _heading = MakeLabel(@"Select Game", 27, LookRegular, CreamColor());
    _heading.translatesAutoresizingMaskIntoConstraints = YES;
    _heading.numberOfLines = 1;
    [self.view addSubview:_heading];
    _gear = [UIButton buttonWithType:UIButtonTypeCustom];
    [_gear setImage:LookImage(@"gear") forState:UIControlStateNormal];
    _gear.tintColor = CreamColor();
    _gear.backgroundColor = [PanelColor() colorWithAlphaComponent:0.49];
    _gear.accessibilityLabel = @"Settings";
    [_gear addAction:[UIAction actionWithHandler:^(UIAction*) {
             PlaySound(SoundTap);
             [weak_self openSettings];
           }]
        forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_gear];

    _cover = [[UIView alloc] init];
    _cover.backgroundColor = UIColor.blackColor;
    [self.view addSubview:_cover];
    // Files can also come over a cable, or from the Files app.
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(reload)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
    [self showPanel];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    if (_welcomed && SetupDone()) {
        [self uncover];
    }
    [self reload];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (self.navigationController.topViewController != self) {
        [self.navigationController setNavigationBarHidden:NO animated:animated];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    PrepareBanners(); // What a game stopped goes on.
    [self startUp];
}

- (void)uncover {
    [_cover removeFromSuperview];
    _cover = nil;
}

/// Shows what comes before the games, if there's something. Else the music starts.
- (void)startUp {
    if (self.presentedViewController || _importing) {
        return;
    }
    if (self.navigationController.topViewController != self) {
        StartMenuMusic(); // The rest waits until this screen is there.
        return;
    }
    // For tests over the cable: HONEYBEE_AUTOPLAY names a game in Games, which starts right away,
    // without any questions.
    static bool autoplayed = false;
    const char* autoplay = std::getenv("HONEYBEE_AUTOPLAY");
    if (autoplay && *autoplay) {
        _welcomed = true;
        [self uncover];
        if (!autoplayed) {
            autoplayed = true;
            [self play:@(autoplay) title:nil slot:0 edit:false];
        }
        return;
    }
    if (!SetupDone()) {
        _welcomed = true; // It starts with it.
        [self presentViewController:MakeSetup() animated:NO completion:nil];
        return;
    }
    if (!_welcomed) {
        _welcomed = true;
        __weak MainScreen* const weak_self = self;
        WelcomeTo(self.navigationController.view, ^{
          [weak_self startUp];
        });
        [self uncover];
        return;
    }
    if (!OnlineAsked()) {
        [self presentViewController:MakeOnlineQuestion() animated:YES completion:nil];
        return;
    }
    StartMenuMusic();
}

// Where things are -------------------------------------------------------------------------------

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _background.frame = self.view.bounds;
    _fade.frame = self.view.bounds;
    _cover.frame = self.view.bounds;
    [self layOut];
}

- (void)layOut {
    const CGSize size = self.view.bounds.size;
    const UIEdgeInsets safe = self.view.safeAreaInsets;
    const CGFloat s = DesignScale(size);
    const CGFloat top = std::max<CGFloat>(safe.top + 4, 16);
    _gear.frame = CGRectMake(size.width - 20 * s - GearSize * s, top, GearSize * s, GearSize * s);
    _gear.layer.cornerRadius = 12 * s;
    _heading.bounds = CGRectMake(0, 0, size.width - 2 * (GearSize + 24) * s, 40 * s);
    _heading.center = CGPointMake(size.width / 2, CGRectGetMidY(_gear.frame) + 6 * s);

    // Where there's room for more columns, the panel is wider by them.
    const CGFloat most = size.width - 48 * s;
    const NSInteger more = static_cast<NSInteger>((most - PanelWidth * s) / (ColumnPitch * s));
    const NSInteger columns = std::clamp(LeastColumns + more, LeastColumns, MostColumns);
    const CGFloat width =
        std::min((PanelWidth + ColumnPitch * (columns - LeastColumns)) * s, size.width - 24);
    const CGFloat open = CGRectGetMaxY(_gear.frame) + 16 * s;
    const CGFloat lowered = std::max(size.height * 0.437, top + 260 * s);
    const CGFloat panel = _chosen ? lowered : open;
    // It goes on below the screen, so its lower corners aren't seen.
    _panel.frame = CGRectMake((size.width - width) / 2, panel, width,
                              size.height - panel + PanelCorner * s);
    _panel.layer.cornerRadius = PanelCorner * s;
    _nothing.frame = _panel.bounds;
    _info.scale = s;
    _info.frame = CGRectMake(0, top, size.width, lowered - top);

    _tiles.frame = _panel.bounds;
    UICollectionViewFlowLayout* const layout =
        static_cast<UICollectionViewFlowLayout*>(_tiles.collectionViewLayout);
    const CGFloat column = std::floor(std::min(ColumnPitch * s, width / columns));
    const CGSize item = CGSizeMake(column, std::floor(RowPitch * s));
    const CGFloat side = std::floor((width - column * columns) / 2);
    const UIEdgeInsets around = UIEdgeInsetsMake(28 * s, side, 0, side);
    if (!CGSizeEqualToSize(layout.itemSize, item) ||
        !UIEdgeInsetsEqualToEdgeInsets(layout.sectionInset, around)) {
        layout.itemSize = item;
        layout.sectionInset = around;
    }
    if (_columns != columns || _tileScale != s) {
        _columns = columns;
        _tileScale = s;
        [_tiles reloadData];
        [self markChosen];
    }
    // The last games can be scrolled out of the dark.
    _tiles.contentInset = UIEdgeInsetsMake(0, 0, size.height * 0.25, 0);
}

/// The panel is darker without games.
- (void)showPanel {
    const bool none = _games.count == 0;
    _nothing.hidden = !none;
    _tiles.hidden = none;
    _panel.backgroundColor = none ? [NightColor() colorWithAlphaComponent:0.72] : PanelColor();
}

// Games ------------------------------------------------------------------------------------------

- (void)reload {
    if (_reading) {
        _changed = true;
        return;
    }
    NSFileManager* const files = NSFileManager.defaultManager;
    NSMutableArray<NSString*>* const names = [NSMutableArray array];
    for (NSString* name in [files contentsOfDirectoryAtPath:GamesFolder() error:nil]) {
        if (IsGame(name)) {
            [names addObject:name];
        }
    }
    [names sortUsingSelector:@selector(localizedStandardCompare:)];
    NSMutableArray<NSString*>* const keys = [NSMutableArray array];
    NSMutableDictionary<NSString*, NSString*>* const unread = [NSMutableDictionary dictionary];
    for (NSString* name in names) {
        NSDictionary* const about =
            [files attributesOfItemAtPath:[GamesFolder() stringByAppendingPathComponent:name]
                                    error:nil];
        NSString* const key =
            [NSString stringWithFormat:@"%@ %llu %f", name, about.fileSize,
                                       about.fileModificationDate.timeIntervalSince1970];
        [keys addObject:key];
        if (!_read[key]) {
            unread[key] = name;
        }
    }
    if (unread.count == 0) {
        [self showGames:keys];
        return;
    }
    _reading = true;
    __weak MainScreen* const weak_self = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSMutableDictionary<NSString*, GameEntry*>* const read = [NSMutableDictionary dictionary];
      for (NSString* key in unread) {
          read[key] = ReadEntry(unread[key]);
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        if (MainScreen* const screen = weak_self) {
            [screen->_read addEntriesFromDictionary:read];
            screen->_reading = false;
            if (screen->_changed) {
                screen->_changed = false;
                [screen reload];
            } else {
                [screen showGames:keys];
            }
        }
      });
    });
}

- (void)showGames:(NSArray<NSString*>*)keys {
    NSMutableArray<GameEntry*>* const games = [NSMutableArray array];
    for (NSString* key in keys) {
        [games addObject:_read[key]];
    }
    [games sortUsingComparator:^(GameEntry* a, GameEntry* b) {
      return [a.title localizedStandardCompare:b.title];
    }];
    if (![games isEqualToArray:_games]) {
        _games = games;
        [_tiles reloadData];
    }
    if (![self.presentedViewController isKindOfClass:GameViewController.class]) {
        PrepareBanners();
    }
    [self showPanel];
    if (_chosen && !self.chosenGame) {
        [self choose:nil];
    } else if (_chosen) {
        [self showInfo];
        [self markChosen];
    }
}

- (GameEntry*)chosenGame {
    for (GameEntry* game in _games) {
        if ([game.file isEqualToString:_chosen]) {
            return game;
        }
    }
    return nil;
}

- (void)markChosen {
    GameEntry* const game = self.chosenGame;
    NSIndexPath* const place =
        game ? [NSIndexPath indexPathForItem:static_cast<NSInteger>([_games indexOfObject:game])
                                   inSection:0]
             : nil;
    [_tiles selectItemAtIndexPath:place
                         animated:NO
                   scrollPosition:UICollectionViewScrollPositionNone];
}

- (void)showInfo {
    GameEntry* const game = self.chosenGame;
    [_info showGame:game canContinue:LatestSlot(game.identifier) != 0];
}

/// Nil goes back to only the list.
- (void)choose:(NSString*)file {
    const bool moves = (file == nil) != (_chosen == nil);
    _chosen = [file copy];
    [self markChosen];
    if (file) {
        [self showInfo];
    } else {
        [self aimAtButtons:false];
    }
    if (!moves) {
        return;
    }
    _info.hidden = NO;
    [self.view bringSubviewToFront:_gear];
    [UIView animateWithDuration:0.5
        delay:0
        usingSpringWithDamping:0.82
        initialSpringVelocity:0
        options:UIViewAnimationOptionAllowUserInteraction |
                UIViewAnimationOptionBeginFromCurrentState
        animations:^{
          self->_info.alpha = file ? 1 : 0;
          self->_heading.alpha = file ? 0 : 1;
          [self layOut];
        }
        completion:^(BOOL) {
          self->_info.hidden = self->_chosen == nil;
          if (self->_chosen) {
              [self showChosenTile];
          }
        }];
}

/// Scrolls the chosen game out of the dark, if it's there.
- (void)showChosenTile {
    [self showTile:_tiles.indexPathsForSelectedItems.firstObject];
}

- (void)showTile:(NSIndexPath*)place {
    UICollectionViewLayoutAttributes* const where =
        place ? [_tiles layoutAttributesForItemAtIndexPath:place] : nil;
    if (!where) {
        return;
    }
    const CGFloat seen = _tiles.bounds.size.height - _tiles.contentInset.bottom;
    if (CGRectGetMaxY(where.frame) > _tiles.contentOffset.y + seen) {
        [_tiles setContentOffset:CGPointMake(0, CGRectGetMaxY(where.frame) - seen) animated:YES];
    } else if (CGRectGetMinY(where.frame) < _tiles.contentOffset.y) {
        // The first row is a little below the top.
        const CGFloat top = place.item < _columns ? 0 : CGRectGetMinY(where.frame);
        [_tiles setContentOffset:CGPointMake(0, top) animated:YES];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)recognizer shouldReceiveTouch:(UITouch*)touch {
    return _chosen && ![touch.view isDescendantOfView:_panel] &&
           ![touch.view isKindOfClass:UIControl.class];
}

- (void)tappedOutside {
    PlaySound(SoundBack);
    [self choose:nil];
}

// The tiles --------------------------------------------------------------------------------------

- (NSInteger)collectionView:(UICollectionView*)view numberOfItemsInSection:(NSInteger)section {
    // The games, the plus, and empty places up to the end of the row
    const NSInteger filled = static_cast<NSInteger>(_games.count) + 1;
    const NSInteger columns = std::max(_columns, LeastColumns);
    return std::max(LeastRows, (filled + columns - 1) / columns) * columns;
}

- (UICollectionViewCell*)collectionView:(UICollectionView*)view
                 cellForItemAtIndexPath:(NSIndexPath*)place {
    TileCell* const cell = [view dequeueReusableCellWithReuseIdentifier:@"tile" forIndexPath:place];
    cell.scale = _tileScale;
    cell.aimed = !_onButtons && place.item == _aimed;
    const NSUInteger index = static_cast<NSUInteger>(place.item);
    if (index < _games.count) {
        [cell showGame:_games[index]];
    } else if (index == _games.count) {
        [cell showPlus];
    } else {
        [cell showNothing];
    }
    return cell;
}

- (BOOL)collectionView:(UICollectionView*)view shouldSelectItemAtIndexPath:(NSIndexPath*)place {
    const NSUInteger index = static_cast<NSUInteger>(place.item);
    if (index == _games.count) {
        PlaySound(SoundTap);
        [self pickFiles];
    } else if (index < _games.count) {
        GameEntry* const game = _games[index];
        const bool again = [game.file isEqualToString:_chosen];
        PlaySound(again ? SoundBack : SoundSelect);
        [self choose:again ? nil : game.file];
    }
    return NO; // `choose` marks it.
}

- (BOOL)collectionView:(UICollectionView*)view shouldDeselectItemAtIndexPath:(NSIndexPath*)place {
    PlaySound(SoundBack);
    [self choose:nil];
    return NO;
}

- (UIContextMenuConfiguration*)collectionView:(UICollectionView*)view
    contextMenuConfigurationForItemsAtIndexPaths:(NSArray<NSIndexPath*>*)places
                                           point:(CGPoint)point {
    const NSUInteger index =
        places.count == 1 ? static_cast<NSUInteger>(places.firstObject.item) : NSNotFound;
    if (index >= _games.count) {
        return nil;
    }
    GameEntry* const game = _games[index];
    __weak MainScreen* const weak_self = self;
    return [UIContextMenuConfiguration
        configurationWithIdentifier:nil
                    previewProvider:nil
                     actionProvider:^(NSArray<UIMenuElement*>*) {
                       UIAction* const play =
                           [UIAction actionWithTitle:@"Play"
                                               image:[UIImage systemImageNamed:@"play"]
                                          identifier:nil
                                             handler:^(UIAction*) {
                                               [weak_self choose:game.file];
                                               [weak_self playChosen];
                                             }];
                       UIAction* const options =
                           [UIAction actionWithTitle:@"Options"
                                               image:[UIImage systemImageNamed:@"gearshape"]
                                          identifier:nil
                                             handler:^(UIAction*) {
                                               [weak_self choose:game.file];
                                               [weak_self openOptions];
                                             }];
                       UIAction* const remove =
                           [UIAction actionWithTitle:@"Delete"
                                               image:[UIImage systemImageNamed:@"trash"]
                                          identifier:nil
                                             handler:^(UIAction*) {
                                               [weak_self askToDelete:game.file];
                                             }];
                       remove.attributes = UIMenuElementAttributesDestructive;
                       return [UIMenu menuWithTitle:game.title
                                           children:@[ play, options, remove ]];
                     }];
}

// With a controller ------------------------------------------------------------------------------

/// Nowhere if it's below 0
- (void)aimAtTile:(NSInteger)tile {
    _aimed = std::min(tile, static_cast<NSInteger>(_games.count));
    [self markAimed];
    if (_aimed >= 0) {
        [self showTile:[NSIndexPath indexPathForItem:_aimed inSection:0]];
    }
}

- (void)markAimed {
    for (NSIndexPath* place in _tiles.indexPathsForVisibleItems) {
        static_cast<TileCell*>([_tiles cellForItemAtIndexPath:place]).aimed =
            !_onButtons && place.item == _aimed;
    }
}

- (void)aimAtButtons:(bool)aims {
    _onButtons = aims;
    [_info aim:aims];
    [self markAimed];
}

- (void)padPutAway {
    _aimed = -1;
    [self aimAtButtons:false];
}

- (bool)padPressed:(PadButton)button {
    if (self.navigationController.view.hidden) {
        return false; // The welcome is there.
    }
    if (_cover || _importing) {
        return true;
    }
    if (button == PadStart) {
        PlaySound(SoundTap);
        [self openSettings];
    } else if (_games.count == 0) {
        if (button == PadChoose) {
            PlaySound(SoundTap);
            [self pickFiles];
        }
    } else if (_onButtons) {
        [self padOnButtons:button];
    } else {
        [self padOnTiles:button];
    }
    return true;
}

- (void)padOnButtons:(PadButton)button {
    switch (button) {
    case PadLeft:
    case PadRight:
        if ([_info aimNext:button == PadLeft ? -1 : 1]) {
            PlaySound(SoundDial);
        }
        break;
    case PadDown:
        PlaySound(SoundDial);
        [self aimAtButtons:false];
        [self aimAtTile:std::max<NSInteger>(_aimed, 0)];
        break;
    case PadChoose:
        [_info pressAimed];
        break;
    case PadBack:
        PlaySound(SoundBack);
        [self choose:nil];
        break;
    default:
        break;
    }
}

- (void)padOnTiles:(PadButton)button {
    const auto last = static_cast<NSInteger>(_games.count); // The plus
    if (button == PadBack) {
        if (_chosen) {
            PlaySound(SoundBack);
            [self choose:nil];
        }
        return;
    }
    if (button > PadChoose) {
        return;
    }
    if (_aimed < 0) {
        PlaySound(SoundDial);
        GameEntry* const chosen = self.chosenGame;
        [self aimAtTile:chosen ? static_cast<NSInteger>([_games indexOfObject:chosen]) : 0];
        return;
    }
    if (button == PadChoose) {
        if (_aimed >= last) {
            PlaySound(SoundTap);
            [self pickFiles];
            return;
        }
        PlaySound(SoundSelect);
        [self choose:_games[static_cast<NSUInteger>(_aimed)].file];
        [self aimAtButtons:true];
        return;
    }
    NSInteger next = _aimed;
    if (button == PadUp) {
        if (_aimed < _columns) {
            if (_chosen) {
                PlaySound(SoundDial);
                [self aimAtButtons:true];
            }
            return;
        }
        next -= _columns;
    } else if (button == PadDown) {
        // From above the empty places to the last one
        next = _aimed / _columns < last / _columns ? std::min(_aimed + _columns, last) : _aimed;
    } else {
        next = std::clamp<NSInteger>(_aimed + (button == PadLeft ? -1 : 1), 0, last);
    }
    if (next != _aimed) {
        PlaySound(SoundDial);
        [self aimAtTile:next];
    }
}

// What can be done -------------------------------------------------------------------------------

- (void)openSettings {
    [self.navigationController pushViewController:[[AppSettings alloc] init] animated:YES];
}

- (void)play:(NSString*)file title:(NSString*)title slot:(unsigned)slot edit:(bool)edit {
    StopMenuMusic();
    StopPreparingBanners();
    GameViewController* const game = [[GameViewController alloc]
         initWithGame:[GamesFolder() stringByAppendingPathComponent:file]
           resolution:static_cast<unsigned>(ResolutionOf(file))
        editHoneycomb:edit];
    game.gameTitle = title;
    game.stateToLoad = slot;
    [self presentViewController:game animated:YES completion:nil];
}

- (void)playChosen {
    if (GameEntry* const game = self.chosenGame) {
        [self play:game.file title:game.title slot:0 edit:false];
    }
}

- (void)continueChosen {
    GameEntry* const game = self.chosenGame;
    if (const unsigned slot = LatestSlot(game.identifier)) {
        [self play:game.file title:game.title slot:slot edit:false];
    }
}

- (void)openOptions {
    GameEntry* const game = self.chosenGame;
    if (!game) {
        return;
    }
    __weak MainScreen* const weak_self = self;
    GameOptions* const options =
        [[GameOptions alloc] initWithGame:game.file
                                    title:game.title
                                     edit:^{
                                       [weak_self play:game.file title:game.title slot:0 edit:true];
                                     }
                                  deleted:^{
                                    [weak_self.navigationController popViewControllerAnimated:YES];
                                  }];
    [self.navigationController pushViewController:options animated:YES];
}

- (void)askToDelete:(NSString*)file {
    __weak MainScreen* const weak_self = self;
    AskToDeleteGame(self, file, ^{
      [weak_self reload];
    });
}

// Importing --------------------------------------------------------------------------------------

- (void)pickFiles {
    __weak MainScreen* const weak_self = self;
    ChooseFiles(self, false, ^(NSArray<NSURL*>* urls) {
      [weak_self addFiles:urls then:nil];
    });
}

- (void)addFiles:(NSArray<NSURL*>*)urls then:(void (^)(void))then {
    if (_importing) {
        DeleteSharedCopies(urls);
        return;
    }
    _importing = true;
    if (SetupDone()) {
        // Opened to import something, which is shown right away
        _welcomed = true;
        [self uncover];
    }
    UIView* const over = [[UIView alloc] initWithFrame:self.view.bounds];
    over.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    over.backgroundColor = [NightColor() colorWithAlphaComponent:0.88];
    over.accessibilityViewIsModal = YES;
    UILabel* const heading = MakeLabel(@"Importing...", 27, LookRegular, CreamColor());
    ImportView* const bar = [[ImportView alloc] init];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [over addSubview:heading];
    [over addSubview:bar];
    [NSLayoutConstraint activateConstraints:@[
        [heading.centerXAnchor constraintEqualToAnchor:over.centerXAnchor],
        [heading.bottomAnchor constraintEqualToAnchor:bar.topAnchor constant:-24],
        [bar.centerXAnchor constraintEqualToAnchor:over.centerXAnchor],
        [bar.centerYAnchor constraintEqualToAnchor:over.centerYAnchor],
        [bar.widthAnchor constraintEqualToAnchor:over.widthAnchor multiplier:0.7],
        [bar.heightAnchor constraintEqualToConstant:50],
    ]];
    over.alpha = 0;
    // Over everything, also when it's another page that's open
    UIView* const whole = self.navigationController.view;
    over.frame = whole.bounds;
    [whole addSubview:over];
    [UIView animateWithDuration:0.25
                     animations:^{
                       over.alpha = 1;
                     }];
    ImportShownIn(bar, urls, ^(ImportResult* result) {
      [UIView animateWithDuration:0.25
          animations:^{
            over.alpha = 0;
          }
          completion:^(BOOL) {
            [over removeFromSuperview];
          }];
      [self imported:result];
      if (then) {
          then();
      }
    });
}

- (void)imported:(ImportResult*)result {
    _importing = false;
    NSString* const found = [result describe];
    PlaySound(found ? SoundConfirm : SoundBack);
    [self reload];
    // What the import came before goes on once everything was told.
    UIViewController* const top = self.navigationController.topViewController;
    __weak MainScreen* const weak_self = self;
    void (^const go_on)(void) = ^{
      [weak_self startUp];
    };
    if (!SetupDone() || result.problems.count > 0) {
        TellProblems(top, result, go_on);
    } else if (!found && result.known == 0) {
        Tell(top, nil, @"There was nothing in it that Honeybee can use.", go_on);
    } else if (!found) {
        Tell(top, nil, @"Data already installed!", go_on);
    } else if (result.packages > 0 || result.miiData) {
        // Games can be seen, the rest can't.
        Tell(top, nil, [@"Imported: " stringByAppendingString:found], go_on);
    } else {
        [self startUp];
    }
}

@end
