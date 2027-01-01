// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>

/// Times the 3DS's own, or 0 to choose one for the screen
NSInteger ResolutionOf(NSString* game);

/// The highest one that fits in the memory iOS lets the app have
NSInteger MostResolution();

/// Asks first. `game` is its file's name.
void AskToDeleteGame(UIViewController* from, NSString* game, void (^deleted)(void));

/// What can be chosen for one game
@interface GameOptions : UITableViewController
- (instancetype)initWithGame:(NSString*)game
                       title:(NSString*)title
                        edit:(void (^)(void))edit
                     deleted:(void (^)(void))deleted;
@end
