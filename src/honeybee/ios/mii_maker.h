// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>
#include "honeybee/own_mii.h"

/// A drawing of a Mii, made here. Games draw it their own way.
@interface MiiFaceView : UIView
@property(nonatomic) Honeybee::MiiLook look;
@end

/**
 * Makes or changes the player's Mii: its look, then its name and birthday, which the 3DS gets
 * too. `done` runs after it's saved.
 */
@interface MiiMaker : UIViewController
- (instancetype)initWithMii:(const Honeybee::MiiLook&)mii done:(void (^)(void))done;
@end

/// Asks for the player's Mii data (CFL_Res.dat from their 3DS) and imports it. `done` gets
/// whether it was.
void ChooseMiiData(UIViewController* from, void (^done)(bool imported));
/// The name and birthday alone, for those without Mii data
UIViewController* MakeMiiNamePage(void (^done)(void));

/// The pages shown the first time Honeybee starts, which end with the Mii maker
UIViewController* MakeWelcome(void (^done)(void));
/// Whether they were shown
bool WelcomeShown();
/// For pictures over the cable: "welcome", "welcome2", "name" or the name of a page of the Mii
/// maker, such as "Hair"
UIViewController* MakeMiiTestPage(NSString* page);
