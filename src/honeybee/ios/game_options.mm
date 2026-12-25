// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <memory>
#include <optional>
#include <string>
#import "honeybee/ios/diagnostics.h"
#import "honeybee/ios/game_options.h"
#import "honeybee/ios/honeycomb_options.h"
#import "honeybee/ios/honeycomb_store.h"
#import "honeybee/ios/importer.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/shared_list.h"
#import "honeybee/ios/sounds.h"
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
enum Section : NSInteger {
    HoneycombSection,
    ResolutionSection,
    LogSection,
    DeleteSection,
    NumSections
};
NSString* const ResolutionsKey = @"resolutions";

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

} // Anonymous namespace

NSInteger ResolutionOf(NSString* game) {
    NSNumber* chosen = [NSUserDefaults.standardUserDefaults dictionaryForKey:ResolutionsKey][game];
    return [chosen isKindOfClass:NSNumber.class] ? MAX(0, MIN(chosen.integerValue, MaxResolution))
                                                 : 0;
}

void AskToDeleteGame(UIViewController* from, NSString* game, void (^deleted)(void)) {
    UIAlertController* const question = [UIAlertController
        alertControllerWithTitle:@"Delete this game?"
                         message:[game stringByAppendingString:
                                           @"\n\nIts saves stay. This can't be undone."]
                  preferredStyle:UIAlertControllerStyleAlert];
    [question addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                 style:UIAlertActionStyleCancel
                                               handler:nil]];
    [question
        addAction:[UIAlertAction actionWithTitle:@"Delete"
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction*) {
                                           [NSFileManager.defaultManager
                                               removeItemAtPath:[GamesFolder()
                                                                    stringByAppendingPathComponent:
                                                                        game]
                                                          error:nil];
                                           DeleteGameLogs(game);
                                           deleted();
                                         }]];
    [from presentViewController:question animated:YES completion:nil];
}

@interface GameOptions () <UIPickerViewDataSource, UIPickerViewDelegate>
@end

@implementation GameOptions {
    NSString* _game;
    void (^_edit)(void);
    void (^_deleted)(void);
    bool _picking;          // The resolution
    u64 _gameId;            // 0 if it isn't known
    NSString* _honeycombId; // The one the game starts with
    NSString* _honeycombName;
}

- (instancetype)initWithGame:(NSString*)game
                       title:(NSString*)title
                        edit:(void (^)(void))edit
                     deleted:(void (^)(void))deleted {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _game = [game copy];
    _edit = [edit copy];
    _deleted = [deleted copy];
    _gameId = Honeybee::ReadGameId([GamesFolder() stringByAppendingPathComponent:game].UTF8String);
    self.title = title;
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    DressTable(self.tableView);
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
    return NumSections;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
    return section == HoneycombSection
               ? [@"Honeycomb: " stringByAppendingString:_honeycombName ?: @""]
               : nil;
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return section == HoneycombSection             ? NumRows
           : section == ResolutionSection && _picking ? 2
                                                      : 1;
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    if (indexPath.section == HoneycombSection) {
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
    if (indexPath.section == LogSection) {
        UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                       reuseIdentifier:nil];
        cell.textLabel.text = @"Send Log";
        const bool possible = HasGameLogs(_game);
        cell.textLabel.textColor = possible ? self.view.tintColor : UIColor.secondaryLabelColor;
        cell.selectionStyle =
            possible ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == DeleteSection) {
        UITableViewCell* const cell =
            [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = @"Delete Game";
        cell.textLabel.textColor = UIColor.systemRedColor;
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
    if (indexPath.section == HoneycombSection) {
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
    if (indexPath.section == LogSection) {
        if (HasGameLogs(_game)) {
            ShareGameLogs(self, [tableView cellForRowAtIndexPath:indexPath] ?: self.view, _game);
        }
        return;
    }
    if (indexPath.section == DeleteSection) {
        AskToDeleteGame(self, _game, _deleted);
        return;
    }
    if (indexPath.row == 0) {
        _picking = !_picking;
        NSIndexPath* const picker = [NSIndexPath indexPathForRow:1 inSection:ResolutionSection];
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
    PlaySound(SoundDial);
    SetResolution(_game, row);
    NSIndexPath* const place = [NSIndexPath indexPathForRow:0 inSection:ResolutionSection];
    [self.tableView reloadRowsAtIndexPaths:@[ place ]
                          withRowAnimation:UITableViewRowAnimationNone];
}

@end
