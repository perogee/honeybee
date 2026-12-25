// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <UIKit/UIKit.h>

/// The moving 3D scene that a game has for the 3DS's HOME Menu. Turns when it's dragged.
@interface BannerView : UIView
/// The part of the view that the scene is fit to. It can stick out of it.
@property(nonatomic) CGRect room;
/// Shows the scene of the game at `path` as soon as it's read. `done` learns if it has one, unless
/// another game was asked for in the meantime. Nil shows nothing.
- (void)showGame:(NSString*)path done:(void (^)(bool has_scene))done;
@end

/// Makes what drawing the games' scenes needs, in the background, for all games it wasn't made for
/// yet. The system keeps it, so that the scenes show up sooner.
void PrepareBanners();
/// The same for one file in the games' folder, without waiting for the others. `done` is always
/// called, on another thread.
void PrepareBanner(NSString* file, void (^done)(void));
/// Leaves the rest for the next PrepareBanners.
void StopPreparingBanners();
