// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstdlib>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "honeybee/ios/diagnostics.h"
#import "honeybee/ios/game_list_controller.h"
#import "honeybee/ios/game_view_controller.h"
#import "honeybee/ios/honeycomb_options.h"
#import "honeybee/ios/honeycomb_store.h"
#import "honeybee/ios/mii_maker.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/rows_controller.h"
#import "honeybee/ios/shared_list.h"
#include "honeybee/session.h"

namespace {

constexpr NSInteger MaxResolution = 10;

/// Of a game's options
enum HoneycombRow : NSInteger {
    EditRow,
    SharedRow,
    ImportRow,
    ShareRow,
    ExportRow,
    RenameRow,
    DescriptionRow,
    DeleteRow,
    NumRows
};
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
- (instancetype)initWithGame:(NSString*)game edit:(void (^)(void))edit;
@end

@implementation GameOptions {
    NSString* _game;
    void (^_edit)(void);
    bool _picking;          // The resolution
    u64 _gameId;            // 0 if it isn't known
    NSString* _honeycombId; // The one the game starts with
    NSString* _honeycombName;
}

- (instancetype)initWithGame:(NSString*)game edit:(void (^)(void))edit {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _game = [game copy];
    _edit = edit;
    _gameId = Honeybee::ReadGameId([GamesFolder() stringByAppendingPathComponent:game].UTF8String);
    self.title = game.stringByDeletingPathExtension;
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self findHoneycomb];
    [self.tableView reloadData];
}

/// The one the game starts with, if it's still there
- (void)findHoneycomb {
    _honeycombId = RememberedHoneycomb(_game);
    std::string error;
    const auto honeycomb = LoadHoneycomb(_honeycombId, error);
    if (!honeycomb) {
        _honeycombId = DefaultHoneycomb(Honeybee::Arrangement::Portrait);
    }
    _honeycombName = honeycomb && !IsDefaultHoneycomb(_honeycombId)
                         ? (@(honeycomb->name.c_str()) ?: @"")
                         : @"Default";
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
    return 3;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? [@"Honeycomb: " stringByAppendingString:_honeycombName ?: @""] : nil;
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? NumRows : section == 2 ? 1 : _picking ? 2 : 1;
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                       reuseIdentifier:nil];
        static NSString* const texts[NumRows] = {@"Edit Honeycomb",   @"Browse Honeycombs Online",
                                                 @"Import Honeycomb", @"Share Honeycomb",
                                                 @"Export Honeycomb", @"Rename Honeycomb",
                                                 @"Description",      @"Delete Honeycomb"};
        cell.textLabel.text = texts[indexPath.row];
        const bool own = !IsDefaultHoneycomb(_honeycombId);
        const bool possible = indexPath.row <= ImportRow || own;
        cell.textLabel.textColor = !possible                    ? UIColor.secondaryLabelColor
                                   : indexPath.row == DeleteRow ? UIColor.systemRedColor
                                                                : self.view.tintColor;
        cell.selectionStyle =
            possible ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 2) {
        UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                       reuseIdentifier:nil];
        cell.textLabel.text = @"Send Log";
        const bool possible = HasGameLogs(_game);
        cell.textLabel.textColor = possible ? self.view.tintColor : UIColor.secondaryLabelColor;
        cell.selectionStyle =
            possible ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.row == 0) {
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
    if (indexPath.section == 0) {
        UIView* const row = [tableView cellForRowAtIndexPath:indexPath] ?: self.view;
        const bool own = !IsDefaultHoneycomb(_honeycombId);
        switch (indexPath.row) {
        case EditRow:
            _edit();
            break;
        case SharedRow:
            [self openSharedList];
            break;
        case ImportRow:
            [self importHoneycomb];
            break;
        case ShareRow:
            if (own) {
                [self shareHoneycomb];
            }
            break;
        case DescriptionRow:
            if (own) {
                [self editDescription];
            }
            break;
        case ExportRow:
            if (own) {
                [self exportHoneycombFrom:row];
            }
            break;
        case RenameRow:
            if (own) {
                [self renameHoneycomb];
            }
            break;
        case DeleteRow:
            if (own) {
                [self deleteHoneycomb];
            }
            break;
        default:
            break;
        }
        return;
    }
    if (indexPath.section == 2) {
        if (HasGameLogs(_game)) {
            ShareGameLogs(self, [tableView cellForRowAtIndexPath:indexPath] ?: self.view, _game);
        }
        return;
    }
    if (indexPath.row == 0) {
        _picking = !_picking;
        NSIndexPath* const picker = [NSIndexPath indexPathForRow:1 inSection:1];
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

- (void)refresh {
    [self findHoneycomb];
    [self.tableView reloadData];
}

- (void)tell:(NSString*)message title:(NSString*)title {
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)importHoneycomb {
    __weak GameOptions* weak_self = self;
    PickHoneycombFile(self, ^(std::optional<Honeybee::Honeycomb> honeycomb, NSString* error) {
      GameOptions* const strong = weak_self;
      if (!strong) {
          return;
      }
      if (!honeycomb) {
          [strong tell:error title:@"This honeycomb couldn't be imported"];
          return;
      }
      auto shared = std::make_shared<Honeybee::Honeycomb>(std::move(*honeycomb));
      const u64 game = strong->_gameId;
      if (game == 0 || shared->game == 0 || shared->game == game) {
          [strong addImported:*shared];
          return;
      }
      AskToUseForThisGame(strong, ^{
        shared->game = game;
        [weak_self addImported:*shared];
      });
    });
}

/// Saves it for this game, and the game starts with it from now on.
- (void)addImported:(const Honeybee::Honeycomb&)honeycomb {
    NSString* const identifier = ImportHoneycomb(honeycomb, _game);
    if (!identifier) {
        [self tell:@"There's not enough room for it, or it couldn't be written."
             title:@"This honeycomb couldn't be imported"];
        return;
    }
    RememberHoneycomb(identifier, _game);
    [self refresh];
}

- (void)openSharedList {
    if (_gameId == 0) {
        [self tell:@"This game's title ID couldn't be read."
             title:@"Shared honeycombs can't be shown"];
        return;
    }
    __weak GameOptions* weak_self = self;
    WhenOnline(self, ^{
      GameOptions* const strong = weak_self;
      if (!strong) {
          return;
      }
      SharedList* const list = [[SharedList alloc] initWithGame:strong->_gameId];
      __weak SharedList* weak_list = list;
      list.downloaded = ^(const Honeybee::Honeycomb& honeycomb, SharedHoneycomb* shared) {
        GameOptions* const options = weak_self;
        if (!options) {
            return;
        }
        NSString* const identifier = ImportHoneycomb(honeycomb, options->_game);
        if (!identifier) {
            [weak_list.navigationController popViewControllerAnimated:YES];
            [options tell:@"There's not enough room for it, or it couldn't be written."
                    title:@"This honeycomb couldn't be saved"];
            return;
        }
        NoteDownloaded(shared.identifier, shared.version, identifier);
        RememberHoneycomb(identifier, options->_game);
        [options refresh];
        [options.navigationController popToViewController:options animated:YES];
      };
      list.alreadyHave = ^(NSString* local) {
        GameOptions* const options = weak_self;
        if (!options) {
            return;
        }
        RememberHoneycomb(local, options->_game);
        [options refresh];
        [options.navigationController popToViewController:options animated:YES];
      };
      [strong.navigationController pushViewController:list animated:YES];
    });
}

- (void)shareHoneycomb {
    std::string error;
    const auto honeycomb = LoadHoneycomb(_honeycombId, error);
    if (!honeycomb) {
        [self tell:@(error.c_str()) title:@"This honeycomb couldn't be shared"];
        return;
    }
    OfferSharing(self, *honeycomb, _honeycombId);
}

- (void)editDescription {
    std::string error;
    const auto honeycomb = LoadHoneycomb(_honeycombId, error);
    if (!honeycomb) {
        [self tell:@(error.c_str()) title:@"This honeycomb couldn't be opened"];
        return;
    }
    __weak GameOptions* weak_self = self;
    NSString* const identifier = _honeycombId;
    EditHoneycombDescription(
        self, nil, @(honeycomb->description.c_str()) ?: @"", ^(NSString* description) {
          std::string problem;
          auto saved = LoadHoneycomb(identifier, problem);
          if (!saved) {
              return;
          }
          saved->description = Honeybee::CutText(description.UTF8String, Honeybee::MaxDescription);
          if (!SaveHoneycomb(*saved, identifier)) {
              [weak_self tell:@"The file couldn't be written."
                        title:@"The description couldn't be saved"];
          }
        });
}

- (void)exportHoneycombFrom:(UIView*)row {
    std::string error;
    const auto honeycomb = LoadHoneycomb(_honeycombId, error);
    NSURL* const file = honeycomb ? ExportHoneycomb(*honeycomb) : nil;
    if (!file) {
        [self tell:honeycomb ? @"The file couldn't be written." : @(error.c_str())
             title:@"This honeycomb couldn't be exported"];
        return;
    }
    ShareHoneycombFile(self, file, row);
}

- (void)renameHoneycomb {
    __weak GameOptions* weak_self = self;
    NSString* const identifier = _honeycombId;
    AskForHoneycombName(self, nil, @"Rename Honeycomb", _honeycombName, @"Rename",
                        ^(NSString* name) {
                          if (!RenameHoneycomb(identifier, name)) {
                              [weak_self tell:@"The file couldn't be written."
                                        title:@"This honeycomb couldn't be renamed"];
                          }
                          [weak_self refresh];
                        });
}

- (void)deleteHoneycomb {
    __weak GameOptions* weak_self = self;
    NSString* const identifier = _honeycombId;
    NSString* const game = _game;
    AskToDeleteHoneycomb(self, _honeycombName, ^{
      if (DeleteHoneycomb(identifier)) {
          RememberHoneycomb(DefaultHoneycomb(Honeybee::Arrangement::Portrait), game);
      }
      [weak_self refresh];
    });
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
    [self.tableView reloadRowsAtIndexPaths:@[ [NSIndexPath indexPathForRow:0 inSection:1] ]
                          withRowAnimation:UITableViewRowAnimationNone];
}

@end

/// The app's few settings
@interface AppSettings : RowsController
@end

@implementation AppSettings

/// The Mii maker needs the Mii data; without it, only the name and birthday can be changed.
- (void)editMii {
    __weak AppSettings* weak_self = self;
    void (^const back)(void) = ^{
      [weak_self.navigationController popToViewController:weak_self animated:YES];
    };
    UIViewController* const page =
        Honeybee::HasMiiData()
            ? static_cast<UIViewController*>([[MiiMaker alloc] initWithMii:Honeybee::GetOwnMii()
                                                                      done:back])
            : MakeMiiNamePage(back);
    [self.navigationController pushViewController:page animated:YES];
}

- (instancetype)init {
    self = [super init];
    self.title = @"Settings";
    return self;
}

- (void)fill {
    RowsSection* const mii = [self addSection:nil footer:nil];
    UITableViewCell* const edit = [self cellWithText:@"Edit Mii" detail:nil];
    edit.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    __weak AppSettings* weak_self = self;
    [self addRowTo:mii
              cell:edit
            tapped:^{
              [weak_self editMii];
            }];
    UITableViewCell* const data =
        [self cellWithText:@"Mii Data" detail:Honeybee::HasMiiData() ? @"Imported" : @"None"];
    [self addRowTo:mii
              cell:data
            tapped:^{
              if (AppSettings* const settings = weak_self) {
                  ChooseMiiData(settings, ^(bool imported) {
                    [weak_self rebuild];
                  });
              }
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

@interface GameListController () <UIDocumentPickerDelegate>
@end

@implementation GameListController {
    NSArray<NSString*>* _games;
    bool _askedOnline; ///< This time the app runs
    bool _autoplayed;
    bool _openedMii;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    WatchSystemKeyboard();
    self.title = @"Honeybee";
    UIBarButtonItem* const settings =
        [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(openSettings)];
    settings.accessibilityLabel = @"Settings";
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                      target:self
                                                      action:@selector(pickFiles)],
        settings
    ];
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self
                            action:@selector(reload)
                  forControlEvents:UIControlEventValueChanged];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reload];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // For pictures over the cable: HONEYBEE_OPEN_MII opens Settings ("settings") or a page of the
    // welcome or the Mii maker (see MakeMiiTestPage).
    const char* mii_page = getenv("HONEYBEE_OPEN_MII");
    if (mii_page && *mii_page) {
        if (!_openedMii && !self.presentedViewController) {
            _openedMii = true;
            if (std::string_view{mii_page} == "settings") {
                [self openSettings];
            } else {
                [self presentViewController:MakeMiiTestPage(@(mii_page))
                                   animated:NO
                                 completion:nil];
            }
        }
        return;
    }
    // For tests over the cable: HONEYBEE_AUTOPLAY names a game in Games, which starts right away,
    // without the question about going online.
    const char* autoplay = getenv("HONEYBEE_AUTOPLAY");
    if (autoplay && *autoplay) {
        if (!_autoplayed && !self.presentedViewController) {
            _autoplayed = true;
            [self play:@(autoplay) edit:false];
        }
        return;
    }
    if (!WelcomeShown() && !self.presentedViewController) {
        [self presentViewController:MakeWelcome(nil) animated:YES completion:nil];
        return; // The online question comes when it's closed.
    }
    if (!OnlineAsked() && !_askedOnline && !self.presentedViewController) {
        _askedOnline = true;
        AskAboutOnline(self, ^(bool){
                       });
    }
}

- (void)openSettings {
    [self.navigationController pushViewController:[[AppSettings alloc] init] animated:YES];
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
    [self play:_games[static_cast<NSUInteger>(indexPath.row)] edit:false];
}

- (void)play:(NSString*)name edit:(bool)edit {
    NSString* path = [GamesFolder() stringByAppendingPathComponent:name];
    GameViewController* game =
        [[GameViewController alloc] initWithGame:path
                                      resolution:static_cast<unsigned>(ResolutionOf(name))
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
                                                        edit:^{
                                                          [weak_self play:name edit:true];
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
                                      DeleteGameLogs(name);
                                      [self reload];
                                    }]];
    [self presentViewController:question animated:YES completion:nil];
}

@end
