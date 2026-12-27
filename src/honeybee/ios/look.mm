// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <random>
#include <vector>
#import "honeybee/ios/look.h"
#import "honeybee/ios/sounds.h"

namespace {

UIColor* Rgb(unsigned rgb, CGFloat alpha = 1) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0
                           green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0
                           alpha:alpha];
}

UIFont* Scaled(NSString* name, CGFloat size, UIFontWeight otherwise) {
    UIFont* const font =
        [UIFont fontWithName:name size:size] ?: [UIFont systemFontOfSize:size weight:otherwise];
    return [[UIFontMetrics defaultMetrics] scaledFontForFont:font maximumPointSize:size * 1.25];
}

std::mt19937& Randomness() {
    static std::mt19937 generator{std::random_device{}()};
    return generator;
}

/// From `from` to `to`
double Any(double from, double to) {
    return std::uniform_real_distribution<double>{from, to}(Randomness());
}

double Length(CGPoint a, CGPoint b) {
    return std::hypot(b.x - a.x, b.y - a.y);
}

/// Points along a rounded rectangle
std::vector<CGPoint> PointsAround(CGRect rect, CGFloat corner) {
    constexpr double Step = 3;
    corner = std::min(corner, std::min(rect.size.width, rect.size.height) / 2);
    std::vector<CGPoint> points;
    const auto line = [&](CGPoint a, CGPoint b) {
        const int steps = std::max(1, static_cast<int>(Length(a, b) / Step));
        for (int i = 0; i < steps; ++i) {
            const double t = static_cast<double>(i) / steps;
            points.push_back(CGPointMake(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t));
        }
    };
    const auto arc = [&](CGPoint center, double from) {
        const int steps = std::max(1, static_cast<int>(corner * M_PI_2 / Step));
        for (int i = 0; i < steps; ++i) {
            const double angle = from + M_PI_2 * i / steps;
            points.push_back(CGPointMake(center.x + corner * std::cos(angle),
                                         center.y + corner * std::sin(angle)));
        }
    };
    const CGFloat left = CGRectGetMinX(rect), right = CGRectGetMaxX(rect);
    const CGFloat top = CGRectGetMinY(rect), bottom = CGRectGetMaxY(rect);
    line({left + corner, top}, {right - corner, top});
    arc({right - corner, top + corner}, -M_PI_2);
    line({right, top + corner}, {right, bottom - corner});
    arc({right - corner, bottom - corner}, 0);
    line({right - corner, bottom}, {left + corner, bottom});
    arc({left + corner, bottom - corner}, M_PI_2);
    line({left, bottom - corner}, {left, top + corner});
    arc({left + corner, top + corner}, M_PI);
    return points;
}

/// Moves the dashes by one dash and gap at a time, forever.
void RunDashes(CAShapeLayer* layer, CGFloat distance, bool backwards, NSTimeInterval duration) {
    if (UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    CABasicAnimation* const run = [CABasicAnimation animationWithKeyPath:@"lineDashPhase"];
    run.fromValue = @0;
    run.toValue = @(backwards ? distance : -distance);
    run.duration = duration;
    run.repeatCount = HUGE_VALF;
    run.removedOnCompletion = NO; // Leaving the app would end it.
    [layer addAnimation:run forKey:@"run"];
}

} // Anonymous namespace

CGFloat DesignScale(CGSize size) {
    constexpr CGFloat Width = 440, Height = 956;
    const CGFloat across = size.width / Width;
    const bool phone = size.width < size.height * 0.6;
    return std::clamp<CGFloat>(phone ? across : std::min(across, size.height / Height), 0.8, 1.6);
}

bool OnPad() {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

UIInterfaceOrientationMask Upright() {
    return UIInterfaceOrientationMaskPortrait |
           (OnPad() ? UIInterfaceOrientationMaskPortraitUpsideDown : 0);
}

UIColor* CreamColor() {
    return Rgb(0xfbff8b);
}

UIColor* AmberColor() {
    return Rgb(0xfdbe00);
}

UIColor* GoldColor() {
    return Rgb(0xb19338, 0.7);
}

UIColor* BrownColor() {
    return Rgb(0x3a3018, 0.7);
}

UIColor* PanelColor() {
    return Rgb(0x272010, 0.59);
}

UIColor* NightColor() {
    return Rgb(0x0a0802);
}

UIFont* LookFont(CGFloat size, LookWeight weight) {
    switch (weight) {
    case LookSemiBold:
        return Scaled(@"Cabin-SemiBold", size, UIFontWeightSemibold);
    case LookMedium:
        return Scaled(@"Cabin-Medium", size, UIFontWeightMedium);
    default:
        return Scaled(@"Cabin-Regular", size, UIFontWeightRegular);
    }
}

UIFont* CardFont(CGFloat size) {
    // The card has a fixed size, so its text does too. The letters are drawn wider than they are.
    UIFontDescriptor* const descriptor = [UIFontDescriptor fontDescriptorWithFontAttributes:@{
        UIFontDescriptorNameAttribute : @"Ignotum-Regular",
        UIFontDescriptorMatrixAttribute :
            [NSValue valueWithCGAffineTransform:CGAffineTransformMakeScale(1.65, 1)],
    }];
    return [UIFont fontWithDescriptor:descriptor size:size];
}

UIImage* LookImage(NSString* name) {
    return [[UIImage imageNamed:name] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

UILabel* MakeLabel(NSString* text, CGFloat size, LookWeight weight, UIColor* color) {
    UILabel* const label = [[UILabel alloc] init];
    label.text = text;
    label.font = LookFont(size, weight);
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}

// Buttons ----------------------------------------------------------------------------------------

@implementation LookButton {
    CGFloat _size;
}

- (instancetype)initWithTitle:(NSString*)title
                         main:(bool)main
                         size:(CGFloat)size
                       tapped:(void (^)(void))tapped {
    self = [super initWithFrame:CGRectZero];
    _text = [title copy];
    _textColor = CreamColor();
    _size = size;
    self.backgroundColor = main ? GoldColor() : BrownColor();
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.titleLabel.minimumScaleFactor = 0.6;
    [self showTitle];
    _sound = main ? SoundConfirm : SoundTap;
    __weak LookButton* const weak_self = self;
    void (^const action)(void) = [tapped copy];
    [self addAction:[UIAction actionWithHandler:^(UIAction*) {
            PlaySound(weak_self.sound);
            action();
          }]
        forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)setDetail:(NSString*)detail {
    _detail = [detail copy];
    [self showTitle];
}

- (void)setText:(NSString*)text {
    _text = [text copy];
    [self showTitle];
}

- (void)setTextColor:(UIColor*)color {
    _textColor = color;
    [self showTitle];
}

- (void)showTitle {
    NSMutableAttributedString* const text = [[NSMutableAttributedString alloc]
        initWithString:_text
            attributes:@{
                NSFontAttributeName : LookFont(_size, LookRegular),
                NSForegroundColorAttributeName : _textColor,
            }];
    if (_detail.length) {
        [text appendAttributedString:[[NSAttributedString alloc]
                                         initWithString:[@"\n" stringByAppendingString:_detail]
                                             attributes:@{
                                                 NSFontAttributeName : LookFont(11, LookMedium),
                                                 NSForegroundColorAttributeName : AmberColor(),
                                             }]];
    }
    [self setAttributedTitle:text forState:UIControlStateNormal];
    self.accessibilityLabel = _text;
    self.accessibilityValue = _detail;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.height / 2;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:highlighted ? 0.08 : 0.35
                          delay:0
         usingSpringWithDamping:highlighted ? 1 : 0.45
          initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                       self.transform = highlighted ? CGAffineTransformMakeScale(0.94, 0.94)
                                                    : CGAffineTransformIdentity;
                     }
                     completion:nil];
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1 : 0.4;
}

@end

// Dashed lines -----------------------------------------------------------------------------------

namespace {

/// Three versions of a line through these points, each a little different. Shown in turns, they
/// look alive. With dashes, every dash is a piece of its own.
NSArray* UnsteadyPaths(const CGPoint* points, size_t count, bool closed, CGFloat strength,
                       CGFloat dash, CGFloat gap) {
    NSMutableArray* const paths = [NSMutableArray array];
    for (int version = 0; version < 3; ++version) {
        // Two waves of random height along the line, so neighbors move together
        const double phase_a = Any(0, 2 * M_PI), phase_b = Any(0, 2 * M_PI);
        const double turns = 2 * M_PI / static_cast<double>(std::max<size_t>(count, 1));
        const double waves_a = std::round(static_cast<double>(count) / 11);
        const double waves_b = std::round(static_cast<double>(count) / 5);
        std::vector<CGPoint> moved(points, points + count);
        for (size_t i = 0; i < count; ++i) {
            const double at = static_cast<double>(i) * turns;
            moved[i].x += strength * std::sin(at * waves_a + phase_a);
            moved[i].y += strength * std::sin(at * waves_b + phase_b);
        }
        const CGMutablePathRef path = CGPathCreateMutable();
        if (dash <= 0) {
            for (size_t i = 0; i < count; ++i) {
                if (i == 0) {
                    CGPathMoveToPoint(path, nullptr, moved[i].x, moved[i].y);
                } else {
                    CGPathAddLineToPoint(path, nullptr, moved[i].x, moved[i].y);
                }
            }
            if (closed) {
                CGPathCloseSubpath(path);
            }
        } else {
            // The dashes are measured on the line as it was, so they stay in place.
            double along = 0;
            bool drawing = false;
            for (size_t i = 0; i < count; ++i) {
                const bool in_dash = std::fmod(along, dash + gap) < dash;
                if (in_dash && drawing) {
                    CGPathAddLineToPoint(path, nullptr, moved[i].x, moved[i].y);
                } else if (in_dash) {
                    CGPathMoveToPoint(path, nullptr, moved[i].x, moved[i].y);
                }
                drawing = in_dash;
                if (i + 1 < count) {
                    along += Length(points[i], points[i + 1]);
                }
            }
        }
        [paths addObject:(__bridge_transfer id)path];
    }
    return paths;
}

/// Shows the paths in turns, forever.
void ShowInTurns(CAShapeLayer* layer, NSArray* paths) {
    layer.path = (__bridge CGPathRef)paths.firstObject;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    CAKeyframeAnimation* const turns = [CAKeyframeAnimation animationWithKeyPath:@"path"];
    turns.values = paths;
    turns.calculationMode = kCAAnimationDiscrete;
    turns.duration = 0.42;
    turns.repeatCount = HUGE_VALF;
    turns.removedOnCompletion = NO;
    [layer addAnimation:turns forKey:@"turns"];
}

} // Anonymous namespace

@implementation DashedRing {
    CGSize _drawn;
}

+ (Class)layerClass {
    return CAShapeLayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.userInteractionEnabled = NO;
    _corner = 14;
    _lineWidth = 1.3;
    _color = AmberColor();
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (CGSizeEqualToSize(_drawn, self.bounds.size) || CGRectIsEmpty(self.bounds)) {
        return;
    }
    _drawn = self.bounds.size;
    CAShapeLayer* const layer = static_cast<CAShapeLayer*>(self.layer);
    layer.fillColor = nil;
    layer.strokeColor = _color.CGColor;
    layer.lineWidth = _lineWidth;
    const std::vector<CGPoint> points =
        PointsAround(CGRectInset(self.bounds, _lineWidth, _lineWidth), _corner);
    double around = 0;
    for (size_t i = 0; i < points.size(); ++i) {
        around += Length(points[i], points[(i + 1) % points.size()]);
    }
    // Dashes four times as long as they're thick, a number of them that fits
    const double pair = around / std::max(1.0, std::round(around / (_lineWidth * 6)));
    layer.lineDashPattern = @[ @(pair * 2 / 3), @(pair / 3) ];
    ShowInTurns(layer, UnsteadyPaths(points.data(), points.size(), true, 0.35, 0, 0));
    RunDashes(layer, pair, false, 0.7);
}

@end

@implementation DashedLine {
    CGSize _drawn;
}

+ (Class)layerClass {
    return CAShapeLayer.class;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (CGSizeEqualToSize(_drawn, self.bounds.size) || CGRectIsEmpty(self.bounds)) {
        return;
    }
    _drawn = self.bounds.size;
    CAShapeLayer* const layer = static_cast<CAShapeLayer*>(self.layer);
    layer.strokeColor = _color.CGColor;
    layer.lineWidth = _lineWidth;
    const CGFloat pair = _lineWidth * 6;
    layer.lineDashPattern = @[ @(pair * 2 / 3), @(pair / 3) ];
    const CGFloat middle = CGRectGetMidY(self.bounds);
    UIBezierPath* const path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(-pair, middle)];
    [path addLineToPoint:CGPointMake(self.bounds.size.width + pair, middle)];
    layer.path = path.CGPath;
    RunDashes(layer, pair, !_toTheRight, 0.6);
}

@end

// The background ---------------------------------------------------------------------------------

namespace {

constexpr int TileColumns = 10; ///< Even, so the cells fit together at the edges
constexpr int TileRows = 8;
constexpr CGFloat ColumnWidth = 88.0 / 3;
constexpr CGFloat RowHeight = 33;
constexpr CGFloat TileWidth = TileColumns * ColumnWidth;
constexpr CGFloat TileHeight = TileRows * RowHeight;

UIImage* HoneycombTile() {
    static UIImage* const tile = [] {
        UIGraphicsImageRendererFormat* const format =
            [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = YES;
        format.scale = 3;
        UIGraphicsImageRenderer* const renderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(TileWidth, TileHeight)
                                                   format:format];
        return [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
          [Rgb(0x201d00) setFill];
          [context fillRect:CGRectMake(0, 0, TileWidth, TileHeight)];
          std::mt19937 random{7}; // The same cells every time
          std::uniform_real_distribution<double> any{-1, 1};
          constexpr CGFloat Inside = 0.868; // The rest is the line between the cells.
          const CGFloat half_width = ColumnWidth / 1.5 * Inside;
          const CGFloat half_height = RowHeight / 2 * Inside;
          for (int column = 0; column < TileColumns; ++column) {
              for (int row = 0; row < TileRows; ++row) {
                  const double shade = any(random), warmth = any(random);
                  [[UIColor colorWithRed:(28 + shade * 4 + warmth * 3) / 255
                                   green:(23 + shade * 4 - warmth * 1.5) / 255
                                    blue:(1 + shade) / 255
                                   alpha:1] setFill];
                  // Cells at an edge are also drawn at the opposite one.
                  for (int x = 0; x <= 1; ++x) {
                      for (int y = 0; y <= 1; ++y) {
                          const CGPoint c =
                              CGPointMake(column * ColumnWidth + x * TileWidth,
                                          (row + (column % 2) * 0.5) * RowHeight + y * TileHeight);
                          UIBezierPath* const cell = [UIBezierPath bezierPath];
                          [cell moveToPoint:CGPointMake(c.x - half_width, c.y)];
                          [cell addLineToPoint:CGPointMake(c.x - half_width / 2,
                                                               c.y - half_height)];
                          [cell addLineToPoint:CGPointMake(c.x + half_width / 2,
                                                               c.y - half_height)];
                          [cell addLineToPoint:CGPointMake(c.x + half_width, c.y)];
                          [cell addLineToPoint:CGPointMake(c.x + half_width / 2,
                                                               c.y + half_height)];
                          [cell addLineToPoint:CGPointMake(c.x - half_width / 2,
                                                               c.y + half_height)];
                          [cell closePath];
                          [cell fill];
                      }
                  }
              }
          }
        }];
    }();
    return tile;
}

/// A way across the screen in random arcs, from outside to outside
std::vector<CGPoint> BeeFlight(CGSize size) {
    constexpr double Step = 3;
    constexpr double Outside = 40;
    std::vector<CGPoint> points;
    CGPoint at;
    double heading;
    if (Any(0, 1) < 0.5) {
        const bool left = Any(0, 1) < 0.5;
        at = CGPointMake(left ? -Outside : size.width + Outside, Any(0.15, 0.85) * size.height);
        heading = (left ? 0 : M_PI) + Any(-0.6, 0.6);
    } else {
        const bool top = Any(0, 1) < 0.5;
        at = CGPointMake(Any(0.15, 0.85) * size.width, top ? -Outside : size.height + Outside);
        heading = (top ? M_PI_2 : -M_PI_2) + Any(-0.6, 0.6);
    }
    double turn = 0, wanted = 0, until = 0, flown = 0;
    const double longest = Any(1.2, 2.2) * size.height;
    while (true) {
        points.push_back(at);
        const bool outside = at.x < -Outside || at.y < -Outside || at.x > size.width + Outside ||
                             at.y > size.height + Outside;
        if ((flown > 200 && outside) || flown > longest * 3) {
            return points;
        }
        if (flown >= until) {
            // Wide arcs mostly, now and then a loop. In the end, it leaves.
            const double side = Any(0, 1) < 0.5 ? -1 : 1;
            const bool loop = Any(0, 1) < 0.25;
            wanted = flown > longest ? 0 : side / (loop ? Any(35, 60) : Any(110, 300));
            until = flown + (loop ? 2 * M_PI / std::abs(wanted) : Any(120, 320));
        }
        turn += (wanted - turn) * 0.08;
        heading += turn * Step;
        at.x += std::cos(heading) * Step;
        at.y += std::sin(heading) * Step;
        flown += Step;
    }
}

CALayer* MakeBee() {
    constexpr CGFloat Size = 70;
    CALayer* const bee = [CALayer layer];
    bee.bounds = CGRectMake(0, 0, Size, Size);
    // Flying to the right; the drawing looks up.
    CALayer* const body = [CALayer layer];
    body.frame = bee.bounds;
    body.contents = (__bridge id)[UIImage imageNamed:@"bee_body"].CGImage;
    CALayer* const turned = [CALayer layer];
    turned.frame = bee.bounds;
    [turned addSublayer:body];
    for (NSString* name in @[ @"bee_wing_left", @"bee_wing_right" ]) {
        CALayer* const wing = [CALayer layer];
        wing.contents = (__bridge id)[UIImage imageNamed:name].CGImage;
        wing.anchorPoint = CGPointMake(0.5, 0.42);
        wing.frame = bee.bounds;
        CABasicAnimation* const flap =
            [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        const double side = [name hasSuffix:@"left"] ? 1 : -1;
        flap.fromValue = @(-0.12 * side);
        flap.toValue = @(0.3 * side);
        flap.duration = 0.05;
        flap.autoreverses = YES;
        flap.repeatCount = HUGE_VALF;
        flap.removedOnCompletion = NO;
        [wing addAnimation:flap forKey:@"flap"];
        [turned addSublayer:wing];
    }
    turned.transform = CATransform3DMakeRotation(M_PI_2, 0, 0, 1);
    [bee addSublayer:turned];
    return bee;
}

} // Anonymous namespace

@implementation HoneycombBackground {
    CALayer* _comb;
    CALayer* _bees;
    CGSize _drawn;
    NSTimer* _next; // Until the next bee comes
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.userInteractionEnabled = NO;
    self.clipsToBounds = YES;
    self.backgroundColor = Rgb(0x1c1700);
    _comb = [CALayer layer];
    _comb.anchorPoint = CGPointZero;
    _bees = [CALayer layer];
    [self.layer addSublayer:_comb];
    [self.layer addSublayer:_bees];
    return self;
}

- (void)dealloc {
    [_next invalidate];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGSize size = self.bounds.size;
    if (CGSizeEqualToSize(_drawn, size)) {
        return;
    }
    _drawn = size;
    _bees.frame = self.bounds;
    _comb.sublayers = nil;
    const id tile = (__bridge id)HoneycombTile().CGImage;
    for (CGFloat x = 0; x < size.width + TileWidth; x += TileWidth) {
        for (CGFloat y = 0; y < size.height + TileHeight; y += TileHeight) {
            CALayer* const piece = [CALayer layer];
            piece.frame = CGRectMake(x, y, TileWidth, TileHeight);
            piece.contents = tile;
            piece.contentsScale = 3;
            piece.opaque = YES;
            [_comb addSublayer:piece];
        }
    }
    if (UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    CABasicAnimation* const drift = [CABasicAnimation animationWithKeyPath:@"position"];
    drift.fromValue = @(CGPointZero);
    drift.toValue = @(CGPointMake(-TileWidth, -TileHeight));
    drift.duration = 48;
    drift.repeatCount = HUGE_VALF;
    drift.removedOnCompletion = NO;
    [_comb addAnimation:drift forKey:@"drift"];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_next invalidate];
    _next = nil;
    if (self.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [self waitForBee:Any(1, 4)];
    } else {
        _bees.sublayers = nil;
    }
}

- (void)waitForBee:(NSTimeInterval)seconds {
    __weak HoneycombBackground* const weak_self = self;
    _next = [NSTimer scheduledTimerWithTimeInterval:seconds
                                            repeats:NO
                                              block:^(NSTimer*) {
                                                [weak_self sendBee];
                                              }];
}

- (void)sendBee {
    [self waitForBee:Any(6, 14)];
    if (_bees.sublayers.count >= 4 || CGRectIsEmpty(self.bounds)) { // Two bees and their trails
        return;
    }
    const std::vector<CGPoint> points = BeeFlight(self.bounds.size);
    const CGFloat width = 3.4;
    constexpr double Speed = 85;
    const double duration = static_cast<double>(points.size()) * 3 / Speed;
    constexpr double TrailStays = 3.5;

    CAShapeLayer* const trail = [CAShapeLayer layer];
    trail.fillColor = nil;
    trail.strokeColor = Rgb(0xffa200).CGColor;
    trail.lineWidth = width;
    trail.lineCap = kCALineCapRound;
    ShowInTurns(trail,
                UnsteadyPaths(points.data(), points.size(), false, 0.6, width * 4, width * 2));

    const CGMutablePathRef way = CGPathCreateMutable();
    CGPathAddLines(way, nullptr, points.data(), points.size());
    CALayer* const bee = MakeBee();
    CAKeyframeAnimation* const fly = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    fly.path = way;
    fly.calculationMode = kCAAnimationPaced;
    fly.rotationMode = kCAAnimationRotateAuto;
    fly.duration = duration;
    fly.fillMode = kCAFillModeForwards;
    fly.removedOnCompletion = NO;
    CGPathRelease(way);

    trail.strokeStart = 0;
    trail.strokeEnd = 0;
    CABasicAnimation* const grow = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    grow.fromValue = @0;
    grow.toValue = @1;
    grow.beginTime = 25 / Speed; // Behind the bee
    grow.duration = duration;
    grow.fillMode = kCAFillModeForwards;
    CABasicAnimation* const vanish = [CABasicAnimation animationWithKeyPath:@"strokeStart"];
    vanish.fromValue = @0;
    vanish.toValue = @1;
    vanish.beginTime = TrailStays;
    vanish.duration = duration;
    vanish.fillMode = kCAFillModeForwards;
    CAAnimationGroup* const both = [CAAnimationGroup animation];
    both.animations = @[ grow, vanish ];
    both.duration = duration + TrailStays;
    both.removedOnCompletion = NO;

    [_bees addSublayer:trail];
    [_bees addSublayer:bee];
    bee.position = points.back();
    [bee addAnimation:fly forKey:@"fly"];
    [trail addAnimation:both forKey:@"trail"];
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      static_cast<int64_t>((duration + TrailStays) * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
          [bee removeFromSuperlayer];
          [trail removeFromSuperlayer];
        });
}

@end

@implementation BottomFade

+ (Class)layerClass {
    return CAGradientLayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.userInteractionEnabled = NO;
    CAGradientLayer* const layer = static_cast<CAGradientLayer*>(self.layer);
    NSMutableArray* const colors = [NSMutableArray array];
    for (NSNumber* strength in @[ @0, @0, @0.17, @0.28, @0.5, @0.78, @0.89, @0.94, @1 ]) {
        [colors addObject:(id)[NightColor() colorWithAlphaComponent:strength.doubleValue].CGColor];
    }
    layer.colors = colors;
    layer.locations = @[ @0, @0.456, @0.62, @0.66, @0.745, @0.831, @0.869, @0.913, @0.956 ];
    return self;
}

@end

// Lists -------------------------------------------------------------------------------------------

void DressTable(UITableView* table) {
    UIView* const behind = [[UIView alloc] init];
    for (UIView* view in @[ [[HoneycombBackground alloc] init], [[BottomFade alloc] init] ]) {
        view.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [behind addSubview:view];
    }
    table.backgroundView = behind;
    table.separatorColor = [CreamColor() colorWithAlphaComponent:0.12];
}

void DressCell(UITableViewCell* cell) {
    UIBackgroundConfiguration* const background =
        [UIBackgroundConfiguration listGroupedCellConfiguration];
    background.backgroundColor = Rgb(0x272010, 0.85);
    cell.backgroundConfiguration = background;
    UIColor* const color = cell.textLabel.textColor;
    if (![color isEqual:UIColor.systemRedColor] && ![color isEqual:UIColor.secondaryLabelColor]) {
        cell.textLabel.textColor = CreamColor();
    }
    if (cell.textLabel.text.length) {
        cell.textLabel.font = LookFont(17, LookMedium);
    }
    if (cell.detailTextLabel.text.length) {
        cell.detailTextLabel.font = LookFont(16, LookRegular);
        cell.detailTextLabel.textColor = AmberColor();
    }
    if ([cell.accessoryView isKindOfClass:UISwitch.class]) {
        static_cast<UISwitch*>(cell.accessoryView).onTintColor = Rgb(0xb19338);
    }
}

void DressHeader(UIView* view) {
    if ([view isKindOfClass:UITableViewHeaderFooterView.class]) {
        UILabel* const label = static_cast<UITableViewHeaderFooterView*>(view).textLabel;
        label.font = LookFont(14, LookMedium);
        label.textColor = [AmberColor() colorWithAlphaComponent:0.8];
    }
}

void DressBar(UINavigationBar* bar) {
    UINavigationBarAppearance* const appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithTransparentBackground];
    appearance.titleTextAttributes = @{
        NSFontAttributeName : LookFont(19, LookSemiBold),
        NSForegroundColorAttributeName : CreamColor(),
    };
    bar.standardAppearance = appearance;
    bar.compactAppearance = appearance;
    bar.scrollEdgeAppearance = appearance;
    bar.tintColor = AmberColor();
}

void AskBeforeLeaving(UIViewController* page, bool (^changed)(void)) {
    __weak UIViewController* const weak_page = page;
    page.navigationItem.backAction = [UIAction actionWithHandler:^(UIAction*) {
      UIViewController* const left = weak_page;
      if (!changed()) {
          [left.navigationController popViewControllerAnimated:YES];
          return;
      }
      UIAlertController* const alert =
          [UIAlertController alertControllerWithTitle:nil
                                              message:@"Leave without saving?"
                                       preferredStyle:UIAlertControllerStyleAlert];
      [alert addAction:[UIAlertAction
                           actionWithTitle:@"Leave"
                                     style:UIAlertActionStyleDestructive
                                   handler:^(UIAlertAction*) {
                                     [weak_page.navigationController
                                         popViewControllerAnimated:YES];
                                   }]];
      [alert addAction:[UIAlertAction actionWithTitle:@"Not Yet"
                                                style:UIAlertActionStyleCancel
                                              handler:nil]];
      [left presentViewController:alert animated:YES completion:nil];
    }];
}

void SetSwipesBack(UIViewController* page, bool on) {
    page.navigationController.interactivePopGestureRecognizer.enabled = on;
    page.navigationController.interactiveContentPopGestureRecognizer.enabled = on;
}

// Painting ---------------------------------------------------------------------------------------

void PaintIn(UIView* view, NSTimeInterval delay, NSTimeInterval duration, void (^done)(void)) {
    [view.superview layoutIfNeeded];
    view.hidden = NO;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        view.alpha = 0;
        [UIView animateWithDuration:duration
            delay:delay
            options:0
            animations:^{
              view.alpha = 1;
            }
            completion:^(BOOL) {
              if (done) {
                  done();
              }
            }];
        return;
    }
    // A few strokes of a wide brush, one below the other, each a little later than the one above
    constexpr int Strokes = 5;
    const CGRect bounds = CGRectInset(view.bounds, -8, -8);
    const CGFloat height = bounds.size.height / Strokes;
    CALayer* const mask = [CALayer layer];
    mask.frame = view.bounds;
    for (int i = 0; i < Strokes; ++i) {
        CAShapeLayer* const stroke = [CAShapeLayer layer];
        UIBezierPath* const path = [UIBezierPath bezierPath];
        const CGFloat y = CGRectGetMinY(bounds) + height * (i + 0.5);
        const CGFloat bend = Any(-0.35, 0.35) * height;
        [path moveToPoint:CGPointMake(CGRectGetMinX(bounds) - height, y + bend)];
        [path addCurveToPoint:CGPointMake(CGRectGetMaxX(bounds) + height, y - bend)
                controlPoint1:CGPointMake(bounds.size.width * 0.33, y - bend)
                controlPoint2:CGPointMake(bounds.size.width * 0.66, y + bend)];
        stroke.path = path.CGPath;
        stroke.fillColor = nil;
        stroke.strokeColor = UIColor.blackColor.CGColor;
        stroke.lineWidth = height * 1.9;
        stroke.lineCap = kCALineCapRound;
        stroke.strokeEnd = 1;
        CABasicAnimation* const paint = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
        paint.fromValue = @0;
        paint.toValue = @1;
        const double late = duration * 0.4 * Any(0, 1);
        paint.beginTime = CACurrentMediaTime() + delay + late;
        paint.duration = duration - late;
        paint.fillMode = kCAFillModeBackwards;
        paint.timingFunction =
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [stroke addAnimation:paint forKey:@"paint"];
        [mask addSublayer:stroke];
    }
    view.layer.mask = mask;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 static_cast<int64_t>((delay + duration) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     if (view.layer.mask == mask) {
                         view.layer.mask = nil;
                     }
                     if (done) {
                         done();
                     }
                   });
}
