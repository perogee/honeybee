// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <vector>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import "honeybee/ios/mii_maker.h"

using Honeybee::MiiLook;
using Honeybee::MiiPart;
using Honeybee::MiiSetting;

namespace {

NSString* const WelcomeKey = @"WelcomeShown";

/// The app's color. Views that aren't on the screen yet don't have it as their tint.
UIColor* Honey() {
    return [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:1];
}

constexpr int SkinColors[][3] = {{255, 211, 173}, {255, 182, 107}, {222, 121, 66},
                                 {255, 170, 140}, {173, 81, 41},   {99, 44, 24}};
constexpr int HairColors[][3] = {{30, 26, 24},   {64, 32, 16},   {92, 24, 10},   {124, 58, 20},
                                 {120, 120, 128}, {78, 62, 16}, {136, 88, 24}, {208, 160, 74}};
constexpr int EyeColors[][3] = {{0, 0, 0},     {108, 112, 112}, {102, 60, 44},
                                {96, 94, 48},  {70, 84, 168},   {56, 112, 88}};
constexpr int MouthColors[][3] = {
    {216, 82, 8}, {240, 12, 8}, {245, 72, 72}, {240, 154, 116}, {140, 80, 64}};
constexpr int GlassesColors[][3] = {{0, 0, 0},    {96, 56, 16}, {168, 16, 8},
                                    {16, 40, 168}, {160, 120, 0}, {120, 120, 112}};
constexpr int FavoriteColors[][3] = {{210, 30, 20}, {255, 110, 25}, {255, 216, 32}, {120, 210, 32},
                                     {0, 120, 48},  {10, 72, 180},  {60, 170, 222}, {245, 90, 125},
                                     {115, 40, 173}, {72, 56, 24},  {224, 224, 224}, {24, 24, 20}};

struct Palette {
    const int (*colors)[3];
    int count;
};

template <std::size_t N>
constexpr Palette PaletteFrom(const int (&colors)[N][3]) {
    return {colors, static_cast<int>(N)};
}

Palette PaletteOf(int MiiLook::*value) {
    if (value == &MiiLook::skin_color) {
        return PaletteFrom(SkinColors);
    }
    if (value == &MiiLook::eye_color) {
        return PaletteFrom(EyeColors);
    }
    if (value == &MiiLook::mouth_color) {
        return PaletteFrom(MouthColors);
    }
    if (value == &MiiLook::glasses_color) {
        return PaletteFrom(GlassesColors);
    }
    if (value == &MiiLook::favorite_color) {
        return PaletteFrom(FavoriteColors);
    }
    return PaletteFrom(HairColors);
}

UIColor* ColorIn(Palette palette, int index, CGFloat darker = 1) {
    const int* const rgb = palette.colors[std::clamp(index, 0, palette.count - 1)];
    return [UIColor colorWithRed:rgb[0] / 255.0 * darker
                           green:rgb[1] / 255.0 * darker
                            blue:rgb[2] / 255.0 * darker
                           alpha:1];
}

constexpr CGFloat Degrees = M_PI / 180;

UIBezierPath* Ellipse(CGFloat x, CGFloat y, CGFloat rx, CGFloat ry) {
    return [UIBezierPath bezierPathWithOvalInRect:CGRectMake(x - rx, y - ry, 2 * rx, 2 * ry)];
}

/// Draws `draw` around a point, turned, and mirrored for the left side.
void DrawAt(CGFloat x, CGFloat y, CGFloat turn, bool mirrored, void (^draw)(void)) {
    CGContextRef const context = UIGraphicsGetCurrentContext();
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, x, y);
    if (mirrored) {
        CGContextScaleCTM(context, -1, 1);
    }
    CGContextRotateCTM(context, turn);
    draw();
    CGContextRestoreGState(context);
}

/// A shape's bottom edge, from right to left
std::vector<CGPoint> FringeOf(int family, CGFloat w, CGFloat top) {
    switch (family) {
    case 0: // Straight bangs
        return {{50 + w + 2, top + 18}, {50 - w - 2, top + 18}};
    case 1: // Parted
        return {{50 + w + 2, top + 22}, {50 + 4, top + 12}, {50 - w - 2, top + 16}};
    case 2: // Spiky
        return {{50 + w + 2, top + 20}, {50 + w * 0.6, top + 14}, {50 + w * 0.3, top + 21},
                {50, top + 13},         {50 - w * 0.3, top + 21}, {50 - w * 0.6, top + 14},
                {50 - w - 2, top + 20}};
    case 3: // Swept back
        return {{50 + w + 2, top + 22}, {50, top + 8}, {50 - w - 2, top + 22}};
    default: // Short
        return {{50 + w + 2, top + 12}, {50 - w - 2, top + 12}};
    }
}

} // namespace

// ---------------------------------------------------------------------------------------------

@implementation MiiFaceView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = UIColor.clearColor;
    self.contentMode = UIViewContentModeRedraw;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Mii";
    return self;
}

- (void)setLook:(Honeybee::MiiLook)look {
    _look = look;
    [self setNeedsDisplay];
}

// In a square of 100 by 100.
- (void)drawRect:(CGRect)rect {
    CGContextRef const context = UIGraphicsGetCurrentContext();
    const CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    CGContextTranslateCTM(context, (self.bounds.size.width - side) / 2,
                          (self.bounds.size.height - side) / 2);
    CGContextScaleCTM(context, side / 100, side / 100);
    const MiiLook m = _look;

    const CGFloat tall = (m.height - 64) / 64.0;
    const CGFloat wide = (m.width - 64) / 64.0;
    const CGFloat hy = 46 - tall * 3; // Taller ones stand higher.
    UIColor* const skin = ColorIn(PaletteFrom(SkinColors), m.skin_color);
    UIColor* const shade = ColorIn(PaletteFrom(SkinColors), m.skin_color, 0.75);
    UIColor* const hair = ColorIn(PaletteFrom(HairColors), m.hair_color);

    // Body
    const CGFloat body = 22 + wide * 7;
    UIBezierPath* const shirt = [UIBezierPath bezierPath];
    [shirt moveToPoint:CGPointMake(50 - body, 100)];
    [shirt addCurveToPoint:CGPointMake(50, hy + 34)
             controlPoint1:CGPointMake(50 - body, hy + 40)
             controlPoint2:CGPointMake(50 - body * 0.5, hy + 34)];
    [shirt addCurveToPoint:CGPointMake(50 + body, 100)
             controlPoint1:CGPointMake(50 + body * 0.5, hy + 34)
             controlPoint2:CGPointMake(50 + body, hy + 40)];
    [shirt closePath];
    [ColorIn(PaletteFrom(FavoriteColors), m.favorite_color) setFill];
    [shirt fill];
    [skin setFill];
    [[UIBezierPath bezierPathWithRect:CGRectMake(45, hy + 22, 10, 13)] fill];

    // Head
    const CGFloat w = 24 + (m.face_type % 4) * 1.2;
    const CGFloat chin = 27 + (m.face_type / 4) * 2.5;
    const CGFloat round = 0.35 + (m.face_type % 3) * 0.2;
    const int family = m.hair_style % 5;
    const int length = m.hair_style / 33;
    if (length >= 2) { // Long hair behind the head
        [hair setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(50 - w - 4, hy - 20, 2 * w + 8,
                                                            24 + length * 9)
                                    cornerRadius:8] fill];
    }
    [skin setFill];
    [Ellipse(50 - w, hy + 2, 3.5, 6) fill];
    [Ellipse(50 + w, hy + 2, 3.5, 6) fill];
    UIBezierPath* const head = [UIBezierPath bezierPath];
    [head moveToPoint:CGPointMake(50 - w, hy)];
    [head addCurveToPoint:CGPointMake(50, hy - 27)
            controlPoint1:CGPointMake(50 - w, hy - 15)
            controlPoint2:CGPointMake(50 - w * 0.55, hy - 27)];
    [head addCurveToPoint:CGPointMake(50 + w, hy)
            controlPoint1:CGPointMake(50 + w * 0.55, hy - 27)
            controlPoint2:CGPointMake(50 + w, hy - 15)];
    [head addCurveToPoint:CGPointMake(50, hy + chin)
            controlPoint1:CGPointMake(50 + w, hy + chin * round)
            controlPoint2:CGPointMake(50 + w * round, hy + chin)];
    [head addCurveToPoint:CGPointMake(50 - w, hy)
            controlPoint1:CGPointMake(50 - w * round, hy + chin)
            controlPoint2:CGPointMake(50 - w, hy + chin * round)];
    [head closePath];
    [head fill];

    const CGFloat ey = hy - 6 + (m.eye_y - 12) * 1.0;
    const CGFloat my = hy + 13 + (m.mouth_y - 13) * 0.8;
    const CGFloat ny = hy + 3 + (m.nose_y - 9) * 0.8;

    if (m.makeup > 0) {
        [[UIColor colorWithRed:1 green:0.45 blue:0.5 alpha:0.35] setFill];
        [Ellipse(50 - w + 7, hy + 8, 4, 2.5) fill];
        [Ellipse(50 + w - 7, hy + 8, 4, 2.5) fill];
    }
    if (m.wrinkles > 0) {
        [shade setStroke];
        for (const CGFloat side : {-1.0, 1.0}) {
            UIBezierPath* const line = [UIBezierPath bezierPath];
            [line moveToPoint:CGPointMake(50 + side * 8, ey + 6)];
            [line addQuadCurveToPoint:CGPointMake(50 + side * 14, ey + 6)
                         controlPoint:CGPointMake(50 + side * 11, ey + 7.5)];
            line.lineWidth = 0.6;
            [line stroke];
        }
    }

    // Beard, below the mouth
    if (m.beard_type > 0) {
        CGContextSaveGState(context);
        [head addClip];
        UIColor* const beard = ColorIn(PaletteFrom(HairColors), m.beard_color);
        [[beard colorWithAlphaComponent:m.beard_type == 4 ? 0.35 : 1] setFill];
        const CGFloat from = m.beard_type == 1 ? my + 3 : my - 4;
        const CGFloat half = m.beard_type == 2 ? 7 : w + 2;
        [[UIBezierPath bezierPathWithRect:CGRectMake(50 - half, from, 2 * half, 40)] fill];
        if (m.beard_type == 5) {
            [[UIBezierPath bezierPathWithRect:CGRectMake(50 - w - 2, hy - 4, 5, 30)] fill];
            [[UIBezierPath bezierPathWithRect:CGRectMake(50 + w - 3, hy - 4, 5, 30)] fill];
        }
        CGContextRestoreGState(context);
    }

    // Hair in front
    CGContextSaveGState(context);
    if (m.hair_flip) {
        CGContextTranslateCTM(context, 100, 0);
        CGContextScaleCTM(context, -1, 1);
    }
    const CGFloat top = hy - 30;
    const CGFloat sides = family == 4 ? -6 : length * 4.0;
    UIBezierPath* const cap = [UIBezierPath bezierPath];
    [cap moveToPoint:CGPointMake(50 - w - 2, hy + sides)];
    [cap addCurveToPoint:CGPointMake(50, top)
           controlPoint1:CGPointMake(50 - w - 3, top + 10)
           controlPoint2:CGPointMake(50 - w * 0.6, top)];
    [cap addCurveToPoint:CGPointMake(50 + w + 2, hy + sides)
           controlPoint1:CGPointMake(50 + w * 0.6, top)
           controlPoint2:CGPointMake(50 + w + 3, top + 10)];
    for (const CGPoint point : FringeOf(family, w, top)) {
        [cap addLineToPoint:point];
    }
    [cap closePath];
    [hair setFill];
    [cap fill];
    CGContextRestoreGState(context);

    // Eyebrows
    UIColor* const brow = ColorIn(PaletteFrom(HairColors), m.brow_color);
    const CGFloat by = ey - 7 + (m.brow_y - 10) * 0.8;
    const CGFloat bx = 7 + m.brow_x * 1.0;
    const CGFloat brow_length = 3.5 + m.brow_scale * 0.5;
    const CGFloat arch = (m.brow_style % 4 == 1) ? 2.0 : 0.6;
    const CGFloat thick = (m.brow_style % 4 == 3 ? 0.7 : 1.1) + m.brow_aspect * 0.3;
    for (const bool left : {true, false}) {
        DrawAt(50 + (left ? -bx : bx), by, (m.brow_rotate - 6) * 5 * Degrees, left, ^{
          UIBezierPath* const line = [UIBezierPath bezierPath];
          [line moveToPoint:CGPointMake(-brow_length, 0)];
          [line addQuadCurveToPoint:CGPointMake(brow_length, 0)
                       controlPoint:CGPointMake(0, -arch)];
          line.lineWidth = thick;
          line.lineCapStyle = kCGLineCapRound;
          [brow setStroke];
          [line stroke];
        });
    }

    // Eyes
    UIColor* const iris = ColorIn(PaletteFrom(EyeColors), m.eye_color);
    const CGFloat ex = 7 + m.eye_x * 1.0;
    const CGFloat rx = 2.8 + m.eye_scale * 0.45;
    const CGFloat ry = rx * (0.55 + m.eye_aspect * 0.1);
    const int eye_kind = m.eye_type % 5;
    for (const bool left : {true, false}) {
        DrawAt(50 + (left ? -ex : ex), ey, (4 - m.eye_rotate) * 4 * Degrees, left, ^{
          if (eye_kind == 3) { // Closed
              UIBezierPath* const line = [UIBezierPath bezierPath];
              [line moveToPoint:CGPointMake(-rx, 0)];
              [line addQuadCurveToPoint:CGPointMake(rx, 0) controlPoint:CGPointMake(0, ry)];
              line.lineWidth = 1;
              line.lineCapStyle = kCGLineCapRound;
              [UIColor.blackColor setStroke];
              [line stroke];
              return;
          }
          UIBezierPath* const white = Ellipse(0, 0, rx, eye_kind == 1 ? ry * 0.7 : ry);
          [UIColor.whiteColor setFill];
          [white fill];
          CGContextRef const inner = UIGraphicsGetCurrentContext();
          CGContextSaveGState(inner);
          [white addClip];
          const CGFloat size = eye_kind == 2 ? ry : ry * 0.8;
          [iris setFill];
          [Ellipse(rx * 0.15, 0, size, size) fill];
          [UIColor.blackColor setFill];
          [Ellipse(rx * 0.15, 0, size * 0.45, size * 0.45) fill];
          [UIColor.whiteColor setFill];
          [Ellipse(rx * 0.15 - size * 0.35, -size * 0.35, size * 0.2, size * 0.2) fill];
          CGContextRestoreGState(inner);
          white.lineWidth = 0.6;
          [[UIColor colorWithWhite:0.15 alpha:1] setStroke];
          [white stroke];
        });
    }

    // Nose
    const CGFloat nose = 1.5 + m.nose_scale * 0.35;
    UIBezierPath* const nose_line = [UIBezierPath bezierPath];
    switch (m.nose_type % 3) {
    case 0:
        [nose_line moveToPoint:CGPointMake(50 - nose, ny)];
        [nose_line addQuadCurveToPoint:CGPointMake(50 + nose, ny)
                          controlPoint:CGPointMake(50, ny + nose)];
        break;
    case 1:
        [nose_line moveToPoint:CGPointMake(50, ny - nose * 2)];
        [nose_line addLineToPoint:CGPointMake(50 + nose * 0.6, ny)];
        [nose_line addLineToPoint:CGPointMake(50 - nose * 0.4, ny)];
        break;
    default:
        [nose_line appendPath:Ellipse(50 - nose * 0.6, ny, nose * 0.35, nose * 0.3)];
        [nose_line appendPath:Ellipse(50 + nose * 0.6, ny, nose * 0.35, nose * 0.3)];
        break;
    }
    nose_line.lineWidth = 0.8;
    nose_line.lineCapStyle = kCGLineCapRound;
    nose_line.lineJoinStyle = kCGLineJoinRound;
    [shade setStroke];
    [nose_line stroke];

    // Mouth
    UIColor* const lips = ColorIn(PaletteFrom(MouthColors), m.mouth_color);
    const CGFloat mw = 3.5 + m.mouth_scale * 0.8;
    const CGFloat mh = mw * (0.2 + m.mouth_aspect * 0.07);
    UIBezierPath* const mouth = [UIBezierPath bezierPath];
    switch (m.mouth_type % 4) {
    case 1: // Flat
        [mouth moveToPoint:CGPointMake(50 - mw, my)];
        [mouth addLineToPoint:CGPointMake(50 + mw, my)];
        mouth.lineWidth = 1.2;
        mouth.lineCapStyle = kCGLineCapRound;
        [lips setStroke];
        [mouth stroke];
        break;
    case 2: // Open
        [mouth appendPath:Ellipse(50, my, mw * 0.6, mh * 1.2 + 0.8)];
        [[UIColor colorWithRed:0.45 green:0.08 blue:0.08 alpha:1] setFill];
        [mouth fill];
        mouth.lineWidth = 0.8;
        [lips setStroke];
        [mouth stroke];
        break;
    default: // Smiles, the last with teeth
        [mouth moveToPoint:CGPointMake(50 - mw, my)];
        [mouth addCurveToPoint:CGPointMake(50 + mw, my)
                 controlPoint1:CGPointMake(50 - mw * 0.5, my + mh * 2 + 1)
                 controlPoint2:CGPointMake(50 + mw * 0.5, my + mh * 2 + 1)];
        [mouth addCurveToPoint:CGPointMake(50 - mw, my)
                 controlPoint1:CGPointMake(50 + mw * 0.5, my + mh * 0.5)
                 controlPoint2:CGPointMake(50 - mw * 0.5, my + mh * 0.5)];
        [mouth closePath];
        [(m.mouth_type % 4 == 3 ? UIColor.whiteColor : lips) setFill];
        [mouth fill];
        mouth.lineWidth = 0.7;
        [lips setStroke];
        [mouth stroke];
        break;
    }

    // Mustache
    if (m.mustache_type > 0) {
        const CGFloat sy = (ny + my) / 2 + (m.mustache_y - 10) * 0.3;
        const CGFloat sw = 2.5 + m.mustache_scale * 0.5;
        UIBezierPath* const mustache = [UIBezierPath bezierPath];
        [mustache moveToPoint:CGPointMake(50, sy - 1)];
        [mustache addQuadCurveToPoint:CGPointMake(50 + sw * 1.4, sy + (m.mustache_type % 2) * 2)
                         controlPoint:CGPointMake(50 + sw, sy - 2)];
        [mustache addQuadCurveToPoint:CGPointMake(50, sy + 1.2)
                         controlPoint:CGPointMake(50 + sw, sy + 1.5)];
        [mustache addQuadCurveToPoint:CGPointMake(50 - sw * 1.4, sy + (m.mustache_type % 2) * 2)
                         controlPoint:CGPointMake(50 - sw, sy + 1.5)];
        [mustache addQuadCurveToPoint:CGPointMake(50, sy - 1)
                         controlPoint:CGPointMake(50 - sw, sy - 2)];
        [ColorIn(PaletteFrom(HairColors), m.beard_color) setFill];
        [mustache fill];
    }

    // Glasses
    if (m.glasses_type > 0) {
        UIColor* const frame = ColorIn(PaletteFrom(GlassesColors), m.glasses_color);
        const CGFloat gy = ey + (m.glasses_y - 10) * 0.8;
        const CGFloat gr = 4 + m.glasses_scale * 0.6;
        UIBezierPath* const lenses = [UIBezierPath bezierPath];
        for (const CGFloat side : {-1.0, 1.0}) {
            const CGRect box = CGRectMake(50 + side * ex - gr, gy - gr * 0.8, 2 * gr, 1.6 * gr);
            [lenses appendPath:m.glasses_type % 3 == 1
                                   ? [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:1.5]
                                   : [UIBezierPath bezierPathWithOvalInRect:box]];
        }
        if (m.glasses_type >= 6) { // Sunglasses
            [[UIColor colorWithWhite:0.05 alpha:0.7] setFill];
            [lenses fill];
        }
        [lenses moveToPoint:CGPointMake(50 - ex + gr, gy)];
        [lenses addLineToPoint:CGPointMake(50 + ex - gr, gy)];
        lenses.lineWidth = 0.9;
        [frame setStroke];
        [lenses stroke];
    }

    if (m.mole_type) {
        const CGFloat r = 0.5 + m.mole_scale * 0.15;
        [[UIColor colorWithRed:0.25 green:0.15 blue:0.1 alpha:1] setFill];
        [Ellipse(50 + (m.mole_x - 8) * 2.0, hy - 20 + m.mole_y * 1.2, r, r) fill];
    }
}

@end

// ---------------------------------------------------------------------------------------------

/// Only upright, like the main menu
@interface PortraitNavigation : UINavigationController
@end

@implementation PortraitNavigation

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

@end

// ---------------------------------------------------------------------------------------------

/// The name and the birthday, which the 3DS gets too
@interface MiiNamePage : UITableViewController <UITextFieldDelegate, UIPickerViewDataSource,
                                                UIPickerViewDelegate>
- (instancetype)initWithMii:(const MiiLook&)mii done:(void (^)(void))done;
@end

@implementation MiiNamePage {
    MiiLook _mii;
    void (^_done)(void);
    UITextField* _name;
    UIPickerView* _birthday;
}

- (instancetype)initWithMii:(const MiiLook&)mii done:(void (^)(void))done {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _mii = mii;
    _done = [done copy];
    if (_mii.birthday_month == 0) {
        _mii.birthday_month = 1;
        _mii.birthday_day = 1;
    }
    self.title = @"Name & Birthday";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                                                      target:self
                                                      action:@selector(save)];

    _name = [[UITextField alloc] init];
    _name.text = @(_mii.name.c_str()) ?: @"";
    _name.placeholder = @"Name";
    _name.clearButtonMode = UITextFieldViewModeWhileEditing;
    _name.returnKeyType = UIReturnKeyDone;
    _name.autocorrectionType = UITextAutocorrectionTypeNo;
    _name.delegate = self;
    _name.translatesAutoresizingMaskIntoConstraints = NO;
    [_name addTarget:self
                  action:@selector(nameChanged)
        forControlEvents:UIControlEventEditingChanged];

    _birthday = [[UIPickerView alloc] init];
    _birthday.dataSource = self;
    _birthday.delegate = self;
    _birthday.translatesAutoresizingMaskIntoConstraints = NO;
    [_birthday selectRow:_mii.birthday_month - 1 inComponent:0 animated:NO];
    [_birthday selectRow:std::max(_mii.birthday_day, 1) - 1 inComponent:1 animated:NO];
    [self nameChanged];
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)nameChanged {
    self.navigationItem.rightBarButtonItem.enabled =
        [_name.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length >
        0;
}

- (BOOL)textField:(UITextField*)field
    shouldChangeCharactersInRange:(NSRange)range
                replacementString:(NSString*)text {
    // As many as a 3DS keeps, in UTF-16 like NSString counts
    return [field.text stringByReplacingCharactersInRange:range withString:text].length <=
           Honeybee::MaxMiiName;
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
    [field resignFirstResponder];
    return YES;
}

- (void)save {
    _mii.name = [_name.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
                    .UTF8String;
    if (_mii.name.empty()) {
        return;
    }
    if (!Honeybee::SaveOwnMii(_mii)) {
        UIAlertController* const alert =
            [UIAlertController alertControllerWithTitle:nil
                                                message:@"The Mii couldn't be saved."
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    if (_done) {
        _done();
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"Name" : @"Birthday";
}

- (NSString*)tableView:(UITableView*)tableView titleForFooterInSection:(NSInteger)section {
    return section == 1 ? @"Your 3DS uses this name and birthday too." : nil;
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    UITableViewCell* const cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                         reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIView* const shown = indexPath.section == 0 ? static_cast<UIView*>(_name) : _birthday;
    [shown removeFromSuperview];
    [cell.contentView addSubview:shown];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    NSMutableArray<NSLayoutConstraint*>* constraints = [NSMutableArray arrayWithArray:@[
        [shown.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [shown.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [shown.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [shown.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
    ]];
    [constraints addObject:indexPath.section == 0
                               ? [shown.heightAnchor constraintGreaterThanOrEqualToConstant:32]
                               : [shown.heightAnchor constraintEqualToConstant:160]];
    [NSLayoutConstraint activateConstraints:constraints];
    return cell;
}

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView*)picker {
    return 2;
}

- (NSInteger)pickerView:(UIPickerView*)picker numberOfRowsInComponent:(NSInteger)component {
    return component == 0 ? 12 : 31;
}

- (NSString*)pickerView:(UIPickerView*)picker
            titleForRow:(NSInteger)row
           forComponent:(NSInteger)component {
    if (component == 1) {
        return [NSString stringWithFormat:@"%ld", static_cast<long>(row + 1)];
    }
    NSDateFormatter* const formatter = [[NSDateFormatter alloc] init];
    return formatter.standaloneMonthSymbols[static_cast<NSUInteger>(row)];
}

- (void)pickerView:(UIPickerView*)picker
      didSelectRow:(NSInteger)row
       inComponent:(NSInteger)component {
    static constexpr int Days[] = {31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    const int month = static_cast<int>([picker selectedRowInComponent:0]) + 1;
    const int day =
        std::min(static_cast<int>([picker selectedRowInComponent:1]) + 1, Days[month - 1]);
    if (day != [picker selectedRowInComponent:1] + 1) {
        [picker selectRow:day - 1 inComponent:1 animated:YES];
    }
    _mii.birthday_month = month;
    _mii.birthday_day = day;
}

@end

// ---------------------------------------------------------------------------------------------

@interface MiiMaker () <UITableViewDataSource, UITableViewDelegate>
- (void)startAt:(MiiPart)part;
@end

@implementation MiiMaker {
    MiiLook _mii;
    void (^_done)(void);
    MiiFaceView* _face;
    UIStackView* _parts;
    UITableView* _table;
    MiiPart _part;
    std::vector<const MiiSetting*> _shown;
}

- (instancetype)initWithMii:(const MiiLook&)mii done:(void (^)(void))done {
    self = [super initWithNibName:nil bundle:nil];
    _mii = mii;
    _done = [done copy];
    _part = MiiPart::Face;
    self.title = @"Mii";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Next"
                                         style:UIBarButtonItemStyleDone
                                        target:self
                                        action:@selector(next)];
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)startAt:(MiiPart)part {
    _part = part;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    _face = [[MiiFaceView alloc] init];
    _face.look = _mii;
    _face.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_face];

    UIScrollView* const strip = [[UIScrollView alloc] init];
    strip.showsHorizontalScrollIndicator = NO;
    strip.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:strip];
    _parts = [[UIStackView alloc] init];
    _parts.spacing = 6;
    _parts.translatesAutoresizingMaskIntoConstraints = NO;
    [strip addSubview:_parts];
    for (int i = 0; i <= static_cast<int>(MiiPart::Mole); ++i) {
        const MiiPart part = static_cast<MiiPart>(i);
        UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:@(Honeybee::NameOf(part)) forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        button.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
        button.layer.cornerRadius = 15;
        button.tag = i;
        __weak MiiMaker* weak_self = self;
        [button addAction:[UIAction actionWithHandler:^(UIAction*) {
                  [weak_self show:part];
                }]
            forControlEvents:UIControlEventTouchUpInside];
        [_parts addArrangedSubview:button];
    }

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _table.dataSource = self;
    _table.delegate = self;
    _table.allowsSelection = NO;
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_table];

    UILayoutGuide* const safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_face.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_face.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_face.heightAnchor constraintEqualToAnchor:self.view.heightAnchor multiplier:0.3],
        [_face.widthAnchor constraintEqualToAnchor:_face.heightAnchor],
        [strip.topAnchor constraintEqualToAnchor:_face.bottomAnchor constant:8],
        [strip.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [strip.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [strip.heightAnchor constraintEqualToConstant:44],
        [_parts.leadingAnchor constraintEqualToAnchor:strip.contentLayoutGuide.leadingAnchor
                                             constant:16],
        [_parts.trailingAnchor constraintEqualToAnchor:strip.contentLayoutGuide.trailingAnchor
                                              constant:-16],
        [_parts.topAnchor constraintEqualToAnchor:strip.contentLayoutGuide.topAnchor constant:6],
        [_parts.bottomAnchor constraintEqualToAnchor:strip.contentLayoutGuide.bottomAnchor
                                            constant:-6],
        [_parts.heightAnchor constraintEqualToAnchor:strip.frameLayoutGuide.heightAnchor
                                            constant:-12],
        [_table.topAnchor constraintEqualToAnchor:strip.bottomAnchor],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    [self show:_part];
}

- (void)show:(MiiPart)part {
    _part = part;
    _shown.clear();
    for (const MiiSetting& setting : Honeybee::GetMiiSettings()) {
        if (setting.part == part) {
            _shown.push_back(&setting);
        }
    }
    for (UIButton* button in _parts.arrangedSubviews) {
        const bool chosen = button.tag == static_cast<NSInteger>(part);
        button.backgroundColor = chosen ? Honey() : UIColor.tertiarySystemFillColor;
        [button setTitleColor:chosen ? UIColor.blackColor : UIColor.labelColor
                     forState:UIControlStateNormal];
    }
    [_table reloadData];
    [_table setContentOffset:CGPointZero animated:NO];
}

- (void)set:(const MiiSetting*)setting to:(int)value {
    _mii.*(setting->value) = std::clamp(value, 0, setting->max);
    _face.look = _mii;
}

- (void)next {
    [self.navigationController pushViewController:[[MiiNamePage alloc] initWithMii:_mii
                                                                              done:_done]
                                         animated:YES];
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return static_cast<NSInteger>(_shown.size());
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    const MiiSetting* const setting = _shown[static_cast<std::size_t>(indexPath.row)];
    UITableViewCell* const cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                         reuseIdentifier:nil];
    UILabel* const title = [[UILabel alloc] init];
    title.text = @(setting->name);
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    title.textColor = UIColor.secondaryLabelColor;

    UIView* control;
    const int value = _mii.*(setting->value);
    __weak MiiMaker* weak_self = self;
    if (setting->color) {
        control = [self swatchesFor:setting];
    } else if (setting->max == 1) {
        NSArray<NSString*>* choices = @[ @"Off", @"On" ];
        if (setting->value == &MiiLook::gender) {
            choices = @[ @"Male", @"Female" ];
        } else if (setting->value == &MiiLook::hair_flip) {
            choices = @[ @"Left", @"Right" ];
        }
        UISegmentedControl* const choice = [[UISegmentedControl alloc] initWithItems:choices];
        choice.selectedSegmentIndex = value;
        [choice addAction:[UIAction actionWithHandler:^(UIAction* action) {
                    [weak_self set:setting
                                to:static_cast<int>(
                                       static_cast<UISegmentedControl*>(action.sender)
                                           .selectedSegmentIndex)];
                  }]
            forControlEvents:UIControlEventValueChanged];
        control = choice;
    } else {
        control = [self sliderFor:setting];
    }
    UIStackView* const stack = [[UIStackView alloc] initWithArrangedSubviews:@[ title, control ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 6;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:stack];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
    ]];
    return cell;
}

/// A slider that stops at whole numbers, with a step down and up on its sides
- (UIView*)sliderFor:(const MiiSetting*)setting {
    UISlider* const slider = [[UISlider alloc] init];
    slider.minimumValue = 0;
    slider.maximumValue = setting->max;
    slider.value = _mii.*(setting->value);
    UILabel* const number = [[UILabel alloc] init];
    number.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
    number.textAlignment = NSTextAlignmentRight;
    number.text = [NSString stringWithFormat:@"%d", _mii.*(setting->value)];
    [number.widthAnchor constraintEqualToConstant:34].active = YES;

    __weak MiiMaker* weak_self = self;
    __weak UISlider* weak_slider = slider;
    __weak UILabel* weak_number = number;
    void (^const set)(int) = ^(int value) {
      const int fitting = std::clamp(value, 0, setting->max);
      weak_slider.value = fitting;
      weak_number.text = [NSString stringWithFormat:@"%d", fitting];
      [weak_self set:setting to:fitting];
    };
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) {
              set(static_cast<int>(std::lround(weak_slider.value)));
            }]
        forControlEvents:UIControlEventValueChanged];
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) {
              weak_slider.value = std::lround(weak_slider.value); // Lands on a step.
            }]
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];

    const auto step = ^UIButton*(NSString* symbol, NSString* label, int by) {
      UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
      [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
      button.accessibilityLabel = label;
      [button.widthAnchor constraintEqualToConstant:32].active = YES;
      [button addAction:[UIAction actionWithHandler:^(UIAction*) {
                set(static_cast<int>(std::lround(weak_slider.value)) + by);
              }]
          forControlEvents:UIControlEventTouchUpInside];
      return button;
    };
    UIStackView* const row = [[UIStackView alloc] initWithArrangedSubviews:@[
        step(@"minus", @"Less", -1), slider, step(@"plus", @"More", 1), number
    ]];
    row.spacing = 6;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

/// Colors to choose from, six to a row
- (UIView*)swatchesFor:(const MiiSetting*)setting {
    const Palette palette = PaletteOf(setting->value);
    UIStackView* const rows = [[UIStackView alloc] init];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.spacing = 8;
    rows.alignment = UIStackViewAlignmentLeading;
    NSMutableArray<UIButton*>* const all = [NSMutableArray array];
    __weak MiiMaker* weak_self = self;
    UIStackView* row = nil;
    for (int i = 0; i < palette.count; ++i) {
        if (i % 6 == 0) {
            row = [[UIStackView alloc] init];
            row.spacing = 10;
            [rows addArrangedSubview:row];
        }
        UIButton* const swatch = [UIButton buttonWithType:UIButtonTypeCustom];
        swatch.backgroundColor = ColorIn(palette, i);
        swatch.layer.cornerRadius = 16;
        swatch.layer.borderColor = Honey().CGColor;
        swatch.layer.borderWidth = i == _mii.*(setting->value) ? 3 : 0;
        swatch.accessibilityLabel = [NSString stringWithFormat:@"Color %d", i + 1];
        [swatch.widthAnchor constraintEqualToConstant:32].active = YES;
        [swatch.heightAnchor constraintEqualToConstant:32].active = YES;
        [swatch addAction:[UIAction actionWithHandler:^(UIAction* action) {
                    for (UIButton* other in all) {
                        other.layer.borderWidth = other == action.sender ? 3 : 0;
                    }
                    [weak_self set:setting to:i];
                  }]
            forControlEvents:UIControlEventTouchUpInside];
        [all addObject:swatch];
        [row addArrangedSubview:swatch];
    }
    return rows;
}

@end

// ---------------------------------------------------------------------------------------------

/// A page with a title, a picture and buttons at the bottom
@interface WelcomePage : UIViewController
- (instancetype)initWithTitle:(NSString*)title
                      picture:(UIView*)picture
                      buttons:(NSArray<UIButton*>*)buttons;
@end

@implementation WelcomePage {
    NSString* _heading;
    UIView* _picture;
    NSArray<UIButton*>* _buttons;
}

- (instancetype)initWithTitle:(NSString*)title
                      picture:(UIView*)picture
                      buttons:(NSArray<UIButton*>*)buttons {
    self = [super initWithNibName:nil bundle:nil];
    _heading = title;
    _picture = picture;
    _buttons = buttons;
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel* const heading = [[UILabel alloc] init];
    heading.text = _heading;
    heading.font = [UIFont systemFontOfSize:32 weight:UIFontWeightBold];
    heading.textAlignment = NSTextAlignmentCenter;
    heading.numberOfLines = 0;
    heading.translatesAutoresizingMaskIntoConstraints = NO;
    _picture.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView* const buttons = [[UIStackView alloc] initWithArrangedSubviews:_buttons];
    buttons.axis = UILayoutConstraintAxisVertical;
    buttons.spacing = 12;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    for (UIView* view in @[ heading, _picture, buttons ]) {
        [self.view addSubview:view];
    }
    UILayoutGuide* const safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [heading.topAnchor constraintEqualToAnchor:safe.topAnchor constant:48],
        [heading.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [heading.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [_picture.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_picture.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [_picture.widthAnchor constraintEqualToAnchor:safe.widthAnchor multiplier:0.6],
        [_picture.heightAnchor constraintEqualToAnchor:_picture.widthAnchor],
        [buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-24],
    ]];
}

@end

namespace {

UIButton* MakeWelcomeButton(NSString* title, bool main, void (^tapped)(void)) {
    UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    if (main) {
        button.backgroundColor = Honey();
        [button setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
        button.layer.cornerRadius = 14;
    }
    [button.heightAnchor constraintEqualToConstant:50].active = YES;
    [button addAction:[UIAction actionWithHandler:^(UIAction*) {
              tapped();
            }]
        forControlEvents:UIControlEventTouchUpInside];
    return button;
}

} // namespace

bool WelcomeShown() {
    return [NSUserDefaults.standardUserDefaults boolForKey:WelcomeKey];
}

namespace {

UIViewController* MakeWelcomeAt(bool second, void (^done)(void)) {
    PortraitNavigation* const navigation = [[PortraitNavigation alloc] init];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    __weak PortraitNavigation* weak_navigation = navigation;
    void (^const finish)(void) = ^{
      [NSUserDefaults.standardUserDefaults setBool:YES forKey:WelcomeKey];
      [weak_navigation.presentingViewController dismissViewControllerAnimated:YES
                                                                   completion:done];
    };

    MiiFaceView* const face = [[MiiFaceView alloc] init];
    face.look = Honeybee::GetOwnMii();
    WelcomePage* const mii_page = [[WelcomePage alloc]
        initWithTitle:@"Let's see your Mii!"
              picture:face
              buttons:@[
                  MakeWelcomeButton(
                      @"Choose Mii Data", true,
                      ^{
                        ChooseMiiData(weak_navigation, ^(bool imported) {
                          if (!imported) {
                              return;
                          }
                          MiiMaker* const maker =
                              [[MiiMaker alloc] initWithMii:Honeybee::GetOwnMii() done:finish];
                          [weak_navigation pushViewController:maker animated:YES];
                        });
                      }),
                  MakeWelcomeButton(@"Skip", false,
                                    ^{
                                      [weak_navigation pushViewController:MakeMiiNamePage(finish)
                                                                 animated:YES];
                                    }),
              ]];

    UIImageView* const hexagon =
        [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"hexagon.fill"]];
    hexagon.contentMode = UIViewContentModeScaleAspectFit;
    hexagon.tintColor = UIColor.systemYellowColor;
    WelcomePage* const first = [[WelcomePage alloc]
        initWithTitle:@"Welcome to Honeybee!"
              picture:hexagon
              buttons:@[ MakeWelcomeButton(@"Continue", true, ^{
                [weak_navigation pushViewController:mii_page animated:YES];
              }) ]];
    navigation.viewControllers = second ? @[ first, mii_page ] : @[ first ];
    return navigation;
}

} // namespace

UIViewController* MakeWelcome(void (^done)(void)) {
    return MakeWelcomeAt(false, done);
}

UIViewController* MakeMiiNamePage(void (^done)(void)) {
    return [[MiiNamePage alloc] initWithMii:Honeybee::GetOwnMii() done:done];
}

/// Answers the file picker. It's kept alive by the picker it answers.
@interface MiiDataPicker : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, weak) UIViewController* from;
@property(nonatomic, copy) void (^done)(bool imported);
@end

@implementation MiiDataPicker

- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    NSURL* const url = urls.firstObject;
    const BOOL scoped = [url startAccessingSecurityScopedResource];
    const std::string error =
        url ? Honeybee::ImportMiiData(url.fileSystemRepresentation) : std::string{};
    if (scoped) {
        [url stopAccessingSecurityScopedResource];
    }
    if (error.empty()) {
        self.done(true);
        return;
    }
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:nil
                                            message:@(error.c_str())
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self.from presentViewController:alert animated:YES completion:nil];
    self.done(false);
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
    self.done(false);
}

@end

void ChooseMiiData(UIViewController* from, void (^done)(bool imported)) {
    UIDocumentPickerViewController* const picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeData ]
                                                                    asCopy:YES];
    MiiDataPicker* const answer = [[MiiDataPicker alloc] init];
    answer.from = from;
    answer.done = done;
    picker.delegate = answer;
    static char key;
    objc_setAssociatedObject(picker, &key, answer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [from presentViewController:picker animated:YES completion:nil];
}

UIViewController* MakeMiiTestPage(NSString* page) {
    if ([page hasPrefix:@"welcome"]) {
        return MakeWelcomeAt([page isEqualToString:@"welcome2"], nil);
    }
    MiiMaker* const maker = [[MiiMaker alloc] initWithMii:Honeybee::GetOwnMii() done:nil];
    for (int i = 0; i <= static_cast<int>(MiiPart::Mole); ++i) {
        if ([page caseInsensitiveCompare:@(Honeybee::NameOf(static_cast<MiiPart>(i)))] ==
            NSOrderedSame) {
            [maker startAt:static_cast<MiiPart>(i)];
        }
    }
    PortraitNavigation* const navigation =
        [[PortraitNavigation alloc] initWithRootViewController:maker];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    if ([page isEqualToString:@"name"]) {
        [navigation pushViewController:[[MiiNamePage alloc] initWithMii:Honeybee::GetOwnMii()
                                                                   done:nil]
                              animated:NO];
    }
    return navigation;
}
