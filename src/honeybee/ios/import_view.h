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

/// Tells what couldn't be imported, if anything.
void TellProblems(UIViewController* from, ImportResult* result);
