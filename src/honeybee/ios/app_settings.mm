// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import "honeybee/ios/app_settings.h"
#import "honeybee/ios/importer.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/main_screen.h"
#import "honeybee/ios/mii_maker.h"
#import "honeybee/ios/mii_view.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/profile_card.h"
#import "honeybee/ios/sounds.h"
#include "honeybee/own_mii.h"

@implementation AppSettings

- (instancetype)init {
    self = [super init];
    self.title = @"Settings";
    self.dressed = true;
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return Upright();
}

- (void (^)(void))comeBack {
    __weak AppSettings* const weak_self = self;
    return ^{
      if (AppSettings* const settings = weak_self) {
          [settings.navigationController popToViewController:settings animated:YES];
      }
    };
}

- (void)open:(UIViewController*)page {
    PlaySound(SoundTap);
    [self.navigationController pushViewController:page animated:YES];
}

- (void)chooseMiiData {
    PlaySound(SoundTap);
    __weak AppSettings* const weak_self = self;
    ChooseFiles(self, false, ^(NSArray<NSURL*>* urls) {
      MainScreen* const main =
          static_cast<MainScreen*>(weak_self.navigationController.viewControllers.firstObject);
      [main addFiles:urls
                then:^{
                  [weak_self rebuild];
                }];
    });
}

- (void)fill {
    __weak AppSettings* const weak_self = self;
    RowsSection* const player = [self addSection:nil footer:nil];
    UITableViewCell* const profile = [self cellWithText:@"Profile"
                                                 detail:@(Honeybee::GetOwnMii().name.c_str())];
    profile.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    [self addRowTo:player
              cell:profile
            tapped:^{
              AppSettings* const settings = weak_self;
              [settings open:[[ProfilePage alloc] initWithDone:[settings comeBack]]];
            }];
    // The Mii maker draws with the Mii data.
    if (Honeybee::HasMiiData()) {
        PrepareMiis();
        UITableViewCell* const mii = [self cellWithText:@"Mii Editor" detail:nil];
        mii.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [self addRowTo:player
                  cell:mii
                tapped:^{
                  AppSettings* const settings = weak_self;
                  [settings open:[[MiiMaker alloc] initWithMii:Honeybee::HasOwnLook()
                                                                       ? Honeybee::GetOwnMii()
                                                                       : Honeybee::RandomMii()
                                                     afterPage:false
                                                          done:[settings comeBack]]];
                }];
    }
    [self addRowTo:player
              cell:[self cellWithText:@"Mii Data"
                               detail:Honeybee::HasMiiData() ? @"Imported" : @"None"]
            tapped:^{
              [weak_self chooseMiiData];
            }];

    RowsSection* const sound = [self addSection:nil footer:nil];
    [self addSwitchTo:sound
                 text:@"Menu Music"
                   on:MenuMusicOn()
              changed:^(bool on) {
                SetMenuMusicOn(on);
              }];
    [self addSwitchTo:sound
                 text:@"Menu Sounds"
                   on:MenuSoundsOn()
              changed:^(bool on) {
                SetMenuSoundsOn(on);
              }];

    RowsSection* const online = [self addSection:nil footer:OnlineFacts];
    [self addSwitchTo:online
                 text:@"Online Features"
                   on:OnlineAllowed()
              changed:^(bool on) {
                SetOnlineAllowed(on);
              }];
}

@end
