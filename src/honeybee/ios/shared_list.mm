// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <memory>
#import "honeybee/ios/online.h"
#import "honeybee/ios/shared_list.h"

namespace {

void Tell(UIViewController* from, NSString* title, NSString* message) {
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [from presentViewController:alert animated:YES completion:nil];
}

/// Shown while something is sent. `close` takes it away, then runs `then`.
UIAlertController* Waiting(UIViewController* from, NSString* title) {
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleAlert];
    [from presentViewController:alert animated:YES completion:nil];
    return alert;
}

void Close(UIAlertController* waiting, void (^then)(void)) {
    if (waiting.presentingViewController) {
        [waiting dismissViewControllerAnimated:YES completion:then];
    } else {
        then();
    }
}

NSString* DownloadsText(NSInteger downloads) {
    return downloads == 1
               ? @"1 download"
               : [NSString stringWithFormat:@"%ld downloads", static_cast<long>(downloads)];
}

} // Anonymous namespace

@implementation SharedList {
    u64 _game;
    NSArray<SharedHoneycomb*>* _list;
    NSString* _message; ///< Instead of the list: while it loads, or what went wrong
    NSString* _loading; ///< The one that's downloading
}

- (instancetype)initWithGame:(u64)game {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _game = game;
    _list = @[];
    _message = @"Loading...";
    self.title = @"Shared Honeycombs";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self
                            action:@selector(load)
                  forControlEvents:UIControlEventValueChanged];
    [self load];
}

- (void)load {
    __weak SharedList* weak_self = self;
    ListShared(_game, ^(NSArray<SharedHoneycomb*>* list, NSString* error) {
      SharedList* const strong = weak_self;
      if (!strong) {
          return;
      }
      strong->_list = list;
      strong->_message = error ?: (list.count == 0 ? @"Nothing shared for this game yet." : nil);
      [strong.refreshControl endRefreshing];
      [strong.tableView reloadData];
    });
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return _message ? 1 : static_cast<NSInteger>(_list.count);
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    if (_message) {
        UITableViewCell* const cell =
            [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = _message;
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
        cell.textLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    SharedHoneycomb* const shared = _list[static_cast<NSUInteger>(indexPath.row)];
    UITableViewCell* const cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = shared.name;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    NSString* const downloads = DownloadsText(shared.downloads);
    cell.detailTextLabel.text =
        shared.summary.length > 0 ? [NSString stringWithFormat:@"%@\n%@", downloads, shared.summary]
                                  : downloads;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    if ([_loading isEqualToString:shared.identifier]) {
        UIActivityIndicatorView* const spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else if (DownloadedCopyOf(shared.identifier, shared.version)) {
        cell.accessoryType = UITableViewCellAccessoryCheckmark;
    }
    return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_message || _loading) {
        return;
    }
    SharedHoneycomb* const shared = _list[static_cast<NSUInteger>(indexPath.row)];
    NSString* const local = DownloadedCopyOf(shared.identifier, shared.version);
    if (local) {
        if (self.alreadyHave) {
            self.alreadyHave(local);
        }
        return;
    }
    _loading = shared.identifier;
    [tableView reloadRowsAtIndexPaths:@[ indexPath ] withRowAnimation:UITableViewRowAnimationNone];
    __weak SharedList* weak_self = self;
    DownloadShared(shared.identifier,
                   ^(std::optional<Honeybee::Honeycomb> honeycomb, NSString* error) {
                     SharedList* const strong = weak_self;
                     if (!strong) {
                         return;
                     }
                     strong->_loading = nil;
                     [strong.tableView reloadData];
                     if (!honeycomb) {
                         Tell(strong, @"This honeycomb couldn't be downloaded", error);
                         return;
                     }
                     if (strong.downloaded) {
                         strong.downloaded(*honeycomb, shared);
                     }
                   });
}

@end

void WhenOnline(UIViewController* from, void (^then)(void)) {
    if (OnlineAllowed()) {
        then();
        return;
    }
    void (^const go_on)(void) = [then copy];
    AskAboutOnline(from, ^(bool allowed) {
      if (allowed) {
          go_on();
      }
    });
}

namespace {

void Share(UIViewController* from, std::shared_ptr<const Honeybee::Honeycomb> honeycomb,
           NSString* local_identifier, bool update) {
    UIAlertController* const waiting = Waiting(from, update ? @"Updating..." : @"Sharing...");
    __weak UIViewController* weak_from = from;
    ShareHoneycomb(*honeycomb, local_identifier, ^(NSString* error) {
      Close(waiting, ^{
        if (UIViewController* const strong = weak_from) {
            if (error) {
                Tell(strong,
                     update ? @"The shared copy couldn't be updated"
                            : @"This honeycomb couldn't be shared",
                     error);
            } else {
                Tell(strong, update ? @"Updated" : @"Shared", nil);
            }
        }
      });
    });
}

void Remove(UIViewController* from, NSString* local_identifier) {
    UIAlertController* const waiting = Waiting(from, @"Removing...");
    __weak UIViewController* weak_from = from;
    RemoveSharedCopy(local_identifier, ^(NSString* error) {
      Close(waiting, ^{
        if (UIViewController* const strong = weak_from) {
            Tell(strong, error ? @"The shared copy couldn't be removed" : @"Removed", error);
        }
      });
    });
}

} // Anonymous namespace

void OfferSharing(UIViewController* from, const Honeybee::Honeycomb& honeycomb,
                  NSString* local_identifier) {
    auto const copy = std::make_shared<const Honeybee::Honeycomb>(honeycomb);
    NSString* const name = @(honeycomb.name.c_str()) ?: @"";
    NSString* const identifier = [local_identifier copy];
    __weak UIViewController* weak_from = from;
    WhenOnline(from, ^{
      UIViewController* const strong = weak_from;
      if (!strong) {
          return;
      }
      UIAlertController* alert = nil;
      if (SharedCopyOf(identifier)) {
          alert = [UIAlertController alertControllerWithTitle:name
                                                      message:nil
                                               preferredStyle:UIAlertControllerStyleAlert];
          [alert addAction:[UIAlertAction actionWithTitle:@"Update Shared Copy"
                                                    style:UIAlertActionStyleDefault
                                                  handler:^(UIAlertAction*) {
                                                    if (weak_from) {
                                                        Share(weak_from, copy, identifier, true);
                                                    }
                                                  }]];
          [alert addAction:[UIAlertAction actionWithTitle:@"Remove from Shared List"
                                                    style:UIAlertActionStyleDestructive
                                                  handler:^(UIAlertAction*) {
                                                    if (weak_from) {
                                                        Remove(weak_from, identifier);
                                                    }
                                                  }]];
      } else {
          alert = [UIAlertController
              alertControllerWithTitle:[NSString stringWithFormat:@"Share \u201C%@\u201D?", name]
                               message:@"Anyone with Honeybee can download it."
                        preferredStyle:UIAlertControllerStyleAlert];
          UIAlertAction* const share =
              [UIAlertAction actionWithTitle:@"Share"
                                       style:UIAlertActionStyleDefault
                                     handler:^(UIAlertAction*) {
                                       if (weak_from) {
                                           Share(weak_from, copy, identifier, false);
                                       }
                                     }];
          [alert addAction:share];
          alert.preferredAction = share;
      }
      [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                style:UIAlertActionStyleCancel
                                              handler:nil]];
      [strong presentViewController:alert animated:YES completion:nil];
    });
}
