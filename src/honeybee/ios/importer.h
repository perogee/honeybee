// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>

/// Where the games are
NSString* GamesFolder();
/// Whether a file in there is a game, by its name
bool IsGame(NSString* name);

/// What came out of importing
@interface ImportResult : NSObject
@property(nonatomic) NSUInteger games;
@property(nonatomic) NSUInteger known;    ///< Games that were there already
@property(nonatomic) NSUInteger packages; ///< Updates and DLC
@property(nonatomic) bool miiData;
@property(nonatomic) NSArray<NSString*>* problems; ///< For the user, one per file
/// "3 games, 1 update or DLC", or nil if there was nothing
- (NSString*)describe;
@end

/**
 * Takes games, updates, DLC and Mii data from files and whole folders. Nothing changes where they
 * are.
 * @param progress Gets the file it's at, and how much of everything is done, from 0 to 1
 */
void ImportFiles(NSArray<NSURL*>* urls, void (^progress)(NSString* name, float part),
                 void (^done)(ImportResult* result));

/// Lets the user choose files or folders. `then` isn't called if they don't.
void ChooseFiles(UIViewController* from, bool only_folders, void (^then)(NSArray<NSURL*>* urls));
