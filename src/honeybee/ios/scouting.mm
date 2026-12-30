// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstdlib>
#import <UIKit/UIKit.h>
#import "honeybee/ios/importer.h"
#import "honeybee/ios/scouting.h"
#include "honeybee/scout.h"

namespace {

/// The games that are left, with how often each was tried
NSString* const LeftKey = @"games_to_scout";
/// A game that takes the app down with it isn't tried forever.
constexpr NSInteger MostTries = 3;

int g_holds = 0;
NSString* g_scouted = nil; ///< The one it's at

NSArray<NSArray*>* Left() {
    return [NSUserDefaults.standardUserDefaults arrayForKey:LeftKey] ?: @[];
}

void SetLeft(NSArray<NSArray*>* left) {
    [NSUserDefaults.standardUserDefaults setObject:left forKey:LeftKey];
}

NSArray<NSArray*>* Without(NSString* game) {
    return [Left() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(
                                                                NSArray* entry, NSDictionary*) {
                     return ![entry[0] isEqualToString:game];
                   }]];
}

/// Heat, or a battery that should last, comes first.
bool HasPower() {
    NSProcessInfo* const device = NSProcessInfo.processInfo;
    return !device.lowPowerModeEnabled &&
           device.thermalState < NSProcessInfoThermalStateSerious;
}

} // Anonymous namespace

void GoOnScouting() {
    // For tests: HONEYBEE_SCOUTING=0
    static const bool is_off = [] {
        const char* value = std::getenv("HONEYBEE_SCOUTING");
        return value && *value == '0';
    }();
    const bool is_free =
        g_holds == 0 && HasPower() &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    if (g_scouted) {
        if (!is_free) {
            Honeybee::StopScout();
        }
        return;
    }
    NSArray* const next = Left().firstObject;
    if (is_off || !is_free || !next) {
        return;
    }
    NSString* const game = next[0];
    const NSInteger tries = [next[1] integerValue];
    NSString* const path = [GamesFolder() stringByAppendingPathComponent:game];
    if (tries >= MostTries || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        SetLeft(Without(game));
        GoOnScouting();
        return;
    }
    g_scouted = game;
    // Counted before, in case the app doesn't get to do it after.
    SetLeft([@[ @[ game, @(tries + 1) ] ] arrayByAddingObjectsFromArray:Without(game)]);
    const bool started =
        Honeybee::Scout({.path = path.fileSystemRepresentation}, [game, tries](bool finished) {
            dispatch_async(dispatch_get_main_queue(), ^{
              g_scouted = nil;
              if (finished) {
                  SetLeft(Without(game));
              } else if (Without(game).count != Left().count) {
                  SetLeft([@[ @[ game, @(tries) ] ] arrayByAddingObjectsFromArray:Without(game)]);
              }
              GoOnScouting();
            });
        });
    if (!started) { // A game runs. It goes on after it.
        g_scouted = nil;
        SetLeft([@[ next ] arrayByAddingObjectsFromArray:Without(game)]);
    }
}

void StartScouting() {
    NSNotificationCenter* const center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[
             UIApplicationDidBecomeActiveNotification,
             NSProcessInfoThermalStateDidChangeNotification,
             NSProcessInfoPowerStateDidChangeNotification
         ]) {
        [center addObserverForName:name
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification*) {
                          GoOnScouting();
                        }];
    }
    // Before the GPU is out of reach
    [center addObserverForName:UIApplicationWillResignActiveNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification*) {
                      Honeybee::StopScout();
                    }];
}

void ScoutGame(NSString* game) {
    SetLeft([Without(game) arrayByAddingObject:@[ game, @0 ]]);
    GoOnScouting();
}

void DontScout(NSString* game) {
    SetLeft(Without(game));
    if ([g_scouted isEqualToString:game]) {
        Honeybee::StopScout();
    }
}

void HoldScouting(bool hold) {
    g_holds += hold ? 1 : -1;
    GoOnScouting();
}
