// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import "honeybee/ios/dialog.h"
#import "honeybee/ios/game_view_controller.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/menu_pad.h"
#import "honeybee/ios/sounds.h"

namespace {

constexpr NSTimeInterval FirstRepeat = 0.38;
constexpr NSTimeInterval NextRepeat = 0.11;
constexpr float StickPush = 0.55f;
constexpr float StickRest = 0.18f;
constexpr float SliderSteps = 20;

bool IsDirection(PadButton button) {
    return button <= PadRight;
}

/// Everything in a view that can be chosen
void FindTargets(UIView* view, NSMutableArray<UIView*>* targets) {
    if (view.hidden || view.alpha < 0.05 || !view.userInteractionEnabled) {
        return;
    }
    if ([view isKindOfClass:UITableViewCell.class]) {
        UITableViewCell* const cell = static_cast<UITableViewCell*>(view);
        if ([cell.accessoryView isKindOfClass:UISwitch.class] ||
            cell.selectionStyle != UITableViewCellSelectionStyleNone) {
            [targets addObject:cell];
            return;
        }
    } else if ([view isKindOfClass:UIControl.class]) {
        if (static_cast<UIControl*>(view).enabled) {
            [targets addObject:view];
        }
        return;
    } else if ([view isKindOfClass:UICollectionViewCell.class] ||
               [view isKindOfClass:UIPickerView.class] ||
               ([view isKindOfClass:UITextView.class] &&
                static_cast<UITextView*>(view).editable)) {
        [targets addObject:view];
        return;
    }
    for (UIView* inside in view.subviews) {
        FindTargets(inside, targets);
    }
}

template <typename Kind>
Kind* FindOver(UIView* view, Class kind) {
    for (; view; view = view.superview) {
        if ([view isKindOfClass:kind]) {
            return static_cast<Kind*>(view);
        }
    }
    return nil;
}

UIView<PadTouchable>* FindTouchable(UIView* view) {
    if (view.hidden || !view.userInteractionEnabled) {
        return nil;
    }
    if ([view conformsToProtocol:@protocol(PadTouchable)]) {
        return static_cast<UIView<PadTouchable>*>(view);
    }
    for (UIView* inside in view.subviews.reverseObjectEnumerator) {
        if (UIView<PadTouchable>* const found = FindTouchable(inside)) {
            return found;
        }
    }
    return nil;
}

UIView* FirstResponderIn(UIView* view) {
    if (view.isFirstResponder) {
        return view;
    }
    for (UIView* inside in view.subviews) {
        if (UIView* const found = FirstResponderIn(inside)) {
            return found;
        }
    }
    return nil;
}

} // Anonymous namespace

/// Sees every touch, but takes none of them
@interface TouchWatcher : UIGestureRecognizer
@property(nonatomic, copy) void (^touched)(void);
@end

@implementation TouchWatcher
- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.touched();
    self.state = UIGestureRecognizerStateFailed;
}
@end

@interface MenuPad : NSObject
- (instancetype)initWithWindow:(UIWindow*)window;
- (void)press:(PadButton)button;
- (void)wake;
/// For good
- (void)stop;
@end

@implementation MenuPad {
    UIWindow* _window;
    CADisplayLink* _link;
    std::array<bool, PadButtonCount> _held;
    std::array<CFTimeInterval, PadButtonCount> _next; ///< When it's repeated
    CFTimeInterval _last;
    bool _fresh; ///< Until all buttons were let go of once
    __weak UIView* _target;
    UIView* _mark;
}

- (instancetype)initWithWindow:(UIWindow*)window {
    self = [super init];
    _window = window;
    _mark = [[UIView alloc] init];
    _mark.userInteractionEnabled = NO;
    _mark.hidden = YES;
    _mark.layer.borderColor = AmberColor().CGColor;
    _mark.layer.borderWidth = 2;
    _mark.layer.zPosition = 1000;
    [window addSubview:_mark];
    TouchWatcher* const watcher = [[TouchWatcher alloc] initWithTarget:nil action:nil];
    watcher.cancelsTouchesInView = NO;
    watcher.delaysTouchesEnded = NO;
    __weak MenuPad* const weak_self = self;
    watcher.touched = ^{
      [weak_self putAway];
    };
    [window addGestureRecognizer:watcher];
    NSNotificationCenter* const center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in
         @[ GCControllerDidConnectNotification, GCControllerDidDisconnectNotification ]) {
        [center addObserver:self selector:@selector(controllersChanged) name:name object:nil];
    }
    [self controllersChanged];
    return self;
}

- (void)controllersChanged {
    bool there = false;
    for (GCController* controller in GCController.controllers) {
        there = there || controller.extendedGamepad;
    }
    if (there && !_link) {
        _fresh = true;
        _last = CACurrentMediaTime();
        _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        _link.preferredFrameRateRange = CAFrameRateRangeMake(60, 60, 60);
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    } else if (!there && _link) {
        [_link invalidate];
        _link = nil;
        [self putAway];
    }
}

- (void)stop {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_link invalidate];
    _link = nil;
}

- (void)wake {
    if (_link.paused) {
        _link.paused = NO;
        _last = CACurrentMediaTime();
    }
}

- (void)putAway {
    _target = nil;
    _mark.hidden = YES;
    id<PadPage> const page = [self page];
    if ([page respondsToSelector:@selector(padPutAway)]) {
        [page padPutAway];
    }
}

// Where the buttons go ---------------------------------------------------------------------------

/// The one that's on top
- (UIViewController*)controller {
    UIViewController* controller = _window.rootViewController;
    while (controller.presentedViewController &&
           !controller.presentedViewController.isBeingDismissed) {
        controller = controller.presentedViewController;
    }
    return controller;
}

- (UIViewController*)top {
    UIViewController* const controller = [self controller];
    return [controller isKindOfClass:UINavigationController.class]
               ? static_cast<UINavigationController*>(controller).topViewController
               : controller;
}

- (id<PadPage>)page {
    UIViewController* const top = [self top];
    return [top conformsToProtocol:@protocol(PadPage)] ? static_cast<id<PadPage>>(top) : nil;
}

- (bool)inGame {
    for (UIViewController* controller = _window.rootViewController; controller;
         controller = controller.presentedViewController) {
        if ([controller isKindOfClass:GameViewController.class]) {
            return true;
        }
    }
    return false;
}

/// Where something can be chosen
- (UIView*)place {
    if (Dialog* const dialog = OpenDialog()) {
        return dialog;
    }
    UIView* const whole = [self controller].view;
    return whole.hidden ? _window : whole;
}

// The controller ---------------------------------------------------------------------------------

- (void)tick {
    const CFTimeInterval now = CACurrentMediaTime();
    const CFTimeInterval passed = std::min(now - _last, 0.1);
    _last = now;
    const bool in_game = [self inGame];
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        (in_game && !OpenDialog())) {
        _fresh = true; // What's held there isn't meant for this.
        if (!_mark.hidden) {
            [self putAway];
        }
        _link.paused = in_game; // The game doesn't need it.
        return;
    }
    GCExtendedGamepad* pad = GCController.current.extendedGamepad;
    for (GCController* controller in GCController.controllers) {
        pad = pad ?: controller.extendedGamepad;
    }
    if (!pad) {
        return;
    }
    if (!in_game && pad.buttonMenu.preferredSystemGestureState != GCSystemGestureStateDisabled) {
        pad.buttonMenu.preferredSystemGestureState = GCSystemGestureStateDisabled;
    }
    const float x = pad.leftThumbstick.xAxis.value, y = pad.leftThumbstick.yAxis.value;
    const bool across = std::abs(x) > std::abs(y);
    const std::array<bool, PadButtonCount> down{
        pad.dpad.up.isPressed || (!across && y > StickPush),
        pad.dpad.down.isPressed || (!across && y < -StickPush),
        pad.dpad.left.isPressed || (across && x < -StickPush),
        pad.dpad.right.isPressed || (across && x > StickPush),
        pad.buttonA.isPressed,
        pad.buttonB.isPressed,
        pad.buttonMenu.isPressed,
        pad.leftShoulder.isPressed,
        pad.rightShoulder.isPressed,
        pad.leftTrigger.value > StickPush,
        pad.rightTrigger.value > StickPush,
    };
    if (_fresh) {
        _fresh = std::ranges::find(down, true) != down.end();
        _held = down;
        return;
    }
    for (std::size_t i = 0; i < down.size(); ++i) {
        const PadButton button = static_cast<PadButton>(i);
        const bool begins = down[i] && !_held[i];
        const bool repeats = down[i] && _held[i] && IsDirection(button) && now >= _next[i];
        _held[i] = down[i];
        if (begins || repeats) {
            _next[i] = now + (begins ? FirstRepeat : NextRepeat);
            [self press:button];
        }
    }
    const CGPoint stick =
        CGPointMake(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value);
    id<PadPage> const page = OpenDialog() ? nil : [self page];
    if (std::hypot(stick.x, stick.y) > StickRest &&
        [page respondsToSelector:@selector(padTurned:seconds:)]) {
        [page padTurned:stick seconds:passed];
    }
    [self follow];
}

- (void)press:(PadButton)button {
    Dialog* const dialog = OpenDialog();
    if (dialog && button == PadBack) {
        [dialog cancel];
        return;
    }
    if (!dialog) {
        if (UIView* const typing = FirstResponderIn(_window);
            typing && (button == PadBack || button == PadStart)) {
            [typing resignFirstResponder];
            return;
        }
        if ([[self page] padPressed:button]) {
            _target = nil;
            _mark.hidden = YES;
            return;
        }
    }
    if (button == PadBack) {
        [self goBack];
    } else if (button == PadChoose) {
        [self choose];
    } else if (IsDirection(button)) {
        [self move:button];
    }
}

- (void)goBack {
    UIViewController* const top = [self top];
    UINavigationController* const navigation = top.navigationController;
    if (top.navigationItem.backAction) {
        [top.navigationItem.backAction performWithSender:nil target:nil];
    } else if (navigation.viewControllers.count > 1 && !top.navigationItem.hidesBackButton) {
        PlaySound(SoundBack);
        [navigation popViewControllerAnimated:YES];
    }
}

// The highlight ----------------------------------------------------------------------------------

- (NSArray<UIView*>*)targets {
    NSMutableArray<UIView*>* const targets = [NSMutableArray array];
    id<PadPage> const page = OpenDialog() ? nil : [self page];
    if ([page respondsToSelector:@selector(padPlaces)]) {
        for (UIView* place in [page padPlaces]) {
            FindTargets(place, targets);
        }
    } else {
        FindTargets([self place], targets);
    }
    return targets;
}

- (CGRect)frameOf:(UIView*)view {
    return [view convertRect:view.bounds toView:_window];
}

/// The highlight goes where its target went.
- (void)follow {
    UIView* const target = _target;
    if (!target || target.window != _window ||
        ![target isDescendantOfView:[self place]] || target.hidden) {
        _mark.hidden = YES;
        return;
    }
    const CGRect frame = CGRectInset([self frameOf:target], -3, -3);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _mark.hidden = NO;
    _mark.frame = frame;
    _mark.layer.cornerRadius = [target isKindOfClass:LookButton.class]
                                   ? frame.size.height / 2
                                   : std::min<CGFloat>(frame.size.height / 2, 14);
    [_window bringSubviewToFront:_mark];
    [CATransaction commit];
}

- (void)aimAt:(UIView*)target {
    _target = target;
    if (UIScrollView* const scroll = FindOver<UIScrollView>(target.superview, UIScrollView.class)) {
        // With some more, so that what comes next is there too
        const CGRect frame = [target convertRect:target.bounds toView:scroll];
        [scroll scrollRectToVisible:CGRectInset(frame, -60, -90) animated:YES];
    }
    [self follow];
}

/// The nearest one that way. What's in line comes first.
- (UIView*)next:(PadButton)direction from:(CGRect)from in:(NSArray<UIView*>*)targets {
    const bool vertical = direction == PadUp || direction == PadDown;
    const CGFloat sign = direction == PadDown || direction == PadRight ? 1 : -1;
    UIView* best = nil;
    CGFloat best_cost = std::numeric_limits<CGFloat>::max();
    for (UIView* target in targets) {
        const CGRect frame = [self frameOf:target];
        const CGFloat ahead = sign * (vertical ? CGRectGetMidY(frame) - CGRectGetMidY(from)
                                               : CGRectGetMidX(frame) - CGRectGetMidX(from));
        if (target == _target || ahead < 4) {
            continue;
        }
        const CGFloat beside =
            vertical ? std::max(CGRectGetMinX(frame) - CGRectGetMaxX(from),
                                CGRectGetMinX(from) - CGRectGetMaxX(frame))
                     : std::max(CGRectGetMinY(frame) - CGRectGetMaxY(from),
                                CGRectGetMinY(from) - CGRectGetMaxY(frame));
        const CGFloat off = vertical ? std::abs(CGRectGetMidX(frame) - CGRectGetMidX(from))
                                     : std::abs(CGRectGetMidY(frame) - CGRectGetMidY(from));
        if (!vertical && beside > 0) {
            continue; // Left and right stay in their row.
        }
        const CGFloat cost = ahead + 4 * std::max<CGFloat>(beside, 0) + 0.2 * off;
        if (cost < best_cost) {
            best_cost = cost;
            best = target;
        }
    }
    return best;
}

/// Left and right change what has a value.
- (bool)change:(UIView*)target by:(NSInteger)step {
    if ([target isKindOfClass:UISlider.class]) {
        UISlider* const slider = static_cast<UISlider*>(target);
        const float range = slider.maximumValue - slider.minimumValue;
        [slider setValue:slider.value + static_cast<float>(step) * range / SliderSteps
                animated:YES];
        [slider sendActionsForControlEvents:UIControlEventValueChanged];
        return true;
    }
    if ([target isKindOfClass:UISegmentedControl.class]) {
        UISegmentedControl* const choice = static_cast<UISegmentedControl*>(target);
        const NSInteger chosen =
            std::clamp<NSInteger>(choice.selectedSegmentIndex + step, 0,
                                  static_cast<NSInteger>(choice.numberOfSegments) - 1);
        if (chosen != choice.selectedSegmentIndex) {
            choice.selectedSegmentIndex = chosen;
            [choice sendActionsForControlEvents:UIControlEventValueChanged];
        }
        return true;
    }
    if ([target isKindOfClass:UIPickerView.class]) {
        UIPickerView* const picker = static_cast<UIPickerView*>(target);
        const NSInteger chosen = std::clamp<NSInteger>([picker selectedRowInComponent:0] + step, 0,
                                                       [picker numberOfRowsInComponent:0] - 1);
        [picker selectRow:chosen inComponent:0 animated:YES];
        if ([picker.delegate respondsToSelector:@selector(pickerView:didSelectRow:inComponent:)]) {
            [picker.delegate pickerView:picker didSelectRow:chosen inComponent:0];
        }
        return true;
    }
    return false;
}

- (void)move:(PadButton)direction {
    NSArray<UIView*>* const targets = [self targets];
    UIView* const target = _target;
    if (!target || ![targets containsObject:target]) {
        // The first one from the top that isn't in the bar
        UIView* first = nil;
        CGRect first_frame{};
        for (UIView* view in targets) {
            const CGRect frame = [self frameOf:view];
            const bool in_bar = FindOver<UINavigationBar>(view, UINavigationBar.class) != nil;
            const CGPoint middle = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
            if (in_bar || !CGRectContainsPoint(_window.bounds, middle)) {
                continue;
            }
            if (!first || CGRectGetMinY(frame) < CGRectGetMinY(first_frame) - 8 ||
                (std::abs(CGRectGetMinY(frame) - CGRectGetMinY(first_frame)) <= 8 &&
                 CGRectGetMinX(frame) < CGRectGetMinX(first_frame))) {
                first = view;
                first_frame = frame;
            }
        }
        if (first) {
            PlaySound(SoundDial);
            [self aimAt:first];
        }
        return;
    }
    if ((direction == PadLeft || direction == PadRight) &&
        [self change:target by:direction == PadRight ? 1 : -1]) {
        return;
    }
    if (UIView* const next = [self next:direction from:[self frameOf:target] in:targets]) {
        PlaySound(SoundDial);
        [self aimAt:next];
    }
}

- (void)choose {
    UIView* const target = _target;
    if (!target || ![[self targets] containsObject:target]) {
        if (UIView<PadTouchable>* const page = FindTouchable([self place])) {
            [page tapped];
        } else {
            [self move:PadDown]; // Shows where it is first.
        }
        return;
    }
    if ([target isKindOfClass:UITableViewCell.class]) {
        UITableViewCell* const cell = static_cast<UITableViewCell*>(target);
        if ([cell.accessoryView isKindOfClass:UISwitch.class]) {
            UISwitch* const view = static_cast<UISwitch*>(cell.accessoryView);
            [view setOn:!view.on animated:YES];
            [view sendActionsForControlEvents:UIControlEventValueChanged];
            return;
        }
        UITableView* const table = FindOver<UITableView>(cell, UITableView.class);
        if (NSIndexPath* const path = [table indexPathForCell:cell]) {
            [table.delegate tableView:table didSelectRowAtIndexPath:path];
        }
    } else if ([target isKindOfClass:UICollectionViewCell.class]) {
        UICollectionView* const list = FindOver<UICollectionView>(target, UICollectionView.class);
        NSIndexPath* const path =
            [list indexPathForCell:static_cast<UICollectionViewCell*>(target)];
        if (path &&
            [list.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
            [list.delegate collectionView:list didSelectItemAtIndexPath:path];
        }
    } else if ([target isKindOfClass:UITextField.class] ||
               [target isKindOfClass:UITextView.class]) {
        [target becomeFirstResponder];
    } else if ([target isKindOfClass:UISwitch.class]) {
        UISwitch* const view = static_cast<UISwitch*>(target);
        [view setOn:!view.on animated:YES];
        [view sendActionsForControlEvents:UIControlEventValueChanged];
    } else if ([target isKindOfClass:UIControl.class]) {
        UIControl* const control = static_cast<UIControl*>(target);
        if (control.showsMenuAsPrimaryAction) {
            if ([control isKindOfClass:UIButton.class]) {
                [static_cast<UIButton*>(control) performPrimaryAction];
            }
        } else {
            [control sendActionsForControlEvents:UIControlEventTouchUpInside];
        }
    }
}

@end

namespace {
MenuPad* g_pad;
} // Anonymous namespace

void StartMenuPad(UIWindow* window) {
    [g_pad stop]; // Of a window that's gone
    g_pad = [[MenuPad alloc] initWithWindow:window];
}

void WakeMenuPad() {
    [g_pad wake];
}

void PressMenuPad(PadButton button) {
    [g_pad press:button];
}
