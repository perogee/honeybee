// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cstdint>
#include <vector>
#import "honeybee/ios/look.h"
#import "honeybee/ios/mii_maker.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/profile_card.h"
#import "honeybee/ios/sounds.h"
#include "honeybee/own_mii.h"

using Honeybee::GameRegion;

namespace {

NSString* const RegionKey = @"region";

constexpr std::array Regions{GameRegion::Japan, GameRegion::America, GameRegion::Europe,
                             GameRegion::Australia, GameRegion::China, GameRegion::Korea,
                             GameRegion::Taiwan};

GameRegion RegionOfPhone() {
    NSString* const country = NSLocale.currentLocale.countryCode ?: @"";
    NSDictionary<NSString*, NSNumber*>* const known = @{
        @"JP" : @(static_cast<int>(GameRegion::Japan)),
        @"AU" : @(static_cast<int>(GameRegion::Australia)),
        @"NZ" : @(static_cast<int>(GameRegion::Australia)),
        @"CN" : @(static_cast<int>(GameRegion::China)),
        @"KR" : @(static_cast<int>(GameRegion::Korea)),
        @"TW" : @(static_cast<int>(GameRegion::Taiwan)),
        @"HK" : @(static_cast<int>(GameRegion::Taiwan)),
    };
    if (NSNumber* const region = known[country]) {
        return static_cast<GameRegion>(region.intValue);
    }
    NSSet<NSString*>* const europe = [NSSet
        setWithArray:[@"AT BE BG CH CY CZ DE DK EE ES FI FR GB GR HR HU IE IS IT LT LU LV MT NL NO "
                      @"PL PT RO RU SE SI SK TR UA ZA" componentsSeparatedByString:@" "]];
    return [europe containsObject:country] ? GameRegion::Europe : GameRegion::America;
}

UIColor* Color(unsigned rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0
                           green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0
                           alpha:1];
}

// The card in the design, in thirds of a point from the screen's left and the card's top
constexpr CGFloat CardLeft = 62, CardTop = 924, CardWidth = 1191, CardHeight = 588;

constexpr std::array DaysOfMonths{31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};

/// The flag alone, without the space around it that its character has and without its round corners,
/// so it can fill a field
UIImage* PictureOfFlag(NSString* flag) {
    constexpr size_t Size = 512;
    NSAttributedString* const text = [[NSAttributedString alloc]
        initWithString:flag
            attributes:@{NSFontAttributeName : [UIFont systemFontOfSize:Size * 0.7]}];
    UIGraphicsImageRendererFormat* const format =
        [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    UIImage* const drawn = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(Size, Size)
                                                                   format:format]
        imageWithActions:^(UIGraphicsImageRendererContext*) {
          const CGSize size = text.size;
          [text drawAtPoint:CGPointMake((Size - size.width) / 2, (Size - size.height) / 2)];
        }];

    std::vector<std::uint8_t> alpha(Size * Size);
    CGContextRef const context =
        CGBitmapContextCreate(alpha.data(), Size, Size, 8, Size, nullptr, kCGImageAlphaOnly);
    CGContextDrawImage(context, CGRectMake(0, 0, Size, Size), drawn.CGImage);
    CGContextRelease(context);
    size_t left = Size, right = 0, top = Size, bottom = 0;
    for (size_t y = 0; y < Size; ++y) {
        for (size_t x = 0; x < Size; ++x) {
            if (alpha[y * Size + x] > 127) {
                left = std::min(left, x);
                right = std::max(right, x + 1);
                top = std::min(top, y);
                bottom = std::max(bottom, y + 1);
            }
        }
    }
    if (left >= right) {
        return drawn;
    }
    const CGRect whole = CGRectMake(left, top, right - left, bottom - top);
    const CGRect inner = CGRectInset(whole, whole.size.width * 0.04, whole.size.height * 0.08);
    CGImageRef const cut = CGImageCreateWithImageInRect(drawn.CGImage, inner);
    UIImage* const picture = [UIImage imageWithCGImage:cut];
    CGImageRelease(cut);
    return picture;
}

} // Anonymous namespace

GameRegion ChosenRegion() {
    NSNumber* const chosen = [NSUserDefaults.standardUserDefaults objectForKey:RegionKey];
    if ([chosen isKindOfClass:NSNumber.class]) {
        for (const GameRegion region : Regions) {
            if (static_cast<int>(region) == chosen.intValue) {
                return region;
            }
        }
    }
    return RegionOfPhone();
}

NSString* FlagOf(GameRegion region) {
    switch (region) {
    case GameRegion::Everywhere:
        return @"🌐";
    case GameRegion::Japan:
        return @"🇯🇵";
    case GameRegion::America:
        return @"🇺🇸";
    case GameRegion::Europe:
        return @"🇪🇺";
    case GameRegion::Australia:
        return @"🇦🇺";
    case GameRegion::China:
        return @"🇨🇳";
    case GameRegion::Korea:
        return @"🇰🇷";
    case GameRegion::Taiwan:
        return @"🇹🇼";
    default:
        return nil;
    }
}

NSString* NameOfRegion(GameRegion region) {
    switch (region) {
    case GameRegion::Everywhere:
        return @"Every Region";
    case GameRegion::Japan:
        return @"Japan";
    case GameRegion::America:
        return @"America";
    case GameRegion::Europe:
        return @"Europe";
    case GameRegion::Australia:
        return @"Australia";
    case GameRegion::China:
        return @"China";
    case GameRegion::Korea:
        return @"Korea";
    case GameRegion::Taiwan:
        return @"Taiwan";
    default:
        return @"Unknown Region";
    }
}

@interface ProfileCard () <UITextFieldDelegate, UIPickerViewDataSource, UIPickerViewDelegate>
@end

@implementation ProfileCard {
    CGFloat _scale;
    Honeybee::MiiLook _mii;
    GameRegion _region;
    UITextField* _name;
    UITextField* _birthday; ///< Only shows it; its keyboard is a picker.
    UIButton* _flag;
    UIView* _photo;
    MiiFaceView* _face;
    NSArray<UIView*>* _nobody; ///< The shape of a person, without a Mii
}

/// A place on the card, given as in the design
- (CGRect)x:(CGFloat)x y:(CGFloat)y w:(CGFloat)width h:(CGFloat)height {
    return CGRectMake((x - CardLeft) * _scale, (y - CardTop) * _scale, width * _scale,
                      height * _scale);
}

- (UIView*)addPiece:(CGRect)frame color:(unsigned)color corner:(CGFloat)corner to:(UIView*)parent {
    UIView* const piece = [[UIView alloc] initWithFrame:frame];
    piece.backgroundColor = Color(color);
    piece.layer.cornerRadius = corner * _scale;
    [parent addSubview:piece];
    return piece;
}

- (CAShapeLayer*)addDashes:(UIBezierPath*)path color:(unsigned)color to:(UIView*)parent {
    CAShapeLayer* const line = [CAShapeLayer layer];
    const CGFloat width = 4.43 * _scale;
    line.path = path.CGPath;
    line.fillColor = nil;
    line.strokeColor = Color(color).CGColor;
    line.lineWidth = width;
    line.lineDashPattern = @[ @(width * 4), @(width * 2) ];
    [parent.layer addSublayer:line];
    return line;
}

- (void)addText:(NSString*)text at:(CGRect)frame size:(CGFloat)size color:(unsigned)color {
    UILabel* const label = [[UILabel alloc] initWithFrame:frame];
    label.text = text;
    label.font = CardFont(size * _scale);
    label.textColor = Color(color);
    label.isAccessibilityElement = NO; // What's next to it says the same.
    [self addSubview:label];
}

- (instancetype)initWithWidth:(CGFloat)screen_width {
    const CGFloat scale = DesignScale(screen_width) / 3;
    self = [super initWithFrame:CGRectMake(0, 0, CardWidth * scale, CardHeight * scale)];
    _scale = scale;
    _mii = Honeybee::GetOwnMii();
    _region = ChosenRegion();

    // The paper, with a colored band at the top
    UIView* const paper = [[UIView alloc] initWithFrame:self.bounds];
    paper.backgroundColor = Color(0xfffff0);
    paper.layer.cornerRadius = 102 * scale;
    paper.clipsToBounds = YES;
    [self addSubview:paper];
    [self addPiece:[self x:84 y:946 w:1147 h:544] color:0xeff0ce corner:80 to:paper];
    [self addPiece:[self x:CardLeft y:CardTop w:CardWidth h:110] color:0xe28337 corner:0 to:paper];
    [self addPiece:[self x:CardLeft y:1033 w:CardWidth h:59] color:0xb0772c corner:0 to:paper];
    // What's printed on it
    struct Bar {
        CGFloat x, y, w, h;
        unsigned color;
        CGFloat corner;
    };
    constexpr std::array Bars{
        Bar{157, 1405, 116, 17, 0xe2bd8d, 8},  Bar{278, 1405, 52, 17, 0xe2bd8d, 8},
        Bar{335, 1405, 72, 17, 0xe2bd8d, 8},   Bar{157, 1431, 59, 18, 0xe2bd8d, 9},
        Bar{221, 1431, 146, 18, 0xe2bd8d, 9},  Bar{157, 1456, 145, 17, 0xe2bd8d, 8},
        Bar{303, 1456, 104, 17, 0xe2bd8d, 8},  Bar{944, 1121, 159, 32, 0xa89f90, 14},
        Bar{1118, 1121, 90, 32, 0xa89f90, 14}, Bar{944, 1175, 54, 22, 0xa89f90, 11},
        Bar{1007, 1175, 90, 22, 0xa89f90, 11}, Bar{1067, 1165, 141, 32, 0xa89f90, 14},
        Bar{944, 1222, 264, 31, 0xa89f90, 14}, Bar{944, 1301, 264, 54, 0xcaae96, 16},
        Bar{944, 1368, 264, 55, 0xcaae96, 16},
    };
    for (const Bar& bar : Bars) {
        [self addPiece:[self x:bar.x y:bar.y w:bar.w h:bar.h]
                 color:bar.color
                corner:bar.corner
                    to:paper];
    }
    UIBezierPath* const fold = [UIBezierPath bezierPath];
    const CGFloat fold_x = (909 - CardLeft) * scale;
    [fold moveToPoint:CGPointMake(fold_x, 0)];
    [fold addLineToPoint:CGPointMake(fold_x, self.bounds.size.height)];
    [self addDashes:fold color:0x705c34 to:paper];

    // The photo
    _photo = [self addPiece:[self x:109 y:1020 w:344 h:359] color:0xfaf0ee corner:40 to:self];
    _photo.clipsToBounds = YES;
    UIView* const head = [self addPiece:[self x:96 y:53 w:166 h:167]
                                  color:0xc3b5b1
                                 corner:83
                                     to:_photo];
    head.frame = CGRectMake(96 * scale, 53 * scale, 166 * scale, 167 * scale);
    UIView* const body = [[UIView alloc]
        initWithFrame:CGRectMake(86 * scale, 235 * scale, 186 * scale, 328 * scale)];
    CAShapeLayer* const oval = [CAShapeLayer layer];
    oval.path = [UIBezierPath bezierPathWithOvalInRect:body.bounds].CGPath;
    oval.fillColor = Color(0xc3b5b1).CGColor;
    [body.layer addSublayer:oval];
    [_photo addSubview:body];
    _nobody = @[ head, body ];
    _face = [[MiiFaceView alloc] initWithFrame:_photo.bounds];
    [_photo addSubview:_face];
    [self addDashes:[UIBezierPath bezierPathWithRoundedRect:_photo.frame cornerRadius:40 * scale]
              color:0x797979
                 to:self];

    // What can be changed
    [self addText:@"WELCOME TO HONEYBEE!"
               at:[self x:478 y:1040 w:420 h:48]
             size:31
            color:0xf6c97c];
    [self addText:@"NAME:" at:[self x:483 y:1106 w:120 h:62] size:42 color:0x938774];
    [self addText:@"BDAY:" at:[self x:483 y:1198 w:120 h:62] size:42 color:0x938774];
    [self addText:@"REGION:" at:[self x:483 y:1290 w:170 h:62] size:42 color:0x938774];
    for (const CGFloat y : {1164.0, 1252.0}) {
        UIBezierPath* const line = [UIBezierPath bezierPath];
        [line moveToPoint:CGPointMake((599 - CardLeft) * scale, (y - CardTop) * scale)];
        [line addLineToPoint:CGPointMake((888 - CardLeft) * scale, (y - CardTop) * scale)];
        [self addDashes:line color:0x938774 to:self];
    }

    _name = [self addField:[self x:601 y:1100 w:290 h:62]];
    _name.text = @(_mii.name.c_str()) ?: @"";
    _name.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:@"Your Name"
            attributes:@{
                NSForegroundColorAttributeName : [Color(0x938774) colorWithAlphaComponent:0.5]
            }];
    _name.font = [UIFont fontWithName:@"Cabin-Regular" size:49 * scale]
                     ?: [UIFont systemFontOfSize:49 * scale];
    _name.returnKeyType = UIReturnKeyDone;
    _name.autocorrectionType = UITextAutocorrectionTypeNo;
    _name.textContentType = UITextContentTypeNickname;
    _name.accessibilityLabel = @"Name";
    [_name addTarget:self
                  action:@selector(nameChanged)
        forControlEvents:UIControlEventEditingChanged];

    _birthday = [self addField:[self x:601 y:1168 w:290 h:82]];
    _birthday.font = CardFont(71 * scale);
    _birthday.tintColor = UIColor.clearColor; // Nothing is typed there.
    _birthday.accessibilityLabel = @"Birthday";
    UIPickerView* const picker = [[UIPickerView alloc] init];
    picker.dataSource = self;
    picker.delegate = self;
    [picker selectRow:std::max(_mii.birthday_month, 1) - 1 inComponent:0 animated:NO];
    [picker selectRow:std::max(_mii.birthday_day, 1) - 1 inComponent:1 animated:NO];
    _birthday.inputView = picker;
    UIToolbar* const bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, screen_width, 44)];
    bar.items = @[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                                      target:nil
                                                      action:nil],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(stopEditing)],
    ];
    _birthday.inputAccessoryView = bar;

    _flag = [UIButton buttonWithType:UIButtonTypeCustom];
    _flag.frame = [self x:641 y:1302 w:244 h:147];
    _flag.backgroundColor = Color(0x797979);
    _flag.layer.cornerRadius = 19.5 * scale;
    _flag.clipsToBounds = YES;
    _flag.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
    _flag.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
    _flag.imageView.contentMode = UIViewContentModeScaleAspectFill;
    _flag.showsMenuAsPrimaryAction = YES;
    [self addSubview:_flag];

    [self showBirthday];
    [self showRegion];
    [self showMii];
    return self;
}

- (UITextField*)addField:(CGRect)frame {
    UITextField* const field = [[UITextField alloc] initWithFrame:frame];
    field.textColor = Color(0x938774);
    field.delegate = self;
    [self addSubview:field];
    return field;
}

- (void)showMii {
    const Honeybee::MiiLook saved = Honeybee::GetOwnMii();
    const bool shown = Honeybee::HasMiiData() && Honeybee::HasOwnMii();
    _face.hidden = !shown;
    for (UIView* piece in _nobody) {
        piece.hidden = shown;
    }
    if (shown) {
        _face.look = saved;
    }
}

- (void)showBirthday {
    _birthday.text = _mii.birthday_month == 0
                         ? @"--/--"
                         : [NSString stringWithFormat:@"%02d/%02d", _mii.birthday_month,
                                                      _mii.birthday_day];
}

- (void)showRegion {
    UIImage* const flag = PictureOfFlag(FlagOf(_region));
    [_flag setImage:flag forState:UIControlStateNormal];
    [_flag setImage:flag forState:UIControlStateHighlighted];
    _flag.accessibilityLabel = [@"Region: " stringByAppendingString:NameOfRegion(_region)];
    NSMutableArray<UIAction*>* const choices = [NSMutableArray array];
    __weak ProfileCard* const weak_self = self;
    for (const GameRegion region : Regions) {
        UIAction* const choice =
            [UIAction actionWithTitle:[NSString stringWithFormat:@"%@  %@", FlagOf(region),
                                                                 NameOfRegion(region)]
                                image:nil
                           identifier:nil
                              handler:^(UIAction*) {
                                [weak_self chooseRegion:region];
                              }];
        choice.state = region == _region ? UIMenuElementStateOn : UIMenuElementStateOff;
        [choices addObject:choice];
    }
    _flag.menu = [UIMenu menuWithTitle:@"" children:choices];
}

- (void)chooseRegion:(GameRegion)region {
    PlaySound(SoundSelect);
    _region = region;
    [self showRegion];
}

- (NSString*)trimmedName {
    return [_name.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

- (bool)complete {
    return self.trimmedName.length > 0;
}

- (void)nameChanged {
    if (self.changed) {
        self.changed();
    }
}

- (void)stopEditing {
    [self endEditing:YES];
}

- (bool)saveOn:(UIViewController*)page {
    // The rest of the Mii may have been changed since the card was made.
    Honeybee::MiiLook mii = Honeybee::GetOwnMii();
    mii.name = self.trimmedName.UTF8String ?: "";
    mii.birthday_month = _mii.birthday_month;
    mii.birthday_day = _mii.birthday_day;
    [NSUserDefaults.standardUserDefaults setInteger:static_cast<NSInteger>(_region)
                                             forKey:RegionKey];
    if (Honeybee::SaveOwnMii(mii)) {
        return true;
    }
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:nil
                                            message:@"The profile couldn't be saved."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [page presentViewController:alert animated:YES completion:nil];
    return false;
}

- (void)slideIn {
    if (UIAccessibilityIsReduceMotionEnabled()) {
        return;
    }
    const CGPoint end = self.center;
    const CGSize screen = self.superview.bounds.size;
    UIBezierPath* const arc = [UIBezierPath bezierPath];
    [arc moveToPoint:CGPointMake(-self.bounds.size.width * 0.7, screen.height * 1.05)];
    [arc addQuadCurveToPoint:end
                controlPoint:CGPointMake(end.x + screen.width * 0.16,
                                         end.y + (screen.height - end.y) * 0.7)];
    CAKeyframeAnimation* const move = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    move.path = arc.CGPath;
    CAKeyframeAnimation* const turn =
        [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation"];
    turn.values = @[ @(-0.42), @(-0.1), @0.03, @0 ];
    turn.keyTimes = @[ @0, @0.7, @0.88, @1 ];
    CAAnimationGroup* const both = [CAAnimationGroup animation];
    both.animations = @[ move, turn ];
    both.duration = 0.85;
    both.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.16:0.8:0.3:1];
    [self.layer addAnimation:both forKey:@"slide in"];
}

// Typing ------------------------------------------------------------------------------------------

- (BOOL)textFieldShouldBeginEditing:(UITextField*)field {
    if (field == _birthday && _mii.birthday_month == 0) {
        _mii.birthday_month = 1;
        _mii.birthday_day = 1;
        [self showBirthday];
    }
    if (field != _name || !NeedsOwnKeyboard(field)) {
        return YES;
    }
    __weak ProfileCard* const weak_self = self;
    AskWithOwnKeyboard(field.window, @"Name", nil, field.text, nil, nil, OwnKeyboardText, @"Done",
                       ^(NSString* text) {
                         [weak_self takeName:text];
                       },
                       ^{
                       });
    return NO;
}

- (void)takeName:(NSString*)name {
    _name.text = name.length > Honeybee::MaxMiiName ? [name substringToIndex:Honeybee::MaxMiiName]
                                                    : name;
    [self nameChanged];
}

- (BOOL)textField:(UITextField*)field
    shouldChangeCharactersInRange:(NSRange)range
                replacementString:(NSString*)text {
    // As many as a 3DS keeps, in UTF-16 like NSString counts
    return field == _name &&
           [field.text stringByReplacingCharactersInRange:range withString:text].length <=
               Honeybee::MaxMiiName;
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
    [field resignFirstResponder];
    return YES;
}

// The birthday ------------------------------------------------------------------------------------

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
    const int month = static_cast<int>([picker selectedRowInComponent:0]) + 1;
    const int day = std::min(static_cast<int>([picker selectedRowInComponent:1]) + 1,
                             DaysOfMonths[static_cast<std::size_t>(month - 1)]);
    if (day != [picker selectedRowInComponent:1] + 1) {
        [picker selectRow:day - 1 inComponent:1 animated:YES];
    }
    _mii.birthday_month = month;
    _mii.birthday_day = day;
    [self showBirthday];
}

@end

// ------------------------------------------------------------------------------------------------

@implementation ProfilePage {
    void (^_done)(void);
    ProfileCard* _card;
    LookButton* _save;
}

- (instancetype)initWithDone:(void (^)(void))done {
    self = [super initWithNibName:nil bundle:nil];
    _done = [done copy];
    self.title = @"Profile";
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    for (UIView* behind in @[ [[HoneycombBackground alloc] init], [[BottomFade alloc] init] ]) {
        behind.frame = self.view.bounds;
        behind.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view addSubview:behind];
    }
    [self.view addGestureRecognizer:[[UITapGestureRecognizer alloc]
                                        initWithTarget:self
                                                action:@selector(stopEditing)]];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    const CGSize size = self.view.bounds.size;
    const CGFloat scale = DesignScale(size.width);
    if (!_card && size.width > 0) {
        __weak ProfilePage* const weak_self = self;
        _card = [[ProfileCard alloc] initWithWidth:size.width];
        _card.changed = ^{
          [weak_self nameChanged];
        };
        [self.view addSubview:_card];
        _save = [[LookButton alloc] initWithTitle:@"Done!"
                                             main:true
                                             size:29 * scale
                                           tapped:^{
                                             [weak_self save];
                                           }];
        _save.translatesAutoresizingMaskIntoConstraints = YES;
        [self.view addSubview:_save];
        [self nameChanged];
    }
    _card.center = CGPointMake(size.width / 2, size.height * 0.36);
    _save.bounds = CGRectMake(0, 0, 260 * scale, 62 * scale);
    _save.center = CGPointMake(size.width / 2, CGRectGetMaxY(_card.frame) + 86 * scale);
}

- (void)nameChanged {
    _save.enabled = _card.complete;
}

- (void)stopEditing {
    [self.view endEditing:YES];
}

- (void)save {
    [self stopEditing];
    if ([_card saveOn:self]) {
        _done();
    }
}

@end
