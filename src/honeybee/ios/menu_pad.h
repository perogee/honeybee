// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>

// Uses the menus with a game controller. A highlight moves from one thing to the next, wherever
// they are on a page; pages with their own way to move take the buttons themselves.

/// By their place, not by their name
typedef NS_ENUM(NSInteger, PadButton) {
    PadUp, ///< The D-pad or the left stick. These four repeat while they're held.
    PadDown,
    PadLeft,
    PadRight,
    PadChoose, ///< The bottom one
    PadBack,   ///< The right one
    PadStart,
    PadL1,
    PadR1,
    PadL2,
    PadR2,
    PadButtonCount
};

/// For view controllers
@protocol PadPage <NSObject>
/// False lets the button do what it does on every page.
- (bool)padPressed:(PadButton)button;
@optional
/// The right stick, -1 to 1, y up. Called again and again while it's pushed.
- (void)padTurned:(CGPoint)stick seconds:(NSTimeInterval)seconds;
/// A finger is used again, so nothing has to be highlighted.
- (void)padPutAway;
/// Where the highlight can go, if that isn't the whole page
- (NSArray<UIView*>*)padPlaces;
@end

/// For views that can be touched anywhere, if there's nothing else to choose
@protocol PadTouchable <NSObject>
- (void)tapped;
@end

/// Has to be called once. In a game it only answers questions.
void StartMenuPad(UIWindow* window);

/// After a game, and when a question appears in one
void WakeMenuPad();

/// What a button of a controller does
void PressMenuPad(PadButton button);
