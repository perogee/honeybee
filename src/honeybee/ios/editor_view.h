// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <optional>
#include <string>
#include <vector>
#import <UIKit/UIKit.h>
#include "honeybee/editor.h"

// Lies over the controls while a honeycomb is edited: the bar, and what marks the selected cells.
// It doesn't draw the cells themselves.
@interface EditorView : UIView
/// Something looks different now. `moved`: only places changed, because a finger is dragging.
@property(nonatomic, copy) void (^changed)(bool moved);
@property(nonatomic, copy) void (^exitTapped)(void);
@property(nonatomic, copy) void (^tryTapped)(void);
@property(nonatomic, copy) void (^optionsTapped)(void);
@property(nonatomic, copy) void (^listTapped)(void);
/// Hidden cells are there while they're selected.
@property(nonatomic, copy) void (^selectionChanged)(void);
@property(nonatomic, copy) void (^settingsTapped)(void);
@property(nonatomic, copy) void (^addImageTapped)(void);
/// Other cells need what should go away. `what` is what's done to it, like "Delete".
@property(nonatomic, copy) void (^needsAnswer)(NSString* what, void (^then)(void));
@property(nonatomic, copy) void (^continueTapped)(void);
/// The game runs, and only the bar is there to come back.
@property(nonatomic) BOOL trying;
/// For a default honeycomb: it's greyed out until Continue makes a new one. Exit and Options work.
@property(nonatomic) BOOL locked;

- (Honeybee::Editor&)editor;
/// Call this after changing something with the editor directly.
- (void)finishChange;
/// Draws the marks again, for example after the phone was turned.
- (void)refresh;
/// Puts the bar at the top of this area, until someone drags it away.
- (void)placeBarIn:(CGRect)area;
@end

// All cells and stacks, the one that gets touches first at the top. A row selects one of them, and
// rows can be moved among those next to them.
@interface CellList : UITableViewController
- (instancetype)initWithEditor:(EditorView*)editor;
@end

// For choosing a piece of the bottom screen, which the game draws below this
@interface SectionView : UIView
/**
 * `screen` is where the bottom screen is. A spot only has a position, and there's none yet if it's
 * new.
 */
- (instancetype)initWithFrame:(CGRect)frame
                       screen:(CGRect)screen
                        title:(NSString*)title
                      section:(std::optional<Honeybee::Rect>)section
                         spot:(bool)spot
                         then:(void (^)(bool done, Honeybee::Rect section))then;
@end

// For choosing some of the 3DS's buttons
@interface ButtonsView : UIView
- (instancetype)initWithFrame:(CGRect)frame
                         keys:(const std::vector<Honeybee::Key>&)keys
                        scale:(CGFloat)scale
                        title:(NSString*)title
                       chosen:(const std::vector<Honeybee::Button>&)chosen
                         then:(void (^)(bool done,
                                        const std::vector<Honeybee::Button>& buttons))then;
@end

// For choosing what a trigger is about: something in the game, or a cell or a stack. Whoever shows
// this has to draw what's below: both of the 3DS's screens, or the cells.
@interface PickerView : UIView
/**
 * @param editor Has the honeycomb. It has to be there for as long as this is.
 * @param area Where the bar and the screens can be
 * @param look What can be chosen in the game. It's empty if the game couldn't be looked at.
 * @param chosen A name, or nothing
 * @param allowed Which cells and stacks can be chosen
 * @param turned Called when the other view is shown.
 */
- (instancetype)initWithFrame:(CGRect)frame
                       editor:(const Honeybee::Editor*)editor
                         area:(const Honeybee::Rect&)area
                         look:(Honeybee::Look)look
                       chosen:(const std::string&)chosen
                    showsGame:(bool)showsGame
                      allowed:(bool (^)(Honeybee::Thing thing))allowed
                       turned:(void (^)(void))turned
                         then:(void (^)(bool done))then;
@property(nonatomic, readonly) bool showsGame;
/// Only something the game draws can be chosen.
@property(nonatomic) bool onlyPictures;
/// A number that's on no screen is chosen. Then showsGame is true as well.
@property(nonatomic, readonly) bool inMemory;
/// The one that was chosen before, or empty for a new one
@property(nonatomic, readonly) std::string chosenMemory;
/// Where the 3DS's screens have to be
- (const Honeybee::BothScreens&)screens;
// What was chosen, depending on the view
- (std::optional<Honeybee::Thing>)thing;
- (std::optional<Honeybee::GameThing>)gameThing;
@end
