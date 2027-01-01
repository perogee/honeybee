// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <memory>
#include <optional>
#include <string>
#include <vector>
#import "honeybee/ios/cheat_list.h"
#import "honeybee/ios/diagnostics.h"
#import "honeybee/ios/dialog.h"
#import "honeybee/ios/game_options.h"
#import "honeybee/ios/honeycomb_options.h"
#import "honeybee/ios/honeycomb_store.h"
#import "honeybee/ios/importer.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/online.h"
#import "honeybee/ios/scouting.h"
#import "honeybee/ios/shared_list.h"
#import "honeybee/ios/sounds.h"
#include "core/arm/nectar/nectar_busy.h"
#include "honeybee/saved_data.h"
#include "honeybee/scout.h"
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
    CheatSection,
    LogSection,
    SavesSection,
    DeleteSection,
    NumSections
};
enum SavesRow : NSInteger {
    DeleteSavesRow,
    DeleteStatesRow,
    NumSavesRows
};
NSString* const ResolutionsKey = @"resolutions";
/// The games whose player knows that cheats can break them
NSString* const CheatsKey = @"cheats on";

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

NSInteger MostResolution() {
    // In MB, for 4x and up. The ones below fit everywhere.
    constexpr NSInteger AlwaysFits = 3;
    constexpr std::array<unsigned, MaxResolution - AlwaysFits> Needed = {1600, 1800, 2000, 2400,
                                                                         2800, 3200, 3700};
    const unsigned allowed = MemoryAllowed();
    if (allowed == 0) {
        return MaxResolution;
    }
    return AlwaysFits + (std::ranges::upper_bound(Needed, allowed) - Needed.begin());
}

NSInteger ResolutionOf(NSString* game) {
    NSNumber* chosen = [NSUserDefaults.standardUserDefaults dictionaryForKey:ResolutionsKey][game];
    return [chosen isKindOfClass:NSNumber.class]
               ? std::clamp<NSInteger>(chosen.integerValue, 0, MostResolution())
               : 0;
}

namespace {

std::string PathOf(NSString* game) {
    return [GamesFolder() stringByAppendingPathComponent:game].fileSystemRepresentation;
}

/// Whether another file in Games is the same game
bool HasTwin(NSString* game, u64 identifier) {
    for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:GamesFolder()
                                                                             error:nil]) {
        if (identifier != 0 && IsGame(name) && ![name isEqualToString:game] &&
            Honeybee::ReadGameId(PathOf(name)) == identifier) {
            return true;
        }
    }
    return false;
}

/// What the game saved by itself
void DeleteSaves(NSString* game) {
    std::vector<std::string> others;
    for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:GamesFolder()
                                                                             error:nil]) {
        if (IsGame(name) && ![name isEqualToString:game]) {
            others.push_back(PathOf(name));
        }
    }
    Honeybee::DeleteSaveData(PathOf(game), others);
}

void DeleteStates(u64 game) {
    if (game == 0) {
        return;
    }
    for (const Honeybee::SavedState& state : Honeybee::ListStates(game, false)) {
        Honeybee::DeleteState(game, state.slot);
    }
}

bool CheatsOn(NSString* game) {
    return [[NSUserDefaults.standardUserDefaults arrayForKey:CheatsKey] containsObject:game];
}

void TurnCheatsOn(NSString* game) {
    NSUserDefaults* const defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:[[defaults arrayForKey:CheatsKey] ?: @[] arrayByAddingObject:game]
                 forKey:CheatsKey];
}

} // Anonymous namespace

void AskToDeleteGame(UIViewController* from, NSString* game, void (^deleted)(void)) {
    enum : NSInteger { Everything, KeepSaves };
    ShowDialog(from.view.window, @"Delete Game?", @"This action will also remove any save data",
               nil,
               @[
                   [DialogButton title:@"Delete" style:DialogRed],
                   [DialogButton title:@"Keep Save Data" style:DialogPlain],
                   [DialogButton title:@"Cancel" style:DialogPlain],
               ],
               ^(NSInteger button) {
                 if (button != Everything && button != KeepSaves) {
                     return;
                 }
                 // What belongs to the game is read from its file, so that goes last.
                 const u64 identifier = Honeybee::ReadGameId(PathOf(game));
                 const bool has_twin = HasTwin(game, identifier); // It keeps what both use.
                 if (button == Everything && !has_twin) {
                     DeleteSaves(game);
                     DeleteStates(identifier);
                     if (identifier != 0) {
                         Honeybee::DeleteCheats(identifier);
                     }
                 }
                 [NSFileManager.defaultManager
                     removeItemAtPath:[GamesFolder() stringByAppendingPathComponent:game]
                                error:nil];
                 DeleteGameLogs(game);
                 DontScout(game);
                 if (!has_twin) {
                     for (const std::string& path : {Honeybee::GetShaderListPath(identifier),
                                                     Core::Nectar::BusyCodePath(identifier)}) {
                         [NSFileManager.defaultManager removeItemAtPath:@(path.c_str()) error:nil];
                     }
                 }
                 deleted();
               });
}

@interface GameOptions () <UIPickerViewDataSource, UIPickerViewDelegate>
@end

@implementation GameOptions {
    NSString* _game;
    void (^_edit)(void);
    void (^_deleted)(void);
    bool _picking;          // The resolution
    u64 _gameId;            // 0 if it isn't known
    bool _hasSaves;
    bool _hasStates;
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
    return Upright();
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
    [self refresh];
}

- (void)findSaves {
    _hasSaves = Honeybee::HasSaveData(PathOf(_game));
    _hasStates = _gameId != 0 && !Honeybee::ListStates(_gameId, false).empty();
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
    switch (section) {
    case HoneycombSection:
        return NumRows;
    case ResolutionSection:
        return _picking ? 2 : 1;
    case SavesSection:
        return NumSavesRows;
    default:
        return 1;
    }
}

/// Red deletes something. Gray can't be chosen.
- (UITableViewCell*)cellWithText:(NSString*)text possible:(bool)possible red:(bool)red {
    UITableViewCell* const cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                         reuseIdentifier:nil];
    cell.textLabel.text = text;
    if (!possible) {
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
    } else if (red) {
        cell.textLabel.textColor = UIColor.systemRedColor;
    }
    cell.selectionStyle =
        possible ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    if (indexPath.section == HoneycombSection) {
        static NSString* const texts[NumRows] = {@"Edit Honeycomb",   @"Browse Honeycombs Online",
                                                 @"Import Honeycomb", @"Share Honeycomb",
                                                 @"Export Honeycomb", @"Rename Honeycomb",
                                                 @"Description",      @"Delete Honeycomb"};
        const bool own = !IsDefaultHoneycomb(_honeycombId);
        return [self cellWithText:texts[indexPath.row]
                         possible:indexPath.row <= ImportRow || own
                              red:indexPath.row == DeleteRow];
    }
    if (indexPath.section == CheatSection) {
        const bool on = CheatsOn(_game);
        UITableViewCell* const cell = [self cellWithText:on ? @"Cheats" : @"Enable Cheats"
                                                possible:_gameId != 0
                                                     red:false];
        cell.accessoryType =
            on ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        return cell;
    }
    if (indexPath.section == SavesSection) {
        const bool saves = indexPath.row == DeleteSavesRow;
        return [self cellWithText:saves ? @"Delete Save Data" : @"Delete All Save States"
                         possible:saves ? _hasSaves : _hasStates
                              red:true];
    }
    if (indexPath.section == LogSection) {
        return [self cellWithText:@"Send Log" possible:HasGameLogs(_game) red:false];
    }
    if (indexPath.section == DeleteSection) {
        return [self cellWithText:@"Delete Game" possible:true red:true];
    }
    if (indexPath.row == 0) {
        UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                                       reuseIdentifier:nil];
        cell.textLabel.text = @"Resolution";
        cell.detailTextLabel.text = NameOfResolution(ResolutionOf(_game));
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
        PlaySound(SoundTap);
        AskToDeleteGame(self, _game, _deleted);
        return;
    }
    if (indexPath.section == CheatSection) {
        if (_gameId != 0) {
            PlaySound(SoundTap);
            [self openCheats];
        }
        return;
    }
    if (indexPath.section == SavesSection) {
        const bool saves = indexPath.row == DeleteSavesRow;
        if (saves ? _hasSaves : _hasStates) {
            PlaySound(SoundTap);
            [self askToDeleteSaves:saves];
        }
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

- (void)askToDeleteSaves:(bool)saves {
    __weak GameOptions* const weak_self = self;
    NSString* const game = _game;
    const u64 identifier = _gameId;
    ShowDialog(self.view.window, @"Are you sure?", nil, nil,
               @[
                   [DialogButton title:@"Yes" style:DialogRed],
                   [DialogButton title:@"No" style:DialogPlain],
               ],
               ^(NSInteger button) {
                 if (button != 0) {
                     return;
                 }
                 if (saves) {
                     DeleteSaves(game);
                 } else {
                     DeleteStates(identifier);
                 }
                 [weak_self refresh];
               });
}

- (void)openCheats {
    if (CheatsOn(_game)) {
        [self.navigationController pushViewController:[[CheatList alloc] initWithGame:_gameId]
                                             animated:YES];
        return;
    }
    __weak GameOptions* const weak_self = self;
    NSString* const game = _game;
    ShowDialog(self.view.window, @"Enabling cheats can potentially break the game!",
               @"Support isn't guaranteed!", nil,
               @[
                   [DialogButton title:@"Continue" style:DialogMain],
                   [DialogButton title:@"Cancel" style:DialogPlain],
               ],
               ^(NSInteger button) {
                 if (button == 0) {
                     TurnCheatsOn(game);
                     [weak_self openCheats];
                 }
               });
}

- (void)refresh {
    [self findSaves];
    [self findHoneycomb];
    [self.tableView reloadData];
}

- (void)tell:(NSString*)message title:(NSString*)title {
    ShowNotice(self.view.window, title, message);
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

- (NSAttributedString*)pickerView:(UIPickerView*)pickerView
            attributedTitleForRow:(NSInteger)row
                     forComponent:(NSInteger)component {
    UIColor* const color =
        row > MostResolution() ? UIColor.tertiaryLabelColor : UIColor.labelColor;
    return [[NSAttributedString alloc] initWithString:NameOfResolution(row)
                                           attributes:@{NSForegroundColorAttributeName : color}];
}

- (void)pickerView:(UIPickerView*)pickerView
      didSelectRow:(NSInteger)row
       inComponent:(NSInteger)component {
    PlaySound(SoundDial);
    if (const NSInteger most = MostResolution(); row > most) {
        row = most;
        [pickerView selectRow:row inComponent:component animated:YES];
    }
    SetResolution(_game, row);
    NSIndexPath* const place = [NSIndexPath indexPathForRow:0 inSection:ResolutionSection];
    [self.tableView reloadRowsAtIndexPaths:@[ place ]
                          withRowAnimation:UITableViewRowAnimationNone];
}

@end
