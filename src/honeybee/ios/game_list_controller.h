// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>

// The first screen: the games in the app's Games folder, and the few settings there are.
@interface GameListController : UITableViewController
/// Copies (or moves, if iOS made a copy already) files into the Games folder.
- (void)addFiles:(NSArray<NSURL*>*)urls;
@end
