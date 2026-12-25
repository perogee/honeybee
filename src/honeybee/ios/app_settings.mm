// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import "honeybee/ios/app_settings.h"
#import "honeybee/ios/import_view.h"
#import "honeybee/ios/mii_maker.h"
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
    return UIInterfaceOrientationMaskPortrait;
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
      ImportShownIn(nil, urls, ^(ImportResult* result) {
        PlaySound(result.miiData ? SoundConfirm : SoundBack);
        [weak_self rebuild];
        if (AppSettings* const settings = weak_self) {
            TellProblems(settings, result);
        }
      });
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
        UITableViewCell* const mii = [self cellWithText:@"Mii Editor" detail:nil];
        mii.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [self addRowTo:player
                  cell:mii
                tapped:^{
                  AppSettings* const settings = weak_self;
                  [settings open:[[MiiMaker alloc] initWithMii:Honeybee::HasOwnMii()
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

    RowsSection* const online = [self
        addSection:nil
            footer:@"Honeybee currently only connects online for the shared honeycomb database. "
                   @"When new online features are added, Honeybee will ask permission once "
                   @"more. We will never collect any data about you."];
    [self addSwitchTo:online
                 text:@"Online Features"
                   on:OnlineAllowed()
              changed:^(bool on) {
                SetOnlineAllowed(on);
              }];
}

@end
