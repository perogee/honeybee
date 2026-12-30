// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <memory>
#include <optional>
#import <AVFoundation/AVFoundation.h>
#import <PhotosUI/PhotosUI.h>
#import <QuartzCore/CAMetalLayer.h>
#include "audio_core/coreaudio_sink.h"
#import "honeybee/ios/cell_settings.h"
#import "honeybee/ios/controller_input.h"
#import "honeybee/ios/controls_view.h"
#import "honeybee/ios/diagnostics.h"
#import "honeybee/ios/dialog.h"
#import "honeybee/ios/editor_view.h"
#import "honeybee/ios/font_list.h"
#import "honeybee/ios/game_view_controller.h"
#import "honeybee/ios/honeycomb_options.h"
#import "honeybee/ios/honeycomb_store.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/mirror_mask.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/pause_menu.h"
#import "honeybee/ios/scouting.h"
#import "honeybee/ios/shared_list.h"
#import "honeybee/ios/stack_settings.h"
#include "honeybee/session.h"

// ---------------------------------------------------------------------------------------------

// The 3DS's screens. Only the bottom one reacts to touch.
@interface ScreensView : UIView
@end

@implementation ScreensView

+ (Class)layerClass {
    return [CAMetalLayer class];
}

- (void)send:(NSSet<UITouch*>*)touches to:(void (*)(unsigned, unsigned))receiver {
    const CGPoint point = [touches.anyObject locationInView:self];
    const CGFloat scale = self.contentScaleFactor;
    receiver(static_cast<unsigned>(std::max<CGFloat>(point.x * scale, 0)),
             static_cast<unsigned>(std::max<CGFloat>(point.y * scale, 0)));
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [self send:touches to:&Honeybee::TouchDown];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [self send:touches to:&Honeybee::TouchMove];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    Honeybee::TouchUp();
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    Honeybee::TouchUp();
}

@end

// ---------------------------------------------------------------------------------------------

// Where the finger on a controller's touchpad is. Translucent black does the same as multiplying
// with gray. The thin bright edge is for dark places, which can't get any darker.
@interface CursorView : UIView
@property(nonatomic) BOOL pressed;
@end

@implementation CursorView

- (instancetype)init {
    self = [super initWithFrame:CGRectMake(0, 0, 24, 24)];
    self.userInteractionEnabled = NO;
    self.hidden = YES;
    const auto add = [&](CGFloat radius, CGFloat line, UIColor* color) {
        CAShapeLayer* layer = [CAShapeLayer layer];
        layer.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(12 - radius, 12 - radius,
                                                                       2 * radius, 2 * radius)]
                         .CGPath;
        layer.fillColor = line > 0 ? nil : color.CGColor;
        layer.strokeColor = line > 0 ? color.CGColor : nil;
        layer.lineWidth = line;
        [self.layer addSublayer:layer];
    };
    add(5, 0, [UIColor colorWithWhite:0 alpha:0.5]);
    add(8.5, 2, [UIColor colorWithWhite:0 alpha:0.65]);
    add(10, 1, [UIColor colorWithWhite:1 alpha:0.3]);
    return self;
}

- (void)setPressed:(BOOL)pressed {
    _pressed = pressed;
    self.transform = pressed ? CGAffineTransformMakeScale(0.75, 0.75) : CGAffineTransformIdentity;
}

@end

// ---------------------------------------------------------------------------------------------

@interface GameViewController () <PHPickerViewControllerDelegate>
- (void)showStage:(Honeybee::Stage)stage value:(std::size_t)value total:(std::size_t)total;
- (void)gameRunning;
- (void)gameStopped:(NSString*)error;
- (void)askForText:(Honeybee::KeyboardRequest)request text:(NSString*)text error:(NSString*)error;
- (void)stateDone:(bool)loaded error:(NSString*)error;
@end

namespace {

/**
 * Passes the emulator's messages on to whatever game is on screen. Never goes away, so the
 * emulator can always call it.
 */
class AppListener final : public Honeybee::Listener {
public:
    __weak GameViewController* controller;

    void OnProgress(Honeybee::Stage stage, std::size_t value, std::size_t total) override {
        dispatch_async(dispatch_get_main_queue(), ^{
          [controller showStage:stage value:value total:total];
        });
    }

    void OnGameRunning() override {
        dispatch_async(dispatch_get_main_queue(), ^{
          [controller gameRunning];
        });
    }

    void OnStopped(const std::string& error) override {
        NSString* message = @(error.c_str());
        dispatch_async(dispatch_get_main_queue(), ^{
          [controller gameStopped:message];
        });
    }

    void OnKeyboard(const Honeybee::KeyboardRequest& request) override {
        const Honeybee::KeyboardRequest copy = request;
        dispatch_async(dispatch_get_main_queue(), ^{
          [controller askForText:copy text:@"" error:nil];
        });
    }

    void OnStateDone(bool loaded, const std::string& error) override {
        NSString* message = @(error.c_str());
        dispatch_async(dispatch_get_main_queue(), ^{
          [controller stateDone:loaded error:message];
        });
    }
};

AppListener& GetListener() {
    static AppListener* const listener = new AppListener;
    return *listener;
}

constexpr unsigned AutomaticMost = 3; ///< FSR 1 makes it bigger than that.

/**
 * As many pixels as the phone shows the upper screen with, but at most AutomaticMost times the
 * 3DS's own. The lower screen if there's no upper one.
 */
unsigned AutomaticResolution(const Honeybee::Screens& screens) {
    double shown = 1;
    if (screens.top) {
        shown = std::max(screens.top->width / 400.0, screens.top->height / 240.0);
    } else if (screens.bottom) {
        shown = std::max(screens.bottom->width / 320.0, screens.bottom->height / 240.0);
    }
    return static_cast<unsigned>(std::clamp(std::ceil(shown - 0.01), 1.0, double{AutomaticMost}));
}

/// Shows its layouts for a controller if there's one, else those for touch.
void MatchController(Honeybee::Honeycomb& honeycomb, bool connected) {
    if (honeycomb.controller == connected) {
        return;
    }
    std::string error;
    const auto model = LoadHoneycomb(DefaultHoneycomb(Honeybee::ArrangementOf(honeycomb)), error);
    if (model) {
        Honeybee::UseControllerLayouts(honeycomb, connected, *model);
    }
}

} // Anonymous namespace

// Can only be turned the way the game is. Otherwise the keyboard can be turned differently.
@interface SettingsNavigation : UINavigationController
@end

@implementation SettingsNavigation
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController* const game = self.presentingViewController;
    return game ? game.supportedInterfaceOrientations : super.supportedInterfaceOrientations;
}
@end

@implementation GameViewController {
    NSString* _path;
    bool _controllerConnected;
    unsigned _resolution;
    bool _started;
    bool _running;
    bool _stopping;
    bool _paused;
    bool _menuOpen; // Or anything else that the game has to wait for
    PauseMenuView* _pauseMenu;
    SaveStatesView* _statesView; // Over the menu
    bool _stateBusy;             // Saving or loading
    CFAbsoluteTime _playStart;   // While the game runs, when it started running

    Honeybee::Honeycomb _honeycomb;
    NSString* _honeycombId;
    bool _learned;      ///< Something about the honeycomb's game things that isn't saved yet
    NSString* _problem; // To tell when the game runs
    bool _editHoneycomb;
    bool _telling; // About a problem
    /// How the screens are laid out at the moment
    Honeybee::Arrangement _arrangement;
    std::optional<Honeybee::Screens> _placed;
    Honeybee::Sheet _sheet;
    bool _turned; // iOS didn't turn the app, so this does it.
    bool _heldLandscape;      ///< How the device was held when that last mattered
    bool _keepsLayout;        ///< The player doesn't want another one for the other way to hold it.
    unsigned _turns;          ///< How often iOS told that the device was turned
    UIView* _heldHost;        ///< Upright for how the device is held, for questions about that
    Dialog* _heldQuestion;    ///< Only the first one

    UIView* _content;       // Everything else is in here.
    EditorView* _editor;    // Only while a honeycomb is edited
    SectionView* _section;  // Only while a piece of the bottom screen is chosen
    ButtonsView* _buttons;  // Only while buttons are chosen
    PickerView* _picker;    // Only while something in the game or the honeycomb is chosen
    Honeybee::GameScreens _seen; // What it showed
    bool _pickedCell;       // The last time, so it starts with that view
    std::string _newMemory; // Its settings ask what it is first.
    UIImage* _bottomScreen; // Of the paused game, once it was needed
    void (^_pickedImage)(const std::string& image);
    ScreensView* _screens;
    ControlsView* _controls;
    CursorView* _cursor;
    ControllerInput* _input;
    UIView* _loading;
    UILabel* _stageLabel;
    UIProgressView* _progress;
    NSTimer* _statsTimer;
    int _statsRate; ///< For tests
    int _statsCount;
}

- (instancetype)initWithGame:(NSString*)path
                  resolution:(unsigned)resolution
               editHoneycomb:(bool)edit {
    self = [super initWithNibName:nil bundle:nil];
    _path = [path copy];
    _resolution = resolution;
    _editHoneycomb = edit;
    self.modalPresentationStyle = UIModalPresentationFullScreen;

    // This has to be known before the view appears, because of the way it's turned.
    std::string error;
    _honeycombId = RememberedHoneycomb(self.gameFile);
    auto honeycomb = LoadHoneycomb(_honeycombId, error);
    if (!honeycomb) {
        _problem = @(error.c_str());
        _honeycombId = DefaultHoneycomb(Honeybee::Arrangement::Portrait);
        honeycomb = LoadHoneycomb(_honeycombId, error);
    }
    if (honeycomb) {
        _honeycomb = *honeycomb;
    }
    _controllerConnected = [ControllerInput anyConnected];
    MatchController(_honeycomb, _controllerConnected);
    return self;
}

- (void)dealloc {
    [UIDevice.currentDevice endGeneratingDeviceOrientationNotifications];
}

- (NSString*)gameFile {
    return _path.lastPathComponent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;

    _content = [[UIView alloc] init];
    [self.view addSubview:_content];

    _screens = [[ScreensView alloc] init];
    _screens.backgroundColor = UIColor.blackColor;
    [_content addSubview:_screens];

    _controls = [[ControlsView alloc] initWithFrame:CGRectZero];
    __weak GameViewController* weak_self = self;
    _controls.menuTapped = ^{
      [weak_self openMenu];
    };
    _controls.mirrorsChanged = ^{
      [weak_self placeScreens];
    };
    _controls.thingsLearned = ^(const std::vector<Honeybee::GameThing>& things) {
      [weak_self rememberThings:things];
    };
    _controls.hidden = YES;
    [_content addSubview:_controls];

    _cursor = [[CursorView alloc] init];
    [_screens addSubview:_cursor];
    _input = [[ControllerInput alloc] init];
    _input.connectionChanged = ^(bool connected) {
      [weak_self controllerConnected:connected];
    };
    _input.cursorChanged = ^(bool visible, bool pressed, float x, float y) {
      [weak_self showCursor:visible pressed:pressed x:x y:y];
    };
    _input.quarterTurns = ^{
      return [weak_self quarterTurns];
    };

    // The loading screen
    UILabel* title =
        MakeLabel(self.gameTitle ?: _path.lastPathComponent.stringByDeletingPathExtension, 27,
                  LookRegular, CreamColor());
    _stageLabel = MakeLabel(@"Loading...", 15, LookRegular, AmberColor());

    _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _progress.progressTintColor = AmberColor();
    _progress.trackTintColor = BrownColor();

    UIStackView* stack =
        [[UIStackView alloc] initWithArrangedSubviews:@[ title, _stageLabel, _progress ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 18;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    _loading = [[UIView alloc] init];
    _loading.backgroundColor = UIColor.blackColor;
    [_loading addSubview:stack];
    [_content addSubview:_loading];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerYAnchor constraintEqualToAnchor:_loading.centerYAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:_loading.leadingAnchor constant:40],
        [stack.trailingAnchor constraintEqualToAnchor:_loading.trailingAnchor constant:-40],
    ]];

    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    [UIDevice.currentDevice beginGeneratingDeviceOrientationNotifications];
    [center addObserver:self
               selector:@selector(deviceTurned)
                   name:UIDeviceOrientationDidChangeNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(leaveApp)
                   name:UIApplicationWillResignActiveNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(returnToApp)
                   name:UIApplicationDidBecomeActiveNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(keyboardShown:)
                   name:UIKeyboardDidShowNotification
                 object:nil];
}

- (void)keyboardShown:(NSNotification*)notification {
    const CGRect keyboard = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    const CGSize app = self.view.bounds.size;
    NSString* line =
        [NSString stringWithFormat:@"Keyboard %.0f x %.0f at %.0f, %.0f, app %.0f x %.0f%s",
                                   keyboard.size.width, keyboard.size.height, keyboard.origin.x,
                                   keyboard.origin.y, app.width, app.height,
                                   _turned ? ", turned by Honeybee" : ""];
    Honeybee::Log(line.UTF8String);
    NoteSystemKeyboard(keyboard, self.view.window);
}

// The layout ------------------------------------------------------------------------------------

/// Whether the app is turned the way the honeycomb needs it.
- (bool)isTurnedRight {
    if (OnPad()) {
        return true; // Its windows can have any shape, and a honeycomb fits in all of them.
    }
    const CGSize size = self.view.bounds.size;
    return (size.width > size.height) == self.honeycomb.landscape;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (CGRectIsEmpty(self.view.bounds)) {
        return;
    }
    if ([self isTurnedRight]) {
        _turned = false;
    } else if (!_turned) {
        // iOS needs a moment for that. If it still hasn't done it then, it won't.
        __weak GameViewController* weak_self = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          [weak_self turnIfNeeded];
        });
    }
    [self layOut];
}

- (void)turnIfNeeded {
    if (!_turned && ![self isTurnedRight]) {
        Honeybee::Log("iOS doesn't turn the app");
        _turned = true;
        [self layOut];
    }
}

/// How many quarter turns to the left the phone has to be held to see everything upright.
- (int)quarterTurns {
    int turns = 0;
    switch (self.view.window.windowScene.interfaceOrientation) {
    case UIInterfaceOrientationLandscapeRight:
        turns = 1;
        break;
    case UIInterfaceOrientationPortraitUpsideDown:
        turns = 2;
        break;
    case UIInterfaceOrientationLandscapeLeft:
        turns = 3;
        break;
    default:
        break;
    }
    return (turns + (_turned ? 1 : 0)) % 4;
}

- (void)layOut {
    CGSize size = self.view.bounds.size;
    UIEdgeInsets insets = self.view.safeAreaInsets;
    if (_turned) {
        std::swap(size.width, size.height);
        insets = UIEdgeInsetsMake(insets.right, insets.top, insets.left, insets.bottom);
    }
    if (!CGSizeEqualToSize(size, _content.bounds.size)) {
        [self closeQuestion]; // Its places aren't right anymore.
    }
    _content.bounds = CGRectMake(0, 0, size.width, size.height);
    _content.center = CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
    _content.transform =
        _turned ? CGAffineTransformMakeRotation(M_PI_2) : CGAffineTransformIdentity;
    _loading.frame = _content.bounds;
    _controls.frame = _content.bounds;
    _editor.frame = _content.bounds;
    _pauseMenu.frame = _content.bounds;
    _pauseMenu.insets = insets;
    _statesView.frame = _content.bounds;
    _statesView.insets = insets;

    if (self.honeycomb.landscape) {
        insets.top = insets.bottom = 0; // There's only the line at the bottom, which hides itself.
    }
    const CGRect area = UIEdgeInsetsInsetRect(_content.bounds, insets);
    if (CGRectIsEmpty(area)) {
        return;
    }
    _arrangement = Honeybee::ArrangementOf(self.honeycomb);
    _sheet = {self.honeycomb,
              {static_cast<float>(area.origin.x), static_cast<float>(area.origin.y),
               static_cast<float>(area.size.width), static_cast<float>(area.size.height)}};
    if (_editor) {
        _editor.editor.SetSheet(_sheet);
    }
    [self showHoneycomb];
    [_editor placeBarIn:area];
    [_editor refresh];
}

/// The one that's on the screen
- (const Honeybee::Honeycomb&)honeycomb {
    return _editor ? _editor.editor.Get() : _honeycomb;
}

- (void)showHoneycomb {
    // Cells and stacks are chosen from the whole honeycomb.
    _controls.openStack = _editor && !_picker ? _editor.editor.GetOpenStack() : std::nullopt;
    _controls.picking = _picker != nil;
    _controls.shownAnyway = _editor ? _editor.editor.GetShownAnyway() : std::vector<bool>{};
    [_controls showHoneycomb:self.honeycomb sheet:_sheet];
    if (_editor) {
        _editor.editor.SetHidden(_controls.hiddenCells, _controls.hiddenStacks);
    }
    [self placeScreens];
}

/// A hidden cell is there while it's selected.
- (void)showSelection {
    _controls.shownAnyway = _editor.editor.GetShownAnyway();
    [self placeScreens];
}

- (void)openCellList {
    if (!_editor || self.presentedViewController) {
        return;
    }
    SettingsNavigation* const navigation = [[SettingsNavigation alloc]
        initWithRootViewController:[[CellList alloc] initWithEditor:_editor]];
    if (@available(iOS 15.0, *)) {
        navigation.sheetPresentationController.detents = @[
            UISheetPresentationControllerDetent.mediumDetent,
            UISheetPresentationControllerDetent.largeDetent
        ];
    }
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)placeScreens {
    const CGFloat scale = UIScreen.mainScreen.nativeScale;
    const bool editing = _editor && !_editor.trying;
    const Honeybee::Honeycomb& honeycomb = self.honeycomb;
    auto [rect, screens] = Honeybee::PlaceScreens(
        honeycomb, _sheet, static_cast<float>(scale),
        [&](std::size_t cell) { return [_controls showsMirror:cell]; }, _controls.readings,
        editing);
    for (Honeybee::Screens::Mirror& mirror : screens.mirrors) {
        const auto image = honeycomb.images.find(mirror.mask_image);
        mirror.mask = image == honeycomb.images.end() ? nullptr : MirrorMaskOf(image->second);
    }
    const auto box = [scale, &area = rect](CGRect place) {
        return Honeybee::Screens::Box{static_cast<unsigned>((place.origin.x - area.x) * scale),
                                      static_cast<unsigned>((place.origin.y - area.y) * scale),
                                      static_cast<unsigned>(place.size.width * scale),
                                      static_cast<unsigned>(place.size.height * scale)};
    };
    if (_section) {
        // Only the bottom screen, as big as possible
        screens.top.reset();
        screens.mirrors.clear();
        screens.bottom = box([self frameForSection]);
    } else if (_picker.showsGame) {
        const auto& [top, bottom] = _picker.screens;
        screens.mirrors.clear();
        screens.top = box(CGRectMake(top.x, top.y, top.width, top.height));
        screens.bottom = box(CGRectMake(bottom.x, bottom.y, bottom.width, bottom.height));
    }
    _screens.frame = CGRectMake(rect.x, rect.y, rect.width, rect.height);
    _screens.contentScaleFactor = scale;
    _controls.touchScreen = CGRectNull;
    if (screens.bottom) {
        const auto& bottom = *screens.bottom;
        _controls.touchScreen = CGRectMake(rect.x + bottom.x / scale, rect.y + bottom.y / scale,
                                           bottom.width / scale, bottom.height / scale);
    }
    if (_placed == screens) {
        return;
    }
    _placed = screens;
    CAMetalLayer* layer = static_cast<CAMetalLayer*>(_screens.layer);
    layer.contentsScale = scale;
    layer.drawableSize = CGSizeMake(screens.width, screens.height);
    layer.opaque = YES;
    if (_started) {
        Honeybee::SetScreens(screens);
    } else {
        [self start:layer screens:screens];
    }
}

- (void)start:(CAMetalLayer*)layer screens:(const Honeybee::Screens&)screens {
    _started = true;
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    AVAudioSession* audio = AVAudioSession.sharedInstance;
    [audio setCategory:AVAudioSessionCategoryPlayback error:nil];
    [audio setPreferredIOBufferDuration:0.01 error:nil];
    [audio setActive:YES error:nil];

    GetListener().controller = self;
    DontScout(self.gameFile); // It has its first start now.
    StartGameLogs(self.gameFile);
    Honeybee::Options options{};
    options.path = _path.fileSystemRepresentation;
    options.surface = (__bridge void*)layer;
    options.screens = screens;
    options.resolution = _resolution ? _resolution : AutomaticResolution(screens);
    options.load_slot = self.stateToLoad;
    Honeybee::Start(options, GetListener());
}

- (void)showStage:(Honeybee::Stage)stage value:(std::size_t)value total:(std::size_t)total {
    using Honeybee::Stage;
    const auto count = [&](NSString* what) {
        return [NSString stringWithFormat:@"%@ %zu / %zu", what, value, total];
    };
    switch (stage) {
    case Stage::Starting:
        _stageLabel.text = @"Loading...";
        break;
    case Stage::Textures:
        _stageLabel.text = count(@"Loading Textures");
        break;
    case Stage::Shaders:
        _stageLabel.text = count(@"Preparing Shaders");
        break;
    case Stage::CompilingCode:
        _stageLabel.text = [NSString stringWithFormat:@"Compiling Game Code %zu%%", value];
        break;
    case Stage::DecodingCode:
        _stageLabel.text = [NSString stringWithFormat:@"Decoding Game Code %zu%%", value];
        break;
    case Stage::Launching:
        _stageLabel.text = @"Launching...";
        break;
    }
    _progress.progress = total ? static_cast<float>(value) / static_cast<float>(total) : 0;
}

- (void)gameRunning {
    _running = true;
    _playStart = CFAbsoluteTimeGetCurrent();
    _loading.hidden = YES;
    _controls.hidden = NO;
    _controls.playing = YES;
    __weak GameViewController* weak_self = self;
    // For tests: HONEYBEE_STATS_RATE=<updates of the statistics a second>, 0 for none on the screen
    const char* const rate = std::getenv("HONEYBEE_STATS_RATE");
    _statsRate = rate ? std::atoi(rate) : -1;
    _statsTimer = [NSTimer scheduledTimerWithTimeInterval:_statsRate > 0 ? 1.0 / _statsRate : 1.0
                                                  repeats:YES
                                                    block:^(NSTimer*) {
                                                      [weak_self updateStats];
                                                    }];
    [_input setActive:true];
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        [self leaveApp];
    }
    if (_problem) {
        [self tell:_problem title:@"Your honeycomb couldn't be opened"];
        _problem = nil;
    } else if (_editHoneycomb) {
        _menuOpen = true;
        [self setGamePaused:true];
        [self startEditing];
    }
    _editHoneycomb = false;
    [self checkOrientation];
}

// Honeycombs ------------------------------------------------------------------------------------

- (void)tellAboutSaving {
    [self tell:@"Maybe there's no space left." title:@"The honeycomb couldn't be saved"];
}

/// For Continue in the editor of a default honeycomb
- (void)askForName {
    if (self.presentedViewController) {
        return;
    }
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:@"New Honeycomb"
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleAlert];
    NSString* suggested = NewHoneycombName(self.gameFile);
    if (_turned || NeedsOwnKeyboard(self.view)) {
        // iOS would show its keyboard on its side.
        __weak GameViewController* weak_self = self;
        AskWithOwnKeyboard(
            _turned ? _content : self.view.window, @"New Honeycomb", nil, suggested, suggested, nil,
            OwnKeyboardText, @"Create",
            ^(NSString* text) {
              NSString* const typed =
                  [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
              [weak_self createHoneycombNamed:typed.length > 0 ? typed : suggested];
            },
            ^{
            });
        return;
    }
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
      field.text = suggested;
      field.placeholder = suggested;
      field.clearButtonMode = UITextFieldViewModeWhileEditing;
      field.autocapitalizationType = UITextAutocapitalizationTypeWords;
    }];
    __weak GameViewController* weak_self = self;
    __weak UIAlertController* weak_alert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    UIAlertAction* create = [UIAlertAction
        actionWithTitle:@"Create"
                  style:UIAlertActionStyleDefault
                handler:^(UIAlertAction*) {
                  NSString* typed = [weak_alert.textFields.firstObject.text
                      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                  [weak_self createHoneycombNamed:typed.length > 0 ? typed : suggested];
                }];
    [alert addAction:create];
    alert.preferredAction = create;
    [self presentViewController:alert animated:YES completion:nil];
}

/// A copy of the default honeycomb that's shown
- (void)createHoneycombNamed:(NSString*)name {
    Honeybee::Honeycomb honeycomb = self.honeycomb;
    honeycomb.name = name.UTF8String;
    honeycomb.game = Honeybee::GetGameId();
    NSString* identifier = SaveNewHoneycomb(honeycomb, self.gameFile);
    if (!identifier) {
        [self tellAboutSaving];
        return;
    }
    _honeycombId = identifier;
    _honeycomb = honeycomb;
    RememberHoneycomb(identifier, self.gameFile);
    if (_editor) {
        _editor.editor.SetSaved(honeycomb.name, honeycomb.game);
        _editor.locked = NO;
    }
}

/// Returns whether that worked.
- (bool)useHoneycomb:(NSString*)identifier {
    if (![self saveEdits]) {
        [self tellAboutSaving];
        return false;
    }
    std::string error;
    const auto honeycomb = LoadHoneycomb(identifier, error);
    if (!honeycomb) {
        [self tell:@(error.c_str()) title:@"This honeycomb couldn't be opened"];
        return false;
    }
    _honeycomb = *honeycomb;
    MatchController(_honeycomb, _controllerConnected);
    _honeycombId = identifier;
    [_controls forgetSwitches];
    if (_editor) {
        _editor.editor.Open(_honeycomb, _sheet);
        _editor.locked = IsDefaultHoneycomb(identifier);
    }
    _turned = false;
    // Windows that close at the moment would keep the app from turning.
    dispatch_async(dispatch_get_main_queue(), ^{
      [self turnApp];
    });
    return true;
}

- (void)turnApp {
    [self.view setNeedsLayout];
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        [self.view.window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        UIWindowScene* scene = self.view.window.windowScene;
        UIWindowSceneGeometryPreferencesIOS* wanted = [[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:self.supportedInterfaceOrientations];
        [scene requestGeometryUpdateWithPreferences:wanted
                                       errorHandler:^(NSError* error) {
                                         Honeybee::Log(error.localizedDescription.UTF8String);
                                       }];
    } else {
        const UIInterfaceOrientation wanted = self.preferredInterfaceOrientationForPresentation;
        [UIDevice.currentDevice setValue:@(wanted) forKey:@"orientation"];
        [UIViewController attemptRotationToDeviceOrientation];
    }
}

- (void)startEditing {
    if (_editor) {
        [self setTrying:false]; // It was opened from the menu while trying something out.
        return;
    }
    EditorView* const editor = [[EditorView alloc] initWithFrame:_content.bounds];
    editor.editor.Open(_honeycomb, _sheet);
    _bottomScreen = nil;
    __weak GameViewController* weak_self = self;
    editor.changed = ^(bool moved) {
      [weak_self honeycombChanged:moved];
    };
    editor.exitTapped = ^{
      [weak_self stopEditing];
    };
    editor.tryTapped = ^{
      [weak_self setTrying:!weak_self.trying];
    };
    editor.optionsTapped = ^{
      [weak_self openEditOptions];
    };
    editor.listTapped = ^{
      [weak_self openCellList];
    };
    editor.selectionChanged = ^{
      [weak_self showSelection];
    };
    editor.settingsTapped = ^{
      [weak_self openSettings];
    };
    editor.addImageTapped = ^{
      [weak_self pickImage:^(const std::string& image) {
        [weak_self addImage:image];
      }];
    };
    editor.needsAnswer = ^(NSString* what, void (^then)(void)) {
      [weak_self askTo:what then:then];
    };
    editor.continueTapped = ^{
      [weak_self askForName];
    };
    _editor = editor;
    _controls.editing = YES;
    editor.editor.SetHidden(_controls.hiddenCells, _controls.hiddenStacks);
    [_content addSubview:editor];
    [self layOut];
    editor.locked = IsDefaultHoneycomb(_honeycombId);
}

/// What the paused game shows on the bottom screen. It only goes on for that the first time.
- (UIImage*)bottomScreen {
    if (_bottomScreen) {
        return _bottomScreen;
    }
    std::optional<Honeybee::Look> look = Honeybee::LookAtGame();
    if (!look) {
        return nil;
    }
    [_controls lookAt:look->screens];
    const std::string& pixels = look->pixels[1];
    static constexpr std::size_t width = 320;
    static constexpr std::size_t height = 240;
    if (pixels.size() != width * height * 3) {
        return nil;
    }
    NSMutableData* const data = [NSMutableData dataWithLength:width * height * 4];
    auto* to = static_cast<char*>(data.mutableBytes);
    for (std::size_t i = 0; i < pixels.size(); i += 3, to += 4) {
        std::copy_n(pixels.data() + i, 3, to);
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colors = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(width, height, 8, 32, width * 4, colors,
                                     static_cast<CGBitmapInfo>(kCGImageAlphaNoneSkipLast), provider,
                                     nullptr, false, kCGRenderingIntentDefault);
    _bottomScreen = [UIImage imageWithCGImage:image];
    CGImageRelease(image);
    CGColorSpaceRelease(colors);
    CGDataProviderRelease(provider);
    return _bottomScreen;
}

- (void)stopEditing {
    if (![self saveEdits]) {
        [self tellAboutSaving]; // It stays open, so nothing is lost.
        return;
    }
    _honeycomb = _editor.editor.Get();
    [_editor removeFromSuperview];
    _editor = nil;
    _controls.editing = NO;
    [self showHoneycomb];
    [self closeMenu];
}

- (void)rememberThings:(const std::vector<Honeybee::GameThing>&)things {
    if (_editor) {
        _editor.editor.Remember(things);
    } else {
        _learned |= Honeybee::Remember(_honeycomb, things);
    }
}

- (void)saveLearned {
    if (_learned && !IsDefaultHoneycomb(_honeycombId)) {
        SaveHoneycomb(_honeycomb, _honeycombId);
    }
    _learned = false;
}

- (bool)trying {
    return _editor.trying;
}

/// Plays with the honeycomb as it is now, and comes back to the editor afterwards.
- (void)setTrying:(bool)trying {
    _editor.trying = trying;
    _bottomScreen = nil; // The game goes on.
    _controls.editing = !trying;
    _menuOpen = !trying;
    if (!trying) {
        [self setGamePaused:true];
    }
    [self showHoneycomb];
    [_editor refresh];
    if (trying) {
        [self setGamePaused:false];
    }
}

- (void)honeycombChanged:(bool)moved {
    if (Honeybee::ArrangementOf(self.honeycomb) != _arrangement) {
        // The screens are shown another way now, maybe with the phone turned.
        _turned = false;
        [self layOut];
        dispatch_async(dispatch_get_main_queue(), ^{
          [self turnApp];
        });
    } else if (moved) {
        [_controls moveHoneycomb:self.honeycomb sheet:_sheet];
        [self placeScreens];
    } else {
        [self showHoneycomb];
    }
}

/**
 * The default honeycombs stay as they are: changing one makes a copy for this game. That's only
 * for safety, because the editor of a default one is locked.
 * Returns false if that didn't work.
 */
- (bool)saveEdits {
    if (!_editor || !_editor.editor.HasChanged()) {
        return true;
    }
    Honeybee::Honeycomb honeycomb = _editor.editor.Get();
    NSString* identifier = _honeycombId;
    if (IsDefaultHoneycomb(identifier)) {
        honeycomb.name = NewHoneycombName(self.gameFile).UTF8String;
        honeycomb.game = Honeybee::GetGameId();
        identifier = SaveNewHoneycomb(honeycomb, self.gameFile);
    } else if (!SaveHoneycomb(honeycomb, identifier)) {
        identifier = nil;
    }
    if (!identifier) {
        Honeybee::Log("The honeycomb couldn't be saved");
        return false;
    }
    _honeycombId = identifier;
    RememberHoneycomb(identifier, self.gameFile);
    _editor.editor.SetSaved(honeycomb.name, honeycomb.game);
    return true;
}

- (void)askTo:(NSString*)what then:(void (^)(void))then {
    [self ask:[NSString
                  stringWithFormat:@"Other cells only work together with this. %@ it anyway?", what]
        options:@[ what ]
         cancel:@"Cancel"
           then:^(NSInteger choice) {
             if (choice == 0) {
                 then();
             }
           }];
}

// Turning the device ----------------------------------------------------------------------------

/// The default honeycomb of each arrangement
static Arrangements DefaultArrangements() {
    Arrangements models{};
    for (std::size_t i = 0; i < models.size(); ++i) {
        std::string error;
        auto model = LoadHoneycomb(DefaultHoneycomb(static_cast<Honeybee::Arrangement>(i)), error);
        if (model) {
            models[i] = std::move(*model);
        }
    }
    return models;
}

/// Nothing while it lies flat
static std::optional<UIInterfaceOrientation> HeldOrientation() {
    switch (UIDevice.currentDevice.orientation) {
    case UIDeviceOrientationPortrait:
        return UIInterfaceOrientationPortrait;
    case UIDeviceOrientationPortraitUpsideDown:
        return UIInterfaceOrientationPortraitUpsideDown;
    // iOS counts these two the other way around for the device.
    case UIDeviceOrientationLandscapeLeft:
        return UIInterfaceOrientationLandscapeRight;
    case UIDeviceOrientationLandscapeRight:
        return UIInterfaceOrientationLandscapeLeft;
    default:
        return std::nullopt;
    }
}

/// How far what's upright then is turned to the right on an upright device
static CGFloat AngleOf(UIInterfaceOrientation orientation) {
    switch (orientation) {
    case UIInterfaceOrientationLandscapeRight:
        return M_PI_2;
    case UIInterfaceOrientationPortraitUpsideDown:
        return M_PI;
    case UIInterfaceOrientationLandscapeLeft:
        return -M_PI_2;
    default:
        return 0;
    }
}

- (void)deviceTurned {
    // It has to be held that way for a moment.
    constexpr int64_t Moment = NSEC_PER_SEC * 6 / 10;
    const unsigned turn = ++_turns;
    __weak GameViewController* const weak_self = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, Moment), dispatch_get_main_queue(), ^{
      GameViewController* const strong = weak_self;
      if (strong && strong->_turns == turn) {
          [strong checkOrientation];
      }
    });
}

/// Goes on with the layout for how the device is held now, or asks for one. While something else
/// is open, that waits.
- (void)checkOrientation {
    static const bool tested = std::getenv("HONEYBEE_AUTOPLAY"); // However the device lies then
    if (tested) {
        return;
    }
    if (const auto held = HeldOrientation()) {
        [self checkHeldAs:*held];
    }
}

/// For tests over the cable
- (void)holdAs:(NSString*)side {
    [self checkHeldAs:[side isEqualToString:@"left"]    ? UIInterfaceOrientationLandscapeLeft
                      : [side isEqualToString:@"right"] ? UIInterfaceOrientationLandscapeRight
                                                        : UIInterfaceOrientationPortrait];
}

- (void)checkHeldAs:(UIInterfaceOrientation)held {
    const bool landscape = UIInterfaceOrientationIsLandscape(held);
    if (_heldQuestion) {
        if (landscape == _honeycomb.landscape) {
            _heldLandscape = landscape; // It's turned back already.
            [_heldQuestion close];
            [self endOrientationQuestions];
        }
        return;
    }
    if (landscape == _heldLandscape || !_running || _stopping || _paused || _menuOpen || _editor ||
        self.presentedViewController) {
        return;
    }
    _heldLandscape = landscape;
    if (landscape == _honeycomb.landscape) {
        return;
    }
    if (const auto arrangement = [self layoutHeld:landscape]) {
        [self showLayout:*arrangement import:false];
    } else if (!_keepsLayout) {
        [self askAboutOrientation:held];
    }
}

NSString* const LandscapeKey = @"landscape layouts";

/// Of the ways to show the screens in landscape, the last one comes back.
- (void)rememberLandscape {
    if (!self.honeycomb.landscape || IsDefaultHoneycomb(_honeycombId)) {
        return;
    }
    NSUserDefaults* const defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary* const all = [NSMutableDictionary
        dictionaryWithDictionary:[defaults dictionaryForKey:LandscapeKey] ?: @{}];
    all[_honeycombId] = @(static_cast<int>(Honeybee::ArrangementOf(self.honeycomb)));
    [defaults setObject:all forKey:LandscapeKey];
}

/// The honeycomb's own layout for that way to hold the device, if it has one
- (std::optional<Honeybee::Arrangement>)layoutHeld:(bool)landscape {
    NSNumber* const last =
        [NSUserDefaults.standardUserDefaults dictionaryForKey:LandscapeKey][_honeycombId];
    std::optional<Honeybee::Arrangement> found;
    for (const auto& [arrangement, layout] : _honeycomb.layouts) {
        if (layout.landscape == landscape &&
            (!found || (last && last.intValue == static_cast<int>(arrangement)))) {
            found = arrangement;
        }
    }
    return found;
}

/// While nothing is edited
- (void)showLayout:(Honeybee::Arrangement)arrangement import:(bool)import {
    std::string error;
    const auto model = LoadHoneycomb(DefaultHoneycomb(arrangement), error);
    if (!model) {
        [self tell:@(error.c_str()) title:@"The screens couldn't be changed"];
        return;
    }
    [self rememberLandscape];
    Honeybee::SwitchLayout(_honeycomb, *model, import);
    [_controls forgetSwitches];
    [self honeycombChanged:true];
    if (!IsDefaultHoneycomb(_honeycombId) && !SaveHoneycomb(_honeycomb, _honeycombId)) {
        [self tellAboutSaving];
    }
}

- (void)askAboutOrientation:(UIInterfaceOrientation)held {
    _menuOpen = true;
    [self setGamePaused:true];
    // The app is still turned the other way.
    const CGFloat angle =
        AngleOf(held) - AngleOf(self.view.window.windowScene.interfaceOrientation);
    CGSize size = self.view.bounds.size;
    if (std::abs(std::sin(angle)) > 0.5) {
        std::swap(size.width, size.height);
    }
    _heldHost = [[UIView alloc] init];
    _heldHost.bounds = CGRectMake(0, 0, size.width, size.height);
    _heldHost.center =
        CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
    _heldHost.transform = CGAffineTransformMakeRotation(angle);
    [self.view addSubview:_heldHost];
    __weak GameViewController* const weak_self = self;
    enum : NSInteger { Keep, Switch };
    _heldQuestion =
        ShowDialog(_heldHost, @"Orientation Switch Detected",
                   @"Would you like to set a layout for this new orientation?",
                   @"Your previous layout will remain the same, which you can return to by simply "
                   @"reorienting your device",
                   @[
                       [DialogButton title:@"Keep Layout" style:DialogPlain],
                       [DialogButton title:@"Switch Layout" style:DialogMain],
                   ],
                   ^(NSInteger button) {
                     GameViewController* const strong = weak_self;
                     if (!strong) {
                         return;
                     }
                     strong->_heldQuestion = nil;
                     if (button == Switch) {
                         [strong askForOwnHoneycomb];
                     } else {
                         strong->_keepsLayout = true;
                         [strong endOrientationQuestions];
                     }
                   });
    _heldQuestion.cancelButton = Keep;
}

/// The default honeycombs don't change, so a game needs one of its own first.
- (void)askForOwnHoneycomb {
    if (!IsDefaultHoneycomb(_honeycombId)) {
        [self askForHeldLayout];
        return;
    }
    __weak GameViewController* const weak_self = self;
    NSString* const suggested = NewHoneycombName(self.gameFile);
    AskWithOwnKeyboard(
        _heldHost, @"New Honeycomb", nil, suggested, suggested, nil, OwnKeyboardText, @"Create",
        ^(NSString* text) {
          NSString* const typed =
              [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
          GameViewController* const strong = weak_self;
          [strong createHoneycombNamed:typed.length > 0 ? typed : suggested];
          if (strong && IsDefaultHoneycomb(strong->_honeycombId)) {
              [strong endOrientationQuestions]; // That was told.
          } else {
              [strong askForHeldLayout];
          }
        },
        ^{
          [weak_self endOrientationQuestions];
        });
}

- (void)askForHeldLayout {
    __weak GameViewController* const weak_self = self;
    AskForArrangement(_heldHost, DefaultArrangements(), !_honeycomb.landscape,
                      ^(std::optional<Honeybee::Arrangement> arrangement) {
                        if (arrangement) {
                            [weak_self beginHeldLayout:*arrangement];
                        } else {
                            [weak_self endOrientationQuestions];
                        }
                      });
}

/// As when it's chosen in the editor's options
- (void)beginHeldLayout:(Honeybee::Arrangement)arrangement {
    std::string error;
    const auto shown_model =
        LoadHoneycomb(DefaultHoneycomb(Honeybee::ArrangementOf(_honeycomb)), error);
    if (!shown_model || !Honeybee::HasOwnCells(_honeycomb, *shown_model)) {
        [self endOrientationQuestions];
        [self showLayout:arrangement import:false];
        return;
    }
    __weak GameViewController* const weak_self = self;
    ShowDialog(_heldHost, @"New Layout", nil, nil,
               @[
                   [DialogButton title:@"Start from Default" style:DialogPlain],
                   [DialogButton title:@"Import Current Layout" style:DialogPlain],
                   [DialogButton title:@"Cancel" style:DialogPlain],
               ],
               ^(NSInteger button) {
                 [weak_self endOrientationQuestions];
                 if (button < 2) {
                     [weak_self showLayout:arrangement import:button == 1];
                 }
               });
}

- (void)endOrientationQuestions {
    _heldQuestion = nil;
    UIView* const host = _heldHost;
    _heldHost = nil;
    host.userInteractionEnabled = NO;
    // The last question fades out in it.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
      [host removeFromSuperview];
    });
    if (!_telling) {
        [self closeMenu];
    }
}

// Settings of a cell ----------------------------------------------------------------------------

- (void)openSettings {
    Honeybee::Editor& editor = _editor.editor;
    if (!editor.HasSettings() || self.presentedViewController) {
        return;
    }
    const Honeybee::Editor::Item item = editor.GetSelection()[0];
    __weak GameViewController* weak_self = self;
    RowsController* shown;
    if (editor.GetSelectedStack()) {
        shown = [self makeStackSettings];
    } else if (item < editor.Get().cells.size()) {
        CellSettings* const settings = [[CellSettings alloc] initWithCell:editor.Get().cells[item]];
        shown = settings;
        [self connectTriggers:settings];
        settings.cellChanged = ^(const Honeybee::Cell& cell) {
          [weak_self changeCell:cell];
        };
        settings.pickSection = ^(NSString* title, Honeybee::Rect current,
                                 void (^then)(Honeybee::Cell& cell, Honeybee::Rect section)) {
          [weak_self closeSettings:^{
            [weak_self askForSection:current title:title spot:false then:then];
          }];
        };
        settings.bottomScreen = ^UIImage* {
          return [weak_self bottomScreen];
        };
        settings.pickSpot = ^(NSString* title, std::optional<Honeybee::Rect> current,
                              void (^then)(Honeybee::Cell& cell, Honeybee::Rect spot)) {
          [weak_self closeSettings:^{
            [weak_self askForSection:current title:title spot:true then:then];
          }];
        };
        settings.pickButtons =
            ^(NSString* title, const std::vector<Honeybee::Button>& current,
              void (^then)(Honeybee::Cell& cell, const std::vector<Honeybee::Button>& buttons)) {
              const std::vector<Honeybee::Button> chosen = current;
              [weak_self closeSettings:^{
                [weak_self askForButtons:chosen title:title then:then];
              }];
            };
        settings.square = editor.GetSquare();
        settings.squareChosen = ^(std::size_t square) {
          if (GameViewController* const controller = weak_self) {
              controller->_editor.editor.ChooseSquare(square);
          }
        };
        settings.assetPicture = ^UIImage*(const std::string& name) {
          GameViewController* const controller = weak_self;
          return controller ? [controller->_controls pictureOfAsset:name] : nil;
        };
        settings.pickAsset = ^{
          [weak_self closeSettings:^{
            [weak_self askForAsset];
          }];
        };
        settings.pickImage = ^{
          [weak_self pickImageForCell];
        };
        __weak CellSettings* const weak_settings = settings;
        settings.pickFont = ^(const std::string& current, void (^chosen)(const std::string& font)) {
          [weak_self showFonts:current over:weak_settings then:chosen];
        };
    } else {
        const bool menu = item == Honeybee::Editor::MenuItem;
        CellSettings* const settings =
            [[CellSettings alloc] initWithOpacity:editor.GetOpacity()
                                            title:menu ? @"Menu Button" : @"Speed"];
        shown = settings;
        settings.opacityChanged = ^(float opacity) {
          [weak_self changeOpacity:opacity];
        };
    }
    SettingsNavigation* const navigation =
        [[SettingsNavigation alloc] initWithRootViewController:shown];
    if (@available(iOS 15.0, *)) {
        // Half of the screen, so that the cell can be seen while it changes
        navigation.sheetPresentationController.detents = @[
            UISheetPresentationControllerDetent.mediumDetent,
            UISheetPresentationControllerDetent.largeDetent
        ];
    }
    [self presentViewController:navigation animated:YES completion:nil];
}

- (StackSettings*)makeStackSettings {
    const Honeybee::Editor& editor = _editor.editor;
    StackSettings* settings =
        [[StackSettings alloc] initWithStack:editor.Get().stacks[*editor.GetSelectedStack()]
                                       order:editor.GetOrder()];
    __weak GameViewController* weak_self = self;
    settings.stackChanged = ^(const Honeybee::Stack& stack) {
      GameViewController* const controller = weak_self;
      return controller ? [controller changeStack:stack] : stack;
    };
    settings.orderChanged = ^(std::size_t from, std::size_t to) {
      [weak_self changeOrderFrom:from to:to];
    };
    [self connectTriggers:settings];
    return settings;
}

- (void)connectTriggers:(TriggerSettings*)settings {
    __weak GameViewController* weak_self = self;
    EditorView* const view = _editor;
    const Honeybee::Thing owner = *view.editor.GetSelectedThing();
    settings.owner = owner;
    settings.honeycomb = ^const Honeybee::Honeycomb&() {
        return view.editor.Get();
    };
    settings.learnNumber = ^bool(std::string name, std::string text) {
      [weak_self findTexturesOf:name];
      if (!view.editor.LearnNumber(name, text, Honeybee::FindOtherPiece)) {
          return false;
      }
      const Honeybee::GameThing* const thing = Honeybee::FindGameThing(view.editor.Get(), name);
      if (const auto number = Honeybee::GetNumberToFind(*thing)) {
          Honeybee::SearchNumber(*number);
      }
      return true;
    };
    settings.learnBar = ^(std::string name, float part) {
      view.editor.LearnBar(name, part);
    };
    settings.setPrecision = ^(std::string name, int precision) {
      view.editor.SetPrecision(name, precision);
      [view finishChange];
    };
    settings.newMemory = std::exchange(_newMemory, {});
    settings.pickThing =
        ^(bool show, std::string current,
          void (^then)(Honeybee::Triggers& triggers, const Honeybee::Check& check)) {
          [weak_self closeSettings:^{
            [weak_self askForThing:current owner:owner show:show then:then];
          }];
        };
}

- (Honeybee::Stack)changeStack:(const Honeybee::Stack&)stack {
    Honeybee::Editor& editor = _editor.editor;
    const auto selected = editor.GetSelectedStack();
    if (!selected) {
        return stack;
    }
    editor.ChangeStack(stack);
    [_editor finishChange];
    return editor.Get().stacks[*selected];
}

- (void)changeOrderFrom:(std::size_t)from to:(std::size_t)to {
    _editor.editor.ChangeOrder(from, to);
    [_editor finishChange];
}

- (void)changeCell:(const Honeybee::Cell&)cell {
    _editor.editor.ChangeCell(cell);
    [_editor finishChange];
}

- (void)changeOpacity:(float)opacity {
    _editor.editor.SetOpacity(opacity);
    [_editor finishChange];
}

/// As big as it fits, below the bar that SectionView has
- (CGRect)frameForSection {
    const Honeybee::Rect& area = _sheet.GetArea();
    const CGFloat top = area.y + 56;
    const CGFloat width = std::floor(MIN(area.width, (area.height - 60) / 240 * 320));
    const CGFloat height = std::floor(width / 320 * 240);
    const CGFloat spare = area.height - 56 - height;
    return CGRectMake(std::floor(area.x + (area.width - width) / 2), std::floor(top + spare / 2),
                      width, height);
}

- (void)closeSettings:(void (^)(void))then {
    [self dismissViewControllerAnimated:YES completion:then];
}

- (void)askForSection:(std::optional<Honeybee::Rect>)current
                title:(NSString*)title
                 spot:(bool)spot
                 then:(void (^)(Honeybee::Cell& cell, Honeybee::Rect section))then {
    if (!_editor || self.isAsking) {
        return;
    }
    __weak GameViewController* weak_self = self;
    _section = [[SectionView alloc] initWithFrame:_content.bounds
                                           screen:[self frameForSection]
                                            title:title
                                          section:current
                                             spot:spot
                                             then:^(bool done, Honeybee::Rect section) {
                                               [weak_self answered:done
                                                              then:^(Honeybee::Cell& cell) {
                                                                then(cell, section);
                                                              }];
                                             }];
    [self showQuestion:_section];
}

- (void)askForButtons:(const std::vector<Honeybee::Button>&)current
                title:(NSString*)title
                 then:(void (^)(Honeybee::Cell& cell,
                                const std::vector<Honeybee::Button>& buttons))then {
    std::string error;
    const auto controller =
        LoadHoneycomb(DefaultHoneycomb(self.honeycomb.landscape ? Honeybee::Arrangement::SideBySide
                                                                : Honeybee::Arrangement::Portrait),
                      error);
    if (!_editor || self.isAsking || !controller) {
        return;
    }
    const Honeybee::Sheet sheet{*controller, _sheet.GetArea()};
    __weak GameViewController* weak_self = self;
    _buttons = [[ButtonsView alloc]
        initWithFrame:_content.bounds
                 keys:Honeybee::FindKeys(*controller, sheet)
                scale:sheet.Scale()
                title:title
               chosen:current
                 then:^(bool done, const std::vector<Honeybee::Button>& buttons) {
                   const std::vector<Honeybee::Button> chosen = buttons;
                   [weak_self answered:done
                                  then:^(Honeybee::Cell& cell) {
                                    then(cell, chosen);
                                  }];
                 }];
    [self showQuestion:_buttons];
}

/// Asks what a trigger is about.
- (void)askForThing:(const std::string&)current
              owner:(Honeybee::Thing)owner
               show:(bool)show
               then:(void (^)(Honeybee::Triggers& triggers, const Honeybee::Check& check))then {
    if (!_editor || self.isAsking) {
        return;
    }
    __weak GameViewController* weak_self = self;
    EditorView* const view = _editor;
    if (!current.empty()) {
        _pickedCell = Honeybee::FindThing(view.editor.Get(), current).has_value();
    }
    [self showPicker:current
           showsGame:!_pickedCell
             allowed:^bool(Honeybee::Thing thing) {
               return !Honeybee::GetChecks(view.editor.Get(), owner, show, thing).empty();
             }
                then:^(bool done) {
                  [weak_self answeredThing:done owner:owner show:show then:then];
                }];
}

/// Like the one above, but only for what the game draws
- (void)askForAsset {
    if (!_editor || self.isAsking) {
        return;
    }
    const Honeybee::Editor& editor = _editor.editor;
    const Honeybee::Editor::Item item = editor.GetSelection().empty()
                                            ? editor.Get().cells.size()
                                            : editor.GetSelection()[0];
    if (item >= editor.Get().cells.size()) {
        return;
    }
    __weak GameViewController* weak_self = self;
    [self showPicker:editor.Get().cells[item].asset
           showsGame:true
             allowed:^bool(Honeybee::Thing) {
               return false;
             }
                then:^(bool done) {
                  [weak_self answeredAsset:done];
                }];
    _picker.onlyPictures = true;
}

- (void)answeredAsset:(bool)done {
    Honeybee::Editor& editor = _editor.editor;
    auto asset = done ? _picker.gameThing : std::nullopt;
    [self closeQuestion];
    std::string name;
    if (asset && editor.HasSettings() && editor.GetSelection()[0] < editor.Get().cells.size()) {
        name = editor.AddGameThing(std::move(*asset));
    }
    if (!name.empty()) {
        Honeybee::Cell cell = editor.Get().cells[editor.GetSelection()[0]];
        Honeybee::SetAsset(cell, name, editor.Get());
        editor.ChangeCell(cell);
        [_editor finishChange];
        [_controls lookAt:_seen]; // It's new, so it wasn't looked for yet.
    }
    [self showHoneycomb];
    [self openSettings];
}

- (void)showPicker:(const std::string&)current
         showsGame:(bool)shows_game
           allowed:(bool (^)(Honeybee::Thing thing))allowed
              then:(void (^)(bool done))then {
    __weak GameViewController* weak_self = self;
    EditorView* const view = _editor;
    std::optional<Honeybee::Look> look = Honeybee::LookAtGame();
    if (!look) {
        Honeybee::Log("There's no picture of the game to choose from");
        look.emplace();
    }
    _seen = look->screens;
    [_controls lookAt:_seen];
    view.editor.FindTextures(look->screens);
    _picker = [[PickerView alloc] initWithFrame:_content.bounds
        editor:&view.editor
        area:_sheet.GetArea()
        look:std::move(*look)
        chosen:current
        showsGame:shows_game
        allowed:allowed
        turned:^{
          [weak_self pickerTurned];
        }
        then:then];
    [self showQuestion:_picker];
}

/// The game may have gone on since something was chosen, and then its textures can be elsewhere.
- (void)findTexturesOf:(const std::string&)name {
    Honeybee::Editor& editor = _editor.editor;
    const Honeybee::GameThing* const thing = Honeybee::FindGameThing(editor.Get(), name);
    const bool is_known =
        !thing || std::ranges::all_of(thing->parts, [](const Honeybee::GameThing::Part& part) {
            const auto found =
                Honeybee::FindOtherPiece(part.piece, part.texture, part.texture_x, part.texture_y);
            return found && found->texels == part.piece.texels;
        });
    if (is_known) {
        return;
    }
    if (const auto look = Honeybee::LookAtGame()) {
        editor.FindTextures(look->screens);
    }
}

- (void)pickerTurned {
    _pickedCell = !_picker.showsGame;
    _controls.hidden = _picker.showsGame;
    [self placeScreens];
}

/// Changes the triggers of the selection, and goes back to its settings.
- (void)answeredThing:(bool)done
                owner:(Honeybee::Thing)owner
                 show:(bool)show
                 then:(void (^)(Honeybee::Triggers& triggers, const Honeybee::Check& check))then {
    Honeybee::Editor& editor = _editor.editor;
    const auto thing = _picker.thing;
    auto game_thing = done ? _picker.gameThing : std::nullopt;
    Honeybee::Check check;
    if (!done || editor.GetSelectedThing() != owner) {
        // It stays as it is.
    } else if (thing) {
        check = {editor.NameThing(*thing),
                 Honeybee::ChooseCheck(editor.Get(), owner, show, *thing)};
    } else if (_picker.inMemory) {
        const std::string chosen = _picker.chosenMemory;
        check.thing = chosen.empty() ? editor.AddMemoryThing() : chosen;
        check.kind = Honeybee::CheckKind::NumberIs;
        _newMemory = chosen.empty() ? check.thing : std::string{};
    } else if (game_thing) {
        check.thing = editor.AddGameThing(std::move(*game_thing));
    }
    [self closeQuestion];
    if (check.thing.empty()) {
        [self showHoneycomb];
    } else {
        Honeybee::Triggers triggers = editor.GetTriggers();
        then(triggers, check);
        editor.ChangeTriggers(triggers);
        [_editor finishChange];
    }
    [self openSettings];
}

- (bool)isAsking {
    return _section || _buttons || _picker;
}

- (void)showQuestion:(UIView*)question {
    _editor.hidden = YES;
    _controls.hidden = !_picker || _picker.showsGame;
    [_content addSubview:question];
    [self showHoneycomb];
}

- (void)closeQuestion {
    if (self.isAsking) {
        for (UIView* question : {static_cast<UIView*>(_section), static_cast<UIView*>(_buttons),
                                 static_cast<UIView*>(_picker)}) {
            [question removeFromSuperview];
        }
        _section = nil;
        _buttons = nil;
        _picker = nil;
        _controls.hidden = _editor.hidden = NO;
    }
}

/// Changes the selected cell if there was an answer, and goes back to its settings.
- (void)answered:(bool)done then:(void (^)(Honeybee::Cell& cell))then {
    [self closeQuestion];
    const Honeybee::Editor& editor = _editor.editor;
    if (done && editor.HasSettings() && editor.GetSelection()[0] < editor.Get().cells.size()) {
        Honeybee::Cell cell = editor.Get().cells[editor.GetSelection()[0]];
        then(cell);
        [self changeCell:cell];
    } else {
        [self placeScreens];
    }
    [self openSettings];
}

// Images ----------------------------------------------------------------------------------------

- (void)addImage:(const std::string&)image {
    _editor.editor.AddImage(image);
    [_editor finishChange];
}

- (void)showFonts:(const std::string&)current
             over:(UIViewController*)settings
             then:(void (^)(const std::string& font))chosen {
    if (!_editor || !settings.navigationController) {
        return;
    }
    std::vector<std::string> own;
    for (const auto& [name, file] : _editor.editor.Get().fonts) {
        own.push_back(name);
    }
    __weak GameViewController* weak_self = self;
    FontList* const list = [[FontList alloc] initWithFonts:own current:current];
    list.chosen = chosen;
    list.fontOf = ^UIFont*(const std::string& font, CGFloat size) {
      GameViewController* const strong = weak_self;
      return strong && strong->_editor ? FontOf(strong->_editor.editor.Get(), font, size)
                                       : [UIFont systemFontOfSize:size];
    };
    list.imported = ^bool(const FontFile& file) {
      GameViewController* const strong = weak_self;
      if (!strong || !strong->_editor || !strong->_editor.editor.HasRoomForImage(file.base64)) {
          return false;
      }
      strong->_editor.editor.AddFont(file.name, file.base64);
      return true;
    };
    [settings.navigationController pushViewController:list animated:YES];
}

- (void)pickImageForCell {
    __weak GameViewController* weak_self = self;
    [self dismissViewControllerAnimated:YES
                             completion:^{
                               [weak_self pickImage:^(const std::string& image) {
                                 [weak_self setImageOfCell:image];
                               }];
                             }];
}

- (void)setImageOfCell:(const std::string&)image {
    Honeybee::Editor& editor = _editor.editor;
    if (editor.HasSettings() && editor.GetSelection()[0] < editor.Get().cells.size()) {
        Honeybee::Cell cell = editor.Get().cells[editor.GetSelection()[0]];
        // A mirror's image is its mask.
        (cell.type == Honeybee::CellType::Mirror ? cell.mask : cell.image) =
            editor.StoreImage(image);
        [self changeCell:cell];
    }
}

- (void)pickImage:(void (^)(const std::string& image))then {
    _pickedImage = [then copy];
    PHPickerConfiguration* configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = PHPickerFilter.imagesFilter;
    PHPickerViewController* picker =
        [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController*)picker didFinishPicking:(NSArray<PHPickerResult*>*)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider* const provider = results.firstObject.itemProvider;
    if (![provider canLoadObjectOfClass:UIImage.class]) {
        return;
    }
    __weak GameViewController* weak_self = self;
    [provider loadObjectOfClass:UIImage.class
              completionHandler:^(id<NSItemProviderReading> object, NSError*) {
                UIImage* const image = static_cast<UIImage*>(object);
                dispatch_async(dispatch_get_main_queue(), ^{
                  [weak_self useImage:image];
                });
              }];
}

- (void)useImage:(UIImage*)image {
    void (^const then)(const std::string&) = _pickedImage;
    _pickedImage = nil;
    if (!image || !then || !_editor || image.size.width <= 0 || image.size.height <= 0) {
        return;
    }
    // Small enough to be shared, and still sharp on a button
    const CGFloat shrink = MIN(1, 384 / MAX(image.size.width, image.size.height));
    const CGSize size = CGSizeMake(MAX(std::round(image.size.width * shrink), 1),
                                   MAX(std::round(image.size.height * shrink), 1));
    UIGraphicsImageRendererFormat* format = [[UIGraphicsImageRendererFormat alloc] init];
    format.scale = 1;
    NSData* data = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format]
        PNGDataWithActions:^(UIGraphicsImageRendererContext*) {
          [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
        }];
    const std::string text = [data base64EncodedStringWithOptions:0].UTF8String;
    if (_editor.editor.HasRoomForImage(text)) {
        then(text);
    } else {
        [self tell:@"Delete some of its images first." title:@"This honeycomb is full"];
    }
}

// -----------------------------------------------------------------------------------------------

- (void)openEditOptions {
    if (!_editor || self.presentedViewController) {
        return;
    }
    bool can_switch = false;
    for (HoneycombEntry* entry in HoneycombsFor(Honeybee::GetGameId())) {
        can_switch |= ![entry.identifier isEqualToString:_honeycombId];
    }
    HoneycombOptions* const options =
        [[HoneycombOptions alloc] initWithModels:DefaultArrangements()
                                          chosen:Honeybee::ArrangementOf(self.honeycomb)
                                       canSwitch:can_switch
                                          locked:_editor.locked];
    __weak GameViewController* weak_self = self;
    options.arrangementChosen = ^(Honeybee::Arrangement arrangement) {
      [weak_self arrange:arrangement];
    };
    options.switchTapped = ^{
      [weak_self openHoneycombList];
    };
    options.resetLayoutTapped = ^{
      [weak_self askToReset:true];
    };
    options.resetTapped = ^{
      [weak_self askToReset:false];
    };
    options.importTapped = ^{
      [weak_self importHoneycomb];
    };
    options.exportTapped = ^{
      [weak_self exportHoneycomb];
    };
    options.renameTapped = ^{
      [weak_self renameHoneycomb];
    };
    options.deleteTapped = ^{
      [weak_self deleteHoneycomb];
    };
    options.sharedTapped = ^{
      [weak_self openSharedList];
    };
    options.shareTapped = ^{
      [weak_self shareHoneycomb];
    };
    options.descriptionTapped = ^{
      [weak_self editDescription];
    };
    SettingsNavigation* const navigation =
        [[SettingsNavigation alloc] initWithRootViewController:options];
    if (@available(iOS 15.0, *)) {
        navigation.sheetPresentationController.detents = @[
            UISheetPresentationControllerDetent.mediumDetent,
            UISheetPresentationControllerDetent.largeDetent
        ];
    }
    [self presentViewController:navigation animated:YES completion:nil];
}

/**
 * Shows the screens another way, with the layout that was left there. If there's none yet, it's the
 * default one, or the one shown now moved over: that's asked if this one has cells of its own.
 */
- (void)arrange:(Honeybee::Arrangement)arrangement {
    if (!_editor || arrangement == Honeybee::ArrangementOf(self.honeycomb)) {
        return;
    }
    std::string error;
    const auto model = LoadHoneycomb(DefaultHoneycomb(arrangement), error);
    const auto shown_model =
        LoadHoneycomb(DefaultHoneycomb(Honeybee::ArrangementOf(self.honeycomb)), error);
    if (!model || !shown_model) {
        [self tell:@(error.c_str()) title:@"The screens couldn't be changed"];
        return;
    }
    if (self.honeycomb.layouts.contains(arrangement) ||
        !Honeybee::HasOwnCells(self.honeycomb, *shown_model)) {
        [self switchLayout:*model import:false];
        return;
    }
    __weak GameViewController* weak_self = self;
    auto shared = std::make_shared<Honeybee::Honeycomb>(std::move(*model));
    [self ask:@"New Layout"
        options:@[ @"Start from Default", @"Import Current Layout" ]
         cancel:@"Cancel"
           then:^(NSInteger choice) {
             if (choice >= 0) {
                 [weak_self switchLayout:*shared import:choice == 1];
             }
           }];
}

- (void)switchLayout:(const Honeybee::Honeycomb&)model import:(bool)import {
    if (!_editor) {
        return;
    }
    [self rememberLandscape];
    _editor.editor.SwitchLayout(model, import);
    [_controls forgetSwitches];
    [_editor finishChange];
}

- (void)askToReset:(bool)only_layout {
    __weak GameViewController* weak_self = self;
    [self ask:only_layout ? @"Reset this layout?" : @"Reset all layouts of this honeycomb?"
        options:@[ @"Reset" ]
         cancel:@"Cancel"
           then:^(NSInteger choice) {
             if (choice == 0) {
                 [weak_self reset:only_layout];
             }
           }];
}

/// Back to the default layout for how the screens are shown. Undo brings it back.
- (void)reset:(bool)only_layout {
    std::string error;
    const auto model =
        LoadHoneycomb(DefaultHoneycomb(Honeybee::ArrangementOf(self.honeycomb)), error);
    if (!_editor || !model) {
        return;
    }
    _editor.editor.Reset(*model, only_layout);
    [_controls forgetSwitches];
    [_editor finishChange];
    [self layOut];
}

- (void)importHoneycomb {
    __weak GameViewController* weak_self = self;
    PickHoneycombFile(self, ^(std::optional<Honeybee::Honeycomb> honeycomb, NSString* error) {
      GameViewController* const strong = weak_self;
      if (!strong) {
          return;
      }
      if (!honeycomb) {
          [strong tell:error title:@"This honeycomb couldn't be imported"];
          return;
      }
      auto shared = std::make_shared<Honeybee::Honeycomb>(std::move(*honeycomb));
      const u64 game = Honeybee::GetGameId();
      if (shared->game == 0 || shared->game == game) {
          [strong addImported:*shared];
          return;
      }
      AskToUseForThisGame(strong, ^{
        shared->game = game;
        [weak_self addImported:*shared];
      });
    });
}

/// Saves it for this game, and shows it.
- (void)addImported:(const Honeybee::Honeycomb&)honeycomb {
    NSString* const identifier = ImportHoneycomb(honeycomb, self.gameFile);
    if (!identifier) {
        [self tellAboutSaving];
        return;
    }
    [self switchTo:identifier];
}

- (void)exportHoneycomb {
    if (!_editor || IsDefaultHoneycomb(_honeycombId)) {
        return;
    }
    if (![self saveEdits]) {
        [self tellAboutSaving];
        return;
    }
    NSURL* const file = ExportHoneycomb(_editor.editor.Get());
    if (!file) {
        [self tell:@"The file couldn't be written." title:@"This honeycomb couldn't be exported"];
        return;
    }
    ShareHoneycombFile(self, file, self.view);
}

- (void)openSharedList {
    __weak GameViewController* weak_self = self;
    WhenOnline(self, ^{
      GameViewController* const strong = weak_self;
      if (!strong) {
          return;
      }
      SharedList* const list = [[SharedList alloc] initWithGame:Honeybee::GetGameId()];
      list.downloaded = ^(const Honeybee::Honeycomb& honeycomb, SharedHoneycomb* shared) {
        auto copy = std::make_shared<Honeybee::Honeycomb>(honeycomb);
        NSString* const shared_id = shared.identifier;
        const NSInteger version = shared.version;
        [weak_self dismissViewControllerAnimated:YES
                                      completion:^{
                                        [weak_self addDownloaded:*copy
                                                          shared:shared_id
                                                         version:version];
                                      }];
      };
      list.alreadyHave = ^(NSString* local) {
        [weak_self dismissViewControllerAnimated:YES
                                      completion:^{
                                        [weak_self switchTo:local];
                                      }];
      };
      UINavigationController* const navigation =
          [[UINavigationController alloc] initWithRootViewController:list];
      list.navigationItem.rightBarButtonItem =
          [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                        target:strong
                                                        action:@selector(closeSharedList)];
      // Over whatever is still showing, such as the question about going online
      UIViewController* top = strong;
      while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) {
          top = top.presentedViewController;
      }
      [top presentViewController:navigation animated:YES completion:nil];
    });
}

- (void)closeSharedList {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)addDownloaded:(const Honeybee::Honeycomb&)honeycomb
               shared:(NSString*)shared_id
              version:(NSInteger)version {
    NSString* const identifier = ImportHoneycomb(honeycomb, self.gameFile);
    if (!identifier) {
        [self tellAboutSaving];
        return;
    }
    NoteDownloaded(shared_id, version, identifier);
    [self switchTo:identifier];
}

- (void)shareHoneycomb {
    if (!_editor || IsDefaultHoneycomb(_honeycombId)) {
        return;
    }
    if (![self saveEdits]) {
        [self tellAboutSaving];
        return;
    }
    OfferSharing(self, _editor.editor.Get(), _honeycombId);
}

- (void)editDescription {
    if (!_editor || IsDefaultHoneycomb(_honeycombId)) {
        return;
    }
    __weak GameViewController* weak_self = self;
    EditHoneycombDescription(self, _turned ? _content : nil,
                             @(_editor.editor.Get().description.c_str()) ?: @"",
                             ^(NSString* description) {
                               [weak_self saveDescription:description];
                             });
}

- (void)saveDescription:(NSString*)description {
    if (!_editor || IsDefaultHoneycomb(_honeycombId) || ![self saveEdits]) {
        return;
    }
    Honeybee::Honeycomb honeycomb = _editor.editor.Get();
    honeycomb.description = Honeybee::CutText(description.UTF8String, Honeybee::MaxDescription);
    if (!SaveHoneycomb(honeycomb, _honeycombId)) {
        [self tellAboutSaving];
        return;
    }
    _editor.editor.SetSavedDescription(honeycomb.description);
    _honeycomb.description = honeycomb.description;
}

- (void)renameHoneycomb {
    if (!_editor || IsDefaultHoneycomb(_honeycombId)) {
        return;
    }
    __weak GameViewController* weak_self = self;
    AskForHoneycombName(self, _turned ? _content : nil, @"Rename Honeycomb",
                        @(_editor.editor.Get().name.c_str()) ?: @"", @"Rename", ^(NSString* name) {
                          [weak_self renameHoneycombTo:name];
                        });
}

- (void)renameHoneycombTo:(NSString*)name {
    if (!_editor || IsDefaultHoneycomb(_honeycombId) || ![self saveEdits]) {
        return;
    }
    Honeybee::Honeycomb honeycomb = _editor.editor.Get();
    honeycomb.name = UniqueHoneycombName(name, honeycomb.game, _honeycombId).UTF8String;
    if (!SaveHoneycomb(honeycomb, _honeycombId)) {
        [self tellAboutSaving];
        return;
    }
    _editor.editor.SetSaved(honeycomb.name, honeycomb.game);
    _honeycomb.name = honeycomb.name;
}

- (void)deleteHoneycomb {
    if (!_editor || IsDefaultHoneycomb(_honeycombId)) {
        return;
    }
    __weak GameViewController* weak_self = self;
    AskToDeleteHoneycomb(self, @(_editor.editor.Get().name.c_str()) ?: @"", ^{
      [weak_self deleteShownHoneycomb];
    });
}

/// Goes on with the default one for how the screens are shown now.
- (void)deleteShownHoneycomb {
    if (!_editor || IsDefaultHoneycomb(_honeycombId)) {
        return;
    }
    // What wasn't saved yet goes with it.
    const Honeybee::Honeycomb& shown = _editor.editor.Get();
    _editor.editor.SetSaved(shown.name, shown.game);
    if (!DeleteHoneycomb(_honeycombId)) {
        [self tell:@"The file couldn't be deleted." title:@"This honeycomb couldn't be deleted"];
        return;
    }
    NSString* const fallback = DefaultHoneycomb(Honeybee::ArrangementOf(self.honeycomb));
    [self switchTo:fallback];
}

- (void)openHoneycombList {
    NSArray<HoneycombEntry*>* list = HoneycombsFor(Honeybee::GetGameId());
    if (list.count == 0) {
        return;
    }
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    for (HoneycombEntry* entry in list) {
        const bool current = [entry.identifier isEqualToString:_honeycombId];
        [names addObject:current ? [@"✓ " stringByAppendingString:entry.name] : entry.name];
    }
    __weak GameViewController* weak_self = self;
    [self ask:@"Switch Honeycomb"
        options:names
         cancel:@"Cancel"
           then:^(NSInteger choice) {
             if (choice >= 0) {
                 [weak_self switchTo:list[static_cast<NSUInteger>(choice)].identifier];
             }
           }];
}

- (void)switchTo:(NSString*)identifier {
    if ([self useHoneycomb:identifier]) {
        RememberHoneycomb(identifier, self.gameFile);
    }
}

/// Calls `then` with the number of the option, or -1.
- (void)ask:(NSString*)question
    options:(NSArray<NSString*>*)options
     cancel:(NSString*)cancel
       then:(void (^)(NSInteger choice))then {
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:question
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleAlert];
    [options enumerateObjectsUsingBlock:^(NSString* option, NSUInteger index, BOOL*) {
      [alert addAction:[UIAlertAction actionWithTitle:option
                                                style:UIAlertActionStyleDefault
                                              handler:^(UIAlertAction*) {
                                                then(static_cast<NSInteger>(index));
                                              }]];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:cancel
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction*) {
                                              then(-1);
                                            }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)wasTold {
    _telling = false;
    if (!_editor || _editor.trying) {
        [self closeMenu];
    }
}

/// Pauses the game until it's read.
- (void)tell:(NSString*)message title:(NSString*)title {
    _telling = true;
    _menuOpen = true;
    [self setGamePaused:true];
    __weak GameViewController* weak_self = self;
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) {
                                              [weak_self wasTold];
                                            }]];
    [self presentViewController:alert animated:YES completion:nil];
}

// -----------------------------------------------------------------------------------------------

/// A controller has layouts of its own, as they were left.
- (void)controllerConnected:(bool)connected {
    _controllerConnected = connected;
    if (self.honeycomb.controller == connected) {
        return;
    }
    std::string error;
    const auto model =
        LoadHoneycomb(DefaultHoneycomb(Honeybee::ArrangementOf(self.honeycomb)), error);
    if (!model) {
        return;
    }
    if (_editor) {
        _editor.editor.UseControllerLayouts(connected, *model);
    } else {
        Honeybee::UseControllerLayouts(_honeycomb, connected, *model);
        if (!IsDefaultHoneycomb(_honeycombId)) {
            SaveHoneycomb(_honeycomb, _honeycombId); // Which one was shown last
        }
    }
    [_controls forgetSwitches];
    [self honeycombChanged:false];
    [_editor refresh];
}

- (void)showCursor:(bool)visible pressed:(bool)pressed x:(float)x y:(float)y {
    unsigned pixel_x = 0;
    unsigned pixel_y = 0;
    _cursor.hidden = !visible || !Honeybee::FindOnBottomScreen(x, y, pixel_x, pixel_y);
    const CGFloat scale = _screens.contentScaleFactor;
    _cursor.center = CGPointMake(pixel_x / scale, pixel_y / scale);
    _cursor.pressed = pressed;
}

- (void)updateStats {
    if (_paused || _stopping) {
        return;
    }
    const auto stats = Honeybee::GetStats();
    if (_statsRate != 0) {
        NSString* const text =
            [NSString stringWithFormat:@"%.0f fps  %.0f%%\n%u MB  %@", stats.fps,
                                       stats.speed * 100, MemoryUsed(), HeatName()];
        // A test needs a different one each time.
        _controls.statsLabel.text =
            _statsRate > 0 ? [text stringByAppendingFormat:@" %d", _statsCount] : text;
    }
    if (++_statsCount % 10 == 0) {
        NSString* line =
            [NSString stringWithFormat:@"%.1f fps, speed %.0f%%, %u MB, temperature %@", stats.fps,
                                       stats.speed * 100, MemoryUsed(), HeatName()];
        Honeybee::Log(line.UTF8String);
    }
}

- (void)gameStopped:(NSString*)error {
    if (!_paused) {
        [self countPlayTime];
    }
    [_statsTimer invalidate];
    _controls.playing = NO;
    [_input setActive:false];
    _running = false;
    _stopping = true;
    UIApplication.sharedApplication.idleTimerDisabled = NO;

    UIViewController* list = self.presentingViewController;
    [list dismissViewControllerAnimated:YES
                             completion:^{
                               if (@available(iOS 16.0, *)) { // It's upright again.
                                   [list setNeedsUpdateOfSupportedInterfaceOrientations];
                               }
                               if (error.length == 0) {
                                   return;
                               }
                               UIAlertController* alert = [UIAlertController
                                   alertControllerWithTitle:@"The game stopped"
                                                    message:error
                                             preferredStyle:UIAlertControllerStyleAlert];
                               [alert addAction:[UIAlertAction
                                                    actionWithTitle:@"OK"
                                                              style:UIAlertActionStyleDefault
                                                            handler:nil]];
                               [list presentViewController:alert animated:YES completion:nil];
                             }];
}

- (void)setGamePaused:(bool)paused {
    if (!_running || _stopping || _paused == paused) {
        return;
    }
    _paused = paused;
    _controls.playing = !paused;
    if (paused) {
        [self countPlayTime];
    } else {
        _playStart = CFAbsoluteTimeGetCurrent();
    }
    if (paused) {
        [_input setActive:false];
        Honeybee::ReleaseAllButtons();
    }
    Honeybee::SetPaused(paused);
    if (paused) {
        [self saveLearned];
    } else {
        [_input setActive:true];
    }
}

// iOS doesn't let apps use the GPU in the background.
- (void)leaveApp {
    [self setGamePaused:true];
    [self saveEdits];
}

- (void)returnToApp {
    [AVAudioSession.sharedInstance setActive:YES error:nil];
    AudioCore::RestartCoreAudio();
    if (!_menuOpen) {
        [self setGamePaused:false];
        [self checkOrientation];
    }
}

- (void)openMenu {
    if (_stopping || self.presentedViewController || _pauseMenu) {
        return;
    }
    _menuOpen = true;
    [self setGamePaused:true];
    __weak GameViewController* weak_self = self;
    PauseMenuView* menu = [[PauseMenuView alloc] initWithFrame:_content.bounds];
    menu.continueTapped = ^{
      [weak_self closeMenu];
    };
    menu.saveStatesTapped = ^{
      [weak_self openSaveStates];
    };
    menu.editTapped = ^{
      [weak_self removePauseMenu];
      [weak_self startEditing];
    };
    menu.quitTapped = ^{
      [weak_self quit];
    };
    menu.quickSaveTapped = ^{
      [weak_self quickSave];
    };
    menu.quickLoadTapped = ^{
      [weak_self askToLoadQuickSave];
    };
    _pauseMenu = menu;
    [_content addSubview:menu];
    [self showSavedStates];
    [self layOut];
}

- (void)removePauseMenu {
    [_statesView removeFromSuperview];
    _statesView = nil;
    [_pauseMenu removeFromSuperview];
    _pauseMenu = nil;
}

- (void)closeMenu {
    [self removePauseMenu];
    _menuOpen = false;
    [self setGamePaused:false];
    [self checkOrientation];
}

// Save states ------------------------------------------------------------------------------------

- (NSString*)playTimeKey {
    return [@"play seconds " stringByAppendingString:self.gameFile];
}

/// Adds the time since the game last started running to the time it was played.
- (void)countPlayTime {
    if (!_running || _playStart == 0) {
        return;
    }
    const double played = MAX(CFAbsoluteTimeGetCurrent() - _playStart, 0);
    _playStart = 0;
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    [defaults setDouble:[defaults doubleForKey:self.playTimeKey] + played forKey:self.playTimeKey];
}

- (u64)playSeconds {
    double seconds = [NSUserDefaults.standardUserDefaults doubleForKey:self.playTimeKey];
    if (_playStart != 0) {
        seconds += MAX(CFAbsoluteTimeGetCurrent() - _playStart, 0);
    }
    return static_cast<u64>(seconds);
}

- (void)showSavedStates {
    const std::vector<Honeybee::SavedState> states = Honeybee::ListStates(Honeybee::GetGameId());
    [_pauseMenu showStates:states];
    [_statesView showStates:states];
}

- (void)openSaveStates {
    if (_statesView || _stateBusy) {
        return;
    }
    __weak GameViewController* weak_self = self;
    SaveStatesView* view = [[SaveStatesView alloc] initWithFrame:_content.bounds];
    view.exitTapped = ^{
      [weak_self closeSaveStates];
    };
    view.slotTapped = ^(unsigned slot, bool filled) {
      if (filled) {
          [weak_self askAboutSlot:slot];
      } else {
          [weak_self saveState:slot];
      }
    };
    view.deleteTapped = ^(unsigned slot) {
      [weak_self askToDelete:slot];
    };
    _statesView = view;
    _pauseMenu.hidden = YES;
    [_content addSubview:view];
    [self showSavedStates];
    [self layOut];
}

- (void)closeSaveStates {
    [_statesView removeFromSuperview];
    _statesView = nil;
    _pauseMenu.hidden = NO;
    [self showSavedStates];
}

- (NSString*)describeSlot:(unsigned)slot {
    for (const Honeybee::SavedState& state : Honeybee::ListStates(Honeybee::GetGameId())) {
        if (state.slot == slot) {
            return [NSString stringWithFormat:@"Saved at %@\nTotal Playtime: %@",
                                              DescribeSavedAt(state.saved_at, true),
                                              DescribePlayTime(state.play_seconds)];
        }
    }
    return nil;
}

- (void)askToLoadQuickSave {
    const auto states = Honeybee::ListStates(Honeybee::GetGameId());
    if (const Honeybee::SavedState* latest = LatestQuickSave(states)) {
        [self askToLoad:latest->slot title:@"Load Quick Save?"];
    }
}

- (void)askToLoad:(unsigned)slot title:(NSString*)title {
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:[self describeSlot:slot]
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak GameViewController* weak_self = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Load"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) {
                                              [weak_self loadState:slot];
                                            }]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// Load it or save over it
- (void)askAboutSlot:(unsigned)slot {
    UIAlertController* alert = [UIAlertController
        alertControllerWithTitle:slot <= Honeybee::QuickSlots ? @"Quick Save" : @"Save State"
                         message:[self describeSlot:slot]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak GameViewController* weak_self = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Load"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) {
                                              [weak_self loadState:slot];
                                            }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Overwrite"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction*) {
                                              [weak_self saveState:slot];
                                            }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)askToDelete:(unsigned)slot {
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:@"Delete this save state?"
                                            message:@"It can't be brought back."
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak GameViewController* weak_self = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Delete"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction*) {
                                              Honeybee::DeleteState(Honeybee::GetGameId(), slot);
                                              [weak_self showSavedStates];
                                            }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)quickSave {
    [self saveState:NextQuickSlot(Honeybee::ListStates(Honeybee::GetGameId()))];
}

- (void)saveState:(unsigned)slot {
    if (_stateBusy || !_running) {
        return;
    }
    _stateBusy = true;
    [_pauseMenu setBusy:YES];
    [_statesView setBusy:YES];
    Honeybee::SaveState(slot, [self playSeconds]);
}

- (void)loadState:(unsigned)slot {
    if (_stateBusy || !_running) {
        return;
    }
    _stateBusy = true;
    _pauseMenu.hidden = YES;
    _statesView.hidden = YES;
    _stageLabel.text = @"Loading Save State...";
    _progress.progress = 0;
    _progress.hidden = NO;
    _loading.hidden = NO;
    [_content bringSubviewToFront:_loading];
    Honeybee::LoadState(slot);
}

- (void)stateDone:(bool)loaded error:(NSString*)error {
    _stateBusy = false;
    [_pauseMenu setBusy:NO];
    [_statesView setBusy:NO];
    if (loaded) {
        _loading.hidden = YES;
        _bottomScreen = nil;
        [self showHoneycomb]; // The game watches what the honeycomb needs again.
    }
    if (error.length > 0) {
        _pauseMenu.hidden = _statesView != nil;
        _statesView.hidden = NO;
        [self showSavedStates];
        [self tell:error
             title:loaded ? @"The save state couldn't be loaded" : @"The game couldn't be saved"];
        return;
    }
    if (loaded) {
        [self closeMenu];
    } else {
        [self showSavedStates];
    }
}

- (void)quit {
    [self saveEdits];
    [self removePauseMenu];
    _menuOpen = false;
    _stopping = true;
    _controls.hidden = YES;
    _editor.hidden = YES;
    _loading.hidden = NO;
    _progress.hidden = YES;
    _stageLabel.text = @"Closing...";
    Honeybee::Stop();
}

- (void)askForText:(Honeybee::KeyboardRequest)request text:(NSString*)text error:(NSString*)error {
    NSString* message =
        error ?: [NSString stringWithFormat:@"Up to %zu characters", request.max_length];
    if (_turned || NeedsOwnKeyboard(self.view)) {
        // iOS would show its keyboard on its side.
        __weak GameViewController* weak_self = self;
        void (^canceled)(void) = nil;
        if (request.can_cancel) {
            canceled = ^{
              Honeybee::AnswerKeyboard("", false);
            };
        }
        AskWithOwnKeyboard(
            _turned ? _content : self.view.window, @"Input Text", message, text,
            @(request.hint.c_str()), nil, OwnKeyboardText, @"OK",
            ^(NSString* answer) {
              const std::string wrong = Honeybee::AnswerKeyboard(answer.UTF8String, true);
              if (!wrong.empty()) {
                  [weak_self askForText:request text:answer error:@(wrong.c_str())];
              }
            },
            canceled);
        return;
    }
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:@"Input Text"
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    NSString* hint = @(request.hint.c_str());
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
      field.placeholder = hint;
      field.text = text;
    }];
    __weak GameViewController* weak_self = self;
    __weak UIAlertController* weak_alert = alert;
    if (request.can_cancel) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                  style:UIAlertActionStyleCancel
                                                handler:^(UIAlertAction*) {
                                                  Honeybee::AnswerKeyboard("", false);
                                                }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) {
                                              NSString* answer =
                                                  weak_alert.textFields.firstObject.text ?: @"";
                                              const std::string wrong =
                                                  Honeybee::AnswerKeyboard(answer.UTF8String, true);
                                              if (!wrong.empty()) {
                                                  [weak_self askForText:request
                                                                   text:answer
                                                                  error:@(wrong.c_str())];
                                              }
                                            }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return self.honeycomb.landscape ? UIInterfaceOrientationMaskLandscape : Upright();
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    // It isn't turned if it's held right already.
    const UIInterfaceOrientation now =
        self.presentingViewController.view.window.windowScene.interfaceOrientation;
    if (self.supportedInterfaceOrientations & (1 << now)) {
        return now;
    }
    return self.honeycomb.landscape ? UIInterfaceOrientationLandscapeRight
                                    : UIInterfaceOrientationPortrait;
}

@end
