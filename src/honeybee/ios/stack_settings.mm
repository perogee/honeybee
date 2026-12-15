// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import "honeybee/ios/stack_settings.h"

@implementation StackSettings {
    Honeybee::Stack _stack;
    NSMutableArray<NSString*>* _order;
}

- (instancetype)initWithStack:(const Honeybee::Stack&)stack
                        order:(const std::vector<std::string>&)order {
    self = [super init];
    _stack = stack;
    _order = [NSMutableArray array];
    for (const std::string& name : order) {
        [_order addObject:@(name.c_str()) ?: @"Cell"];
    }
    self.title = @"Stack";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.editing = YES; // Shows the handles for changing the order.
    self.tableView.allowsSelectionDuringEditing = YES;
    [self addDoneButton];
}

- (void)change:(void (^)(Honeybee::Stack& stack))change {
    change(_stack);
    _stack = self.stackChanged(_stack);
}

- (Honeybee::Triggers)triggers {
    return {_stack.hook, {}};
}

- (void)setTriggers:(const Honeybee::Triggers&)triggers {
    const Honeybee::Hook hook = triggers.show;
    [self change:^(Honeybee::Stack& stack) {
      stack.hook = hook;
    }];
    [self rebuild];
}

- (void)fill {
    __weak StackSettings* weak_self = self;
    [self addTextFieldTo:[self addSection:nil footer:nil]
                    text:@"Name"
                   value:@(_stack.name.c_str())
                 changed:^(NSString* value) {
                   [weak_self change:^(Honeybee::Stack& stack) {
                     stack.name = value.UTF8String ?: "";
                   }];
                   [weak_self rebuild];
                 }];
    [self addTriggers];
    [self addSliderTo:[self addSection:nil footer:nil]
                 text:@"Opacity"
                value:_stack.opacity
                 from:0
                   to:1
              changed:^(float value) {
                [weak_self change:^(Honeybee::Stack& stack) {
                  stack.opacity = value;
                }];
              }];
    if (_order.count < 2) {
        return;
    }
    RowsSection* section = [self addSection:@"Order" footer:nil];
    for (NSString* name in _order) {
        [self addRowTo:section cell:[self cellWithText:name detail:nil] tapped:nil];
    }
    [self letRowsMoveIn:section
                   then:^(NSUInteger from, NSUInteger to) {
                     [weak_self moveFrom:from to:to];
                   }];
}

- (void)moveFrom:(NSUInteger)from to:(NSUInteger)to {
    NSString* const name = _order[from];
    [_order removeObjectAtIndex:from];
    [_order insertObject:name atIndex:to];
    self.orderChanged(from, to);
}

@end
