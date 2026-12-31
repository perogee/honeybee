// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <vector>
#import "honeybee/ios/banner_view.h"
#import "honeybee/ios/import_view.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/menu_pad.h"
#import "honeybee/ios/mii_maker.h"
#import "honeybee/ios/mii_view.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/profile_card.h"
#import "honeybee/ios/setup.h"
#import "honeybee/ios/sounds.h"
#include "honeybee/own_mii.h"
#include "video_core/renderer_metal/mtl_ahead.h"

namespace {

NSString* const DoneKey = @"setup done";

/// The design's page, in thirds of a point
constexpr CGFloat PageWidth = 1320, PageHeight = 2868;

struct Place {
    UIView* view;
    CGFloat x, y, width, height;
    CGFloat anchor; ///< Moves with the screen's height; `y` keeps its distance to it
};

/// The pages are bigger on an iPad, so their text is too. In a window that's smaller than this
/// scale, what's on them shrinks.
constexpr CGFloat LeastPadScale = 1.1;
CGFloat TextSize(CGFloat size) {
    return OnPad() ? size * 1.2 : size;
}

UILabel* MakeText(NSString* text, CGFloat size, LookWeight weight, UIColor* color) {
    return MakeLabel(text, TextSize(size), weight, color);
}

/// How a page comes
enum class Change { None, Painted, Faded };

} // Anonymous namespace

bool SetupDone() {
    return [NSUserDefaults.standardUserDefaults boolForKey:DoneKey];
}

/// One page of the setup. What's on it keeps its place in the design, for screens of any height.
@interface SetupPage : UIView <PadTouchable>
- (instancetype)initWithHoneycomb:(bool)honeycomb;
/// What's added next keeps its distance to this height in the design, however high the screen is,
/// for things that belong together. 0 ends that.
@property(nonatomic) CGFloat anchor;
/// When it's touched where nothing else is
@property(nonatomic, copy) void (^touched)(void);
/// The middle and size are in the design's pixels. A height of 0 fits the text.
- (void)add:(UIView*)view x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width height:(CGFloat)height;
@end

@implementation SetupPage {
    std::vector<Place> _places;
    NSArray<UIView*>* _behind;
}

- (instancetype)initWithHoneycomb:(bool)honeycomb {
    self = [super initWithFrame:CGRectZero];
    self.backgroundColor = UIColor.blackColor;
    if (honeycomb) {
        _behind = @[ [[HoneycombBackground alloc] init], [[BottomFade alloc] init] ];
        for (UIView* view in _behind) {
            [self addSubview:view];
        }
    }
    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                       action:@selector(tapped)]];
    return self;
}

- (void)tapped {
    [self endEditing:YES];
    if (_touched) {
        _touched();
    }
}

- (void)add:(UIView*)view x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width height:(CGFloat)height {
    view.translatesAutoresizingMaskIntoConstraints = YES;
    [self addSubview:view];
    _places.push_back({view, x, y, width, height, _anchor == 0 ? y : _anchor});
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGSize size = self.bounds.size;
    for (UIView* view in _behind) {
        view.frame = self.bounds;
    }
    const CGFloat scale = std::min(DesignScale(size), size.width / 440) / 3;
    const CGFloat shrunk = OnPad() ? std::min<CGFloat>(scale * 3 / LeastPadScale, 1) : 1;
    for (const Place& place : _places) {
        CGSize fitting = CGSizeMake(place.width * scale, place.height * scale);
        if (place.width == PageWidth) {
            fitting.width = size.width; // From one edge to the other
        }
        if (place.height == 0) {
            const CGSize room = CGSizeMake(fitting.width / shrunk, CGFLOAT_MAX);
            fitting.height = [place.view sizeThatFits:room].height * shrunk;
        }
        if ([place.view isKindOfClass:ProfileCard.class]) {
            const CGFloat bigger = fitting.width / place.view.bounds.size.width;
            place.view.transform = CGAffineTransformMakeScale(bigger, bigger);
        } else {
            place.view.bounds =
                CGRectMake(0, 0, fitting.width / shrunk, fitting.height / shrunk);
            if (OnPad()) {
                place.view.transform = CGAffineTransformMakeScale(shrunk, shrunk);
            }
        }
        place.view.center = CGPointMake(size.width / 2 + (place.x - PageWidth / 2) * scale,
                                        size.height * place.anchor / PageHeight +
                                            (place.y - place.anchor) * scale);
    }
}

@end

namespace {

NSString* const PreparingText = @"preparing hive";

/// Asks on the welcome whether this device should make all shaders now.
void AskToPrepare(SetupPage* page, void (^answer)(bool)) {
    NSMutableArray<UIView*>* const views = [NSMutableArray array];
    void (^const choose)(bool) = ^(bool yes) {
      NSArray<UIView*>* const shown = [views copy];
      [views removeAllObjects];
      if (shown.count == 0) {
          return; // Already answered
      }
      [UIView animateWithDuration:0.2
          animations:^{
            for (UIView* view in shown) {
                view.alpha = 0;
            }
          }
          completion:^(BOOL) {
            for (UIView* view in shown) {
                [view removeFromSuperview];
            }
          }];
      answer(yes);
    };
    const CGFloat title_size = TextSize(19);
    LookButton* const accept = [[LookButton alloc] initWithTitle:@"Yes!"
                                                            main:true
                                                            size:title_size
                                                          tapped:^{
                                                            choose(true);
                                                          }];
    LookButton* const decline = [[LookButton alloc] initWithTitle:@"No thanks"
                                                             main:false
                                                             size:title_size
                                                           tapped:^{
                                                             choose(false);
                                                           }];
    const auto add = [&](UIView* view, CGFloat x, CGFloat y, CGFloat width, CGFloat height) {
        [views addObject:view];
        [page add:view x:x y:y width:width height:height];
    };
    constexpr CGFloat Middle = PageWidth / 2;
    add(MakeText(@"Prepare Shaders?", 30, LookSemiBold, CreamColor()), Middle, 1650, 1240, 0);
    add(MakeText(@"This should help reduce stutters!", 14, LookRegular, AmberColor()), Middle, 1755,
        1100, 0);
    add(accept, 367, 1950, 499, 120);
    add(decline, 953, 1950, 499, 120);
    [page layoutIfNeeded];
    page.isAccessibilityElement = NO; // What's on it can be read, then.
    for (UIView* view in views) {
        view.alpha = 0;
    }
    [UIView animateWithDuration:0.3
                     animations:^{
                       for (UIView* view in views) {
                           view.alpha = 1;
                       }
                     }];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, views.firstObject);
}

/// Calls `next` once the shaders are made, with `sign` shown until then: those every game needs, or
/// all of them. `text` is the sign's.
void WaitForShaders(UIView* sign, UILabel* text, CFTimeInterval until, void (^next)(void)) {
    if (const auto percent = Metal::PreparedPercent()) {
        text.text = [NSString stringWithFormat:@"%@ %d%%", PreparingText, *percent];
    }
    if (!Metal::IsPreparing() || CACurrentMediaTime() >= until) {
        [UIView animateWithDuration:0.2
                         animations:^{
                           sign.alpha = 0;
                         }];
        next();
        return;
    }
    if (sign.alpha == 0) {
        [UIView animateWithDuration:0.3
                         animations:^{
                           sign.alpha = 1;
                         }];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(),
                   ^{
                     WaitForShaders(sign, text, until, next);
                   });
}

/**
 * The welcome, which draws itself once it's shown. It stays until the shaders are made, but not
 * for long if that takes unusually long; the rest is made while the app is used.
 * @param rest How long it stays after that, in seconds
 * @param next Runs once, after that or when it's touched
 */
SetupPage* MakeWelcome(double rest, void (^next)(void)) {
    SetupPage* const page = [[SetupPage alloc] initWithHoneycomb:false];
    page.anchor = 1264; // Between the lines
    UIColor* const olive =
        [UIColor colorWithRed:0x65 / 255.0 green:0x68 / 255.0 blue:0x10 / 255.0 alpha:1];
    for (const bool upper : {true, false}) {
        DashedLine* const line = [[DashedLine alloc] init];
        line.lineWidth = 2.33;
        line.color = olive;
        line.toTheRight = upper;
        [page add:line x:PageWidth / 2 y:upper ? 1156 : 1372 width:PageWidth height:12];
    }
    struct Word {
        NSString* name;
        CGFloat x, y, width, height;
        UIColor* color;
        MenuSound sound;
    };
    UIColor* const orange =
        [UIColor colorWithRed:0xff / 255.0 green:0xc1 / 255.0 blue:0x49 / 255.0 alpha:1];
    const Word words[] = {
        {@"word_welcome", 408, 955, 422, 121, orange, SoundPencil3},
        {@"word_to", 574, 1076, 89, 63, orange, SoundPencil4},
        {@"word_honeybee", 80, 978, 1171, 532, CreamColor(), SoundPencil1},
    };
    NSMutableArray<UIImageView*>* const views = [NSMutableArray array];
    for (const Word& word : words) {
        UIImageView* const view = [[UIImageView alloc] initWithImage:LookImage(word.name)];
        view.tintColor = word.color;
        view.hidden = YES;
        view.isAccessibilityElement = NO;
        [views addObject:view];
        [page add:view
                x:word.x + word.width / 2
                y:word.y + word.height / 2
            width:word.width
           height:word.height];
    }
    UIActivityIndicatorView* const spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = AmberColor();
    [spinner startAnimating];
    UILabel* const text = MakeText(PreparingText, 14, LookRegular, AmberColor());
    UIStackView* const sign =
        [[UIStackView alloc] initWithArrangedSubviews:@[ spinner, text ]];
    sign.axis = UILayoutConstraintAxisVertical;
    sign.alignment = UIStackViewAlignmentCenter;
    sign.spacing = 8;
    sign.alpha = 0;
    [page add:sign x:PageWidth / 2 y:1600 width:900 height:180];
    page.isAccessibilityElement = YES;
    page.accessibilityLabel = @"Welcome to Honeybee";
    constexpr CFTimeInterval Longest = 20;
    const CFTimeInterval until = CACurrentMediaTime() + Longest;
    __weak SetupPage* const weak_page = page;
    __block bool over = false;
    __block bool left = false;
    void (^const go_on)(void) = ^{
      if (!over) {
          over = true;
          void (^const leave)(void) = ^{
            left = true;
            next();
          };
          if (!Metal::CanPrepareEverything()) {
              WaitForShaders(sign, text, until, leave);
              return;
          }
          AskToPrepare(weak_page, ^(bool yes) {
            if (!yes) {
                Metal::PrepareNoMore();
                leave(); // The rest is made while the app is used.
                return;
            }
            Metal::PrepareEverything();
            UIApplication* const app = UIApplication.sharedApplication;
            app.idleTimerDisabled = YES; // It would stop with the screen.
            WaitForShaders(sign, text, INFINITY, ^{
              app.idleTimerDisabled = NO;
              leave();
            });
          });
      }
    };
    page.touched = go_on;
    double at = 0.5;
    for (NSUInteger i = 0; i < views.count; ++i) {
        const double takes = i == 2 ? 0.65 : i == 0 ? 0.42 : 0.26;
        UIImageView* const view = views[i];
        const MenuSound sound = words[i].sound;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(at * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         if (!left) {
                             PlaySound(sound);
                             PaintIn(view, 0, takes, nil);
                         }
                       });
        at += takes + 0.12;
    }
    at += rest;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(at * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), go_on);
    return page;
}

} // Anonymous namespace

@interface SetupController : UIViewController
- (instancetype)initOnlyAsking:(bool)only_asking;
@end

/// Only upright, also with the Mii maker in it
@interface SetupNavigation : UINavigationController
@end

@implementation SetupNavigation
- (UIViewController*)popViewControllerAnimated:(BOOL)animated {
    PlaySound(SoundBack);
    return [super popViewControllerAnimated:animated];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return Upright();
}
@end

@implementation SetupController {
    bool _only_asking;
    SetupPage* _page;
    bool _welcomed;
    ProfileCard* _card;
    LookButton* _saveCard;
}

- (instancetype)initOnlyAsking:(bool)only_asking {
    self = [super initWithNibName:nil bundle:nil];
    _only_asking = only_asking;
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
    if (_only_asking) {
        [self showOnline];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!_page) {
        [self showWelcome];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _page.frame = self.view.bounds;
}

- (void)turnTo:(SetupPage*)page change:(Change)change {
    SetupPage* const before = _page;
    before.userInteractionEnabled = NO;
    _page = page;
    page.frame = self.view.bounds;
    [self.view addSubview:page];
    [page layoutIfNeeded];
    if (change == Change::Painted) {
        PlaySound(SoundPencil2);
        PaintIn(page, 0, 0.7, ^{
          [before removeFromSuperview];
        });
    } else if (change == Change::Faded && before) {
        page.alpha = 0;
        [UIView animateWithDuration:0.45
            animations:^{
              page.alpha = 1;
            }
            completion:^(BOOL) {
              [before removeFromSuperview];
            }];
    } else {
        [before removeFromSuperview];
    }
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, page);
}

/// A text that can be tapped
- (UIButton*)smallButton:(NSString*)title tapped:(void (^)(void))tapped {
    UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIFont* const font = LookFont(TextSize(14), LookRegular);
    [button setAttributedTitle:[[NSAttributedString alloc]
                                   initWithString:title
                                       attributes:@{
                                           NSFontAttributeName : font,
                                           NSForegroundColorAttributeName : AmberColor(),
                                       }]
                      forState:UIControlStateNormal];
    void (^const action)(void) = [tapped copy];
    [button addAction:[UIAction actionWithHandler:^(UIAction*) {
              PlaySound(SoundTap);
              action();
            }]
        forControlEvents:UIControlEventTouchUpInside];
    return button;
}

// Welcome -----------------------------------------------------------------------------------------

- (void)showWelcome {
    __weak SetupController* const weak_self = self;
    [self turnTo:MakeWelcome(1.5,
                             ^{
                               [weak_self showImport];
                             })
          change:Change::None];
}

// One stop shop -----------------------------------------------------------------------------------

- (void)showImport {
    if (_welcomed) {
        return;
    }
    _welcomed = true;
    SetupPage* const page = [[SetupPage alloc] initWithHoneycomb:false];
    [page add:MakeText(@"One Stop Shop!", 42, LookRegular, CreamColor())
             x:PageWidth / 2
             y:952
         width:1240
        height:0];
    UILabel* const text =
        MakeText(@"Choose a directory and Honeybee will automatically detect games, updates, DLC "
                 @"and Mii data for a smooth setup process!",
                 14, LookRegular, AmberColor());
    [page add:text x:PageWidth / 2 y:1137 width:1100 height:0];
    ImportView* const bar = [[ImportView alloc] init];
    bar.hidden = YES;
    [page add:bar x:PageWidth / 2 y:1423 width:900 height:150];

    __weak SetupController* const weak_self = self;
    __weak UILabel* const weak_text = text;
    __block __weak LookButton* weak_choose;
    UIButton* const skip = [self smallButton:@"Skip"
                                      tapped:^{
                                        [weak_self showProfile];
                                      }];
    LookButton* const choose = [[LookButton alloc]
        initWithTitle:@"Select Directory"
                 main:false
                 size:TextSize(26)
               tapped:^{
                 ChooseFiles(weak_self, true, ^(NSArray<NSURL*>* urls) {
                   weak_choose.hidden = YES;
                   skip.hidden = YES;
                   bar.hidden = NO;
                   ImportShownIn(bar, urls, ^(ImportResult* result) {
                     bar.hidden = YES;
                     [weak_self imported:result
                                    text:weak_text
                                   again:^{
                                     weak_choose.hidden = NO;
                                     skip.hidden = NO;
                                   }];
                   });
                 });
               }];
    weak_choose = choose;
    [page add:choose x:PageWidth / 2 y:1423 width:782 height:186];
    [page add:skip x:PageWidth / 2 y:1590 width:500 height:130];
    [self turnTo:page change:Change::Painted];
}

- (void)imported:(ImportResult*)result text:(UILabel*)text again:(void (^)(void))again {
    NSString* const found = [result describe];
    const bool useful = found || result.known > 0;
    PrepareBanners(); // The rest of the setup leaves it the time.
    PlaySound(useful ? SoundConfirm : SoundBack);
    if (found) {
        text.text = [@"Found: " stringByAppendingString:found];
    } else if (useful) {
        text.text = @"Everything in it is already here.";
    } else if (result.problems.count > 0) {
        text.text = @"Nothing could be imported.";
    } else {
        text.text = @"There was nothing in it that Honeybee can use.";
    }
    [_page setNeedsLayout];
    if (!useful) {
        again();
        TellProblems(self, result, nil);
        return;
    }
    __weak SetupController* const weak_self = self;
    void (^const go_on)(void) = ^{
      if (result.miiData) {
          [weak_self showMiiPrompt];
      } else {
          [weak_self showProfile];
      }
    };
    if (result.problems.count > 0) {
        // They're read before it goes on.
        LookButton* const next = [[LookButton alloc] initWithTitle:@"Continue"
                                                              main:true
                                                              size:TextSize(26)
                                                            tapped:go_on];
        [_page add:next x:PageWidth / 2 y:1423 width:782 height:186];
        TellProblems(self, result, nil);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(1.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), go_on);
}

// The Mii -----------------------------------------------------------------------------------------

- (void)showMiiPrompt {
    PrepareMiis();
    SetupPage* const page = [[SetupPage alloc] initWithHoneycomb:false];
    [page add:MakeText(@"Let’s Make a Mii!", 42, LookRegular, CreamColor())
             x:PageWidth / 2
             y:952
         width:1240
        height:0];
    [page add:MakeText(@"Set a Mii for everyone to see!", 14, LookRegular, AmberColor())
             x:PageWidth / 2
             y:1060
         width:1100
        height:0];
    __weak SetupController* const weak_self = self;
    LookButton* const create = [[LookButton alloc] initWithTitle:@"Create a Mii"
                                                            main:false
                                                            size:TextSize(26)
                                                          tapped:^{
                                                            [weak_self openMiiMaker];
                                                          }];
    [page add:create x:PageWidth / 2 y:1423 width:782 height:186];
    [page add:[self smallButton:@"Skip and go directly to Profile Setup"
                         tapped:^{
                           [weak_self showProfile];
                         }]
             x:PageWidth / 2
             y:1590
         width:1000
        height:130];
    [self turnTo:page change:Change::Painted];
}

- (void)openMiiMaker {
    __weak SetupController* const weak_self = self;
    MiiMaker* const maker =
        [[MiiMaker alloc] initWithMii:Honeybee::HasOwnLook() ? Honeybee::GetOwnMii()
                                                             : Honeybee::RandomMii()
                            afterPage:true
                                 done:^{
                                   SetupController* const setup = weak_self;
                                   [setup showProfile];
                                   [setup.navigationController popToViewController:setup
                                                                          animated:YES];
                                 }];
    [self.navigationController setNavigationBarHidden:NO animated:NO];
    [self.navigationController pushViewController:maker animated:NO];
}

// The profile -------------------------------------------------------------------------------------

- (void)showProfile {
    SetupPage* const page = [[SetupPage alloc] initWithHoneycomb:true];
    [page add:MakeText(@"Setup Profile", 30, LookSemiBold, CreamColor())
             x:PageWidth / 2
             y:693
         width:1240
        height:0];
    [page add:MakeText(@"Almost done! Tell us more about you!", 14, LookRegular, AmberColor())
             x:PageWidth / 2
             y:795
         width:1100
        height:0];
    __weak SetupController* const weak_self = self;
    ProfileCard* const card = [[ProfileCard alloc] initForScreen:self.view.bounds.size];
    card.changed = ^{
      [weak_self cardChanged];
    };
    _card = card;
    [page add:card x:PageWidth / 2 y:1218 width:1191 height:588];
    _saveCard = [[LookButton alloc] initWithTitle:@"Done!"
                                             main:true
                                             size:TextSize(29)
                                           tapped:^{
                                             [weak_self saveCard];
                                           }];
    [page add:_saveCard x:PageWidth / 2 y:1789 width:782 height:187];
    [self cardChanged];
    [self turnTo:page change:Change::Faded];
    [card slideIn];
}

- (void)cardChanged {
    _saveCard.enabled = _card.complete;
}

- (void)saveCard {
    [self.view endEditing:YES];
    if (![_card saveOn:self]) {
        return;
    }
    if (OnlineAsked()) {
        [self finish];
    } else {
        [self showOnline];
    }
}

// The question ------------------------------------------------------------------------------------

- (void)showOnline {
    SetupPage* const page = [[SetupPage alloc] initWithHoneycomb:true];
    [page add:MakeText(@"One last thing....", 30, LookSemiBold, CreamColor())
             x:PageWidth / 2
             y:693
         width:1240
        height:0];
    UILabel* const text = MakeText(@"Honeybee needs your OK so we can enable online features for "
                                   @"you!\n(We’ll never collect your data, promise!)",
                                   12, LookRegular, AmberColor());
    [page add:text x:PageWidth / 2 y:880 width:1160 height:0];
    __weak SetupController* const weak_self = self;
    const auto answer = ^(bool allowed) {
      SetOnlineAllowed(allowed);
      [weak_self finish];
    };
    [page add:[[LookButton alloc] initWithTitle:@"Yes!"
                                           main:true
                                           size:TextSize(19)
                                         tapped:^{
                                           answer(true);
                                         }]
             x:367
             y:1290
         width:499
        height:120];
    [page add:[[LookButton alloc] initWithTitle:@"No thanks"
                                           main:false
                                           size:TextSize(19)
                                         tapped:^{
                                           answer(false);
                                         }]
             x:953
             y:1290
         width:499
        height:120];
    __weak SetupPage* const weak_page = page;
    __weak UILabel* const weak_text = text;
    __block __weak UIView* weak_more;
    LookButton* const more = [[LookButton alloc]
        initWithTitle:@"More Info"
                 main:false
                 size:TextSize(19)
               tapped:^{
                 weak_text.text = OnlineFacts;
                 weak_more.hidden = YES;
                 [weak_page setNeedsLayout];
               }];
    weak_more = more;
    [page add:more x:PageWidth / 2 y:1476 width:499 height:120];
    [self turnTo:page change:Change::Faded];
}

- (void)finish {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:DoneKey];
    self.view.userInteractionEnabled = NO;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

@end

namespace {

UIViewController* Wrap(SetupController* setup) {
    SetupNavigation* const navigation =
        [[SetupNavigation alloc] initWithRootViewController:setup];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    navigation.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    return navigation;
}

} // Anonymous namespace

UIViewController* MakeSetup() {
    return Wrap([[SetupController alloc] initOnlyAsking:false]);
}

void WelcomeTo(UIView* menu, void (^done)(void)) {
    __block SetupPage* page = nil;
    page = MakeWelcome(0.7, ^{
      SetupPage* const shown = page;
      page = nil;
      shown.userInteractionEnabled = NO;
      PlaySound(SoundPencil2);
      PaintIn(menu, 0, 0.7, ^{
        [shown removeFromSuperview];
        done();
      });
      UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, menu);
    });
    page.frame = menu.frame;
    page.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [menu.superview insertSubview:page belowSubview:menu];
    menu.hidden = YES;
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, page);
}

UIViewController* MakeOnlineQuestion() {
    return Wrap([[SetupController alloc] initOnlyAsking:true]);
}
