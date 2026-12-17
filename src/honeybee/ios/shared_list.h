// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <optional>
#import <UIKit/UIKit.h>
#include "common/common_types.h"
#include "honeybee/honeycomb.h"

@class SharedHoneycomb;

/// The honeycombs shared for a game, the most downloaded first. Tapping one downloads it.
@interface SharedList : UITableViewController
- (instancetype)initWithGame:(u64)game;
/// With the downloaded honeycomb. The list doesn't close itself.
@property(nonatomic, copy) void (^downloaded)
    (const Honeybee::Honeycomb& honeycomb, SharedHoneycomb* shared);
/// When that version was downloaded before and is still saved
@property(nonatomic, copy) void (^alreadyHave)(NSString* local_identifier);
@end

/// Asks about going online first if that wasn't allowed. `then` is only called once it is.
void WhenOnline(UIViewController* from, void (^then)(void));

/// Shares a saved honeycomb, or updates or removes the shared copy if this phone shared it.
void OfferSharing(UIViewController* from, const Honeybee::Honeycomb& honeycomb,
                  NSString* local_identifier);
