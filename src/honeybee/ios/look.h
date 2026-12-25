// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#import "honeybee/ios/sounds.h"

// How Honeybee's menus look: colors, fonts, buttons and the dashed lines that move.

/// The design is drawn 440 points wide. What its sizes are multiplied with in this width
CGFloat DesignScale(CGFloat width);

UIColor* CreamColor(); ///< Titles, buttons, drawings
UIColor* AmberColor(); ///< Smaller text, and what's chosen
UIColor* GoldColor();  ///< Behind the button that goes on
UIColor* BrownColor(); ///< Behind other buttons
UIColor* PanelColor(); ///< Behind lists
UIColor* NightColor(); ///< What the bottom fades to

typedef NS_ENUM(NSInteger, LookWeight) { LookRegular, LookMedium, LookSemiBold };
/// Grows with the text size chosen in iOS, up to a point.
UIFont* LookFont(CGFloat size, LookWeight weight);
/// The narrow font of the profile card
UIFont* CardFont(CGFloat size);

/// A drawing in the app, to be tinted
UIImage* LookImage(NSString* name);

UILabel* MakeLabel(NSString* text, CGFloat size, LookWeight weight, UIColor* color);

/// A round button that gives in when it's pressed, with a sound
@interface LookButton : UIButton
- (instancetype)initWithTitle:(NSString*)title
                         main:(bool)main
                         size:(CGFloat)size
                       tapped:(void (^)(void))tapped;
/// A smaller line under the title
@property(nonatomic, copy) NSString* detail;
@property(nonatomic, copy) NSString* text; ///< The title
@property(nonatomic) UIColor* textColor;
@property(nonatomic) MenuSound sound; ///< For a touch
@end

/// Dashes that run around a rounded rectangle, a little unsteady as if drawn by hand
@interface DashedRing : UIView
@property(nonatomic) CGFloat corner;
@property(nonatomic) CGFloat lineWidth;
@property(nonatomic) UIColor* color;
@end

/// Dashes that run along a line from side to side
@interface DashedLine : UIView
@property(nonatomic) CGFloat lineWidth;
@property(nonatomic) UIColor* color;
@property(nonatomic) bool toTheRight;
@end

/// Three versions of a line through these points, each a little different. Shown in turns, they
/// look alive. With dashes, every dash is a piece of its own.
NSArray* UnsteadyPaths(const CGPoint* points, size_t count, bool closed, CGFloat strength,
                       CGFloat dash, CGFloat gap);
/// Shows the paths in turns, forever.
void ShowInTurns(CAShapeLayer* layer, NSArray* paths);

/// The honeycomb behind the menus, which moves slowly, with a bee now and then
@interface HoneycombBackground : UIView
@end

/// Fades to the dark from the middle of the screen to its bottom. Touches go through.
@interface BottomFade : UIView
@end

/// Lists in the same look: in front of the honeycomb, with rows one can see through
void DressTable(UITableView* table);
/// From willDisplayCell. Red and gray text stays as it is.
void DressCell(UITableViewCell* cell);
/// From willDisplayHeaderView and willDisplayFooterView
void DressHeader(UIView* view);
void DressBar(UINavigationBar* bar);

/// Shows the view as if it was painted with a brush, from left to right.
void PaintIn(UIView* view, NSTimeInterval delay, NSTimeInterval duration, void (^done)(void));
