// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <string>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "honeybee/ios/dialog.h"
#import "honeybee/ios/honeycomb_options.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/sounds.h"

namespace {

/// The phone with the 3DS's screens on it, the way the honeycomb shows them
UIImage* PictureOf(const Honeybee::Honeycomb& honeycomb) {
    static constexpr CGFloat Size = 34; // The long side of the phone
    const CGFloat ratio = honeycomb.width > 0 && honeycomb.height > 0
                              ? std::min(honeycomb.width, honeycomb.height) /
                                    std::max(honeycomb.width, honeycomb.height)
                              : 0.5;
    const CGSize phone =
        honeycomb.landscape ? CGSizeMake(Size, Size * ratio) : CGSizeMake(Size * ratio, Size);
    const CGSize canvas = CGSizeMake(Size + 4, Size + 4);
    const CGRect outline =
        CGRectMake((canvas.width - phone.width) / 2, (canvas.height - phone.height) / 2,
                   phone.width, phone.height);
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:canvas];
    UIImage* picture = [renderer imageWithActions:^(UIGraphicsImageRendererContext*) {
      UIBezierPath* body = [UIBezierPath bezierPathWithRoundedRect:outline cornerRadius:4];
      body.lineWidth = 1.5;
      [UIColor.blackColor setStroke];
      [body stroke];
      const CGFloat scale_x = phone.width / std::max(honeycomb.width, 1.0f);
      const CGFloat scale_y = phone.height / std::max(honeycomb.height, 1.0f);
      [UIColor.blackColor setFill];
      for (const auto& screen : {honeycomb.top_screen, honeycomb.bottom_screen}) {
          if (!screen) {
              continue;
          }
          const Honeybee::Rect& rect = screen->rect;
          const CGRect place =
              CGRectMake(outline.origin.x + rect.x * scale_x, outline.origin.y + rect.y * scale_y,
                         rect.width * scale_x, rect.height * scale_y);
          UIRectFill(CGRectInset(place, 1.5, 1.5));
      }
    }];
    return [picture imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

NSString* LabelOf(Honeybee::Arrangement arrangement) {
    switch (arrangement) {
    case Honeybee::Arrangement::Portrait:
        return @"Portrait";
    case Honeybee::Arrangement::OneScreen:
        return @"Landscape, one screen";
    case Honeybee::Arrangement::SideBySide:
        return @"Landscape, side by side";
    case Honeybee::Arrangement::Stacked:
        return @"Landscape, big top screen over a small bottom screen";
    }
    return nil;
}

} // Anonymous namespace

@implementation HoneycombOptions {
    NSArray<UIImage*>* _pictures;
    Honeybee::Arrangement _chosen;
    bool _canSwitch;
    bool _locked;
}

- (instancetype)initWithModels:(const Arrangements&)models
                        chosen:(Honeybee::Arrangement)chosen
                     canSwitch:(bool)can_switch
                        locked:(bool)locked {
    self = [super init];
    NSMutableArray<UIImage*>* pictures = [NSMutableArray array];
    for (std::size_t i = 0; i < models.size(); ++i) {
        UIImage* picture = PictureOf(models[i]);
        picture.accessibilityLabel = LabelOf(static_cast<Honeybee::Arrangement>(i));
        [pictures addObject:picture];
    }
    _pictures = pictures;
    _chosen = chosen;
    _canSwitch = can_switch;
    _locked = locked;
    self.title = @"Options";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self addDoneButton];
}

- (void)fill {
    UISegmentedControl* choice = [[UISegmentedControl alloc] initWithItems:_pictures];
    choice.selectedSegmentIndex = static_cast<NSInteger>(_chosen);
    choice.enabled = !_locked;
    __weak HoneycombOptions* weak_self = self;
    [choice addAction:[UIAction actionWithHandler:^(UIAction* action) {
              const auto index =
                  static_cast<UISegmentedControl*>(action.sender).selectedSegmentIndex;
              [weak_self choose:static_cast<Honeybee::Arrangement>(index)];
            }]
        forControlEvents:UIControlEventValueChanged];
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    choice.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:choice];
    [NSLayoutConstraint activateConstraints:@[
        [choice.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [choice.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [choice.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [choice.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
        [choice.heightAnchor constraintEqualToConstant:48],
    ]];
    [self addRowTo:[self addSection:nil footer:nil] cell:cell tapped:nil];

    RowsSection* const section = [self addSection:nil footer:nil];
    const auto add = [&](RowsSection* to, NSString* text, bool possible, bool red,
                         void (^tapped)(void)) {
        UITableViewCell* row = [self cellWithText:text detail:nil];
        if (red) {
            row.textLabel.textColor =
                possible ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
        } else {
            row.textLabel.enabled = possible;
        }
        void (^const what)(void) = [tapped copy];
        void (^action)(void) = nil;
        if (possible) {
            action = ^{
              [weak_self close:what];
            };
        }
        [self addRowTo:to cell:row tapped:action];
    };
    // The blocks are read when a row is tapped, so they can be set after this.
    const bool locked = _locked;
    add(section, @"Switch Honeycomb", _canSwitch, false, ^{
      if (weak_self.switchTapped) {
          weak_self.switchTapped();
      }
    });
    add(section, @"Browse Honeycombs Online", true, false, ^{
      if (weak_self.sharedTapped) {
          weak_self.sharedTapped();
      }
    });
    add(section, @"Import Honeycomb", true, false, ^{
      if (weak_self.importTapped) {
          weak_self.importTapped();
      }
    });
    RowsSection* const own = [self addSection:nil footer:nil];
    add(own, @"Share Honeycomb", !locked, false, ^{
      if (weak_self.shareTapped) {
          weak_self.shareTapped();
      }
    });
    add(own, @"Export Honeycomb", !locked, false, ^{
      if (weak_self.exportTapped) {
          weak_self.exportTapped();
      }
    });
    add(own, @"Rename Honeycomb", !locked, false, ^{
      if (weak_self.renameTapped) {
          weak_self.renameTapped();
      }
    });
    add(own, @"Description", !locked, false, ^{
      if (weak_self.descriptionTapped) {
          weak_self.descriptionTapped();
      }
    });
    RowsSection* const resets = [self addSection:nil footer:nil];
    add(resets, @"Reset Current Layout", !locked, true, ^{
      if (weak_self.resetLayoutTapped) {
          weak_self.resetLayoutTapped();
      }
    });
    add(resets, @"Reset Honeycomb", !locked, true, ^{
      if (weak_self.resetTapped) {
          weak_self.resetTapped();
      }
    });
    add(resets, @"Delete Honeycomb", !locked, true, ^{
      if (weak_self.deleteTapped) {
          weak_self.deleteTapped();
      }
    });
}

- (void)choose:(Honeybee::Arrangement)arrangement {
    void (^const chosen)(Honeybee::Arrangement) = self.arrangementChosen;
    [self close:^{
      chosen(arrangement);
    }];
}

/// Closes, then does that.
- (void)close:(void (^)(void))then {
    void (^const after)(void) = [then copy];
    [self.presentingViewController dismissViewControllerAnimated:YES completion:after];
}

@end

// ---------------------------------------------------------------------------------------------

/// Stays until a file is chosen or the picker is closed.
@interface HoneycombFilePicker : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, copy) void (^then)
    (std::optional<Honeybee::Honeycomb> honeycomb, NSString* error);
@property(nonatomic, strong) HoneycombFilePicker* keepAlive;
@end

@implementation HoneycombFilePicker

- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    NSURL* const url = urls.firstObject;
    const BOOL scoped = [url startAccessingSecurityScopedResource];
    NSData* const data = url ? [NSData dataWithContentsOfURL:url] : nil;
    if (scoped) {
        [url stopAccessingSecurityScopedResource];
    }
    std::string error;
    std::optional<Honeybee::Honeycomb> honeycomb;
    if (!data) {
        error = "The file couldn't be read.";
    } else {
        honeycomb = Honeybee::ReadHoneycomb(
            {static_cast<const char*>(data.bytes), static_cast<std::size_t>(data.length)}, error);
    }
    if (self.then) {
        NSString* const reason = honeycomb ? nil : (@(error.c_str()) ?: @"");
        self.then(std::move(honeycomb), reason);
    }
    self.keepAlive = nil;
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
    self.keepAlive = nil;
}

@end

void AskForHoneycombName(UIViewController* from, UIView* turned, NSString* title, NSString* current,
                         NSString* button, void (^then)(NSString* name)) {
    if (turned || NeedsOwnKeyboard(from.view)) {
        // iOS would show its keyboard on its side.
        void (^const named)(NSString*) = [then copy];
        AskWithOwnKeyboard(
            turned ?: from.view.window, title, nil, current, current, nil, OwnKeyboardText, button,
            ^(NSString* text) {
              NSString* const typed =
                  [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
              named(typed.length > 0 ? typed : current);
            },
            ^{
            });
        return;
    }
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
      field.text = current;
      field.placeholder = current;
      field.clearButtonMode = UITextFieldViewModeWhileEditing;
      field.autocapitalizationType = UITextAutocapitalizationTypeWords;
    }];
    __weak UIAlertController* weak_alert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    UIAlertAction* const done = [UIAlertAction
        actionWithTitle:button
                  style:UIAlertActionStyleDefault
                handler:^(UIAlertAction*) {
                  NSString* const typed = [weak_alert.textFields.firstObject.text
                      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                  then(typed.length > 0 ? typed : current);
                }];
    [alert addAction:done];
    alert.preferredAction = done;
    [from presentViewController:alert animated:YES completion:nil];
}

void PickHoneycombFile(UIViewController* from,
                       void (^then)(std::optional<Honeybee::Honeycomb> honeycomb,
                                    NSString* error)) {
    HoneycombFilePicker* const delegate = [[HoneycombFilePicker alloc] init];
    delegate.then = then;
    delegate.keepAlive = delegate;
    UIDocumentPickerViewController* const picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeData ]
                                                                    asCopy:YES];
    picker.delegate = delegate;
    [from presentViewController:picker animated:YES completion:nil];
}

void ShareHoneycombFile(UIViewController* from, NSURL* file, UIView* source) {
    UIActivityViewController* const share =
        [[UIActivityViewController alloc] initWithActivityItems:@[ file ]
                                          applicationActivities:nil];
    share.popoverPresentationController.sourceView = source;
    share.popoverPresentationController.sourceRect = source.bounds;
    [from presentViewController:share animated:YES completion:nil];
}

void AskToDeleteHoneycomb(UIViewController* from, NSString* name, void (^then)(void)) {
    ShowDialog(from.view.window, [NSString stringWithFormat:@"Delete \u201C%@\u201D?", name],
               @"It can't be brought back.", nil,
               @[
                   [DialogButton title:@"Delete" style:DialogRed],
                   [DialogButton title:@"Cancel" style:DialogPlain],
               ],
               ^(NSInteger button) {
                 if (button == 0) {
                     then();
                 }
               });
}

void AskForArrangement(UIView* host, const Arrangements& models, bool landscape,
                       void (^then)(std::optional<Honeybee::Arrangement> arrangement)) {
    UIStackView* const row = [[UIStackView alloc] init];
    row.spacing = 10;
    row.distribution = UIStackViewDistributionFillEqually;
    void (^const chosen)(std::optional<Honeybee::Arrangement>) = [then copy];
    __block __weak Dialog* dialog = nil;
    for (std::size_t i = 0; i < models.size(); ++i) {
        const auto arrangement = static_cast<Honeybee::Arrangement>(i);
        UIButton* const tile = [UIButton buttonWithType:UIButtonTypeCustom];
        [tile setImage:PictureOf(models[i]) forState:UIControlStateNormal];
        tile.tintColor = CreamColor();
        tile.backgroundColor = BrownColor();
        tile.layer.cornerRadius = 14;
        tile.accessibilityLabel = LabelOf(arrangement);
        tile.enabled = models[i].landscape == landscape;
        tile.alpha = tile.enabled ? 1 : 0.3;
        [tile.heightAnchor constraintEqualToConstant:64].active = YES;
        [tile addAction:[UIAction actionWithHandler:^(UIAction*) {
                PlaySound(SoundConfirm);
                [dialog close];
                chosen(arrangement);
              }]
            forControlEvents:UIControlEventTouchUpInside];
        [row addArrangedSubview:tile];
    }
    dialog = ShowDialog(host, @"Choose Layout", nil, nil, row,
                        @[ [DialogButton title:@"Cancel" style:DialogPlain] ], ^(NSInteger) {
                          chosen(std::nullopt);
                        });
}

void AskToUseForThisGame(UIViewController* from, void (^then)(void)) {
    ShowDialog(from.view.window, @"Made for another game", @"Use it for this game anyway?", nil,
               @[
                   [DialogButton title:@"Use It" style:DialogMain],
                   [DialogButton title:@"Cancel" style:DialogPlain],
               ],
               ^(NSInteger button) {
                 if (button == 0) {
                     then();
                 }
               });
}

// ---------------------------------------------------------------------------------------------

/// A text of at most Honeybee::MaxDescription characters
@interface DescriptionEditor : UIViewController <UITextViewDelegate>
@property(nonatomic, copy) NSString* text;
@property(nonatomic, copy) void (^saved)(NSString* description);
@end

@implementation DescriptionEditor {
    UITextView* _field;
    UILabel* _count;
}

/// Characters as the file counts them
static NSUInteger CharactersIn(NSString* text) {
    return [text lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Description";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                      target:self
                                                      action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                                                      target:self
                                                      action:@selector(save)];
    _field = [[UITextView alloc] init];
    _field.text = self.text ?: @"";
    _field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _field.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    _field.layer.cornerRadius = 10;
    _field.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 8);
    _field.delegate = self;
    _count = [[UILabel alloc] init];
    _count.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _count.textColor = UIColor.secondaryLabelColor;
    _count.textAlignment = NSTextAlignmentRight;
    for (UIView* view in @[ _field, _count ]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:view];
    }
    UILayoutGuide* const safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_field.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [_field.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [_field.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [_field.heightAnchor constraintEqualToConstant:180],
        [_count.trailingAnchor constraintEqualToAnchor:_field.trailingAnchor],
        [_count.topAnchor constraintEqualToAnchor:_field.bottomAnchor constant:6],
    ]];
    [self showCount];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_field becomeFirstResponder];
}

- (void)showCount {
    _count.text = [NSString stringWithFormat:@"%lu/%zu",
                                             static_cast<unsigned long>(CharactersIn(_field.text)),
                                             Honeybee::MaxDescription];
}

- (BOOL)textView:(UITextView*)textView
    shouldChangeTextInRange:(NSRange)range
            replacementText:(NSString*)text {
    NSString* const result = [textView.text stringByReplacingCharactersInRange:range
                                                                    withString:text];
    return CharactersIn(result) <= Honeybee::MaxDescription;
}

- (void)textViewDidChange:(UITextView*)textView {
    [self showCount];
}

- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)save {
    NSString* const text = [_field.text
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    void (^const saved)(NSString*) = self.saved;
    [self dismissViewControllerAnimated:YES
                             completion:^{
                               if (saved) {
                                   saved(text);
                               }
                             }];
}

@end

void EditHoneycombDescription(UIViewController* from, UIView* turned, NSString* current,
                              void (^then)(NSString* description)) {
    if (turned || NeedsOwnKeyboard(from.view)) {
        // iOS would show its keyboard on its side.
        void (^const saved)(NSString*) = [then copy];
        AskWithOwnKeyboard(
            turned ?: from.view.window, @"Description", nil, current, nil, nil, OwnKeyboardText,
            @"Save",
            ^(NSString* text) {
              NSString* const trimmed = [text
                  stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
              saved(@(Honeybee::CutText(trimmed.UTF8String ?: "", Honeybee::MaxDescription).c_str())
                        ?: @"");
            },
            ^{
            });
        return;
    }
    DescriptionEditor* const editor = [[DescriptionEditor alloc] init];
    editor.text = current;
    editor.saved = then;
    UINavigationController* const navigation =
        [[UINavigationController alloc] initWithRootViewController:editor];
    [from presentViewController:navigation animated:YES completion:nil];
}
