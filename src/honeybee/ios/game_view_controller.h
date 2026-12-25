// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>

// Loads a game, shows how far that is, and then plays it. Closes itself when the game stops.
@interface GameViewController : UIViewController
/**
 * @param resolution Times the 3DS's own resolution, or 0 to choose one for the screen.
 * @param edit Open the editor once the game runs.
 */
- (instancetype)initWithGame:(NSString*)path
                  resolution:(unsigned)resolution
               editHoneycomb:(bool)edit;
/// Shown while it loads. The file's name if it's nil
@property(nonatomic, copy) NSString* gameTitle;
/// The slot of the save state to start from, or 0
@property(nonatomic) unsigned stateToLoad;
@end
