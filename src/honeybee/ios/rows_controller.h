// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>

@interface RowsSection : NSObject
@end

/// A list whose rows are made by `fill`, for settings
@interface RowsController : UITableViewController
/// In the look of the menus outside of games. To be set before it's shown
@property(nonatomic) bool dressed;
/// Subclasses add their sections and rows here.
- (void)fill;
/// Makes all rows anew.
- (void)rebuild;

- (RowsSection*)addSection:(NSString*)title footer:(NSString*)footer;
- (void)addRowTo:(RowsSection*)section cell:(UITableViewCell*)cell tapped:(void (^)(void))tapped;
/// Rows can be dragged to other places in this section. The list has to be in its editing mode.
- (void)letRowsMoveIn:(RowsSection*)section then:(void (^)(NSUInteger from, NSUInteger to))then;
/// Puts a button that closes these settings at the top.
- (void)addDoneButton;

/// A row with a text, and something to the right of it
- (UITableViewCell*)cellWithText:(NSString*)text detail:(NSString*)detail;
/// A row that opens a menu
- (void)addMenuTo:(RowsSection*)section
             text:(NSString*)text
           symbol:(NSString*)symbol
          actions:(NSArray<UIAction*>*)actions;
/// `changed` is called when the finger lifts.
- (void)addSliderTo:(RowsSection*)section
               text:(NSString*)text
              value:(float)value
               from:(float)smallest
                 to:(float)biggest
            changed:(void (^)(float value))changed;
/// Whole numbers, one more or less at a time
- (void)addStepperTo:(RowsSection*)section
                text:(NSString*)text
               value:(int)value
                from:(int)smallest
                  to:(int)biggest
             changed:(void (^)(int value))changed;
- (void)addSwitchTo:(RowsSection*)section
               text:(NSString*)text
                 on:(bool)on
            changed:(void (^)(bool on))changed;
- (void)addChoiceTo:(RowsSection*)section
            choices:(NSArray<NSString*>*)choices
             chosen:(NSInteger)chosen
            changed:(void (^)(NSInteger chosen))changed;
- (void)addTextFieldTo:(RowsSection*)section
                  text:(NSString*)text
                 value:(NSString*)value
               changed:(void (^)(NSString* value))changed;
@end
