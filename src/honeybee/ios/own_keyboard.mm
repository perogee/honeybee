// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#import "honeybee/ios/own_keyboard.h"
#include "honeybee/session.h"

namespace {

NSString* const LearnedKey = @"keyboard on its side";

bool g_told = false; ///< The log knows that Honeybee shows its own.

/// iOS showed its keyboard on its side once, this time or before.
bool Learned() {
    return [NSUserDefaults.standardUserDefaults boolForKey:LearnedKey];
}

void TellLog(const char* why) {
    if (!g_told) {
        g_told = true;
        Honeybee::Log(why);
    }
}

bool IsWide(CGSize size) {
    return size.width > size.height;
}

constexpr double RepeatAfter = 0.45; ///< Seconds that erasing has to be held to repeat
constexpr double RepeatEvery = 0.08;
constexpr double LockWithin = 0.3; ///< Shift tapped twice in that time stays on.

NSString* const Shift = @"{shift}";
NSString* const Erase = @"{erase}";
NSString* const Page = @"{page}";
NSString* const Space = @"{space}";
NSString* const Done = @"{done}";
NSString* const Gap = @""; ///< Half a key of nothing

} // Anonymous namespace

/// Inside an app like LiveContainer, which runs apps from its own files
bool InsideOtherApp() {
    static const bool inside = [] {
        NSString* const path = NSBundle.mainBundle.bundlePath;
        // Installed apps are in the system's place for apps, not in an app's data.
        return [path containsString:@"/Data/Application/"] ||
               [path containsString:@"/Documents/Applications/"];
    }();
    return inside;
}

/// There, a window of any shape is fine, and so is a small keyboard that floats.
bool IsPadItself() {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad &&
           !InsideOtherApp();
}

bool NeedsOwnKeyboard(UIView* view) {
    if (IsPadItself()) {
        return false;
    }
    UIWindow* const window = view.window;
    if (!window) {
        return Learned();
    }
    const bool wide = IsWide(window.bounds.size);
    UIWindowScene* const scene = window.windowScene;
    const CGSize screen = scene ? scene.screen.bounds.size : window.bounds.size;
    if (IsWide(screen) != wide) {
        TellLog("The app's window is turned differently from the screen, so Honeybee shows its "
                "own keyboard");
        return true;
    }
    if (scene && scene.interfaceOrientation != UIInterfaceOrientationUnknown &&
        UIInterfaceOrientationIsPortrait(scene.interfaceOrientation) == wide) {
        TellLog("The app's window is turned differently from iOS, so Honeybee shows its own "
                "keyboard");
        return true;
    }
    // iOS keeps the keyboard upright for the phone held upright: only sideways is a problem.
    if (wide && InsideOtherApp()) {
        TellLog("Honeybee runs inside another app and is turned, so it shows its own keyboard");
        return true;
    }
    if (wide && Learned()) {
        TellLog("iOS showed its keyboard on its side before, so Honeybee shows its own");
        return true;
    }
    return false;
}

void NoteSystemKeyboard(CGRect frame, UIWindow* window) {
    if (IsPadItself() || !window || frame.size.height < 60) {
        return; // Not a keyboard that's shown
    }
    const CGFloat width = window.bounds.size.width;
    if ((frame.size.width < width * 0.8 || frame.size.width > width * 1.2) && !Learned()) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:LearnedKey];
        Honeybee::Log("iOS showed its keyboard on its side, so Honeybee shows its own from now on");
    }
}

void WatchSystemKeyboard() {
    static id observer = nil;
    if (observer) {
        return;
    }
    observer = [NSNotificationCenter.defaultCenter
        addObserverForName:UIKeyboardDidShowNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification* notification) {
                  const CGRect frame =
                      [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
                  UIWindow* window = nil;
                  for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
                      if ([scene isKindOfClass:UIWindowScene.class]) {
                          for (UIWindow* candidate in static_cast<UIWindowScene*>(scene).windows) {
                              if (candidate.isKeyWindow) {
                                  window = candidate;
                              }
                          }
                      }
                  }
                  NoteSystemKeyboard(frame, window);
                }];
}

// The keys ---------------------------------------------------------------------------------------

@interface OwnKey : UIButton
@property(nonatomic) bool special;
@property(nonatomic, copy) NSString* name;
@property(nonatomic) CGFloat weight; ///< How wide it is
@end

@implementation OwnKey
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [self paint];
}

- (void)paint {
    if ([self.name isEqualToString:Done]) {
        self.backgroundColor = self.tintColor;
        self.alpha = self.highlighted ? 0.6 : 1;
        return;
    }
    const CGFloat white = self.special ? 0.27 : 0.42;
    self.backgroundColor = [UIColor colorWithWhite:self.highlighted ? white + 0.2 : white alpha:1];
}

- (void)tintColorDidChange {
    [super tintColorDidChange];
    [self paint];
}
@end

@interface OwnKeys : UIView
@property(nonatomic, copy) void (^typed)(NSString* text);
@property(nonatomic, copy) void (^erased)(void);
@property(nonatomic, copy) void (^finished)(void);
@property(nonatomic) UIEdgeInsets insets; ///< Kept free, for the phone's edges
- (instancetype)initWithKind:(OwnKeyboardKind)kind doneTitle:(NSString*)title;
/// The next letter is big.
- (void)setShift:(bool)on;
@end

@implementation OwnKeys {
    bool _numbers;
    int _shift; ///< 0 off, 1 for the next letter, 2 stays on
    NSTimeInterval _shiftTapped;
    NSString* _doneTitle;
    NSMutableArray<NSArray<OwnKey*>*>* _rows;
    NSTimer* _repeat;
}

- (instancetype)initWithKind:(OwnKeyboardKind)kind doneTitle:(NSString*)title {
    self = [super initWithFrame:CGRectZero];
    _numbers = kind == OwnKeyboardNumber;
    _doneTitle = [title copy];
    self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1];
    [self makeKeys];
    return self;
}

- (NSArray<NSArray<NSString*>*>*)layout {
    if (_numbers) {
        return @[
            @[ @"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"0" ],
            @[ @"-", @"/", @":", @";", @"(", @")", @"&", @"@", @"\"", @"'" ],
            @[ @"#", @"%", @"*", @"+", @"=", @".", @",", @"?", @"!", Erase ],
            @[ Page, Space, Done ],
        ];
    }
    return @[
        @[ @"q", @"w", @"e", @"r", @"t", @"y", @"u", @"i", @"o", @"p" ],
        @[ Gap, @"a", @"s", @"d", @"f", @"g", @"h", @"j", @"k", @"l", Gap ],
        @[ Shift, @"z", @"x", @"c", @"v", @"b", @"n", @"m", Erase ],
        @[ Page, Space, Done ],
    ];
}

- (CGFloat)weightOf:(NSString*)name {
    if ([name isEqualToString:Gap]) {
        return 0.5;
    }
    if ([name isEqualToString:Shift] || [name isEqualToString:Erase] ||
        [name isEqualToString:Page]) {
        return 1.5;
    }
    if ([name isEqualToString:Space]) {
        return 5.5;
    }
    if ([name isEqualToString:Done]) {
        return 3;
    }
    return 1;
}

- (void)makeKeys {
    for (NSArray<OwnKey*>* row in _rows) {
        for (OwnKey* key in row) {
            [key removeFromSuperview];
        }
    }
    _rows = [NSMutableArray array];
    for (NSArray<NSString*>* names in self.layout) {
        NSMutableArray<OwnKey*>* row = [NSMutableArray array];
        for (NSString* name in names) {
            OwnKey* const key = [OwnKey buttonWithType:UIButtonTypeCustom];
            key.name = name;
            key.weight = [self weightOf:name];
            key.special = [name hasPrefix:@"{"];
            key.layer.cornerRadius = 6;
            key.hidden = [name isEqualToString:Gap];
            key.titleLabel.font = [UIFont systemFontOfSize:key.special ? 17 : 23];
            [key setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            [self connect:key];
            [self addSubview:key];
            [row addObject:key];
        }
        [_rows addObject:row];
    }
    [self label];
    [self setNeedsLayout];
}

- (void)connect:(OwnKey*)key {
    __weak OwnKeys* weak_self = self;
    __weak OwnKey* weak_key = key;
    if ([key.name isEqualToString:Erase]) {
        [key addAction:[UIAction actionWithHandler:^(UIAction*) {
               [weak_self startErasing];
             }]
            forControlEvents:UIControlEventTouchDown];
        [key addAction:[UIAction actionWithHandler:^(UIAction*) {
               [weak_self stopErasing];
             }]
            forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                             UIControlEventTouchCancel];
        return;
    }
    [key addAction:[UIAction actionWithHandler:^(UIAction*) {
           [weak_self tapped:weak_key];
         }]
        forControlEvents:UIControlEventTouchUpInside];
}

- (void)label {
    for (NSArray<OwnKey*>* row in _rows) {
        for (OwnKey* key in row) {
            NSString* const name = key.name;
            NSString* symbol = nil;
            NSString* title = nil;
            if ([name isEqualToString:Shift]) {
                symbol = _shift == 2 ? @"capslock.fill" : _shift == 1 ? @"shift.fill" : @"shift";
            } else if ([name isEqualToString:Erase]) {
                symbol = @"delete.left";
            } else if ([name isEqualToString:Page]) {
                title = _numbers ? @"ABC" : @"123";
            } else if ([name isEqualToString:Space]) {
                title = @"space";
            } else if ([name isEqualToString:Done]) {
                title = _doneTitle;
            } else {
                title = _shift ? name.uppercaseString : name;
            }
            [key setTitle:title forState:UIControlStateNormal];
            [key setImage:symbol ? [UIImage systemImageNamed:symbol] : nil
                 forState:UIControlStateNormal];
            key.imageView.tintColor = UIColor.whiteColor;
            if ([name isEqualToString:Done]) {
                [key setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
                key.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
            }
            [key paint];
        }
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    static constexpr CGFloat KeyGap = 6;
    static constexpr CGFloat RowGap = 9;
    static constexpr CGFloat Edge = 4;
    const CGRect area = UIEdgeInsetsInsetRect(self.bounds, _insets);
    const CGFloat width = area.size.width - 2 * Edge;
    const CGFloat height =
        (area.size.height - 2 * Edge - RowGap * static_cast<CGFloat>(_rows.count - 1)) /
        static_cast<CGFloat>(_rows.count);
    CGFloat y = area.origin.y + Edge;
    for (NSArray<OwnKey*>* row in _rows) {
        CGFloat weights = 0;
        for (OwnKey* key in row) {
            weights += key.weight;
        }
        const CGFloat unit =
            (width - KeyGap * static_cast<CGFloat>(row.count - 1)) / std::max<CGFloat>(weights, 1);
        CGFloat x = area.origin.x + Edge;
        for (OwnKey* key in row) {
            const CGFloat key_width = unit * key.weight;
            key.frame = CGRectMake(x, y, key_width, height);
            x += key_width + KeyGap;
        }
        y += height + RowGap;
    }
}

- (void)setShift:(bool)on {
    if (_numbers || (_shift == 2 && on)) {
        return;
    }
    _shift = on ? 1 : 0;
    [self label];
}

- (void)tapped:(OwnKey*)key {
    NSString* const name = key.name;
    if ([name isEqualToString:Shift]) {
        const NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
        _shift = now - _shiftTapped < LockWithin ? 2 : _shift ? 0 : 1;
        _shiftTapped = now;
        [self label];
    } else if ([name isEqualToString:Page]) {
        _numbers = !_numbers;
        _shift = 0;
        [self makeKeys];
    } else if ([name isEqualToString:Space]) {
        self.typed(@" ");
    } else if ([name isEqualToString:Done]) {
        self.finished();
    } else {
        self.typed(_shift ? name.uppercaseString : name);
        if (_shift == 1) {
            _shift = 0;
            [self label];
        }
    }
}

- (void)startErasing {
    self.erased();
    __weak OwnKeys* weak_self = self;
    [_repeat invalidate];
    _repeat = [NSTimer scheduledTimerWithTimeInterval:RepeatAfter
                                              repeats:NO
                                                block:^(NSTimer*) {
                                                  [weak_self keepErasing];
                                                }];
}

- (void)keepErasing {
    __weak OwnKeys* weak_self = self;
    _repeat = [NSTimer scheduledTimerWithTimeInterval:RepeatEvery
                                              repeats:YES
                                                block:^(NSTimer*) {
                                                  OwnKeys* const keys = weak_self;
                                                  if (keys) {
                                                      keys.erased();
                                                  }
                                                }];
}

- (void)stopErasing {
    [_repeat invalidate];
    _repeat = nil;
}

- (void)removeFromSuperview {
    [self stopErasing];
    [super removeFromSuperview];
}
@end

// The question ------------------------------------------------------------------------------------

@interface OwnPrompt : UIView <UITextFieldDelegate>
@end

@implementation OwnPrompt {
    UIView* _panel;
    UILabel* _title;
    UILabel* _message;
    UITextField* _field;
    UIButton* _cancel;
    UIButton* _done;
    OwnKeys* _keys;
    OwnKeyboardKind _kind;
    void (^_answered)(NSString* text);
    void (^_canceled)(void);
}

- (instancetype)initWithTitle:(NSString*)title
                      message:(NSString*)message
                         text:(NSString*)text
                  placeholder:(NSString*)placeholder
                         unit:(NSString*)unit
                         kind:(OwnKeyboardKind)kind
                    doneTitle:(NSString*)done_title
                     answered:(void (^)(NSString* text))answered
                     canceled:(void (^)(void))canceled {
    self = [super initWithFrame:CGRectZero];
    _kind = kind;
    _answered = [answered copy];
    _canceled = [canceled copy];
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];

    _panel = [[UIView alloc] init];
    _panel.backgroundColor = [UIColor colorWithWhite:0.17 alpha:1];
    _panel.layer.cornerRadius = 16;
    [self addSubview:_panel];

    _title = [[UILabel alloc] init];
    _title.text = title;
    _title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _title.textColor = UIColor.whiteColor;
    _title.textAlignment = NSTextAlignmentCenter;
    _title.numberOfLines = 2;
    [_panel addSubview:_title];

    if (message.length) {
        _message = [[UILabel alloc] init];
        _message.text = message;
        _message.font = [UIFont systemFontOfSize:13];
        _message.textColor = UIColor.secondaryLabelColor;
        _message.textAlignment = NSTextAlignmentCenter;
        _message.numberOfLines = 2;
        [_panel addSubview:_message];
    }

    _field = [[UITextField alloc] init];
    _field.text = text;
    _field.placeholder = placeholder;
    _field.font = [UIFont systemFontOfSize:20];
    _field.textColor = UIColor.whiteColor;
    _field.backgroundColor = [UIColor colorWithWhite:0.25 alpha:1];
    _field.layer.cornerRadius = 10;
    _field.textAlignment = kind == OwnKeyboardNumber ? NSTextAlignmentCenter : NSTextAlignmentLeft;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.spellCheckingType = UITextSpellCheckingTypeNo;
    _field.inputView = [[UIView alloc] initWithFrame:CGRectZero]; // iOS shows none of its own.
    _field.delegate = self;
    _field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    _field.leftViewMode = UITextFieldViewModeAlways;
    UILabel* const after = [[UILabel alloc] init];
    after.text = unit ? [unit stringByAppendingString:@"   "] : @"   ";
    after.font = _field.font;
    after.textColor = UIColor.secondaryLabelColor;
    [after sizeToFit];
    _field.rightView = after;
    _field.rightViewMode = UITextFieldViewModeAlways;
    [_panel addSubview:_field];

    __weak OwnPrompt* weak_self = self;
    if (canceled) {
        _cancel = [self buttonWithTitle:@"Cancel"
                                   done:false
                                 action:^{
                                   [weak_self cancel];
                                 }];
    }
    _done = [self buttonWithTitle:done_title
                             done:true
                           action:^{
                             [weak_self finish];
                           }];

    _keys = [[OwnKeys alloc] initWithKind:kind doneTitle:done_title];
    _keys.typed = ^(NSString* typed) {
      [weak_self type:typed];
    };
    _keys.erased = ^{
      [weak_self erase];
    };
    _keys.finished = ^{
      [weak_self finish];
    };
    [_keys setShift:kind == OwnKeyboardText && text.length == 0];
    [self addSubview:_keys];
    return self;
}

- (UIButton*)buttonWithTitle:(NSString*)title done:(bool)done action:(void (^)(void))action {
    UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font =
        [UIFont systemFontOfSize:17 weight:done ? UIFontWeightSemibold : UIFontWeightRegular];
    button.backgroundColor = [UIColor colorWithWhite:0.28 alpha:1];
    button.layer.cornerRadius = 10;
    [button addAction:[UIAction actionWithHandler:^(UIAction*) {
              action();
            }]
        forControlEvents:UIControlEventTouchUpInside];
    [_panel addSubview:button];
    return button;
}

- (void)start {
    [_field becomeFirstResponder]; // For the cursor, and for keyboards that are plugged in
}

- (void)type:(NSString*)text {
    [_field insertText:text];
}

- (void)erase {
    [_field deleteBackward];
    if (_field.text.length == 0) {
        [_keys setShift:_kind == OwnKeyboardText];
    }
}

- (void)close {
    [_field resignFirstResponder];
    [self removeFromSuperview];
}

- (void)finish {
    NSString* const text = _field.text ?: @"";
    void (^const answered)(NSString*) = _answered;
    [self close];
    answered(text);
}

- (void)cancel {
    void (^const canceled)(void) = _canceled;
    [self close];
    if (canceled) {
        canceled();
    }
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
    [self finish];
    return NO;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGRect all = self.bounds;
    const UIEdgeInsets safe = self.safeAreaInsets;
    const CGFloat tall = all.size.height;
    const CGFloat keys_height = (IsWide(all.size) ? std::clamp<CGFloat>(tall * 0.46, 150, 240)
                                                  : std::clamp<CGFloat>(tall * 0.3, 210, 290)) +
                                safe.bottom;
    _keys.insets = UIEdgeInsetsMake(0, safe.left, safe.bottom, safe.right);
    _keys.frame = CGRectMake(0, tall - keys_height, all.size.width, keys_height);
    [_keys setNeedsLayout];

    static constexpr CGFloat Padding = 14;
    const CGFloat width = std::min<CGFloat>(all.size.width - safe.left - safe.right - 32, 460);
    const CGFloat inner = width - 2 * Padding;
    CGFloat y = Padding;
    const CGFloat title_height = [_title sizeThatFits:CGSizeMake(inner, 100)].height;
    _title.frame = CGRectMake(Padding, y, inner, title_height);
    y += title_height + 4;
    if (_message) {
        const CGFloat message_height = [_message sizeThatFits:CGSizeMake(inner, 100)].height;
        _message.frame = CGRectMake(Padding, y, inner, message_height);
        y += message_height;
    }
    y += 10;
    _field.frame = CGRectMake(Padding, y, inner, 42);
    y += 42 + 10;
    if (_cancel) {
        const CGFloat half = (inner - 8) / 2;
        _cancel.frame = CGRectMake(Padding, y, half, 40);
        _done.frame = CGRectMake(Padding + half + 8, y, half, 40);
    } else {
        _done.frame = CGRectMake(Padding, y, inner, 40);
    }
    y += 40 + Padding;

    const CGFloat top = std::max<CGFloat>(safe.top, 8);
    const CGFloat room = _keys.frame.origin.y - 8 - top;
    const CGFloat panel_y = top + std::max<CGFloat>((room - y) / 2, 0);
    _panel.frame = CGRectMake((all.size.width - width) / 2, panel_y, width, y);
}
@end

void AskWithOwnKeyboard(UIView* host, NSString* title, NSString* message, NSString* text,
                        NSString* placeholder, NSString* unit, OwnKeyboardKind kind,
                        NSString* done_title, void (^done)(NSString* text),
                        void (^canceled)(void)) {
    if (!host) {
        return;
    }
    OwnPrompt* const prompt = [[OwnPrompt alloc] initWithTitle:title
                                                       message:message
                                                          text:text
                                                   placeholder:placeholder
                                                          unit:unit
                                                          kind:kind
                                                     doneTitle:done_title
                                                      answered:done
                                                      canceled:canceled];
    prompt.frame = host.bounds;
    prompt.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [host addSubview:prompt];
    [prompt start];
}
