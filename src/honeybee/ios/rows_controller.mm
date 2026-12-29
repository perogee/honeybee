// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <objc/runtime.h>
#import "honeybee/ios/look.h"
#import "honeybee/ios/own_keyboard.h"
#import "honeybee/ios/rows_controller.h"
#import "honeybee/ios/sounds.h"

// A row and what happens when it's tapped
@interface Row : NSObject
@property(nonatomic) UITableViewCell* cell;
@property(nonatomic, copy) void (^tapped)(void);
@end
@implementation Row
@end

@interface RowsSection ()
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* footer;
@property(nonatomic) NSMutableArray<Row*>* rows;
@property(nonatomic, copy) void (^moved)(NSUInteger from, NSUInteger to);
@end
@implementation RowsSection
@end

/// Asks with Honeybee's own keyboard when iOS would show its keyboard on its side.
@interface TextFieldAsker : NSObject <UITextFieldDelegate>
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) void (^commit)(NSString* text);
@end

@implementation TextFieldAsker
- (BOOL)textFieldShouldBeginEditing:(UITextField*)field {
    if (!NeedsOwnKeyboard(field)) {
        return YES;
    }
    __weak UITextField* weak_field = field;
    void (^const commit)(NSString*) = self.commit;
    AskWithOwnKeyboard(field.window, self.title ?: @"", nil, field.text, nil, nil, OwnKeyboardText,
                       @"Done",
                       ^(NSString* text) {
                         weak_field.text = text;
                         commit(text);
                       },
                       ^{
                       });
    return NO;
}
@end

namespace {
char g_asker_key; ///< Where a text field keeps its TextFieldAsker
} // Anonymous namespace

@implementation RowsController {
    NSMutableArray<RowsSection*>* _sections;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (self.dressed) {
        DressTable(self.tableView);
    }
}

- (void)tableView:(UITableView*)table
      willDisplayCell:(UITableViewCell*)cell
    forRowAtIndexPath:(NSIndexPath*)path {
    if (self.dressed) {
        DressCell(cell);
    }
}

- (void)tableView:(UITableView*)table
    willDisplayHeaderView:(UIView*)view
               forSection:(NSInteger)section {
    if (self.dressed) {
        DressHeader(view);
    }
}

- (void)tableView:(UITableView*)table
    willDisplayFooterView:(UIView*)view
               forSection:(NSInteger)section {
    if (self.dressed) {
        DressHeader(view);
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self rebuild];
}

- (void)rebuild {
    _sections = [NSMutableArray array];
    [self fill];
    [self.tableView reloadData];
}

- (void)fill {
}

- (RowsSection*)addSection:(NSString*)title footer:(NSString*)footer {
    RowsSection* section = [[RowsSection alloc] init];
    section.title = title;
    section.footer = footer;
    section.rows = [NSMutableArray array];
    [_sections addObject:section];
    return section;
}

- (void)addRowTo:(RowsSection*)section cell:(UITableViewCell*)cell tapped:(void (^)(void))tapped {
    Row* row = [[Row alloc] init];
    row.cell = cell;
    row.tapped = tapped;
    cell.selectionStyle =
        tapped ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    [section.rows addObject:row];
}

- (void)letRowsMoveIn:(RowsSection*)section then:(void (^)(NSUInteger from, NSUInteger to))then {
    section.moved = then;
}

- (void)addDoneButton {
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(close)];
}

- (void)close {
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (Row*)rowAt:(NSIndexPath*)path {
    return _sections[static_cast<NSUInteger>(path.section)].rows[static_cast<NSUInteger>(path.row)];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
    return static_cast<NSInteger>(_sections.count);
}

- (NSInteger)tableView:(UITableView*)table numberOfRowsInSection:(NSInteger)section {
    return static_cast<NSInteger>(_sections[static_cast<NSUInteger>(section)].rows.count);
}

- (NSString*)tableView:(UITableView*)table titleForHeaderInSection:(NSInteger)section {
    return _sections[static_cast<NSUInteger>(section)].title;
}

- (NSString*)tableView:(UITableView*)table titleForFooterInSection:(NSInteger)section {
    return _sections[static_cast<NSUInteger>(section)].footer;
}

- (UITableViewCell*)tableView:(UITableView*)table cellForRowAtIndexPath:(NSIndexPath*)path {
    return [self rowAt:path].cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (void (^const tapped)(void) = [self rowAt:path].tapped) {
        tapped();
    }
}

// Moving rows

- (BOOL)tableView:(UITableView*)table canMoveRowAtIndexPath:(NSIndexPath*)path {
    return _sections[static_cast<NSUInteger>(path.section)].moved != nil;
}

- (UITableViewCellEditingStyle)tableView:(UITableView*)table
           editingStyleForRowAtIndexPath:(NSIndexPath*)path {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView*)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath*)path {
    return NO;
}

- (NSIndexPath*)tableView:(UITableView*)table
    targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath*)from
                         toProposedIndexPath:(NSIndexPath*)to {
    if (to.section == from.section) {
        return to;
    }
    const NSInteger last = [self tableView:table numberOfRowsInSection:from.section] - 1;
    return [NSIndexPath indexPathForRow:to.section < from.section ? 0 : last
                              inSection:from.section];
}

- (void)tableView:(UITableView*)table
    moveRowAtIndexPath:(NSIndexPath*)from
           toIndexPath:(NSIndexPath*)to {
    RowsSection* const section = _sections[static_cast<NSUInteger>(from.section)];
    const auto old_row = static_cast<NSUInteger>(from.row);
    const auto new_row = static_cast<NSUInteger>(to.row);
    Row* const row = section.rows[old_row];
    [section.rows removeObjectAtIndex:old_row];
    [section.rows insertObject:row atIndex:new_row];
    if (old_row != new_row && section.moved) {
        section.moved(old_row, new_row);
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.view endEditing:YES]; // So that a text that's being typed counts
}

// Kinds of rows -------------------------------------------------------------------------------

- (UITableViewCell*)cellWithText:(NSString*)text detail:(NSString*)detail {
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                                   reuseIdentifier:nil];
    cell.textLabel.text = text;
    cell.detailTextLabel.text = detail;
    return cell;
}

- (void)addMenuTo:(RowsSection*)section
             text:(NSString*)text
           symbol:(NSString*)symbol
          actions:(NSArray<UIAction*>*)actions {
    UITableViewCell* cell = [self cellWithText:text detail:nil];
    cell.imageView.image = [UIImage systemImageNamed:symbol];
    UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = cell.contentView.bounds;
    button.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    button.accessibilityLabel = text;
    button.menu = [UIMenu menuWithTitle:@"" children:actions];
    button.showsMenuAsPrimaryAction = YES;
    [cell.contentView addSubview:button];
    [self addRowTo:section cell:cell tapped:nil];
}

/// Puts a view into a row, behind the text if there is one.
- (void)addRowTo:(RowsSection*)section text:(NSString*)text view:(UIView*)view {
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:view];
    NSLayoutXAxisAnchor* left = margins.leadingAnchor;
    if (text) {
        UILabel* label = [[UILabel alloc] init];
        label.text = text;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:label];
        [label.widthAnchor constraintEqualToConstant:120].active = YES;
        [label.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor].active = YES;
        [label.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor].active = YES;
        left = label.trailingAnchor;
    }
    [view.leadingAnchor constraintEqualToAnchor:left].active = YES;
    [view.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor].active = YES;
    [view.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor].active = YES;
    [self addRowTo:section cell:cell tapped:nil];
}

- (void)addStepperTo:(RowsSection*)section
                text:(NSString*)text
               value:(int)value
                from:(int)smallest
                  to:(int)biggest
             changed:(void (^)(int value))changed {
    UITableViewCell* const cell =
        [self cellWithText:text detail:[NSString stringWithFormat:@"%d", value]];
    UIStepper* const stepper = [[UIStepper alloc] init];
    stepper.minimumValue = smallest;
    stepper.maximumValue = biggest;
    stepper.value = value;
    stepper.autorepeat = NO; // The rows can be made anew after each step.
    stepper.accessibilityLabel = text;
    [stepper addAction:[UIAction actionWithHandler:^(UIAction* action) {
               changed(static_cast<int>(static_cast<UIStepper*>(action.sender).value));
             }]
        forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = stepper;
    [self addRowTo:section cell:cell tapped:nil];
}

- (void)addSliderTo:(RowsSection*)section
               text:(NSString*)text
              value:(float)value
               from:(float)smallest
                 to:(float)biggest
            changed:(void (^)(float value))changed {
    UISlider* slider = [[UISlider alloc] init];
    slider.minimumValue = smallest;
    slider.maximumValue = biggest;
    slider.value = value;
    slider.continuous = NO;
    [slider addAction:[UIAction actionWithHandler:^(UIAction* action) {
              changed(static_cast<UISlider*>(action.sender).value);
            }]
        forControlEvents:UIControlEventValueChanged];
    [self addRowTo:section text:text view:slider];
}

- (void)addSwitchTo:(RowsSection*)section
               text:(NSString*)text
                 on:(bool)on
            changed:(void (^)(bool on))changed {
    UISwitch* view = [[UISwitch alloc] init];
    view.on = on;
    [view addAction:[UIAction actionWithHandler:^(UIAction* action) {
            changed(static_cast<UISwitch*>(action.sender).on);
            PlaySound(SoundSwitch);
          }]
        forControlEvents:UIControlEventValueChanged];
    UITableViewCell* cell = [self cellWithText:text detail:nil];
    cell.accessoryView = view;
    [self addRowTo:section cell:cell tapped:nil];
}

- (void)addChoiceTo:(RowsSection*)section
            choices:(NSArray<NSString*>*)choices
             chosen:(NSInteger)chosen
            changed:(void (^)(NSInteger chosen))changed {
    UISegmentedControl* control = [[UISegmentedControl alloc] initWithItems:choices];
    control.selectedSegmentIndex = chosen;
    [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
               changed(static_cast<UISegmentedControl*>(action.sender).selectedSegmentIndex);
             }]
        forControlEvents:UIControlEventValueChanged];
    [self addRowTo:section text:nil view:control];
}

- (void)addTextFieldTo:(RowsSection*)section
                  text:(NSString*)text
                 value:(NSString*)value
               changed:(void (^)(NSString* value))changed {
    UITextField* field = [[UITextField alloc] init];
    __block NSString* last = value;
    field.text = value;
    field.placeholder = @"Nothing";
    field.returnKeyType = UIReturnKeyDone;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    void (^const commit)(NSString*) = ^(NSString* typed) {
      if (![typed isEqualToString:last]) {
          last = typed;
          changed(typed);
      }
    };
    [field addAction:[UIAction actionWithHandler:^(UIAction* action) {
             commit(static_cast<UITextField*>(action.sender).text ?: @"");
           }]
        forControlEvents:UIControlEventEditingDidEnd];
    TextFieldAsker* const asker = [[TextFieldAsker alloc] init];
    asker.title = text;
    asker.commit = commit;
    field.delegate = asker;
    objc_setAssociatedObject(field, &g_asker_key, asker, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // With this the keyboard closes when Done is tapped.
    [field addAction:[UIAction actionWithHandler:^(UIAction*){
                     }]
        forControlEvents:UIControlEventEditingDidEndOnExit];
    [self addRowTo:section text:text view:field];
}

@end
