// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstdlib>
#include <string>
#import "honeybee/ios/honeycomb_store.h"
#import "honeybee/ios/online.h"

@implementation SharedHoneycomb
@end

namespace {

/// Goes up when the online features change, so that the question is asked again.
constexpr NSInteger OnlineVersion = 1;
NSString* const AskedKey = @"online asked";
NSString* const AllowedKey = @"online allowed";
NSString* const SharedKey = @"shared copies";  // Saved honeycomb -> {"id", "key"}
NSString* const DownloadedKey = @"downloaded"; // Shared one -> {"version", "local"}
NSString* const VotesKey = @"votes";           // Shared one -> 1 or -1
NSString* const ReportedKey = @"reported";     // Shared one -> true
NSString* const Server = @"https://honeycombs.honeybee-emu.workers.dev/v1";

NSString* const NotAllowed = @"Online features are off.";
NSString* const NoConnection = @"Honeybee couldn't connect.";

NSURLSession* Session() {
    static NSURLSession* const session = [] {
        // Nothing is kept between requests: no cookies, no cache.
        NSURLSessionConfiguration* const configuration =
            NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.timeoutIntervalForRequest = 20;
        configuration.HTTPCookieStorage = nil;
        configuration.URLCache = nil;
        return [NSURLSession sessionWithConfiguration:configuration];
    }();
    return session;
}

/// `then` runs on the main thread with the answer, or the reason there's none.
void Send(NSMutableURLRequest* request, void (^then)(NSData* data, NSString* error)) {
    if (!OnlineAllowed()) {
        then(nil, NotAllowed);
        return;
    }
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    NSURLSessionDataTask* const task = [Session()
        dataTaskWithRequest:request
          completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
            NSString* problem = nil;
            const NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                                         ? static_cast<NSHTTPURLResponse*>(response).statusCode
                                         : 0;
            if (error || !data) {
                // Without internet it's the phone, else the server.
                const bool offline = error && [error.domain isEqualToString:NSURLErrorDomain] &&
                                     (error.code == NSURLErrorNotConnectedToInternet ||
                                      error.code == NSURLErrorDataNotAllowed);
                problem = offline ? NoConnection : ServerUnavailable;
            } else if (status < 200 || status >= 300) {
                // Our own server explains; anything else is Cloudflare saying it's too busy or
                // down.
                NSDictionary* const answer = [NSJSONSerialization JSONObjectWithData:data
                                                                             options:0
                                                                               error:nil];
                id const text = [answer isKindOfClass:NSDictionary.class] ? answer[@"error"] : nil;
                problem =
                    [text isKindOfClass:NSString.class] && status < 500 ? text : ServerUnavailable;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
              then(problem ? nil : data, problem);
            });
          }];
    [task resume];
}

NSMutableURLRequest* RequestTo(NSString* path) {
    return [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:[Server stringByAppendingString:path]]];
}

NSDictionary* JsonOf(NSData* data) {
    id const value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

NSString* NewKey() {
    unsigned char bytes[32];
    arc4random_buf(bytes, sizeof(bytes));
    NSMutableString* key = [NSMutableString string];
    for (unsigned char byte : bytes) {
        [key appendFormat:@"%02x", byte];
    }
    return key;
}

NSDictionary* Stored(NSString* name) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:name] ?: @{};
}

void Store(NSString* name, NSString* key, id value) {
    NSMutableDictionary* all = [Stored(name) mutableCopy];
    all[key] = value;
    [NSUserDefaults.standardUserDefaults setObject:all forKey:name];
}

UIAlertController* Question(NSString* message, void (^then)(bool allowed)) {
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:@"Activate online features?"
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Yes"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) {
                                              SetOnlineAllowed(true);
                                              then(true);
                                            }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"No"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) {
                                              SetOnlineAllowed(false);
                                              then(false);
                                            }]];
    return alert;
}

} // Anonymous namespace

NSString* const ServerUnavailable = @"Server is currently unavailable. Please try again later!";

bool OnlineAsked() {
    return [NSUserDefaults.standardUserDefaults integerForKey:AskedKey] >= OnlineVersion;
}

bool OnlineAllowed() {
    return OnlineAsked() && [NSUserDefaults.standardUserDefaults boolForKey:AllowedKey];
}

void SetOnlineAllowed(bool allowed) {
    [NSUserDefaults.standardUserDefaults setInteger:OnlineVersion forKey:AskedKey];
    [NSUserDefaults.standardUserDefaults setBool:allowed forKey:AllowedKey];
}

void AskAboutOnline(UIViewController* from, void (^then)(bool allowed)) {
    void (^const answered)(bool) = [then copy];
    UIAlertController* const alert =
        Question(@"Honeybee asks permission to enable its online features.", answered);
    __weak UIViewController* weak_from = from;
    [alert addAction:[UIAlertAction actionWithTitle:@"More Info"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) {
                                              UIAlertController* const more = Question(
                                                  @"Honeybee currently only connects online for "
                                                  @"the shared honeycomb database. When new online "
                                                  @"features are added, Honeybee will ask "
                                                  @"permission once more. We will never collect "
                                                  @"any data about you.",
                                                  answered);
                                              [weak_from presentViewController:more
                                                                      animated:YES
                                                                    completion:nil];
                                            }]];
    [from presentViewController:alert animated:YES completion:nil];
}

void ListShared(u64 game, void (^then)(NSArray<SharedHoneycomb*>* list, NSString* error)) {
    NSString* const path =
        [NSString stringWithFormat:@"/list?game=%016llX", static_cast<unsigned long long>(game)];
    Send(RequestTo(path), ^(NSData* data, NSString* error) {
      if (error) {
          then(@[], error);
          return;
      }
      NSArray* const entries = JsonOf(data)[@"honeycombs"];
      NSMutableArray<SharedHoneycomb*>* list = [NSMutableArray array];
      if ([entries isKindOfClass:NSArray.class]) {
          for (NSDictionary* entry in entries) {
              if (![entry isKindOfClass:NSDictionary.class] ||
                  ![entry[@"id"] isKindOfClass:NSString.class] ||
                  ![entry[@"name"] isKindOfClass:NSString.class] ||
                  Stored(ReportedKey)[entry[@"id"]]) {
                  continue;
              }
              SharedHoneycomb* const shared = [[SharedHoneycomb alloc] init];
              shared.identifier = entry[@"id"];
              shared.name = entry[@"name"];
              shared.summary = [entry[@"description"] isKindOfClass:NSString.class]
                                   ? entry[@"description"]
                                   : @"";
              shared.downloads = [entry[@"downloads"] isKindOfClass:NSNumber.class]
                                     ? [entry[@"downloads"] integerValue]
                                     : 0;
              shared.score = [entry[@"score"] isKindOfClass:NSNumber.class]
                                 ? [entry[@"score"] integerValue]
                                 : 0;
              shared.version = [entry[@"version"] isKindOfClass:NSNumber.class]
                                   ? [entry[@"version"] integerValue]
                                   : 1;
              [list addObject:shared];
          }
      }
      then(list, nil);
    });
}

void DownloadShared(NSString* identifier,
                    void (^then)(std::optional<Honeybee::Honeycomb> honeycomb, NSString* error)) {
    NSString* const path = [@"/file/"
        stringByAppendingString:[identifier stringByAddingPercentEncodingWithAllowedCharacters:
                                                NSCharacterSet.alphanumericCharacterSet]];
    Send(RequestTo(path), ^(NSData* data, NSString* error) {
      if (error) {
          then(std::nullopt, error);
          return;
      }
      std::string problem;
      auto honeycomb = Honeybee::ReadHoneycomb(
          {static_cast<const char*>(data.bytes), static_cast<std::size_t>(data.length)}, problem);
      NSString* const reason = honeycomb ? nil : (@(problem.c_str()) ?: @"");
      then(std::move(honeycomb), reason);
    });
}

NSString* SharedCopyOf(NSString* local_identifier) {
    NSDictionary* const entry = Stored(SharedKey)[local_identifier];
    return [entry isKindOfClass:NSDictionary.class] ? entry[@"id"] : nil;
}

void ShareHoneycomb(const Honeybee::Honeycomb& honeycomb, NSString* local_identifier,
                    void (^then)(NSString* error)) {
    const std::string text = Honeybee::WriteHoneycomb(honeycomb);
    NSData* const body = [NSData dataWithBytes:text.data() length:text.size()];
    NSDictionary* const entry = Stored(SharedKey)[local_identifier];
    const bool shared_before = [entry isKindOfClass:NSDictionary.class] &&
                               [entry[@"id"] isKindOfClass:NSString.class] &&
                               [entry[@"key"] isKindOfClass:NSString.class];
    NSString* const key = shared_before ? entry[@"key"] : NewKey();
    void (^const share_new)(void) = ^{
      NSMutableURLRequest* const request = RequestTo(@"/share");
      request.HTTPMethod = @"POST";
      request.HTTPBody = body;
      [request setValue:key forHTTPHeaderField:@"X-Owner-Key"];
      [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
      Send(request, ^(NSData* data, NSString* error) {
        NSString* const identifier = JsonOf(data)[@"id"];
        if (!error && [identifier isKindOfClass:NSString.class]) {
            Store(SharedKey, local_identifier, @{@"id" : identifier, @"key" : key});
        }
        then(error);
      });
    };
    if (!shared_before) {
        share_new();
        return;
    }
    NSMutableURLRequest* const request =
        RequestTo([@"/share/" stringByAppendingString:entry[@"id"]]);
    request.HTTPMethod = @"PUT";
    request.HTTPBody = body;
    [request setValue:key forHTTPHeaderField:@"X-Owner-Key"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    Send(request, ^(NSData*, NSString* error) {
      if ([error isEqualToString:@"That honeycomb isn't shared anymore."]) {
          share_new(); // It was taken off the list, so it's shared anew.
          return;
      }
      then(error);
    });
}

void RemoveSharedCopy(NSString* local_identifier, void (^then)(NSString* error)) {
    NSDictionary* const entry = Stored(SharedKey)[local_identifier];
    if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"id"] isKindOfClass:NSString.class] ||
        ![entry[@"key"] isKindOfClass:NSString.class]) {
        then(nil);
        return;
    }
    NSMutableURLRequest* const request =
        RequestTo([@"/share/" stringByAppendingString:entry[@"id"]]);
    request.HTTPMethod = @"DELETE";
    [request setValue:entry[@"key"] forHTTPHeaderField:@"X-Owner-Key"];
    Send(request, ^(NSData*, NSString* error) {
      if (!error || [error isEqualToString:@"That honeycomb isn't shared anymore."]) {
          NSMutableDictionary* all = [Stored(SharedKey) mutableCopy];
          [all removeObjectForKey:local_identifier];
          [NSUserDefaults.standardUserDefaults setObject:all forKey:SharedKey];
          error = nil;
      }
      then(error);
    });
}

void NoteDownloaded(NSString* shared_identifier, NSInteger version, NSString* local_identifier) {
    Store(
        DownloadedKey, shared_identifier,
        @{@"version" : @(version),
          @"local" : local_identifier});
}

NSString* DownloadedCopyOf(NSString* shared_identifier, NSInteger version) {
    NSDictionary* const entry = Stored(DownloadedKey)[shared_identifier];
    if (![entry isKindOfClass:NSDictionary.class] ||
        ![entry[@"version"] isKindOfClass:NSNumber.class] ||
        [entry[@"version"] integerValue] != version ||
        ![entry[@"local"] isKindOfClass:NSString.class]) {
        return nil;
    }
    std::string error;
    return LoadHoneycomb(entry[@"local"], error) ? entry[@"local"] : nil;
}

bool WasDownloaded(NSString* shared_identifier) {
    return [Stored(DownloadedKey)[shared_identifier] isKindOfClass:NSDictionary.class];
}

NSInteger VoteOn(NSString* shared_identifier) {
    id const vote = Stored(VotesKey)[shared_identifier];
    return [vote isKindOfClass:NSNumber.class] ? std::clamp<NSInteger>([vote integerValue], -1, 1)
                                               : 0;
}

void Vote(NSString* shared_identifier, NSInteger vote,
          void (^then)(NSInteger score, NSString* error)) {
    const NSInteger from = VoteOn(shared_identifier);
    const NSInteger to = std::clamp<NSInteger>(vote, -1, 1);
    if (from == to || !WasDownloaded(shared_identifier)) {
        then(-1, nil);
        return;
    }
    NSMutableURLRequest* const request =
        RequestTo([@"/vote/" stringByAppendingString:shared_identifier]);
    request.HTTPMethod = @"POST";
    request.HTTPBody =
        [[NSString stringWithFormat:@"{\"from\":%ld,\"to\":%ld}", static_cast<long>(from),
                                    static_cast<long>(to)] dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    Send(request, ^(NSData* data, NSString* error) {
      if (error) {
          then(-1, error);
          return;
      }
      if (to == 0) {
          NSMutableDictionary* all = [Stored(VotesKey) mutableCopy];
          [all removeObjectForKey:shared_identifier];
          [NSUserDefaults.standardUserDefaults setObject:all forKey:VotesKey];
      } else {
          Store(VotesKey, shared_identifier, @(to));
      }
      id const score = JsonOf(data)[@"score"];
      then([score isKindOfClass:NSNumber.class] ? [score integerValue] : -1, nil);
    });
}

void ReportShared(NSString* shared_identifier, void (^then)(NSString* error)) {
    NSMutableURLRequest* const request = RequestTo(
        [@"/report/" stringByAppendingString:[shared_identifier
                                                 stringByAddingPercentEncodingWithAllowedCharacters:
                                                     NSCharacterSet.alphanumericCharacterSet]]);
    request.HTTPMethod = @"POST";
    Send(request, ^(NSData*, NSString* error) {
      if (!error || [error isEqualToString:@"That honeycomb isn't shared anymore."]) {
          Store(ReportedKey, shared_identifier, @YES);
          error = nil;
      }
      then(error);
    });
}
