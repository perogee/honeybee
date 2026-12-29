// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>
#import "honeybee/ios/dialog.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/menu_pad.h"
#import "honeybee/ios/mii_maker.h"
#import "honeybee/ios/mii_view.h"
#import "honeybee/ios/sounds.h"
#include "honeybee/mii_head.h"

using Honeybee::MiiLook;
using Honeybee::MiiMood;
using Honeybee::MiiPart;
using Honeybee::MiiSetting;

namespace {

// The design's pixels
constexpr CGFloat PageWidth = 1320;
constexpr CGFloat PageHeight = 2868;

/// The buttons at the side, from the top
struct PartGroup {
    const char* name;
    const char* picture;
    std::vector<MiiPart> parts;
};

const std::array<PartGroup, 8>& PartGroups() {
    static const std::array<PartGroup, 8> groups{{
        {"Face", "part_face", {MiiPart::Face, MiiPart::Mole}},
        {"Hair", "part_hair", {MiiPart::Hair}},
        {"Eyebrows", "part_brows", {MiiPart::Eyebrows}},
        {"Eyes", "part_eyes", {MiiPart::Eyes}},
        {"Nose", "part_nose", {MiiPart::Nose}},
        {"Mouth", "part_mouth", {MiiPart::Mouth}},
        {"Glasses and Beard", "part_extras", {MiiPart::Glasses, MiiPart::Beard}},
        {"Body", "part_body", {MiiPart::Body}},
    }};
    return groups;
}
constexpr int BodyCategory = 7;
constexpr int NoCategory = -1;

UIColor* TileColor() {
    return [UIColor colorWithRed:0x1a / 255.0 green:0x11 / 255.0 blue:0x0d / 255.0 alpha:1];
}

/// What a setting is called where its category has more than one part
NSString* TitleOf(const MiiSetting& setting) {
    NSString* const name = @(setting.name);
    if (setting.value == &MiiLook::glasses_type) {
        return @"Glasses";
    }
    if (setting.part == MiiPart::Glasses) {
        return [@"Glasses " stringByAppendingString:name];
    }
    if (setting.part == MiiPart::Mole && setting.value != &MiiLook::mole_type) {
        return [@"Mole " stringByAppendingString:name];
    }
    if (setting.value == &MiiLook::beard_color) {
        return @"Beard Color";
    }
    return name;
}

/// Whether changing it does anything with this look
bool Matters(const MiiSetting& setting, const MiiLook& look) {
    if (setting.part == MiiPart::Glasses) {
        return setting.value == &MiiLook::glasses_type || look.glasses_type > 0;
    }
    if (setting.part == MiiPart::Mole) {
        return setting.value == &MiiLook::mole_type || look.mole_type > 0;
    }
    if (setting.value == &MiiLook::mustache_scale || setting.value == &MiiLook::mustache_y) {
        return look.mustache_type > 0;
    }
    if (setting.value == &MiiLook::beard_color) {
        return look.mustache_type > 0 || look.beard_type > 0;
    }
    return true;
}

UIColor* ColorOf(int MiiLook::* value, int index) {
    std::array<std::uint8_t, 3> rgb;
    if (value == &MiiLook::favorite_color) {
        rgb = Honeybee::MiiFavoriteColor(index);
    } else if (value == &MiiLook::skin_color) {
        rgb = Honeybee::MiiSkinColor(index);
    } else if (value == &MiiLook::eye_color) {
        rgb = Honeybee::MiiEyeColor(index);
    } else if (value == &MiiLook::mouth_color) {
        rgb = Honeybee::MiiLipColor(index);
    } else if (value == &MiiLook::glasses_color) {
        rgb = Honeybee::MiiGlassesColor(index);
    } else {
        rgb = Honeybee::MiiHairColor(index);
    }
    return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1];
}

/// The settings chosen from pictures, and the part of the head their pictures show: its middle,
/// and how much there is above and below
struct PictureSetting {
    int MiiLook::* value;
    float middle;
    float half;
};
constexpr PictureSetting PictureSettings[] = {
    {&MiiLook::face_type, 32, 45},     {&MiiLook::hair_style, 32, 45},
    {&MiiLook::eye_type, 32, 20},      {&MiiLook::brow_style, 40, 20},
    {&MiiLook::nose_type, 24, 14},     {&MiiLook::mouth_type, 15, 14},
    {&MiiLook::mustache_type, 14, 18}, {&MiiLook::beard_type, 16, 32},
    {&MiiLook::glasses_type, 32, 28},  {&MiiLook::wrinkles, 26, 30},
    {&MiiLook::makeup, 26, 30},
};

const PictureSetting* PictureSettingOf(int MiiLook::* value) {
    for (const PictureSetting& setting : PictureSettings) {
        if (setting.value == value) {
            return &setting;
        }
    }
    return nullptr;
}

/// An amber ring on the chosen one
void Mark(UIView* view, bool chosen) {
    view.layer.borderColor = (chosen ? AmberColor() : CreamColor()).CGColor;
    view.layer.borderWidth = chosen ? 3.5 : 1;
    view.accessibilityTraits =
        UIAccessibilityTraitButton | (chosen ? UIAccessibilityTraitSelected : 0);
}

} // Anonymous namespace

// ---------------------------------------------------------------------------------------------

/// Pictures to choose a part from, each the Mii with that part, in two rows
@interface MiiChoices : UIView <UICollectionViewDataSource, UICollectionViewDelegate>
- (instancetype)initWithLook:(const MiiLook&)look
                     setting:(const MiiSetting*)setting
                      picked:(void (^)(int))picked;
@end

@implementation MiiChoices {
    MiiLook _look;
    const MiiSetting* _setting;
    PictureSetting _picture;
    void (^_picked)(int);
    UICollectionView* _list;
    UICollectionViewFlowLayout* _layout;
    NSMutableDictionary<NSNumber*, UIImage*>* _pictures;
    NSMutableSet<NSNumber*>* _asked;
    int _chosen;
}

- (instancetype)initWithLook:(const MiiLook&)look
                     setting:(const MiiSetting*)setting
                      picked:(void (^)(int))picked {
    self = [super initWithFrame:CGRectZero];
    _look = look;
    _setting = setting;
    _picture = *PictureSettingOf(setting->value);
    _picked = [picked copy];
    _pictures = [NSMutableDictionary dictionary];
    _asked = [NSMutableSet set];
    _chosen = look.*(setting->value);

    _layout = [[UICollectionViewFlowLayout alloc] init];
    _layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    _layout.minimumLineSpacing = 8;
    _layout.minimumInteritemSpacing = 8;
    _layout.sectionInset = UIEdgeInsetsMake(0, 16, 0, 16);
    _list = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:_layout];
    _list.backgroundColor = UIColor.clearColor;
    _list.showsHorizontalScrollIndicator = NO;
    _list.dataSource = self;
    _list.delegate = self;
    [_list registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"choice"];
    [self addSubview:_list];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (CGRectEqualToRect(_list.frame, self.bounds)) {
        return;
    }
    const CGFloat side = std::floor((self.bounds.size.height - _layout.minimumLineSpacing) / 2);
    _layout.itemSize = CGSizeMake(std::max<CGFloat>(side, 1), std::max<CGFloat>(side, 1));
    _list.frame = self.bounds;
    [_list layoutIfNeeded];
    [_list scrollToItemAtIndexPath:[NSIndexPath indexPathForItem:_chosen inSection:0]
                  atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally
                          animated:NO];
}

- (NSInteger)collectionView:(UICollectionView*)collectionView
     numberOfItemsInSection:(NSInteger)section {
    return _setting->max + 1;
}

- (UICollectionViewCell*)collectionView:(UICollectionView*)collectionView
                 cellForItemAtIndexPath:(NSIndexPath*)indexPath {
    UICollectionViewCell* const cell =
        [collectionView dequeueReusableCellWithReuseIdentifier:@"choice" forIndexPath:indexPath];
    const int value = static_cast<int>(indexPath.item);
    UIImageView* view = (UIImageView*)[cell.contentView viewWithTag:1];
    if (!view) {
        view = [[UIImageView alloc] initWithFrame:cell.contentView.bounds];
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        view.tag = 1;
        [cell.contentView addSubview:view];
        cell.contentView.backgroundColor = TileColor();
        cell.contentView.layer.cornerRadius = 10;
        cell.contentView.clipsToBounds = YES;
        cell.layer.cornerRadius = 10;
    }
    Mark(cell, value == _chosen);
    cell.accessibilityLabel =
        [NSString stringWithFormat:@"%@ %d", TitleOf(*_setting), value + 1];
    cell.isAccessibilityElement = YES;
    NSNumber* const key = @(value);
    view.image = _pictures[key];
    if (!view.image && ![_asked containsObject:key]) {
        [_asked addObject:key];
        MiiLook look = _look;
        look.*(_setting->value) = value;
        const PictureSetting picture = _picture;
        const CGFloat scale = self.traitCollection.displayScale;
        const int pixels = static_cast<int>(_layout.itemSize.width * scale);
        __weak MiiChoices* const weak_self = self;
        static dispatch_queue_t const queue =
            dispatch_queue_create("honeybee.mii.pictures", DISPATCH_QUEUE_SERIAL);
        dispatch_async(queue, ^{
          if (!weak_self) {
              return;
          }
          UIImage* const image =
              MiiPicture(look, picture.middle, picture.half, pixels, AmberColor());
          dispatch_async(dispatch_get_main_queue(), ^{
            [weak_self show:image for:value];
          });
        });
    }
    return cell;
}

- (void)show:(UIImage*)image for:(int)value {
    if (!image) {
        return;
    }
    _pictures[@(value)] = image;
    UICollectionViewCell* const cell =
        [_list cellForItemAtIndexPath:[NSIndexPath indexPathForItem:value inSection:0]];
    ((UIImageView*)[cell.contentView viewWithTag:1]).image = image;
}

- (void)collectionView:(UICollectionView*)collectionView
    didSelectItemAtIndexPath:(NSIndexPath*)indexPath {
    _chosen = static_cast<int>(indexPath.item);
    for (UICollectionViewCell* cell in collectionView.visibleCells) {
        Mark(cell, [collectionView indexPathForCell:cell].item == _chosen);
    }
    PlaySound(SoundTap);
    _picked(_chosen);
}

@end

// ---------------------------------------------------------------------------------------------

@interface MiiMaker () <PadPage>
@end

@implementation MiiMaker {
    MiiLook _mii;
    MiiLook _before; ///< As it was when this was opened
    void (^_done)(void);
    bool _after_page;
    bool _appeared;
    bool _asking;
    int _category;
    const MiiSetting* _setting;

    HoneycombBackground* _background;
    MiiFigureView* _figure;
    BottomFade* _fade;
    UILabel* _title;
    NSArray<UIButton*>* _tiles;
    DashedRing* _ring;
    UIView* _panel;
    UIScrollView* _strip;
    UIStackView* _chips;
    std::vector<const MiiSetting*> _shown; // By chip
    UIView* _control;
    LookButton* _finish;
    UILabel* _question;
    LookButton* _no;
    LookButton* _yes;
}

- (instancetype)initWithMii:(const MiiLook&)mii
                  afterPage:(bool)after_page
                       done:(void (^)(void))done {
    self = [super initWithNibName:nil bundle:nil];
    _mii = mii;
    _before = mii;
    _after_page = after_page;
    _done = [done copy];
    _category = NoCategory;
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return Upright();
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    self.view.clipsToBounds = YES;
    __weak MiiMaker* const weak_self = self;
    AskBeforeLeaving(self, ^bool {
      MiiMaker* const maker = weak_self;
      return maker && !(maker->_mii == maker->_before);
    });

    _background = [[HoneycombBackground alloc] init];
    [self.view addSubview:_background];
    _figure = [[MiiFigureView alloc] initWithFrame:self.view.bounds];
    _figure.look = _mii;
    [_figure spinIn];
    [self.view addSubview:_figure];

    NSMutableArray<UIButton*>* const tiles = [NSMutableArray array];
    for (int i = 0; i < static_cast<int>(PartGroups().size()); ++i) {
        const PartGroup& group = PartGroups()[i];
        UIButton* const tile = [UIButton buttonWithType:UIButtonTypeCustom];
        tile.backgroundColor = TileColor();
        tile.tintColor = CreamColor();
        tile.layer.cornerRadius = 9;
        tile.accessibilityLabel = @(group.name);
        [tile setImage:LookImage(@(group.picture)) forState:UIControlStateNormal];
        tile.imageView.contentMode = UIViewContentModeScaleAspectFit;
        [tile addAction:[UIAction actionWithHandler:^(UIAction*) {
                [weak_self tapCategory:i];
              }]
            forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:tile];
        [tiles addObject:tile];
    }
    _tiles = tiles;
    _ring = [[DashedRing alloc] init];
    _ring.color = AmberColor();
    _ring.lineWidth = 1.4;
    _ring.corner = 12;
    _ring.userInteractionEnabled = NO;
    _ring.hidden = YES;
    [self.view addSubview:_ring];

    _fade = [[BottomFade alloc] init];
    [self.view addSubview:_fade];

    _panel = [[UIView alloc] init];
    _panel.backgroundColor = [PanelColor() colorWithAlphaComponent:0.86];
    _panel.layer.cornerRadius = 30;
    _panel.clipsToBounds = YES;
    _panel.hidden = YES;
    [self.view addSubview:_panel];
    _strip = [[UIScrollView alloc] init];
    _strip.showsHorizontalScrollIndicator = NO;
    _strip.contentInset = UIEdgeInsetsMake(0, 16, 0, 16);
    [_panel addSubview:_strip];
    _chips = [[UIStackView alloc] init];
    _chips.spacing = 6;
    [_strip addSubview:_chips];

    _finish = [[LookButton alloc] initWithTitle:@"Done!"
                                           main:true
                                           size:29
                                         tapped:^{
                                           [weak_self ask:true];
                                         }];
    _finish.sound = SoundTap;
    _question = MakeLabel(@"Are you sure?", 28, LookSemiBold, CreamColor());
    _no = [[LookButton alloc] initWithTitle:@"Not Yet"
                                       main:false
                                       size:26
                                     tapped:^{
                                       [weak_self ask:false];
                                     }];
    _no.sound = SoundBack;
    _yes = [[LookButton alloc] initWithTitle:@"Yes!"
                                        main:true
                                        size:26
                                      tapped:^{
                                        [weak_self accept];
                                      }];
    for (UIView* view in @[ _finish, _question, _no, _yes ]) {
        view.translatesAutoresizingMaskIntoConstraints = YES;
        [self.view addSubview:view];
    }
    for (UIView* view in @[ _question, _no, _yes ]) {
        view.alpha = 0;
    }

    _title = MakeLabel(@"Let’s make a Mii!", 29, LookSemiBold, CreamColor());
    _title.translatesAutoresizingMaskIntoConstraints = YES;
    _title.accessibilityTraits |= UIAccessibilityTraitHeader;
    [self.view addSubview:_title];
    [self markTiles];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    DressBar(self.navigationController.navigationBar);
    if (!_appeared) {
        [self.view layoutIfNeeded];
        [self hideBeforeEntrance];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    SetSwipesBack(self, false); // The Mii is turned that way.
    if (!_appeared) {
        _appeared = true;
        [self enter];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    SetSwipesBack(self, true);
}

// Coming in ---------------------------------------------------------------------------------------

- (void)hideBeforeEntrance {
    const CGFloat away =
        UIAccessibilityIsReduceMotionEnabled() ? 0 : self.view.bounds.size.width / 3;
    for (UIButton* tile in _tiles) {
        tile.transform = CGAffineTransformMakeTranslation(away, 0);
    }
    _finish.alpha = 0;
    if (_after_page) {
        _title.alpha = 0;
        _background.alpha = 0;
        _fade.alpha = 0;
    }
}

- (void)enter {
    if (_after_page) {
        // The page before has the title in its middle, on black.
        constexpr CGFloat TitleBefore = 952;
        constexpr CGFloat SizeBefore = 42.0 / 29;
        const CGFloat down =
            self.view.bounds.size.height * TitleBefore / PageHeight - _title.center.y;
        if (!UIAccessibilityIsReduceMotionEnabled()) {
            _title.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, down),
                                                      SizeBefore, SizeBefore);
        }
        _title.alpha = 1;
    }
    [UIView animateWithDuration:0.8
                          delay:0
         usingSpringWithDamping:0.86
          initialSpringVelocity:0
                        options:0
                     animations:^{
                       self->_title.transform = CGAffineTransformIdentity;
                       self->_background.alpha = 1;
                       self->_fade.alpha = 1;
                     }
                     completion:nil];
    NSTimeInterval delay = 0.7;
    for (UIButton* tile in _tiles) {
        [UIView animateWithDuration:0.6
                              delay:delay
             usingSpringWithDamping:0.75
              initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                           tile.transform = CGAffineTransformIdentity;
                         }
                         completion:nil];
        delay += 0.05;
    }
    [UIView animateWithDuration:0.4
                          delay:delay
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                       self->_finish.alpha = 1;
                     }
                     completion:nil];
}

// Where things are --------------------------------------------------------------------------------

/// Sets a view's place so that it stays right while the view is moved by its transform.
static void Put(UIView* view, CGRect frame) {
    view.bounds = CGRectMake(0, 0, frame.size.width, frame.size.height);
    view.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    const CGSize size = self.view.bounds.size;
    const CGFloat scale = std::min(DesignScale(size), size.width / 440) / 3;
    const auto down = [size](CGFloat y) { return size.height * y / PageHeight; };
    _background.frame = self.view.bounds;
    _figure.frame = self.view.bounds;
    _fade.frame = self.view.bounds;

    const CGFloat top = self.view.safeAreaInsets.top; // Below the bar with the back button
    Put(_title, CGRectMake(0, top - 44, size.width, 44));

    // The side menu ends above the panel.
    const CGFloat panel_top = down(1842);
    const CGFloat first = std::max(top + 14, down(285));
    const CGFloat step = std::min(185 * scale, (panel_top - 10 - first) / _tiles.count);
    const CGFloat side = step * 167 / 185;
    for (NSUInteger i = 0; i < _tiles.count; ++i) {
        Put(_tiles[i], CGRectMake(size.width - 64 * scale - side, first + step * i, side, side));
    }
    if (_category != NoCategory) {
        Put(_ring, CGRectInset(_tiles[_category].frame, -4, -4));
    }

    const CGRect finish = CGRectMake((size.width - 782 * scale) / 2, down(2651) - 93 * scale,
                                     782 * scale, 186 * scale);
    Put(_finish, finish);
    const CGFloat gap = 32 * scale;
    const CGFloat half = (finish.size.width + 120 * scale - gap) / 2;
    Put(_no, CGRectMake(size.width / 2 - gap / 2 - half, finish.origin.y, half,
                        finish.size.height));
    Put(_yes, CGRectMake(size.width / 2 + gap / 2, finish.origin.y, half, finish.size.height));
    Put(_question, CGRectMake(0, finish.origin.y - 52, size.width, 40));

    const CGFloat panel_width = 1091 * scale;
    Put(_panel, CGRectMake((size.width - panel_width) / 2, panel_top, panel_width,
                           finish.origin.y - 12 - panel_top));
    constexpr CGFloat StripTop = 12;
    constexpr CGFloat StripHeight = 34;
    _strip.frame = CGRectMake(0, StripTop, panel_width, StripHeight);
    [self fitChips];
    _control.frame = [self controlFrame];
    [self placeFigure];
}

- (CGRect)controlFrame {
    constexpr CGFloat Top = 56;
    constexpr CGFloat Bottom = 14;
    const CGSize size = _panel.bounds.size;
    return CGRectMake(0, Top, size.width, std::max<CGFloat>(size.height - Top - Bottom, 0));
}

- (void)fitChips {
    const CGSize fitting = [_chips systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    _chips.frame = CGRectMake(0, 0, fitting.width, _strip.bounds.size.height);
    _strip.contentSize = CGSizeMake(fitting.width, _strip.bounds.size.height);
}

- (void)placeFigure {
    const CGSize size = self.view.bounds.size;
    const CGFloat unit = 12.1 * std::min(size.width / PageWidth, size.height / PageHeight);
    if (_asking) {
        // All of it, in the middle
        [_figure placeChin:CGPointMake(size.width / 2, size.height * 1270 / PageHeight)
                      unit:unit * 0.9];
    } else if (_category == BodyCategory) {
        [_figure placeChin:CGPointMake(size.width * 594 / PageWidth, size.height * 985 / PageHeight)
                      unit:unit * 0.68];
    } else {
        [_figure
            placeChin:CGPointMake(size.width * 594 / PageWidth, size.height * 1362 / PageHeight)
                 unit:unit];
    }
}

// Changing something ------------------------------------------------------------------------------

- (void)markTiles {
    for (NSUInteger i = 0; i < _tiles.count; ++i) {
        const bool chosen = static_cast<int>(i) == _category;
        _tiles[i].layer.borderColor = (chosen ? AmberColor() : CreamColor()).CGColor;
        _tiles[i].layer.borderWidth = 2.1;
        _tiles[i].accessibilityTraits =
            UIAccessibilityTraitButton | (chosen ? UIAccessibilityTraitSelected : 0);
    }
    _ring.hidden = _category == NoCategory || _asking;
}

/// Opens a category's options, or closes them if they're open
- (void)tapCategory:(int)category {
    const bool closes = category == _category;
    PlaySound(closes ? SoundBack : SoundTap);
    const bool was_open = _category != NoCategory;
    _category = closes ? NoCategory : category;
    [self markTiles];
    if (!closes) {
        Put(_ring, CGRectInset(_tiles[category].frame, -4, -4));
        _setting = nullptr;
        [self showChips];
    }
    [self placeFigure];
    if (closes || !was_open) {
        [self slidePanel:!closes];
    }
}

- (void)slidePanel:(bool)in {
    const CGFloat below = self.view.bounds.size.height - _panel.center.y +
                          _panel.bounds.size.height;
    if (in && _panel.hidden) {
        _panel.transform = CGAffineTransformMakeTranslation(0, below);
    }
    _panel.hidden = NO;
    [UIView animateWithDuration:0.45
        delay:0
        usingSpringWithDamping:in ? 0.8 : 1
        initialSpringVelocity:0
        options:UIViewAnimationOptionBeginFromCurrentState |
                UIViewAnimationOptionAllowUserInteraction
        animations:^{
          self->_panel.transform =
              in ? CGAffineTransformIdentity : CGAffineTransformMakeTranslation(0, below);
        }
        completion:^(BOOL finished) {
          if (finished && !in) {
              self->_panel.hidden = YES;
          }
        }];
}

/// The names of the category's settings, of which one is shown
- (void)showChips {
    for (UIView* chip in _chips.arrangedSubviews) {
        [chip removeFromSuperview];
    }
    _shown.clear();
    for (const MiiPart part : PartGroups()[_category].parts) {
        for (const MiiSetting& setting : Honeybee::GetMiiSettings()) {
            if (setting.part == part && Matters(setting, _mii)) {
                _shown.push_back(&setting);
            }
        }
    }
    __weak MiiMaker* const weak_self = self;
    for (const MiiSetting* const setting : _shown) {
        UIButton* const chip = [UIButton buttonWithType:UIButtonTypeCustom];
        [chip setTitle:TitleOf(*setting) forState:UIControlStateNormal];
        chip.titleLabel.font = LookFont(15, LookSemiBold);
        chip.layer.cornerRadius = 15;
        const CGFloat width = std::ceil(chip.intrinsicContentSize.width) + 26;
        [chip.widthAnchor constraintEqualToConstant:width].active = YES;
        [chip addAction:[UIAction actionWithHandler:^(UIAction*) {
                PlaySound(SoundTap);
                [weak_self choose:setting];
              }]
            forControlEvents:UIControlEventTouchUpInside];
        [_chips addArrangedSubview:chip];
    }
    [self fitChips];
    if (std::ranges::find(_shown, _setting) == _shown.end()) {
        _strip.contentOffset = CGPointMake(-_strip.contentInset.left, 0);
        [self choose:_shown.front()];
    } else {
        [self markChips];
    }
}

- (void)markChips {
    for (std::size_t i = 0; i < _shown.size(); ++i) {
        UIButton* const chip = (UIButton*)_chips.arrangedSubviews[i];
        const bool chosen = _shown[i] == _setting;
        chip.backgroundColor = chosen ? AmberColor() : UIColor.clearColor;
        chip.accessibilityTraits =
            UIAccessibilityTraitButton | (chosen ? UIAccessibilityTraitSelected : 0);
        [chip setTitleColor:chosen ? TileColor() : CreamColor() forState:UIControlStateNormal];
        if (chosen) {
            [_strip scrollRectToVisible:CGRectInset(chip.frame, -30, 0) animated:YES];
        }
    }
}

- (void)choose:(const MiiSetting*)setting {
    _setting = setting;
    [self markChips];
    [_control removeFromSuperview];
    _control = [self controlFor:setting];
    _control.frame = [self controlFrame];
    [_panel addSubview:_control];
}

- (void)set:(const MiiSetting*)setting to:(int)value {
    const int fitting = std::clamp(value, 0, setting->max);
    if (_mii.*(setting->value) == fitting) {
        return;
    }
    _mii.*(setting->value) = fitting;
    _figure.look = _mii;
    if (_category == NoCategory) {
        return; // A finger was still on a slider when its category was closed.
    }
    // Some settings only matter with others.
    std::size_t matter = 0;
    for (const MiiPart part : PartGroups()[_category].parts) {
        matter += std::ranges::count_if(Honeybee::GetMiiSettings(), [&](const MiiSetting& other) {
            return other.part == part && Matters(other, _mii);
        });
    }
    if (matter != _shown.size()) {
        [self showChips];
    }
}

/// Puts a control in the middle of the room it gets
- (UIView*)centered:(UIView*)control width:(CGFloat)width {
    UIView* const room = [[UIView alloc] init];
    control.translatesAutoresizingMaskIntoConstraints = NO;
    [room addSubview:control];
    [NSLayoutConstraint activateConstraints:@[
        [control.centerXAnchor constraintEqualToAnchor:room.centerXAnchor],
        [control.centerYAnchor constraintEqualToAnchor:room.centerYAnchor],
    ]];
    if (width > 0) {
        [control.widthAnchor constraintEqualToAnchor:room.widthAnchor multiplier:width].active =
            YES;
    }
    return room;
}

- (UIView*)controlFor:(const MiiSetting*)setting {
    __weak MiiMaker* const weak_self = self;
    if (setting->color) {
        return [self centered:[self swatchesFor:setting] width:0];
    }
    if (PictureSettingOf(setting->value)) {
        return [[MiiChoices alloc] initWithLook:_mii
                                        setting:setting
                                         picked:^(int picked) {
                                           [weak_self set:setting to:picked];
                                         }];
    }
    if (setting->max == 1) {
        NSArray<NSString*>* choices = @[ @"Off", @"On" ];
        if (setting->value == &MiiLook::gender) {
            choices = @[ @"Male", @"Female" ];
        } else if (setting->value == &MiiLook::hair_flip) {
            choices = @[ @"Left", @"Right" ];
        }
        return [self centered:[self choiceFor:setting from:choices] width:0.7];
    }
    return [self centered:[self sliderFor:setting] width:0.88];
}

- (UIView*)choiceFor:(const MiiSetting*)setting from:(NSArray<NSString*>*)choices {
    UISegmentedControl* const choice = [[UISegmentedControl alloc] initWithItems:choices];
    choice.selectedSegmentIndex = _mii.*(setting->value);
    choice.selectedSegmentTintColor = AmberColor();
    choice.backgroundColor = TileColor();
    [choice setTitleTextAttributes:@{
        NSFontAttributeName : LookFont(17, LookSemiBold),
        NSForegroundColorAttributeName : CreamColor(),
    }
                          forState:UIControlStateNormal];
    [choice setTitleTextAttributes:@{
        NSFontAttributeName : LookFont(17, LookSemiBold),
        NSForegroundColorAttributeName : TileColor(),
    }
                          forState:UIControlStateSelected];
    [choice.heightAnchor constraintEqualToConstant:44].active = YES;
    __weak MiiMaker* const weak_self = self;
    [choice addAction:[UIAction actionWithHandler:^(UIAction* action) {
              PlaySound(SoundSwitch);
              UISegmentedControl* const sender = (UISegmentedControl*)action.sender;
              [weak_self set:setting to:static_cast<int>(sender.selectedSegmentIndex)];
            }]
        forControlEvents:UIControlEventValueChanged];
    return choice;
}

/// A slider that clicks from one whole number to the next, with a step down and up on its sides
- (UIView*)sliderFor:(const MiiSetting*)setting {
    UISlider* const slider = [[UISlider alloc] init];
    slider.minimumValue = 0;
    slider.maximumValue = setting->max;
    slider.value = _mii.*(setting->value);
    slider.minimumTrackTintColor = AmberColor();
    slider.maximumTrackTintColor = TileColor();
    slider.thumbTintColor = CreamColor();
    slider.accessibilityLabel = TitleOf(*setting);

    __weak MiiMaker* const weak_self = self;
    __weak UISlider* const weak_slider = slider;
    __block int shown = _mii.*(setting->value);
    void (^const set)(int, bool) = ^(int value, bool lands) {
      const int fitting = std::clamp(value, 0, setting->max);
      if (lands) {
          weak_slider.value = fitting;
      }
      if (fitting != shown) {
          shown = fitting;
          PlaySound(SoundDial);
          [weak_self set:setting to:fitting];
      }
    };
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) {
              set(static_cast<int>(std::lround(weak_slider.value)), false);
            }]
        forControlEvents:UIControlEventValueChanged];
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) {
              set(static_cast<int>(std::lround(weak_slider.value)), true);
            }]
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];

    const auto step = ^UIButton*(NSString* symbol, NSString* label, int by) {
      UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
      [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
      button.tintColor = CreamColor();
      button.accessibilityLabel = label;
      [button.widthAnchor constraintEqualToConstant:44].active = YES;
      [button.heightAnchor constraintEqualToConstant:44].active = YES;
      [button addAction:[UIAction actionWithHandler:^(UIAction*) {
                set(shown + by, true);
              }]
          forControlEvents:UIControlEventTouchUpInside];
      return button;
    };
    UIStackView* const row = [[UIStackView alloc] initWithArrangedSubviews:@[
        step(@"minus", @"Less", -1), slider, step(@"plus", @"More", 1)
    ]];
    row.spacing = 4;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

/// Colors to choose from, in one or two rows
- (UIView*)swatchesFor:(const MiiSetting*)setting {
    constexpr int MostInRow = 6;
    const int count = setting->max + 1;
    const int in_row = count <= MostInRow ? count : (count + 1) / 2;
    UIStackView* const rows = [[UIStackView alloc] init];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.spacing = 14;
    rows.alignment = UIStackViewAlignmentCenter;
    __weak UIStackView* const weak_rows = rows;
    __weak MiiMaker* const weak_self = self;
    UIStackView* row = nil;
    for (int i = 0; i < count; ++i) {
        if (i % in_row == 0) {
            row = [[UIStackView alloc] init];
            row.spacing = 11;
            [rows addArrangedSubview:row];
        }
        UIButton* const swatch = [UIButton buttonWithType:UIButtonTypeCustom];
        swatch.backgroundColor = ColorOf(setting->value, i);
        constexpr CGFloat Size = 42;
        swatch.layer.cornerRadius = Size / 2;
        Mark(swatch, i == _mii.*(setting->value));
        swatch.accessibilityLabel = [NSString stringWithFormat:@"Color %d", i + 1];
        [swatch.widthAnchor constraintEqualToConstant:Size].active = YES;
        [swatch.heightAnchor constraintEqualToConstant:Size].active = YES;
        [swatch addAction:[UIAction actionWithHandler:^(UIAction* action) {
                  for (UIStackView* line in weak_rows.arrangedSubviews) {
                      for (UIView* other in line.arrangedSubviews) {
                          Mark(other, other == action.sender);
                      }
                  }
                  PlaySound(SoundTap);
                  [weak_self set:setting to:i];
                }]
            forControlEvents:UIControlEventTouchUpInside];
        [row addArrangedSubview:swatch];
    }
    return rows;
}

// With a controller ------------------------------------------------------------------------------

- (NSArray<UIView*>*)padPlaces {
    if (_asking) {
        return @[ _no, _yes ];
    }
    return _category == NoCategory ? [_tiles arrayByAddingObject:_finish]
                                   : @[ _control, _finish ];
}

- (bool)padPressed:(PadButton)button {
    if (_asking) {
        if (button == PadBack) {
            PlaySound(SoundBack);
            [self ask:false];
            return true;
        }
        return false;
    }
    switch (button) {
    case PadL1:
    case PadR1: {
        const int count = static_cast<int>(_tiles.count);
        const int step = button == PadL1 ? -1 : 1;
        const int from = _category == NoCategory && step < 0 ? count : _category;
        [self tapCategory:(from + step + count) % count];
        return true;
    }
    case PadL2:
    case PadR2: {
        if (_category == NoCategory) {
            return true;
        }
        const auto at = std::ranges::find(_shown, _setting) - _shown.begin();
        const auto count = static_cast<std::ptrdiff_t>(_shown.size());
        const auto next = std::clamp<std::ptrdiff_t>(at + (button == PadL2 ? -1 : 1), 0, count - 1);
        if (next != at) {
            PlaySound(SoundTap);
            [self choose:_shown[static_cast<std::size_t>(next)]];
        }
        return true;
    }
    case PadStart:
        PlaySound(SoundTap);
        [self ask:true];
        return true;
    default:
        return false;
    }
}

- (void)padTurned:(CGPoint)stick seconds:(NSTimeInterval)seconds {
    constexpr float RadiansPerSecond = 4.5f;
    [_figure turnBy:static_cast<float>(stick.x * seconds) * RadiansPerSecond];
}

// Done --------------------------------------------------------------------------------------------

/// Asks whether it's done while the Mii wonders too, or goes back to changing it
- (void)ask:(bool)asks {
    _asking = asks;
    if (_category != NoCategory) {
        [self slidePanel:!asks];
    }
    _figure.mood = asks ? MiiMood::Thinking : MiiMood::Calm;
    [self placeFigure];
    [self markTiles];
    [self.navigationItem setHidesBackButton:asks animated:YES];
    const CGFloat away = self.view.bounds.size.width / 3;
    [UIView animateWithDuration:0.4
                          delay:0
         usingSpringWithDamping:0.9
          initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                       for (UIButton* tile in self->_tiles) {
                           tile.transform = asks ? CGAffineTransformMakeTranslation(away, 0)
                                                 : CGAffineTransformIdentity;
                       }
                       self->_finish.alpha = asks ? 0 : 1;
                       for (UIView* view in @[ self->_question, self->_no, self->_yes ]) {
                           view.alpha = asks ? 1 : 0;
                       }
                     }
                     completion:nil];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification,
                                    asks ? _question : _finish);
}

- (void)accept {
    if (!Honeybee::SaveOwnMii(_mii)) {
        [self ask:false];
        ShowNotice(self.view.window, @"The Mii couldn't be saved.", nil);
        return;
    }
    _figure.mood = MiiMood::Happy;
    self.view.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.25
                     animations:^{
                       for (UIView* view in @[ self->_question, self->_no, self->_yes ]) {
                           view.alpha = 0;
                       }
                     }];
    constexpr double Celebration = 2;
    __weak MiiMaker* const weak_self = self;
    const auto after = static_cast<int64_t>(Celebration * NSEC_PER_SEC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, after), dispatch_get_main_queue(), ^{
      MiiMaker* const maker = weak_self;
      if (maker) {
          maker->_done();
      }
    });
}

@end
