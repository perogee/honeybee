// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#import "honeybee/ios/dialog.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/menu_pad.h"
#import "honeybee/ios/sounds.h"

@interface DialogButton ()
@property(nonatomic, copy) NSString* title;
@property(nonatomic) DialogStyle style;
@end

@implementation DialogButton
+ (instancetype)title:(NSString*)title style:(DialogStyle)style {
    DialogButton* const button = [[DialogButton alloc] init];
    button.title = title;
    button.style = style;
    return button;
}
@end

@interface Dialog ()
@property(nonatomic, readonly) bool waits; ///< For an answer
@end

@implementation Dialog {
    UIView* _panel;
    bool _answered;
    void (^_then)(NSInteger);
}

- (instancetype)initWithTitle:(NSString*)title
                      message:(NSString*)message
                         note:(NSString*)note
                        extra:(UIView*)extra
                      buttons:(NSArray<DialogButton*>*)buttons
                         then:(void (^)(NSInteger))then {
    self = [super initWithFrame:CGRectZero];
    _then = [then copy];
    _cancelButton = static_cast<NSInteger>(buttons.count) - 1;
    self.backgroundColor = [NightColor() colorWithAlphaComponent:0.72];
    self.accessibilityViewIsModal = YES;

    _panel = [[UIView alloc] init];
    _panel.backgroundColor = [UIColor colorWithRed:0x27 / 255.0
                                             green:0x20 / 255.0
                                              blue:0x10 / 255.0
                                             alpha:1];
    _panel.layer.cornerRadius = 30;
    _panel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_panel];

    UIStackView* const texts = [[UIStackView alloc] init];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 10;
    [texts addArrangedSubview:MakeLabel(title, 22, LookRegular, CreamColor())];
    if (message.length) {
        [texts addArrangedSubview:MakeLabel(message, 16, LookRegular, CreamColor())];
    }
    if (note.length) {
        [texts addArrangedSubview:MakeLabel(note, 13, LookRegular, AmberColor())];
    }
    // Two short answers fit next to each other.
    const bool row = buttons.count == 2 && buttons[0].title.length + buttons[1].title.length < 26;
    UIStackView* const answers = [[UIStackView alloc] init];
    answers.axis = row ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    answers.distribution = UIStackViewDistributionFillEqually;
    answers.spacing = 10;
    __weak Dialog* const weak_self = self;
    [buttons enumerateObjectsUsingBlock:^(DialogButton* button, NSUInteger index, BOOL*) {
      LookButton* const view = [[LookButton alloc]
          initWithTitle:button.title
                   main:button.style == DialogMain
                   size:18
                 tapped:^{
                   [weak_self answer:static_cast<NSInteger>(index)];
                 }];
      if (button.style == DialogRed) {
          view.textColor = UIColor.systemRedColor;
      }
      if (static_cast<NSInteger>(index) == self->_cancelButton && buttons.count > 1) {
          view.sound = SoundBack;
      }
      [view.heightAnchor constraintEqualToConstant:46].active = YES;
      [answers addArrangedSubview:view];
    }];

    UIStackView* const all = [[UIStackView alloc]
        initWithArrangedSubviews:extra ? @[ texts, extra, answers ] : @[ texts, answers ]];
    all.axis = UILayoutConstraintAxisVertical;
    all.spacing = 22;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [_panel addSubview:all];
    NSLayoutConstraint* const width =
        [_panel.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-48];
    width.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [_panel.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_panel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        width,
        [_panel.widthAnchor constraintLessThanOrEqualToConstant:380],
        [all.topAnchor constraintEqualToAnchor:_panel.topAnchor constant:24],
        [all.bottomAnchor constraintEqualToAnchor:_panel.bottomAnchor constant:-20],
        [all.leadingAnchor constraintEqualToAnchor:_panel.leadingAnchor constant:20],
        [all.trailingAnchor constraintEqualToAnchor:_panel.trailingAnchor constant:-20],
    ]];
    return self;
}

- (void)appear {
    self.alpha = 0;
    _panel.transform = CGAffineTransformMakeScale(0.9, 0.9);
    [UIView animateWithDuration:0.35
                          delay:0
         usingSpringWithDamping:0.75
          initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                       self.alpha = 1;
                       self->_panel.transform = CGAffineTransformIdentity;
                     }
                     completion:nil];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _panel);
}

- (void)answer:(NSInteger)button {
    if (_answered) {
        return;
    }
    void (^const then)(NSInteger) = _then;
    [self goAway];
    if (then) {
        then(button);
    }
}

- (void)goAway {
    _answered = true;
    _then = nil;
    self.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.18
        animations:^{
          self.alpha = 0;
        }
        completion:^(BOOL) {
          [self removeFromSuperview];
        }];
}

- (void)close {
    if (!_answered) {
        [self goAway];
    }
}

- (bool)waits {
    return !_answered && self.window;
}

- (void)cancel {
    PlaySound(SoundBack);
    [self answer:_cancelButton];
}

@end

namespace {
NSPointerArray* g_dialogs; ///< The newest one is the last. Doesn't keep them.
} // Anonymous namespace

Dialog* OpenDialog() {
    for (NSInteger i = static_cast<NSInteger>(g_dialogs.count) - 1; i >= 0; --i) {
        Dialog* const dialog =
            (__bridge Dialog*)[g_dialogs pointerAtIndex:static_cast<NSUInteger>(i)];
        if (dialog.waits) {
            return dialog;
        }
        [g_dialogs removePointerAtIndex:static_cast<NSUInteger>(i)];
    }
    return nil;
}

Dialog* ShowDialog(UIView* host, NSString* title, NSString* message, NSString* note,
                   NSArray<DialogButton*>* buttons, void (^then)(NSInteger button)) {
    return ShowDialog(host, title, message, note, nil, buttons, then);
}

Dialog* ShowDialog(UIView* host, NSString* title, NSString* message, NSString* note, UIView* extra,
                   NSArray<DialogButton*>* buttons, void (^then)(NSInteger button)) {
    Dialog* const dialog = [[Dialog alloc] initWithTitle:title
                                                 message:message
                                                    note:note
                                                   extra:extra
                                                 buttons:buttons
                                                    then:then];
    dialog.frame = host.bounds;
    dialog.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [host endEditing:YES];
    [host addSubview:dialog];
    [dialog layoutIfNeeded];
    [dialog appear];
    if (!g_dialogs) {
        g_dialogs = [NSPointerArray weakObjectsPointerArray];
    }
    [g_dialogs addPointer:(__bridge void*)dialog];
    WakeMenuPad();
    return dialog;
}

void ShowNotice(UIView* host, NSString* title, NSString* message) {
    ShowDialog(host, title ?: message, title ? message : nil, nil,
               @[ [DialogButton title:@"OK" style:DialogMain] ], nil);
}
