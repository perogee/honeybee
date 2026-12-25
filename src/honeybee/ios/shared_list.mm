// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <memory>
#import "honeybee/ios/look.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/shared_list.h"

namespace {

void Tell(UIViewController* from, NSString* title, NSString* message) {
    if ([message isEqualToString:ServerUnavailable]) {
        title = @"Error!";
    }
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
    NSString* _message;               ///< Instead of the list: while it loads, or what went wrong
    NSString* _loading;               ///< The one that's downloading
    NSMutableSet<NSString*>* _voting; ///< Whose vote is on its way
}

- (instancetype)initWithGame:(u64)game {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _game = game;
    _list = @[];
    _message = @"Loading...";
    _voting = [NSMutableSet set];
    self.title = @"Shared Honeycombs";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    DressTable(self.tableView);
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
      if ([error isEqualToString:ServerUnavailable]) {
          Tell(strong, nil, error);
      }
    });
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return _message ? 1 : static_cast<NSInteger>(_list.count);
}

- (void)tableView:(UITableView*)tableView
      willDisplayCell:(UITableViewCell*)cell
    forRowAtIndexPath:(NSIndexPath*)indexPath {
    DressCell(cell);
}

- (void)tableView:(UITableView*)tableView
    willDisplayHeaderView:(UIView*)view
               forSection:(NSInteger)section {
    DressHeader(view);
}

- (void)tableView:(UITableView*)tableView
    willDisplayFooterView:(UIView*)view
               forSection:(NSInteger)section {
    DressHeader(view);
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
    } else {
        cell.accessoryView = [self votesOf:shared row:indexPath.row];
    }
    return cell;
}

/// The score between thumbs up and thumbs down, with a checkmark first if it's saved here
- (UIView*)votesOf:(SharedHoneycomb*)shared row:(NSInteger)row {
    const NSInteger vote = VoteOn(shared.identifier);
    const bool can_vote =
        WasDownloaded(shared.identifier) && ![_voting containsObject:shared.identifier];
    UIStackView* const stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 2;
    if (DownloadedCopyOf(shared.identifier, shared.version)) {
        UIImageView* const saved =
            [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"]];
        saved.accessibilityLabel = @"Downloaded";
        [stack addArrangedSubview:saved];
        [stack setCustomSpacing:8 afterView:saved];
    }
    const auto thumb = [&](bool up) {
        const bool chosen = vote == (up ? 1 : -1);
        NSString* const symbol = [NSString
            stringWithFormat:@"hand.thumbs%@%@", up ? @"up" : @"down", chosen ? @".fill" : @""];
        UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
        button.tag = row;
        button.enabled = can_vote;
        button.accessibilityLabel = up ? @"Thumbs Up" : @"Thumbs Down";
        button.selected = chosen;
        [button addTarget:self
                      action:up ? @selector(thumbsUp:) : @selector(thumbsDown:)
            forControlEvents:UIControlEventTouchUpInside];
        [NSLayoutConstraint activateConstraints:@[
            [button.widthAnchor constraintEqualToConstant:36],
            [button.heightAnchor constraintEqualToConstant:36],
        ]];
        return button;
    };
    [stack addArrangedSubview:thumb(true)];
    UILabel* const score = [[UILabel alloc] init];
    score.text = [NSString stringWithFormat:@"%ld", static_cast<long>(shared.score)];
    score.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
    score.textAlignment = NSTextAlignmentCenter;
    [score.widthAnchor constraintGreaterThanOrEqualToConstant:24].active = YES;
    [stack addArrangedSubview:score];
    [stack addArrangedSubview:thumb(false)];
    stack.frame = CGRectMake(
        0, 0, [stack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width, 36);
    return stack;
}

- (void)thumbsUp:(UIButton*)button {
    [self vote:1 row:button.tag];
}

- (void)thumbsDown:(UIButton*)button {
    [self vote:-1 row:button.tag];
}

/// The same thumb again takes the vote back.
- (void)vote:(NSInteger)vote row:(NSInteger)row {
    if (_message || row < 0 || static_cast<NSUInteger>(row) >= _list.count) {
        return;
    }
    SharedHoneycomb* const shared = _list[static_cast<NSUInteger>(row)];
    if ([_voting containsObject:shared.identifier]) {
        return;
    }
    const NSInteger wanted = VoteOn(shared.identifier) == vote ? 0 : vote;
    [_voting addObject:shared.identifier];
    [self reloadShared:shared];
    __weak SharedList* weak_self = self;
    Vote(shared.identifier, wanted, ^(NSInteger score, NSString* error) {
      SharedList* const strong = weak_self;
      if (!strong) {
          return;
      }
      [strong->_voting removeObject:shared.identifier];
      if (score >= 0) {
          shared.score = score;
      }
      [strong reloadShared:shared];
      if (error) {
          Tell(strong, @"The vote didn't go through", error);
      }
    });
}

- (UISwipeActionsConfiguration*)tableView:(UITableView*)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath*)indexPath {
    if (_message || static_cast<NSUInteger>(indexPath.row) >= _list.count) {
        return nil;
    }
    SharedHoneycomb* const shared = _list[static_cast<NSUInteger>(indexPath.row)];
    __weak SharedList* weak_self = self;
    UIContextualAction* const report = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:@"Report"
                          handler:^(UIContextualAction*, UIView*, void (^done)(BOOL)) {
                            done(NO);
                            [weak_self askToReport:shared];
                          }];
    UISwipeActionsConfiguration* const actions =
        [UISwipeActionsConfiguration configurationWithActions:@[ report ]];
    actions.performsFirstActionWithFullSwipe = NO;
    return actions;
}

- (void)askToReport:(SharedHoneycomb*)shared {
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:@"Report this honeycomb?"
                                            message:shared.name
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak SharedList* weak_self = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Report"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction*) {
                                              [weak_self report:shared];
                                            }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// It leaves this phone's list once the report is in.
- (void)report:(SharedHoneycomb*)shared {
    __weak SharedList* weak_self = self;
    ReportShared(shared.identifier, ^(NSString* error) {
      SharedList* const strong = weak_self;
      if (!strong) {
          return;
      }
      if (error) {
          Tell(strong, @"The report didn't go through", error);
          return;
      }
      const NSUInteger index = [strong->_list indexOfObject:shared];
      if (strong->_message || index == NSNotFound) {
          return;
      }
      NSMutableArray<SharedHoneycomb*>* const rest = [strong->_list mutableCopy];
      [rest removeObjectAtIndex:index];
      strong->_list = rest;
      if (rest.count == 0) {
          strong->_message = @"Nothing shared for this game yet.";
          [strong.tableView reloadData];
          return;
      }
      [strong.tableView
          deleteRowsAtIndexPaths:@[ [NSIndexPath indexPathForRow:static_cast<NSInteger>(index)
                                                       inSection:0] ]
                withRowAnimation:UITableViewRowAnimationAutomatic];
    });
}

/// Its row, if it's still in the list
- (void)reloadShared:(SharedHoneycomb*)shared {
    const NSUInteger index = [_list indexOfObject:shared];
    if (_message || index == NSNotFound) {
        return;
    }
    [self.tableView
        reloadRowsAtIndexPaths:@[ [NSIndexPath indexPathForRow:static_cast<NSInteger>(index)
                                                     inSection:0] ]
              withRowAnimation:UITableViewRowAnimationNone];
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
          [alert addAction:[UIAlertAction actionWithTitle:@"Stop Sharing"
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
