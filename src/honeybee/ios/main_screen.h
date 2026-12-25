// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>

/// The games in the app's Games folder, as icons to choose from. The first setup starts from here.
@interface MainScreen : UIViewController
/// Imports files, for example from another app's share sheet, and tells how it went. `then` can be
/// nil.
- (void)addFiles:(NSArray<NSURL*>*)urls then:(void (^)(void))then;
@end
