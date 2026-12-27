// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "honeybee/ios/font_list.h"

@interface FontList () <UIDocumentPickerDelegate>
@end

@implementation FontList {
    std::vector<std::string> _own;
    std::string _current;
    UIButton* _import;
}

- (instancetype)initWithFonts:(const std::vector<std::string>&)own
                      current:(const std::string&)current {
    self = [super init];
    _own = own;
    _current = current;
    self.title = @"Font";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _import = [UIButton buttonWithType:UIButtonTypeSystem];
    [_import setTitle:@"Import Font" forState:UIControlStateNormal];
    [_import setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _import.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _import.backgroundColor = UIColor.systemBlueColor;
    _import.contentEdgeInsets = UIEdgeInsetsMake(12, 24, 12, 24);
    _import.layer.cornerRadius = 24;
    [_import addTarget:self
                  action:@selector(importFont)
        forControlEvents:UIControlEventTouchUpInside];
    _import.translatesAutoresizingMaskIntoConstraints = NO;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Above the list, not in it, so it stays where it is while the list scrolls
    UIView* const above = self.navigationController.view ?: self.view;
    [above addSubview:_import];
    [NSLayoutConstraint activateConstraints:@[
        [_import.centerXAnchor constraintEqualToAnchor:above.centerXAnchor],
        [_import.bottomAnchor constraintEqualToAnchor:above.safeAreaLayoutGuide.bottomAnchor
                                             constant:-12],
    ]];
    UIEdgeInsets insets = self.tableView.contentInset;
    insets.bottom = 70;
    self.tableView.contentInset = insets;
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_import removeFromSuperview];
}

- (UITableViewCell*)rowFor:(const std::string&)font look:(UIFont*)look {
    UITableViewCell* const cell = [self cellWithText:NameOfFont(font) detail:nil];
    cell.textLabel.font = look;
    cell.accessoryType =
        font == _current ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)fill {
    __weak FontList* weak_self = self;
    const CGFloat size = UIFont.labelFontSize;
    const auto add = [&](RowsSection* section, const std::string& font, UIFont* look) {
        const std::string chosen = font;
        [self addRowTo:section
                  cell:[self rowFor:font look:look]
                tapped:^{
                  [weak_self choose:chosen];
                }];
    };
    if (!_own.empty()) {
        RowsSection* const own = [self addSection:@"This Honeycomb" footer:nil];
        for (const std::string& font : _own) {
            add(own, font, self.fontOf ? self.fontOf(font, size) : nil);
        }
    }
    RowsSection* const installed = [self addSection:UIDevice.currentDevice.localizedModel
                                             footer:nil];
    add(installed, "", [UIFont systemFontOfSize:size weight:UIFontWeightSemibold]);
    NSArray<NSString*>* const families =
        [UIFont.familyNames sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    for (NSString* family in families) {
        add(installed, family.UTF8String ?: "", [UIFont fontWithName:family size:size]);
    }
}

- (void)choose:(const std::string&)font {
    _current = font;
    if (self.chosen) {
        self.chosen(font);
    }
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)importFont {
    UTType* const font = [UTType typeWithIdentifier:@"public.font"] ?: UTTypeData;
    UIDocumentPickerViewController* const picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ font ] asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    NSURL* const url = urls.firstObject;
    const BOOL scoped = [url startAccessingSecurityScopedResource];
    NSData* const data = url ? [NSData dataWithContentsOfURL:url] : nil;
    if (scoped) {
        [url stopAccessingSecurityScopedResource];
    }
    const auto file = ReadFontFile(data);
    if (!file) {
        [self tell:@"This file isn't a font Honeybee can use."];
        return;
    }
    if (!self.imported || !self.imported(*file)) {
        [self tell:@"This font is too big to fit in the honeycomb."];
        return;
    }
    if (std::ranges::find(_own, file->name) == _own.end()) {
        _own.push_back(file->name);
    }
    [self choose:file->name];
}

- (void)tell:(NSString*)message {
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:nil
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
