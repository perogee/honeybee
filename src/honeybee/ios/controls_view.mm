// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>
#import <QuartzCore/QuartzCore.h>
#include "honeybee/asset_painter.h"
#include "honeybee/cell_input.h"
#include "honeybee/game_things.h"
#import "honeybee/ios/controls_view.h"
#import "honeybee/ios/fonts.h"
#import "honeybee/ios/mirror_mask.h"

using Honeybee::CellType;

namespace {

struct CellViews {
    CellType type;
    bool idle;
    bool invisible; ///< Only the editor shows it.
    bool bare;      ///< A button without a background: only its text or image
    bool round;     ///< Only mirrors need to know.
    /// The button, the four arrows of a D-pad, or the base and the knob of a stick
    std::vector<UIView*> parts;
    // Only for mirrors
    CGFloat radius = 0; ///< Of its corners and soft edges, in points
    CGFloat fade = 0;
    std::shared_ptr<const std::vector<u8>> mask;
    // Only for asset mirrors
    std::string asset;
    CALayer* picture = nil; ///< In the frame, as big as it fits
    std::shared_ptr<const Pica::ElementPicture> shown;
    std::shared_ptr<const Pica::ElementPicture> old; ///< From before it was gone
};

UIImage* MakeImage(const std::shared_ptr<const Pica::ElementPicture>& picture) {
    NSData* const pixels = [NSData dataWithBytes:picture->pixels.data()
                                          length:picture->pixels.size()];
    CGDataProviderRef const provider =
        CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGColorSpaceRef const colors = CGColorSpaceCreateDeviceRGB();
    CGImageRef const image =
        CGImageCreate(picture->width, picture->height, 8, 32, picture->width * 4, colors,
                      static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedLast), provider, nullptr,
                      true, kCGRenderingIntentDefault);
    UIImage* const result = [UIImage imageWithCGImage:image];
    CGImageRelease(image);
    CGColorSpaceRelease(colors);
    CGDataProviderRelease(provider);
    return result;
}

UIColor* IdleColor() {
    return [UIColor colorWithWhite:0.22 alpha:1];
}

UIColor* PressedColor() {
    return [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:1];
}

CGRect ToCGRect(const Honeybee::Rect& rect) {
    return CGRectMake(rect.x, rect.y, rect.width, rect.height);
}

UILabel* MakeKey(NSString* text) {
    UILabel* label = [[UILabel alloc] init];
    label.text = text;
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = UIColor.whiteColor;
    label.backgroundColor = IdleColor();
    label.adjustsFontSizeToFitWidth = YES;
    label.clipsToBounds = YES;
    return label;
}

UIView* MakeCircle(CGFloat white) {
    UIView* circle = [[UIView alloc] init];
    circle.backgroundColor = [UIColor colorWithWhite:white alpha:1];
    circle.userInteractionEnabled = NO;
    return circle;
}

/**
 * The same picture each time, so it's only decoded once: the controls are made anew after most
 * changes in the editor, and when the phone turns. iOS decodes a picture when it's first seen,
 * so the ones of hidden cells wait, and it lets go of them when memory runs low.
 */
UIImage* PictureOf(const std::string& base64) {
    static NSCache<NSString*, UIImage*>* const pictures = [] {
        NSCache<NSString*, UIImage*>* cache = [[NSCache alloc] init];
        cache.countLimit = 256;
        return cache;
    }();
    NSString* const key =
        [NSString stringWithFormat:@"%zx-%zu", std::hash<std::string>{}(base64), base64.size()];
    if (UIImage* const found = [pictures objectForKey:key]) {
        return found;
    }
    NSData* const data = [[NSData alloc] initWithBase64EncodedString:@(base64.c_str()) ?: @""
                                                             options:0];
    UIImage* const picture = data ? [UIImage imageWithData:data] : nil;
    if (picture) {
        [pictures setObject:picture forKey:key];
    }
    return picture;
}

UIView* MakeImage(const std::string& base64) {
    UIImageView* view = [[UIImageView alloc] initWithImage:PictureOf(base64)];
    view.contentMode = UIViewContentModeScaleAspectFit;
    return view;
}

/// These have nothing to see, except while their honeycomb is edited.
bool IsInvisible(CellType type) {
    return type == CellType::SmartJoystick || type == CellType::TrackpadJoystick ||
           type == CellType::TouchRegion || type == CellType::Gestures;
}

/// Stays the same until the finger lifts.
std::uintptr_t IdOf(UITouch* touch) {
    return reinterpret_cast<std::uintptr_t>((__bridge void*)touch);
}

} // Anonymous namespace

@implementation ControlsView {
    Honeybee::CellInput _input;
    std::vector<CellViews> _cells;
    std::vector<Honeybee::CellInput::State> _shown;
    /// What each mirror shows, if it's there. Only asset mirrors have a place.
    std::vector<std::optional<Honeybee::Rect>> _shownMirrors;
    std::vector<bool> _faint; ///< Cells that aren't in the open stack, or aren't there
    Honeybee::GameThingReader _reader;
    Honeybee::AssetPainter _painter;
    std::map<std::string, Honeybee::GameThing> _painted; ///< Which things its pictures are of
    CADisplayLink* _ticks;
    UIButton* _menu;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = UIColor.clearColor;

    _statsLabel = [[UILabel alloc] init];
    _statsLabel.numberOfLines = 2;
    _statsLabel.textAlignment = NSTextAlignmentCenter;
    _statsLabel.textColor = [UIColor colorWithWhite:0.7 alpha:1];
    [self addSubview:_statsLabel];

    _menu = [UIButton buttonWithType:UIButtonTypeSystem];
    [_menu setTitle:@"MENU" forState:UIControlStateNormal];
    _menu.tintColor = PressedColor();
    _menu.layer.borderColor = PressedColor().CGColor;
    _menu.layer.borderWidth = 1;
    [_menu addTarget:self action:@selector(tapMenu) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_menu];
    return self;
}

- (void)showHoneycomb:(const Honeybee::Honeycomb&)honeycomb sheet:(const Honeybee::Sheet&)sheet {
    for (const CellViews& cell : _cells) {
        for (UIView* part : cell.parts) {
            [part removeFromSuperview];
        }
    }
    _cells.clear();
    if (_playing) {
        Honeybee::ReleaseAllButtons(); // The old cells can't do that anymore.
    }
    const std::vector<std::string> switched_on = _input.GetSwitchedOn();
    _input.SetHoneycomb(honeycomb, sheet);

    _input.SwitchOn(switched_on);
    _reader.SetHoneycomb(honeycomb);
    Honeybee::WatchElements(_reader.GetWatched());
    Honeybee::WatchPixels(_reader.GetWatchedPixels());
    _input.SetGameReadings(_reader.GetReadings());

    for (const Honeybee::Cell& cell : honeycomb.cells) {
        const Honeybee::GameThing* const asset =
            cell.asset.empty() ? nullptr : Honeybee::FindGameThing(honeycomb, cell.asset);
        if (!asset) {
            continue;
        }
        const auto [it, is_new] = _painted.try_emplace(asset->name, *asset);
        if (!is_new && it->second != *asset) {
            it->second = *asset;
            _painter.Forget(asset->name);
        }
    }

    for (const Honeybee::Cell& cell : honeycomb.cells) {
        CellViews views{cell.type,
                        cell.interactions.empty(),
                        (cell.type == CellType::Button && cell.invisible) ||
                            cell.type == CellType::TouchMenu,
                        cell.type == CellType::Button && !cell.invisible && cell.no_background,
                        cell.type == CellType::Mirror && cell.round,
                        {}};
        NSString* const text = @(cell.text.c_str()) ?: @"";
        switch (cell.type) {
        case CellType::Button:
        case CellType::Mirror:
        case CellType::AssetMirror:
        case CellType::Text: {
            UILabel* const key = MakeKey(text);
            if (cell.type == CellType::AssetMirror) {
                views.asset = cell.asset;
                views.picture = [CALayer layer];
                views.picture.hidden = YES;
                [key.layer addSublayer:views.picture];
            }
            if (IsMirror(cell.type)) {
                key.backgroundColor = UIColor.clearColor; // The game draws what's below.
            } else if (views.invisible || views.bare) {
                key.backgroundColor = UIColor.clearColor;
                key.layer.borderColor = UIColor.whiteColor.CGColor;
            } else if (cell.type == CellType::Text) {
                key.backgroundColor = UIColor.clearColor;
                key.numberOfLines = 0;
            }
            if (!cell.image.empty()) {
                UIView* const image = MakeImage(honeycomb.images.at(cell.image));
                key.bounds = CGRectMake(0, 0, 100, 100); // It grows and shrinks with the cell.
                image.frame = CGRectMake(4, 4, 92, 92);
                image.autoresizingMask =
                    UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                [key addSubview:image];
            }
            views.parts.push_back(key);
            break;
        }
        case CellType::Image:
            views.parts.push_back(MakeImage(honeycomb.images.at(cell.image)));
            break;
        case CellType::TouchMenu:
            for (int square = 0; square < cell.columns * cell.rows; ++square) {
                UILabel* const key =
                    MakeKey([NSString stringWithFormat:@"%d,%d", square % cell.columns + 1,
                                                       square / cell.columns + 1]);
                key.backgroundColor = UIColor.clearColor;
                key.layer.borderColor = UIColor.whiteColor.CGColor;
                views.parts.push_back(key);
            }
            break;
        case CellType::DPad:
            for (NSString* arrow in @[ @"▲", @"▼", @"◀", @"▶" ]) {
                views.parts.push_back(MakeKey(arrow));
            }
            break;
        case CellType::Stick:
        case CellType::SmartJoystick:
            views.parts.push_back(MakeCircle(0.13));
            views.parts.push_back(MakeCircle(0.38));
            break;
        default:
            break;
        }
        if (IsInvisible(cell.type)) {
            UILabel* const region = MakeKey(@(Honeybee::NameOf(cell.type)));
            region.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.25];
            region.layer.borderWidth = 1;
            region.layer.borderColor = UIColor.whiteColor.CGColor;
            views.parts.push_back(region); // The last one, see showCells
        }
        for (UIView* part : views.parts) {
            [self addSubview:part];
        }
        _cells.push_back(std::move(views));
    }
    [self bringSubviewToFront:_statsLabel];
    [self bringSubviewToFront:_menu];
    [self moveHoneycomb:honeycomb sheet:sheet];

    _shown.clear();
    _shownMirrors = [self findMirrors]; // Whoever shows a honeycomb places them, too.
    [self showCells];
}

- (void)moveHoneycomb:(const Honeybee::Honeycomb&)honeycomb sheet:(const Honeybee::Sheet&)sheet {
    const CGFloat scale = sheet.Scale();
    const auto font = [scale](CGFloat size) {
        return [UIFont systemFontOfSize:size * scale weight:UIFontWeightSemibold];
    };
    constexpr CGFloat faint = 0.3;
    const bool open = _editing && _openStack && *_openStack < honeycomb.stacks.size();
    const CGFloat outside = open ? faint : 1;
    _faint.assign(_cells.size(), false);
    for (std::size_t i = 0; i < _cells.size() && i < honeycomb.cells.size(); ++i) {
        const Honeybee::Cell& cell = honeycomb.cells[i];
        const CGRect frame = ToCGRect(sheet.Fit(cell.place));
        const auto& parts = _cells[i].parts;
        _cells[i].round = cell.type == CellType::Mirror && cell.round; // Settings can change it.
        if (cell.type == CellType::Mirror) {
            _cells[i].radius = cell.softness * MIN(frame.size.width, frame.size.height) / 2;
            _cells[i].fade = cell.fade;
            const auto image = honeycomb.images.find(cell.mask);
            _cells[i].mask =
                image == honeycomb.images.end() ? nullptr : MirrorMaskOf(image->second);
        }
        // While it's edited, one has to see where it is.
        CGFloat opacity = Honeybee::OpacityOf(honeycomb, i);
        if (_editing) {
            opacity = MAX(opacity, 0.25);
        }
        if (open) {
            const Honeybee::Stack& stack = honeycomb.stacks[*_openStack];
            _faint[i] = i < stack.begin || i >= stack.end;
        } else if (_editing && _picking) {
            _faint[i] = !_input.GetStates()[i].there;
        }
        opacity *= _faint[i] ? faint : 1;
        for (UIView* part : parts) {
            part.alpha = opacity;
        }
        switch (cell.type) {
        case CellType::TouchMenu: {
            const CGFloat width = frame.size.width / cell.columns;
            const CGFloat height = frame.size.height / cell.rows;
            for (std::size_t square = 0; square < parts.size(); ++square) {
                const auto columns = static_cast<std::size_t>(cell.columns);
                UILabel* const key = static_cast<UILabel*>(parts[square]);
                key.frame = CGRectInset(CGRectMake(frame.origin.x + (square % columns) * width,
                                                   frame.origin.y + (square / columns) * height,
                                                   width, height),
                                        2 * scale, 2 * scale);
                key.font = font(13);
                key.adjustsFontSizeToFitWidth = YES;
                key.layer.borderWidth = _editing ? 1 : 0;
                key.layer.cornerRadius = 7 * scale;
            }
            break;
        }
        case CellType::Button:
        case CellType::Mirror:
        case CellType::AssetMirror:
        case CellType::Text: {
            UILabel* const key = static_cast<UILabel*>(parts[0]);
            key.frame = frame;
            key.font = FontOf(honeycomb, cell.font, cell.text_size * scale);
            // Only the editor shows where a mirror ends.
            key.layer.borderWidth =
                (IsMirror(cell.type) || _cells[i].invisible || _cells[i].bare) && _editing ? 1 : 0;
            key.layer.cornerRadius =
                IsMirror(cell.type)
                    ? (cell.round ? MIN(frame.size.width, frame.size.height) / 2 : 0)
                : cell.round ? frame.size.width / 2
                             : 7 * scale;
            break;
        }
        case CellType::Image:
            parts[0].frame = frame;
            break;
        case CellType::DPad: {
            const CGFloat width = frame.size.width / 3;
            const CGFloat height = frame.size.height / 3;
            static constexpr int places[4][2] = {{1, 0}, {1, 2}, {0, 1}, {2, 1}};
            for (std::size_t arrow = 0; arrow < parts.size(); ++arrow) {
                UILabel* const key = static_cast<UILabel*>(parts[arrow]);
                key.frame = CGRectMake(frame.origin.x + places[arrow][0] * width,
                                       frame.origin.y + places[arrow][1] * height, width, height);
                key.font = [UIFont systemFontOfSize:width * 0.47 weight:UIFontWeightSemibold];
                key.layer.cornerRadius = 7 * scale;
            }
            break;
        }
        case CellType::Stick:
        case CellType::SmartJoystick: {
            const CGFloat size =
                cell.type == CellType::Stick ? frame.size.width : cell.joystick_size * scale;
            for (const std::size_t part : {0, 1}) {
                const CGFloat diameter = part == 0 ? size : size / 2;
                parts[part].bounds = CGRectMake(0, 0, diameter, diameter);
                parts[part].center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
                parts[part].layer.cornerRadius = diameter / 2;
            }
            break;
        }
        default:
            break;
        }
        if (IsInvisible(cell.type)) {
            UILabel* const region = static_cast<UILabel*>(parts.back());
            region.frame = frame;
            region.alpha = _faint[i] ? faint : 1;
            region.font = font(13);
            region.layer.cornerRadius = 7 * scale;
        }
    }

    [self cutOutMirrors];

    _menu.frame = ToCGRect(sheet.Fit(honeycomb.menu));
    _menu.alpha = MAX(honeycomb.menu.opacity, 0.3) * outside; // It's the way out of everything.
    _menu.layer.cornerRadius = 7 * scale;
    _menu.titleLabel.font = font(13);
    _statsLabel.hidden = !honeycomb.stats;
    if (honeycomb.stats) {
        _statsLabel.frame = ToCGRect(sheet.Fit(*honeycomb.stats));
        _statsLabel.alpha =
            (_editing ? MAX(honeycomb.stats->opacity, 0.25) : honeycomb.stats->opacity) * outside;
        _statsLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 * scale
                                                            weight:UIFontWeightRegular];
    }
}

- (void)forgetSwitches {
    _input.Reset();
}

- (void)setPlaying:(BOOL)playing {
    _playing = playing;
    _input.LetGo(); // Whoever pauses the game also releases its buttons.
    [_ticks invalidate];
    _ticks = nil;
    if (playing) {
        // This keeps itself alive until the game is paused or stops.
        _ticks = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        _ticks.preferredFrameRateRange = CAFrameRateRangeMake(60, 60, 60); // The games' rate
        [_ticks addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
    [self showCells];
}

- (void)tick {
    if (_editing) {
        return;
    }
    const double now = CACurrentMediaTime();
    if (Honeybee::GameScreens screens; Honeybee::GetGameScreens(screens)) {
        _reader.See(screens, now);
    }
    if (std::vector<std::optional<Honeybee::Color>> colors; Honeybee::GetPixelColors(colors)) {
        _reader.See(colors, now);
    }
    Honeybee::FindNumbers(_reader.GetNumbersToFind());
    Honeybee::FindBars(_reader.GetBarsToFind());
    auto better = _reader.Use(Honeybee::GetFoundNumbers());
    for (Honeybee::GameThing& bar : _reader.Use(Honeybee::GetFoundBars())) {
        better.push_back(std::move(bar));
    }
    if (!better.empty() && _thingsLearned) {
        _thingsLearned(better);
    }
    _reader.Tick(now);
    _input.SetGameReadings(_reader.GetReadings());
    if (self.canPress) {
        _input.Tick(now);
    }
    [self showCells];
}

- (void)lookAt:(const Honeybee::GameScreens&)screens {
    _reader.See(screens, CACurrentMediaTime());
    _reader.Settle();
    _input.SetGameReadings(_reader.GetReadings());
    [self showAssets];
    _painter.Finish(); // The game is paused, so there's time.
    [self showAssets];
}

- (BOOL)canPress {
    return _playing && !_editing;
}

- (void)setShownAnyway:(std::vector<bool>)shownAnyway {
    _shownAnyway = std::move(shownAnyway);
    [self showCells];
    [self cutOutMirrors];
}

- (std::vector<bool>)hiddenCells {
    std::vector<bool> hidden;
    for (const auto& state : _input.GetStates()) {
        hidden.push_back(!state.there);
    }
    return hidden;
}

- (std::vector<bool>)hiddenStacks {
    std::vector<bool> hidden;
    for (const bool there : _input.GetStacksThere()) {
        hidden.push_back(!there);
    }
    return hidden;
}

- (void)setEditing:(BOOL)editing {
    _editing = editing;
    for (const CellViews& cell : _cells) {
        if (IsMirror(cell.type) || cell.invisible) {
            for (UIView* part : cell.parts) {
                part.layer.borderWidth = editing ? 1 : 0;
            }
        }
    }
    _shown.clear();
    [self showCells];
}

- (void)tapMenu {
    if (self.menuTapped) {
        self.menuTapped();
    }
}

- (BOOL)showsCell:(std::size_t)cell {
    if (_editing) {
        return _picking || _input.GetStates()[cell].there ||
               (cell < _shownAnyway.size() && _shownAnyway[cell]);
    }
    return _input.GetStates()[cell].there;
}

/// The game can't draw faint ones.
- (BOOL)showsMirror:(std::size_t)cell {
    return [self showsCell:cell] && !_faint[cell];
}

- (UIImage*)pictureOfAsset:(const std::string&)name {
    const auto picture = _painter.Get(name);
    return picture ? MakeImage(picture) : nil;
}

/// Shows what the assets look like now.
- (void)showAssets {
    for (CellViews& cell : _cells) {
        if (!cell.picture || cell.asset.empty()) {
            continue;
        }
        const Honeybee::SeenAsset* const asset = _reader.GetAsset(cell.asset);
        const bool has_look = asset && asset->HasLook();
        if (has_look) {
            _painter.Show(cell.asset, *asset);
        }
        const auto picture = _painter.Get(cell.asset);
        if (!has_look) {
            cell.old = picture;
        }
        // One that comes back must not show its old picture first.
        const bool hidden =
            !picture || (!has_look && !_editing) ||
            (cell.picture.hidden && picture == cell.old && !_painter.IsCurrent(cell.asset));
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        cell.picture.hidden = hidden;
        if (!hidden && picture != cell.shown) {
            cell.picture.contents = (__bridge id)MakeImage(picture).CGImage;
            cell.shown = picture;
        }
        if (!hidden) {
            const CGRect bounds = cell.parts[0].bounds;
            const Honeybee::Rect frame = Honeybee::FitInside(
                {0, 0, static_cast<float>(bounds.size.width),
                 static_cast<float>(bounds.size.height)},
                static_cast<float>(picture->width), static_cast<float>(picture->height));
            if (const CGRect place = ToCGRect(frame);
                !CGRectEqualToRect(place, cell.picture.frame)) {
                cell.picture.frame = place;
            }
        }
        [CATransaction commit];
    }
}

- (const std::vector<Honeybee::GameReading>&)readings {
    return _reader.GetReadings();
}

- (std::vector<std::optional<Honeybee::Rect>>)findMirrors {
    const Honeybee::Honeycomb& honeycomb = _input.GetHoneycomb();
    std::vector<std::optional<Honeybee::Rect>> mirrors(_cells.size());
    for (std::size_t i = 0; i < _cells.size(); ++i) {
        if (!IsMirror(_cells[i].type) || ![self showsMirror:i]) {
            continue;
        }
        if (_cells[i].type == CellType::Mirror) {
            mirrors[i].emplace();
        } else {
            const Honeybee::SeenAsset* const asset = _reader.GetAsset(_cells[i].asset);
            if (asset && !asset->HasLook()) { // Otherwise the game doesn't draw it.
                mirrors[i] = Honeybee::FindAsset(honeycomb, honeycomb.cells[i], self.readings);
            }
        }
    }
    // The same ones as in PlaceScreens
    std::size_t count = 0;
    for (std::size_t i = mirrors.size(); i-- > 0;) {
        if (mirrors[i] && _cells[i].type == CellType::Mirror &&
            ++count > Honeybee::MaxShownMirrors) {
            mirrors[i].reset();
        }
    }
    return mirrors;
}

/// The game draws mirrors below all of this, so what they cover has to be left out here.
- (void)cutOutMirrors {
    _shownMirrors = [self findMirrors];
    for (std::size_t i = 0; i < _cells.size(); ++i) {
        [self cutOutMirrorsOf:i];
    }
}

- (void)cutOutMirrorsOf:(std::size_t)cell {
    for (UIView* part : _cells[cell].parts) {
        const CGRect frame = part.frame;
        std::vector<Honeybee::Rect> holes;
        std::vector<CGRect> round_holes;
        std::vector<MirrorHole> soft_holes; // All of them, if one is soft or has a mask
        bool soft = false;
        for (std::size_t i = cell + 1; i < _cells.size(); ++i) {
            if (i >= _shownMirrors.size() || !_shownMirrors[i]) {
                continue;
            }
            CGRect mirror = _cells[i].parts[0].frame;
            if (const Honeybee::Rect& shows = *_shownMirrors[i]; shows.width > 0) {
                const Honeybee::Rect box{
                    static_cast<float>(mirror.origin.x), static_cast<float>(mirror.origin.y),
                    static_cast<float>(mirror.size.width), static_cast<float>(mirror.size.height)};
                mirror = ToCGRect(Honeybee::FitInside(box, shows.width, shows.height));
            }
            if (!CGRectIntersectsRect(mirror, frame)) {
                continue;
            }
            const CGRect hole = CGRectOffset(mirror, -frame.origin.x, -frame.origin.y);
            soft_holes.push_back(
                {hole, _cells[i].radius, _cells[i].fade, _cells[i].round, _cells[i].mask});
            soft |= _cells[i].radius > 0 || _cells[i].mask;
            if (_cells[i].round) {
                round_holes.push_back(hole);
            } else {
                holes.push_back(
                    {static_cast<float>(hole.origin.x), static_cast<float>(hole.origin.y),
                     static_cast<float>(hole.size.width), static_cast<float>(hole.size.height)});
            }
        }
        if (holes.empty() && round_holes.empty()) {
            if (part.layer.mask) {
                part.layer.mask = nil;
            }
            continue;
        }
        if (soft) {
            // As see-through as the mirrors are seen
            CGImageRef const image = MakeCutOut(frame.size, soft_holes);
            CALayer* const mask = [CALayer layer];
            mask.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
            mask.contents = (__bridge id)image;
            CGImageRelease(image);
            part.layer.mask = mask;
            continue;
        }
        const Honeybee::Rect whole{0, 0, static_cast<float>(frame.size.width),
                                   static_cast<float>(frame.size.height)};
        UIBezierPath* const path = [UIBezierPath bezierPath];
        for (const Honeybee::Rect& piece : Honeybee::CutOut(whole, holes)) {
            [path appendPath:[UIBezierPath bezierPathWithRect:ToCGRect(piece)]];
        }
        // What's left of the pieces where the round ones are
        for (const CGRect hole : round_holes) {
            [path appendPath:[UIBezierPath
                                 bezierPathWithRoundedRect:hole
                                              cornerRadius:MIN(hole.size.width, hole.size.height) /
                                                           2]];
        }
        CAShapeLayer* const mask = [CAShapeLayer layer];
        mask.path = path.CGPath;
        mask.fillRule = kCAFillRuleEvenOdd;
        part.layer.mask = mask;
    }
}

- (void)showCells {
    [self showAssets];
    const auto& states = _input.GetStates();
    const bool all = _shown.size() != states.size();
    for (std::size_t i = 0; i < _cells.size(); ++i) {
        const auto& state = states[i];
        const auto& parts = _cells[i].parts;
        const bool hidden = ![self showsCell:i] || (_cells[i].invisible && !_editing);
        for (UIView* part : parts) {
            if (part.hidden != hidden) {
                part.hidden = hidden;
            }
        }
        if (IsInvisible(_cells[i].type)) {
            parts.back().hidden = !_editing || hidden;
        }
        if (_cells[i].type == CellType::SmartJoystick) {
            parts[0].hidden = parts[1].hidden = hidden || !state.joystick;
        }
        if (!all && _shown[i] == state) {
            continue;
        }
        UIColor* const color = state.pressed ? PressedColor() : IdleColor();
        switch (_cells[i].type) {
        case CellType::Button:
            if (_cells[i].bare) {
                UILabel* const key = static_cast<UILabel*>(parts[0]);
                key.textColor = state.pressed ? PressedColor() : UIColor.whiteColor;
                for (UIView* image in key.subviews) {
                    image.alpha = state.pressed ? 0.5 : 1;
                }
            } else if (!_cells[i].invisible) {
                parts[0].backgroundColor = color;
            }
            break;
        case CellType::Mirror:
        case CellType::AssetMirror:
            parts[0].layer.borderColor = color.CGColor;
            break;
        case CellType::DPad:
            for (std::size_t arrow = 0; arrow < parts.size(); ++arrow) {
                parts[arrow].backgroundColor = state.arrows[arrow] ? PressedColor() : IdleColor();
            }
            break;
        case CellType::Stick:
        case CellType::SmartJoystick: {
            const CGRect base = ToCGRect(state.joystick.value_or(state.rect));
            const CGFloat reach = parts[0].bounds.size.width * 0.25;
            const CGPoint middle = CGPointMake(CGRectGetMidX(base), CGRectGetMidY(base));
            parts[0].center = middle;
            parts[1].center = CGPointMake(middle.x + state.x * reach, middle.y - state.y * reach);
            [self cutOutMirrorsOf:i];
            break;
        }
        default:
            break;
        }
    }
    _shown = states;

    const bool changed = [self findMirrors] != _shownMirrors;
    if (all || changed) {
        [self cutOutMirrors];
    }
    if (changed && self.mirrorsChanged) {
        self.mirrorsChanged();
    }
}

// ---------------------------------------------------------------------------------------------

// Fingers can start next to a cell and slide onto it, but not on the 3DS's bottom screen.
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* const hit = [super hitTest:point withEvent:event];
    if (hit != self || _editing || !CGRectContainsPoint(_touchScreen, point)) {
        return hit;
    }
    const bool on_cell = _input.IsOnCell(static_cast<float>(point.x), static_cast<float>(point.y));
    return on_cell ? self : nil;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (!self.canPress) {
        return;
    }
    for (UITouch* touch in touches) {
        const CGPoint point = [touch locationInView:self];
        _input.Down(IdOf(touch), static_cast<float>(point.x), static_cast<float>(point.y),
                    touch.timestamp);
    }
    [self showCells];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (!self.canPress) {
        return;
    }
    for (UITouch* touch in touches) {
        const CGPoint point = [touch locationInView:self];
        _input.Move(IdOf(touch), static_cast<float>(point.x), static_cast<float>(point.y),
                    touch.timestamp);
    }
    [self showCells];
}

- (void)liftFingers:(NSSet<UITouch*>*)touches cancelled:(bool)cancelled {
    if (!self.canPress) {
        return;
    }
    for (UITouch* touch in touches) {
        _input.Up(IdOf(touch), touch.timestamp, cancelled);
    }
    [self showCells];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [self liftFingers:touches cancelled:false];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [self liftFingers:touches cancelled:true];
}

@end
