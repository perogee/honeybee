// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>

// iOS shows its keyboard the way it thinks the phone is held. LiveContainer can turn only the
// app's window, and then the keyboard is on its side. Honeybee asks with its own keyboard then.

typedef NS_ENUM(NSInteger, OwnKeyboardKind) {
    OwnKeyboardText,
    OwnKeyboardNumber,
};

/// Whether text has to be asked for with Honeybee's own keyboard, in the view's window
bool NeedsOwnKeyboard(UIView* view);

/**
 * What iOS said about its keyboard, in screen coordinates. If it's on its side, Honeybee's own is
 * used from then on, also the next times the app runs.
 */
void NoteSystemKeyboard(CGRect frame, UIWindow* window);
/// Notes every keyboard iOS shows from now on. Called once when the app starts.
void WatchSystemKeyboard();

/**
 * Asks over everything in `host`, usually a window.
 * @param unit Shown after the text, or nil
 * @param canceled nil if it can't be canceled
 */
void AskWithOwnKeyboard(UIView* host, NSString* title, NSString* message, NSString* text,
                        NSString* placeholder, NSString* unit, OwnKeyboardKind kind,
                        NSString* done_title, void (^done)(NSString* text), void (^canceled)(void));
