// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, DialogStyle) {
    DialogPlain,
    DialogMain, ///< The one that goes on
    DialogRed,  ///< Something will be gone.
};

@interface DialogButton : NSObject
+ (instancetype)title:(NSString*)title style:(DialogStyle)style;
@end

/// A question over everything in a view. A controller can answer it too.
@interface Dialog : UIView
/// The one that changes nothing. It's the last one if nothing else is said.
@property(nonatomic) NSInteger cancelButton;
/// As if that one was tapped
- (void)cancel;
/// Without an answer
- (void)close;
@end

/// The question that's on top, or nil
Dialog* OpenDialog();

/**
 * Asks something in the look of the menus.
 * @param host Usually a window
 * @param message Smaller, below the title. Can be nil.
 * @param note Even smaller, below that. Can be nil.
 * @param extra Between the texts and the buttons. Can be nil.
 * @param then Gets the button's index, once the question is gone. Can be nil.
 */
Dialog* ShowDialog(UIView* host, NSString* title, NSString* message, NSString* note,
                   NSArray<DialogButton*>* buttons, void (^then)(NSInteger button));
Dialog* ShowDialog(UIView* host, NSString* title, NSString* message, NSString* note, UIView* extra,
                   NSArray<DialogButton*>* buttons, void (^then)(NSInteger button));

/// Tells something, with only an OK button. One of the two can be nil.
void ShowNotice(UIView* host, NSString* title, NSString* message);
