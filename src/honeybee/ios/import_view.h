// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>
#import "honeybee/ios/importer.h"

/// How far importing is: a bar and the file it's at
@interface ImportView : UIView
- (void)showName:(NSString*)name part:(float)part;
@end

/// Imports while `view` shows how far it is. The phone stays on.
void ImportShownIn(ImportView* view, NSArray<NSURL*>* urls, void (^done)(ImportResult* result));

/// Tells something, also when a page that was just used is still closing. `then` can be nil.
void Tell(UIViewController* from, NSString* title, NSString* text, void (^then)(void));
/// Tells what couldn't be imported. If there's nothing, `then` runs right away.
void TellProblems(UIViewController* from, ImportResult* result, void (^then)(void));
