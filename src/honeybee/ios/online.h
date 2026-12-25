// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <optional>
#import <UIKit/UIKit.h>
#include "common/common_types.h"
#include "honeybee/honeycomb.h"

// The shared honeycombs, the only thing Honeybee goes online for, and only once it was allowed.

/// Whether the question was answered for the online features there are now
bool OnlineAsked();
bool OnlineAllowed();
void SetOnlineAllowed(bool allowed);

/// What Honeybee goes online for, for the player
extern NSString* const OnlineFacts;

/// The question, with More Info. `then` gets the answer, or isn't called if it was put away.
void AskAboutOnline(UIViewController* from, void (^then)(bool allowed));

@interface SharedHoneycomb : NSObject
@property(nonatomic, copy) NSString* identifier;
@property(nonatomic, copy) NSString* name;
@property(nonatomic, copy) NSString* summary; ///< The description
@property(nonatomic) NSInteger downloads;
@property(nonatomic) NSInteger score; ///< Thumbs up minus thumbs down, at least 0
@property(nonatomic) NSInteger version;
@end

/// The error when the server can't be reached or is too busy, while the phone is online
extern NSString* const ServerUnavailable;

/// The ones shared for a game, without those this phone reported, the best voted first, then the
/// most downloaded. Error is nil if it worked.
void ListShared(u64 game, void (^then)(NSArray<SharedHoneycomb*>* list, NSString* error));

/// `then` gets the honeycomb, or why there's none.
void DownloadShared(NSString* identifier,
                    void (^then)(std::optional<Honeybee::Honeycomb> honeycomb, NSString* error));

/// The shared copy of a saved honeycomb, if this phone shared it. Nil if there's none.
NSString* SharedCopyOf(NSString* local_identifier);

/// Shares it, or a new version of the shared copy if there's one. Error is nil if it worked.
void ShareHoneycomb(const Honeybee::Honeycomb& honeycomb, NSString* local_identifier,
                    void (^then)(NSString* error));

/// Takes the shared copy off the list.
void RemoveSharedCopy(NSString* local_identifier, void (^then)(NSString* error));

/// Remembers which saved honeycomb came from a shared one, so it's not downloaded again.
void NoteDownloaded(NSString* shared_identifier, NSInteger version, NSString* local_identifier);
/// The saved honeycomb that came from that version of a shared one, if it's still there
NSString* DownloadedCopyOf(NSString* shared_identifier, NSInteger version);
/// Any version, even if it was deleted since. Only those can be voted on.
bool WasDownloaded(NSString* shared_identifier);

/// 1 thumbs up, -1 thumbs down, 0 none. Only this phone knows it.
NSInteger VoteOn(NSString* shared_identifier);
/// `then` gets the new score, or why it didn't work.
void Vote(NSString* shared_identifier, NSInteger vote,
          void (^then)(NSInteger score, NSString* error));

/// Once per phone, which remembers it and doesn't list it anymore. Error is nil if it worked.
void ReportShared(NSString* shared_identifier, void (^then)(NSString* error));
