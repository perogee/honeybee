// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "honeybee/ios/diagnostics.h"
#import "honeybee/ios/game_list_controller.h"
#import "honeybee/ios/game_view_controller.h"
#import "honeybee/ios/honeycomb_store.h"

namespace {

constexpr NSInteger MaxResolution = 10;
NSString* const ResolutionsKey = @"resolutions";

/// 0 lets the game choose one for the screen.
NSInteger ResolutionOf(NSString* game) {
    NSNumber* chosen = [NSUserDefaults.standardUserDefaults dictionaryForKey:ResolutionsKey][game];
    return [chosen isKindOfClass:NSNumber.class] ? MAX(0, MIN(chosen.integerValue, MaxResolution))
                                                 : 0;
}

void SetResolution(NSString* game, NSInteger resolution) {
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary* all = [NSMutableDictionary
        dictionaryWithDictionary:[defaults dictionaryForKey:ResolutionsKey] ?: @{}];
    all[game] = resolution ? @(resolution) : nil;
    [defaults setObject:all forKey:ResolutionsKey];
}

NSString* NameOfResolution(NSInteger resolution) {
    return resolution ? [NSString stringWithFormat:@"%ldx", static_cast<long>(resolution)]
                      : @"Automatic";
}

NSString* GamesFolder() {
    NSString* documents =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString* folder = [documents stringByAppendingPathComponent:@"Games"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    return folder;
}

bool IsGame(NSString* name) {
    return [@[ @"3ds", @"cci", @"cxi", @"3dsx", @"app" ]
        containsObject:name.pathExtension.lowercaseString];
}

} // Anonymous namespace

/// What can be chosen for one game.
@interface GameOptions : UITableViewController <UIPickerViewDataSource, UIPickerViewDelegate>
- (instancetype)initWithGame:(NSString*)game play:(void (^)(bool create))play;
@end

@implementation GameOptions {
    NSString* _game;
    void (^_play)(bool create);
    bool _picking; // The resolution
}

- (instancetype)initWithGame:(NSString*)game play:(void (^)(bool create))play {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _game = [game copy];
    _play = play;
    self.title = game.stringByDeletingPathExtension;
    return self;
}

- (bool)hasHoneycomb {
    return !IsDefaultHoneycomb(RememberedHoneycomb(_game));
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData]; // It may have a honeycomb now.
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return _picking ? 3 : 2;
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    if (indexPath.row == 0) {
        UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                       reuseIdentifier:nil];
        cell.textLabel.text = self.hasHoneycomb ? @"Edit Honeycomb" : @"Create Honeycomb";
        cell.textLabel.textColor = self.view.tintColor;
        return cell;
    }
    if (indexPath.row == 1) {
        UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                                       reuseIdentifier:nil];
        cell.textLabel.text = @"Resolution";
        cell.detailTextLabel.text = NameOfResolution(ResolutionOf(_game));
        cell.detailTextLabel.textColor =
            _picking ? self.view.tintColor : UIColor.secondaryLabelColor;
        return cell;
    }
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIPickerView* picker = [[UIPickerView alloc] init];
    picker.dataSource = self;
    picker.delegate = self;
    [picker selectRow:ResolutionOf(_game) inComponent:0 animated:NO];
    picker.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:picker];
    [NSLayoutConstraint activateConstraints:@[
        [picker.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
        [picker.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
        [picker.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
        [picker.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
        [picker.heightAnchor constraintEqualToConstant:180],
    ]];
    return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) {
        _play(!self.hasHoneycomb);
    } else if (indexPath.row == 1) {
        _picking = !_picking;
        NSIndexPath* const picker = [NSIndexPath indexPathForRow:2 inSection:0];
        [tableView
            performBatchUpdates:^{
              if (_picking) {
                  [tableView insertRowsAtIndexPaths:@[ picker ]
                                   withRowAnimation:UITableViewRowAnimationFade];
              } else {
                  [tableView deleteRowsAtIndexPaths:@[ picker ]
                                   withRowAnimation:UITableViewRowAnimationFade];
              }
              [tableView reloadRowsAtIndexPaths:@[ indexPath ]
                               withRowAnimation:UITableViewRowAnimationNone];
            }
                     completion:nil];
    }
}

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView*)pickerView {
    return 1;
}

- (NSInteger)pickerView:(UIPickerView*)pickerView numberOfRowsInComponent:(NSInteger)component {
    return MaxResolution + 1;
}

- (NSString*)pickerView:(UIPickerView*)pickerView
            titleForRow:(NSInteger)row
           forComponent:(NSInteger)component {
    return NameOfResolution(row);
}

- (void)pickerView:(UIPickerView*)pickerView
      didSelectRow:(NSInteger)row
       inComponent:(NSInteger)component {
    SetResolution(_game, row);
    [self.tableView reloadRowsAtIndexPaths:@[ [NSIndexPath indexPathForRow:1 inSection:0] ]
                          withRowAnimation:UITableViewRowAnimationNone];
}

@end

@interface GameListController () <UIDocumentPickerDelegate>
@end

@implementation GameListController {
    NSArray<NSString*>* _games;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Honeybee";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                      target:self
                                                      action:@selector(pickFiles)];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Send Log"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(sendLog)];
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self
                            action:@selector(reload)
                  forControlEvents:UIControlEventValueChanged];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reload];
}

- (void)reload {
    NSMutableArray<NSString*>* games = [NSMutableArray array];
    for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:GamesFolder()
                                                                             error:nil]) {
        if (IsGame(name)) {
            [games addObject:name];
        }
    }
    [games sortUsingSelector:@selector(localizedStandardCompare:)];
    _games = games;
    [self.tableView reloadData];
    [self.refreshControl endRefreshing];
}

- (void)sendLog {
    ShareLogs(self, self.view);
}

- (void)showMessage:(NSString*)message title:(NSString*)title {
    UIAlertController* alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

// Adding games ---------------------------------------------------------------------------------

- (void)pickFiles {
    UIDocumentPickerViewController* picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeData ]
                                                                    asCopy:YES];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    [self addFiles:urls];
}

- (void)addFiles:(NSArray<NSURL*>*)urls {
    UIAlertController* wait =
        [UIAlertController alertControllerWithTitle:@"Adding..."
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleAlert];
    const auto add = ^{
      NSMutableArray<NSString*>* problems = [NSMutableArray array];
      NSFileManager* files = [[NSFileManager alloc] init];
      for (NSURL* url in urls) {
          NSString* name = url.lastPathComponent;
          if (!IsGame(name)) {
              [problems addObject:[NSString stringWithFormat:@"%@ isn't a 3ds, cci, cxi or 3dsx "
                                                             @"file.",
                                                             name]];
              continue;
          }
          const BOOL scoped = [url startAccessingSecurityScopedResource];
          NSURL* target =
              [NSURL fileURLWithPath:[GamesFolder() stringByAppendingPathComponent:name]];
          NSError* error = nil;
          // The picker and the share sheet hand over a copy inside the app. Anything else stays
          // where it is.
          const bool own_copy = [url.path containsString:@"/tmp/"] ||
                                [url.path containsString:@"/Inbox/"] ||
                                [url.path containsString:@"-Inbox/"];
          if ([files fileExistsAtPath:target.path]) {
              [problems addObject:[name stringByAppendingString:@" is already there."]];
          } else if (!(own_copy && [files moveItemAtURL:url toURL:target error:nil]) &&
                     ![files copyItemAtURL:url toURL:target error:&error]) {
              [files removeItemAtURL:target error:nil]; // Might be half a game.
              [problems addObject:[NSString stringWithFormat:@"%@: %@", name,
                                                             error.localizedDescription]];
          }
          if (scoped) {
              [url stopAccessingSecurityScopedResource];
          }
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        [wait dismissViewControllerAnimated:YES
                                 completion:^{
                                   [self reload];
                                   if (problems.count) {
                                       [self showMessage:[problems componentsJoinedByString:@"\n"]
                                                   title:@"Not everything was added"];
                                   }
                                 }];
      });
    };
    [self presentViewController:wait
                       animated:YES
                     completion:^{
                       dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), add);
                     }];
}

// The table ------------------------------------------------------------------------------------

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return static_cast<NSInteger>(_games.count);
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
    return @"Games";
}

- (NSString*)tableView:(UITableView*)tableView titleForFooterInSection:(NSInteger)section {
    return _games.count ? nil : @"Tap + to add decrypted games.";
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    cell.textLabel.text =
        _games[static_cast<NSUInteger>(indexPath.row)].stringByDeletingPathExtension;
    cell.textLabel.numberOfLines = 2;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self play:_games[static_cast<NSUInteger>(indexPath.row)] createHoneycomb:false edit:false];
}

- (void)play:(NSString*)name createHoneycomb:(bool)create edit:(bool)edit {
    NSString* path = [GamesFolder() stringByAppendingPathComponent:name];
    GameViewController* game =
        [[GameViewController alloc] initWithGame:path
                                      resolution:static_cast<unsigned>(ResolutionOf(name))
                                 createHoneycomb:create
                                   editHoneycomb:edit];
    [self presentViewController:game animated:YES completion:nil];
}

- (UISwipeActionsConfiguration*)tableView:(UITableView*)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath*)indexPath {
    NSString* name = _games[static_cast<NSUInteger>(indexPath.row)];
    UIContextualAction* remove = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:@"Delete"
                          handler:^(UIContextualAction*, UIView*, void (^done)(BOOL)) {
                            done(NO); // It's only gone after the question.
                            [self askToDelete:name];
                          }];
    UIContextualAction* options = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:@"Options"
                          handler:^(UIContextualAction*, UIView*, void (^done)(BOOL)) {
                            done(YES);
                            [self openOptions:name];
                          }];
    UISwipeActionsConfiguration* actions =
        [UISwipeActionsConfiguration configurationWithActions:@[ remove, options ]];
    actions.performsFirstActionWithFullSwipe = NO;
    return actions;
}

- (void)openOptions:(NSString*)name {
    __weak GameListController* weak_self = self;
    GameOptions* options = [[GameOptions alloc] initWithGame:name
                                                        play:^(bool create) {
                                                          [weak_self play:name
                                                              createHoneycomb:create
                                                                         edit:!create];
                                                        }];
    [self.navigationController pushViewController:options animated:YES];
}

- (void)askToDelete:(NSString*)name {
    UIAlertController* question = [UIAlertController
        alertControllerWithTitle:@"Delete this game?"
                         message:[name stringByAppendingString:
                                           @"\n\nIts saves stay. This can't be undone."]
                  preferredStyle:UIAlertControllerStyleAlert];
    [question addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                 style:UIAlertActionStyleCancel
                                               handler:nil]];
    [question addAction:[UIAlertAction
                            actionWithTitle:@"Delete"
                                      style:UIAlertActionStyleDestructive
                                    handler:^(UIAlertAction*) {
                                      [NSFileManager.defaultManager
                                          removeItemAtPath:[GamesFolder()
                                                               stringByAppendingPathComponent:name]
                                                     error:nil];
                                      [self reload];
                                    }]];
    [self presentViewController:question animated:YES completion:nil];
}

@end
