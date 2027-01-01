// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <optional>
#include <string>
#include <utility>
#include <vector>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "honeybee/ios/cheat_list.h"
#import "honeybee/ios/dialog.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/sounds.h"
#include "honeybee/saved_data.h"

using Honeybee::CheatEntry;

namespace {

NSString* const FormatText = @"Each line has to look like this:\n12345678 90ABCDEF";

NSString* Trimmed(NSString* text) {
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

/// Two numbers in each line again, for text that was typed without lines
NSString* InLines(NSString* text) {
    NSMutableString* const lines = [NSMutableString string];
    NSUInteger count = 0;
    NSCharacterSet* const blanks = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (NSString* word in [text componentsSeparatedByCharactersInSet:blanks]) {
        if (word.length) {
            [lines appendFormat:@"%@%@", count == 0 ? @"" : count % 2 ? @" " : @"\n", word];
            ++count;
        }
    }
    return lines;
}

/// What's in a file, or nothing if it isn't a list of cheats
std::optional<std::vector<CheatEntry>> CheatsIn(NSURL* file) {
    NSString* const kind = file.pathExtension.lowercaseString;
    if (![kind isEqualToString:@"txt"] && ![kind isEqualToString:@"cheat"]) {
        return std::nullopt;
    }
    NSNumber* size = nil;
    [file getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    constexpr unsigned long long MostBytes = 4 * 1024 * 1024;
    if (size.unsignedLongLongValue > MostBytes) {
        return std::nullopt;
    }
    NSData* const data = [NSData dataWithContentsOfURL:file];
    if (!data) {
        return std::nullopt;
    }
    NSString* const text =
        [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
            ?: [[NSString alloc] initWithData:data encoding:NSWindowsCP1252StringEncoding];
    return text ? Honeybee::ParseCheats(text.UTF8String) : std::nullopt;
}

} // Anonymous namespace

// The editor -------------------------------------------------------------------------------------

/// One box with the name, the description and the code
@interface CheatEditor : UIViewController <UITextFieldDelegate, UITextViewDelegate>
- (instancetype)initWithCheat:(const CheatEntry&)cheat
                        isNew:(bool)is_new
                         done:(bool (^)(const CheatEntry& cheat))done;
@end

@implementation CheatEditor {
    CheatEntry _cheat;
    bool _isNew;
    bool (^_done)(const CheatEntry&);
    UITextField* _name;
    UITextView* _about;
    UITextView* _code;
    UILabel* _hint;
}

- (instancetype)initWithCheat:(const CheatEntry&)cheat
                        isNew:(bool)is_new
                         done:(bool (^)(const CheatEntry& cheat))done {
    self = [super initWithNibName:nil bundle:nil];
    _cheat = cheat;
    _isNew = is_new;
    _done = [done copy];
    self.title = is_new ? @"New Cheat" : @"Edit Cheat";
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return Upright();
}

- (UITextView*)textView:(NSString*)text font:(UIFont*)font {
    UITextView* const view = [[UITextView alloc] init];
    view.text = text;
    view.font = font;
    view.textColor = CreamColor();
    view.backgroundColor = UIColor.clearColor;
    view.textContainerInset = UIEdgeInsetsMake(12, 15, 12, 15);
    view.delegate = self;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    return view;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    for (UIView* view in @[ [[HoneycombBackground alloc] init], [[BottomFade alloc] init] ]) {
        view.frame = self.view.bounds;
        view.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view addSubview:view];
    }
    __weak CheatEditor* const weak_self = self;
    AskBeforeLeaving(self, ^bool {
      return [weak_self changed];
    });
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                                                      target:self
                                                      action:@selector(save)];

    UIView* const box = [[UIView alloc] init];
    box.backgroundColor = [NightColor() colorWithAlphaComponent:0.72];
    box.layer.cornerRadius = 28;
    box.clipsToBounds = YES;
    box.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:box];

    UIColor* const gray = [UIColor colorWithWhite:0.6 alpha:0.7];
    _name = [[UITextField alloc] init];
    _name.text = @(_cheat.name.c_str());
    _name.font = LookFont(20, LookMedium);
    _name.textColor = CreamColor();
    _name.attributedPlaceholder =
        [[NSAttributedString alloc] initWithString:@"Name"
                                        attributes:@{NSForegroundColorAttributeName : gray}];
    _name.accessibilityLabel = @"Name";
    _name.returnKeyType = UIReturnKeyNext;
    _name.delegate = self;
    _name.translatesAutoresizingMaskIntoConstraints = NO;
    _about = [self textView:@(_cheat.description.c_str()) font:LookFont(16, LookRegular)];
    _about.accessibilityLabel = @"Description";
    _hint = MakeLabel(@"Write description here", 16, LookRegular, gray);
    _hint.textAlignment = NSTextAlignmentNatural;
    _hint.isAccessibilityElement = NO;
    _code = [self textView:@(_cheat.code.c_str())
                      font:[UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightRegular]];
    _code.accessibilityLabel = @"Cheat";
    _code.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    _code.autocorrectionType = UITextAutocorrectionTypeNo;
    _code.spellCheckingType = UITextSpellCheckingTypeNo;
    _code.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    NSMutableArray<DashedLine*>* const lines = [NSMutableArray array];
    for (int i = 0; i < 2; ++i) {
        DashedLine* const line = [[DashedLine alloc] init];
        line.lineWidth = 1.5;
        line.color = AmberColor();
        line.unsteady = true;
        line.toTheRight = i == 1;
        line.translatesAutoresizingMaskIntoConstraints = NO;
        [lines addObject:line];
    }
    for (UIView* view in @[ _name, lines[0], _about, _hint, lines[1], _code ]) {
        [box addSubview:view];
    }
    UILayoutGuide* const safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint* const about_height =
        [_about.heightAnchor constraintEqualToAnchor:box.heightAnchor multiplier:0.27];
    about_height.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint* const width =
        [box.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-32];
    width.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [box.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        width,
        [box.widthAnchor constraintLessThanOrEqualToConstant:620],
        [box.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [box.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor
                                         constant:-16],
        [_name.topAnchor constraintEqualToAnchor:box.topAnchor],
        [_name.heightAnchor constraintEqualToConstant:60],
        [_name.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:20],
        [_name.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-20],
        [lines[0].topAnchor constraintEqualToAnchor:_name.bottomAnchor],
        [_about.topAnchor constraintEqualToAnchor:lines[0].bottomAnchor],
        about_height,
        [_about.heightAnchor constraintGreaterThanOrEqualToConstant:64],
        [_hint.topAnchor constraintEqualToAnchor:_about.topAnchor constant:12],
        [_hint.leadingAnchor constraintEqualToAnchor:_about.leadingAnchor constant:20],
        [lines[1].topAnchor constraintEqualToAnchor:_about.bottomAnchor],
        [_code.topAnchor constraintEqualToAnchor:lines[1].bottomAnchor],
        [_code.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
    ]];
    for (UIView* view in @[ lines[0], _about, lines[1], _code ]) {
        [view.leadingAnchor constraintEqualToAnchor:box.leadingAnchor].active = YES;
        [view.trailingAnchor constraintEqualToAnchor:box.trailingAnchor].active = YES;
    }
    for (DashedLine* line in lines) {
        [line.heightAnchor constraintEqualToConstant:8].active = YES;
    }
    [self showHint];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    SetSwipesBack(self, false);
    if (_isNew && !NeedsOwnKeyboard(self.view)) {
        [_name becomeFirstResponder];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    SetSwipesBack(self, true);
}

- (void)showHint {
    _hint.hidden = _about.text.length > 0;
}

- (void)textViewDidChange:(UITextView*)view {
    [self showHint];
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
    [_about becomeFirstResponder];
    return NO;
}

/// Where iOS would show its keyboard on its side
- (void)askFor:(NSString*)title text:(NSString*)text then:(void (^)(NSString*))then {
    AskWithOwnKeyboard(self.view.window, title, nil, text, nil, nil, OwnKeyboardText, @"Done", then,
                       ^{
                       });
}

- (BOOL)textFieldShouldBeginEditing:(UITextField*)field {
    if (!NeedsOwnKeyboard(self.view)) {
        return YES;
    }
    [self askFor:@"Name"
            text:field.text
            then:^(NSString* text) {
              field.text = text;
            }];
    return NO;
}

- (BOOL)textViewShouldBeginEditing:(UITextView*)view {
    if (!NeedsOwnKeyboard(self.view)) {
        return YES;
    }
    const bool code = view == _code;
    __weak CheatEditor* const weak_self = self;
    [self askFor:code ? @"Cheat" : @"Description"
            text:[view.text stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
            then:^(NSString* text) {
              view.text = code ? InLines(text) : text;
              [weak_self showHint];
            }];
    return NO;
}

/// As it's written now
- (CheatEntry)written {
    CheatEntry cheat = _cheat;
    cheat.name = Trimmed(_name.text).UTF8String ?: "";
    cheat.description = Trimmed(_about.text).UTF8String ?: "";
    cheat.code = Trimmed(_code.text).UTF8String ?: "";
    return cheat;
}

- (bool)changed {
    return !([self written] == _cheat);
}

- (void)save {
    CheatEntry cheat = [self written];
    if (cheat.name.empty()) {
        ShowNotice(self.view.window, @"The cheat needs a name", nil);
        return;
    }
    const auto code = Honeybee::TidyCheatCode(cheat.code);
    if (!code) {
        ShowNotice(self.view.window, @"The cheat can't be read", FormatText);
        return;
    }
    cheat.code = *code;
    [self.view endEditing:YES];
    if (_done(cheat)) {
        PlaySound(SoundConfirm);
        [self.navigationController popViewControllerAnimated:YES];
    }
}

@end

// The list ---------------------------------------------------------------------------------------

@interface CheatList () <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@end

@implementation CheatList {
    u64 _game;
    std::vector<CheatEntry> _cheats;
    UITableView* _table;
}

- (instancetype)initWithGame:(u64)game {
    self = [super initWithNibName:nil bundle:nil];
    _game = game;
    self.title = @"Cheats";
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return Upright();
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _cheats = Honeybee::ReadCheats(_game);
    _table = [[UITableView alloc] initWithFrame:self.view.bounds
                                          style:UITableViewStyleInsetGrouped];
    _table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _table.dataSource = self;
    _table.delegate = self;
    DressTable(_table);
    [self.view addSubview:_table];

    __weak CheatList* const weak_self = self;
    LookButton* const create = [[LookButton alloc] initWithTitle:@"Create New"
                                                            main:true
                                                            size:18
                                                          tapped:^{
                                                            [weak_self edit:-1];
                                                          }];
    create.sound = SoundTap;
    LookButton* const import = [[LookButton alloc] initWithTitle:@"Import Entry"
                                                            main:false
                                                            size:18
                                                          tapped:^{
                                                            [weak_self pickFile];
                                                          }];
    // The rows go on behind them.
    create.backgroundColor = [UIColor colorWithRed:0.52 green:0.43 blue:0.18 alpha:1];
    import.backgroundColor = [UIColor colorWithRed:0.17 green:0.14 blue:0.07 alpha:1];
    UIStackView* const buttons =
        [[UIStackView alloc] initWithArrangedSubviews:@[ create, import ]];
    buttons.spacing = 10;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:buttons];
    UILayoutGuide* const safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint* const width =
        [buttons.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-40];
    width.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [buttons.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        width,
        [buttons.widthAnchor constraintLessThanOrEqualToConstant:460],
        [buttons.heightAnchor constraintEqualToConstant:50],
        [buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10],
    ]];
    _table.contentInset = UIEdgeInsetsMake(0, 0, 76, 0);
    _table.verticalScrollIndicatorInsets = _table.contentInset;
}

/// If it can't be saved, everything stays as it was.
- (bool)changeTo:(std::vector<CheatEntry>)cheats {
    if (!Honeybee::WriteCheats(_game, cheats)) {
        ShowNotice(self.view.window, @"The cheats couldn't be saved", nil);
        return false;
    }
    _cheats = std::move(cheats);
    return true;
}

// The rows ---------------------------------------------------------------------------------------

- (NSInteger)tableView:(UITableView*)table numberOfRowsInSection:(NSInteger)section {
    return static_cast<NSInteger>(_cheats.size());
}

- (void)show:(bool)on in:(UITableViewCell*)cell {
    UIImageView* const box = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:on ? @"checkmark.square.fill" : @"square"
                              withConfiguration:[UIImageSymbolConfiguration
                                                    configurationWithPointSize:24]]];
    box.tintColor = on ? AmberColor() : [CreamColor() colorWithAlphaComponent:0.5];
    cell.accessoryView = box;
    cell.accessibilityValue = on ? @"On" : @"Off";
}

- (UITableViewCell*)tableView:(UITableView*)table cellForRowAtIndexPath:(NSIndexPath*)place {
    const CheatEntry& cheat = _cheats[static_cast<std::size_t>(place.row)];
    UITableViewCell* const cell =
        [table dequeueReusableCellWithIdentifier:@"cheat"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"cheat"];
    cell.textLabel.text = @(cheat.name.c_str());
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.text = @(cheat.description.c_str());
    cell.detailTextLabel.numberOfLines = 0;
    [self show:cheat.enabled in:cell];
    return cell;
}

- (void)tableView:(UITableView*)table
      willDisplayCell:(UITableViewCell*)cell
    forRowAtIndexPath:(NSIndexPath*)place {
    DressCell(cell);
    if (cell.detailTextLabel.text.length) {
        cell.detailTextLabel.font = LookFont(13, LookRegular);
    }
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)place {
    [table deselectRowAtIndexPath:place animated:YES];
    std::vector<CheatEntry> cheats = _cheats;
    CheatEntry& cheat = cheats[static_cast<std::size_t>(place.row)];
    cheat.enabled = !cheat.enabled;
    const bool on = cheat.enabled;
    if ([self changeTo:std::move(cheats)]) {
        PlaySound(SoundSwitch);
        [self show:on in:[table cellForRowAtIndexPath:place]];
    }
}

- (UISwipeActionsConfiguration*)tableView:(UITableView*)table
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath*)place {
    __weak CheatList* const weak_self = self;
    // The first one is at the edge. Swiping all the way does it.
    UIContextualAction* const remove = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:@"Delete"
                          handler:^(UIContextualAction*, UIView*, void (^done)(BOOL)) {
                            done([weak_self remove:place]);
                          }];
    UIContextualAction* const edit = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:@"Edit"
                          handler:^(UIContextualAction*, UIView*, void (^done)(BOOL)) {
                            done(YES);
                            [weak_self edit:place.row];
                          }];
    edit.backgroundColor = [UIColor colorWithRed:0.69 green:0.52 blue:0.08 alpha:1];
    UISwipeActionsConfiguration* const actions =
        [UISwipeActionsConfiguration configurationWithActions:@[ remove, edit ]];
    actions.performsFirstActionWithFullSwipe = YES;
    return actions;
}

- (bool)remove:(NSIndexPath*)place {
    std::vector<CheatEntry> cheats = _cheats;
    if (place.row >= static_cast<NSInteger>(cheats.size())) {
        return false;
    }
    cheats.erase(cheats.begin() + place.row);
    if (![self changeTo:std::move(cheats)]) {
        return false;
    }
    PlaySound(SoundBack);
    [_table deleteRowsAtIndexPaths:@[ place ] withRowAnimation:UITableViewRowAnimationLeft];
    return true;
}

// Writing and importing --------------------------------------------------------------------------

/// Below 0 is a new one.
- (void)edit:(NSInteger)row {
    __weak CheatList* const weak_self = self;
    CheatEntry cheat;
    if (row >= 0) {
        cheat = _cheats[static_cast<std::size_t>(row)];
    } else {
        cheat.enabled = true;
    }
    CheatEditor* const editor =
        [[CheatEditor alloc] initWithCheat:cheat
                                     isNew:row < 0
                                      done:^bool(const CheatEntry& written) {
                                        return [weak_self put:written at:row];
                                      }];
    [self.navigationController pushViewController:editor animated:YES];
}

- (bool)put:(const CheatEntry&)cheat at:(NSInteger)row {
    std::vector<CheatEntry> cheats = _cheats;
    if (row < 0) {
        cheats.push_back(cheat);
    } else {
        cheats[static_cast<std::size_t>(row)] = cheat;
    }
    if (![self changeTo:std::move(cheats)]) {
        return false;
    }
    [_table reloadData];
    return true;
}

- (void)pickFile {
    // Not only .txt and .cheat, as iOS doesn't know the second kind.
    UIDocumentPickerViewController* const picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeData ]
                                                                    asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController*)picker
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    [self addCheatsFrom:urls.firstObject];
}

- (void)addCheatsFrom:(NSURL*)file {
    const auto found = CheatsIn(file);
    if (!found) {
        PlaySound(SoundBack);
        ShowNotice(self.view.window, @"This file can't be imported",
                   @"It isn't a .txt or .cheat file with cheats in the right format.");
        return;
    }
    std::vector<CheatEntry> cheats = _cheats;
    for (const CheatEntry& cheat : *found) {
        const bool known = std::ranges::any_of(cheats, [&](const CheatEntry& other) {
            return other.name == cheat.name && other.code == cheat.code;
        });
        if (!known) {
            cheats.push_back(cheat);
        }
    }
    if ([self changeTo:std::move(cheats)]) {
        PlaySound(SoundConfirm);
        [_table reloadData];
    }
}

@end
