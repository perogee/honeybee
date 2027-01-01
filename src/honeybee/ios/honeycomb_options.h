// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <array>
#include <optional>
#include "honeybee/honeycomb.h"
#import "honeybee/ios/rows_controller.h"

using Arrangements = std::array<Honeybee::Honeycomb, Honeybee::NumArrangements>;

/// The options of the editor. Choosing something closes them.
@interface HoneycombOptions : RowsController
/**
 * @param models The default honeycomb of each arrangement, for its picture
 * @param locked Only switching is possible.
 */
- (instancetype)initWithModels:(const Arrangements&)models
                        chosen:(Honeybee::Arrangement)chosen
                     canSwitch:(bool)can_switch
                        locked:(bool)locked;
@property(nonatomic, copy) void (^arrangementChosen)(Honeybee::Arrangement arrangement);
@property(nonatomic, copy) void (^switchTapped)(void);
@property(nonatomic, copy) void (^resetLayoutTapped)(void);
@property(nonatomic, copy) void (^resetTapped)(void);
@property(nonatomic, copy) void (^importTapped)(void);
@property(nonatomic, copy) void (^exportTapped)(void);
@property(nonatomic, copy) void (^renameTapped)(void);
@property(nonatomic, copy) void (^deleteTapped)(void);
@property(nonatomic, copy) void (^sharedTapped)(void);
@property(nonatomic, copy) void (^shareTapped)(void);
@property(nonatomic, copy) void (^descriptionTapped)(void);
@end

// Questions about honeycomb files, for the editor and the list of games

// `turned`: where Honeybee's own keyboard has to be shown because Honeybee turned it, or nil.

/// `then` gets what was typed, or `current` if nothing was.
void AskForHoneycombName(UIViewController* from, UIView* turned, NSString* title, NSString* current,
                         NSString* button, void (^then)(NSString* name));
/// A honeycomb file from Files. `then` gets it, or why it can't be used.
void PickHoneycombFile(UIViewController* from,
                       void (^then)(std::optional<Honeybee::Honeycomb> honeycomb, NSString* error));
/// The share sheet, to save or send a file
void ShareHoneycombFile(UIViewController* from, NSURL* file, UIView* source);
void AskToDeleteHoneycomb(UIViewController* from, NSString* name, void (^then)(void));
/// At most Honeybee::MaxDescription characters. `then` only gets it if it was saved.
void EditHoneycombDescription(UIViewController* from, UIView* turned, NSString* current,
                              void (^then)(NSString* description));
/**
 * Asks how the screens are shown.
 * @param models As for the options
 * @param landscape The arrangements for the other way to hold the device can't be chosen.
 * @param then Gets nothing if none was chosen.
 */
void AskForArrangement(UIView* host, const Arrangements& models, bool landscape,
                       void (^then)(std::optional<Honeybee::Arrangement> arrangement));
/// For a honeycomb that was made for another game. `then` is only called for yes.
void AskToUseForThisGame(UIViewController* from, void (^then)(void));
