// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <optional>
#include <set>
#include <utility>
#include <vector>
#import "honeybee/ios/editor_view.h"

using Honeybee::CellType;
using Honeybee::Editor;

namespace {

struct TypeInfo {
    CellType type;
    NSString* name;
    NSString* about;
    NSString* symbol;
    bool invisible = false;
};

/// All that can be added, in the order of the menu
const std::vector<TypeInfo>& GetTypes() {
    static const std::vector<TypeInfo> types = {
        {CellType::Button, @"Button", @"Press cell to trigger action", @"a.circle"},
        {CellType::Button, @"Invisible Button",
         @"Invisible button cell for UI purposes. Press to trigger action", @"square.dashed", true},
        {CellType::DPad, @"D-Pad", @"Standard directional pad", @"dpad"},
        {CellType::Stick, @"Stick", @"Static joystick", @"circle.circle"},
        {CellType::SmartJoystick, @"Smart Joystick",
         @"Joystick that appears on touch inside specified region", @"hand.point.up.left"},
        {CellType::TrackpadJoystick, @"Trackpad Joystick",
         @"Region that emulates trackball input for joystick", @"rectangle.and.hand.point.up.left"},
        {CellType::Mirror, @"Mirror",
         @"Mirror selected section of the touchscreen, interactable in multiple ways",
         @"rectangle.on.rectangle"},
        {CellType::TouchRegion, @"Touch Region",
         @"Map region of the screen to a section of the touchscreen", @"hand.tap"},
        {CellType::Gestures, @"Gestures", @"Map region of the screen to detect gestures",
         @"hand.draw"},
        {CellType::Image, @"Image", @"Display scalable image on screen", @"photo"},
        {CellType::Text, @"Text", @"Display scalable text on screen", @"textformat"},
    };
    return types;
}

NSString* SymbolOf(const Honeybee::Cell& cell) {
    for (const TypeInfo& info : GetTypes()) {
        if (info.type == cell.type && info.invisible == cell.invisible) {
            return info.symbol;
        }
    }
    return @"square";
}

NSArray<UIAction*>* MakeTypeActions(const Editor& editor,
                                    void (^chosen)(CellType type, bool invisible)) {
    NSMutableArray<UIAction*>* actions = [NSMutableArray array];
    for (const TypeInfo& info : GetTypes()) {
        const CellType type = info.type;
        const bool invisible = info.invisible;
        UIAction* action = [UIAction actionWithTitle:info.name
                                               image:[UIImage systemImageNamed:info.symbol]
                                          identifier:nil
                                             handler:^(UIAction*) {
                                               chosen(type, invisible);
                                             }];
        if (@available(iOS 15.0, *)) {
            action.subtitle = info.about;
        }
        if (!editor.HasRoomFor(type)) {
            action.attributes = UIMenuElementAttributesDisabled;
        }
        [actions addObject:action];
    }
    return actions;
}

UIColor* MarkColor() {
    return [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:1];
}

/// Diagonal stripes for the outlines of stacks
UIColor* StackPattern() {
    static UIColor* const pattern = [] {
        constexpr CGFloat size = 12;
        UIGraphicsImageRenderer* renderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
        return [UIColor
            colorWithPatternImage:[renderer imageWithActions:^(UIGraphicsImageRendererContext*) {
              [[UIColor colorWithRed:0.16 green:0.13 blue:0.05 alpha:1] setFill];
              [[UIBezierPath bezierPathWithRect:CGRectMake(0, 0, size, size)] fill];
              [MarkColor() setStroke];
              UIBezierPath* const stripes = [UIBezierPath bezierPath];
              stripes.lineWidth = 4.5;
              // The outer two fill the corners, so that the pieces fit together.
              for (const CGFloat x : {-size, CGFloat{0}, size}) {
                  [stripes moveToPoint:CGPointMake(x - size, 2 * size)];
                  [stripes addLineToPoint:CGPointMake(x + 2 * size, -size)];
              }
              [stripes stroke];
            }]];
    }();
    return pattern;
}

UIColor* BarColor() {
    return [UIColor colorWithWhite:0.13 alpha:0.96];
}

constexpr CGFloat BarRow = 44; ///< The height of a row of buttons

UIButton* MakeBarButton(NSString* title, NSString* symbol, NSString* label, CGFloat width) {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
    if (title) {
        [button setTitle:title forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    } else {
        [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    }
    button.tintColor = UIColor.whiteColor;
    button.accessibilityLabel = label;
    button.frame = CGRectMake(0, 0, width, BarRow);
    return button;
}

/// Spreads the buttons over the whole width.
UIView* MakeBarRow(NSArray<UIButton*>* buttons, CGFloat width) {
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, BarRow)];
    CGFloat spare = width;
    for (UIButton* button in buttons) {
        spare -= button.frame.size.width;
    }
    CGFloat x = 0;
    for (UIButton* button in buttons) {
        const CGFloat size = button.frame.size.width;
        button.frame = CGRectMake(x, 0, size, BarRow);
        x += size + spare / static_cast<CGFloat>(buttons.count - 1);
        [row addSubview:button];
    }
    return row;
}

/**
 * The bar of a view that asks for something: a title between Cancel and Done. `target` needs the
 * methods cancel and finish.
 */
UIView* MakeQuestionBar(id target, NSString* title, CGFloat width, UIButton* __strong* done) {
    UIButton* cancel = MakeBarButton(@"Cancel", nil, @"Cancel", 76);
    [cancel addTarget:target action:@selector(cancel) forControlEvents:UIControlEventTouchUpInside];
    *done = MakeBarButton(@"Done", nil, @"Done", 76);
    (*done).tintColor = MarkColor();
    [*done addTarget:target action:@selector(finish) forControlEvents:UIControlEventTouchUpInside];
    UIView* bar = MakeBarRow(@[ cancel, *done ], width);
    UILabel* label = [[UILabel alloc] initWithFrame:CGRectInset(bar.bounds, 76, 0)];
    label.text = title;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    [bar addSubview:label];
    bar.backgroundColor = BarColor();
    bar.layer.cornerRadius = 12;
    return bar;
}

std::uintptr_t IdOf(UITouch* touch) {
    return reinterpret_cast<std::uintptr_t>((__bridge void*)touch);
}

CGRect ToCGRect(const Honeybee::Rect& rect) {
    return CGRectMake(rect.x, rect.y, rect.width, rect.height);
}

/// Adds the outline of a stack. They can lie over each other.
void AddStackOutline(UIBezierPath* path, const Honeybee::Rect& rect) {
    [path appendPath:[UIBezierPath bezierPathWithRoundedRect:ToCGRect(rect) cornerRadius:11]];
    const Honeybee::Rect inside = rect.Grown(-Editor::StackLine);
    if (inside.width > 0 && inside.height > 0) {
        [path appendPath:[UIBezierPath bezierPathWithRoundedRect:ToCGRect(inside) cornerRadius:5]
                             .bezierPathByReversingPath];
    }
}

CAShapeLayer* MakeStackLayer() {
    CAShapeLayer* layer = [CAShapeLayer layer];
    layer.fillColor = StackPattern().CGColor;
    return layer;
}

/// Keeps a view inside of this after it was dragged.
void KeepInside(UIView* view, CGRect room) {
    CGRect frame = view.frame;
    frame.origin.x =
        MAX(MIN(frame.origin.x, CGRectGetMaxX(room) - frame.size.width), CGRectGetMinX(room));
    frame.origin.y =
        MAX(MIN(frame.origin.y, CGRectGetMaxY(room) - frame.size.height), CGRectGetMinY(room));
    view.frame = frame;
}

} // Anonymous namespace

@implementation EditorView {
    Editor _editor;

    UIView* _bar;
    UIView* _mainButtons;
    UIView* _stepButtons;
    UIButton* _exit;
    UIButton* _add;
    UIButton* _undo;
    UIButton* _back;
    NSArray<UIButton*>* _lockedButtons;
    UIView* _cover; ///< While it's locked
    bool _barMoved;
    std::vector<Editor::Item> _shownSelection; ///< For selectionChanged

    CAShapeLayer* _stacks;
    CAShapeLayer* _faintStacks; ///< Those that aren't in the open one
    CAShapeLayer* _outlines;
    CAShapeLayer* _guides;
    UIView* _handle;
    UIButton* _menu;
    UIView* _arrows;
    UIButton* _raise;
    UIButton* _lower;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = UIColor.clearColor;

    _faintStacks = MakeStackLayer();
    _faintStacks.opacity = 0.25;
    [self.layer addSublayer:_faintStacks];
    _stacks = MakeStackLayer();
    [self.layer addSublayer:_stacks];
    _outlines = [CAShapeLayer layer];
    _outlines.fillColor = UIColor.clearColor.CGColor;
    _outlines.strokeColor = MarkColor().CGColor;
    _outlines.lineWidth = 2;
    [self.layer addSublayer:_outlines];
    _guides = [CAShapeLayer layer];
    _guides.strokeColor = [UIColor colorWithRed:0.3 green:0.8 blue:1 alpha:0.9].CGColor;
    _guides.lineWidth = 1;
    [self.layer addSublayer:_guides];

    _handle = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 22, 22)];
    _handle.backgroundColor = UIColor.whiteColor;
    _handle.layer.cornerRadius = 11;
    _handle.layer.borderWidth = 3;
    _handle.layer.borderColor = MarkColor().CGColor;
    _handle.userInteractionEnabled = NO; // The editor knows where it is.
    [self addSubview:_handle];

    _menu = [UIButton buttonWithType:UIButtonTypeSystem];
    _menu.frame = CGRectMake(0, 0, 30, 30);
    [_menu setImage:[UIImage systemImageNamed:@"line.horizontal.3"] forState:UIControlStateNormal];
    _menu.tintColor = UIColor.blackColor;
    _menu.backgroundColor = MarkColor();
    _menu.layer.cornerRadius = 15;
    _menu.accessibilityLabel = @"Menu of the selected cells";
    _menu.showsMenuAsPrimaryAction = YES;
    [self addSubview:_menu];

    _arrows = [[UIView alloc] init];
    _arrows.backgroundColor = MarkColor();
    _arrows.layer.cornerRadius = 15;
    _raise = [self makeArrow:@"chevron.up" label:@"Move forward" action:@selector(tapRaise)];
    _lower = [self makeArrow:@"chevron.down" label:@"Move back" action:@selector(tapLower)];
    [self addSubview:_arrows];

    [self makeBar];
    return self;
}

- (Honeybee::Editor&)editor {
    return _editor;
}

- (UIButton*)makeArrow:(NSString*)symbol label:(NSString*)label action:(SEL)action {
    UIButton* arrow = [UIButton buttonWithType:UIButtonTypeSystem];
    [arrow setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    arrow.tintColor = UIColor.blackColor;
    arrow.accessibilityLabel = label;
    [arrow addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [_arrows addSubview:arrow];
    return arrow;
}

// The bar -------------------------------------------------------------------------------------

- (void)makeBar {
    _exit = MakeBarButton(@"Exit", nil, @"Exit", 76);
    [_exit addTarget:self action:@selector(tapExit) forControlEvents:UIControlEventTouchUpInside];
    _add = MakeBarButton(nil, @"plus", @"Add a cell", 48);
    _add.showsMenuAsPrimaryAction = YES;
    _undo = MakeBarButton(nil, @"arrow.uturn.backward", @"Undo", 48);
    [_undo addTarget:self action:@selector(tapUndo) forControlEvents:UIControlEventTouchUpInside];
    UIButton* play = MakeBarButton(nil, @"play.fill", @"Try it out", 48);
    [play addTarget:self action:@selector(tapTry) forControlEvents:UIControlEventTouchUpInside];
    UIButton* list = MakeBarButton(nil, @"list.bullet", @"Cells", 48);
    [list addTarget:self action:@selector(tapList) forControlEvents:UIControlEventTouchUpInside];
    UIButton* options = MakeBarButton(@"Options", nil, @"Options", 76);
    [options addTarget:self
                  action:@selector(tapOptions)
        forControlEvents:UIControlEventTouchUpInside];
    _mainButtons = MakeBarRow(@[ _exit, _add, _undo, list, play, options ], 344);
    _lockedButtons = @[ _add, list, play ];

    NSMutableArray<UIButton*>* steps = [NSMutableArray array];
    NSArray<NSString*>* const directions = @[ @"left", @"up", @"down", @"right" ];
    for (NSUInteger i = 0; i < directions.count; ++i) {
        NSString* const direction = directions[i];
        UIButton* step = MakeBarButton(nil, [@"arrow." stringByAppendingString:direction],
                                       [@"A tiny step " stringByAppendingString:direction], 48);
        step.tag = static_cast<NSInteger>(i);
        [step addTarget:self
                      action:@selector(tapStep:)
            forControlEvents:UIControlEventTouchUpInside];
        [steps addObject:step];
    }
    _stepButtons = MakeBarRow(steps, _mainButtons.frame.size.width);
    _stepButtons.center = CGPointMake(_stepButtons.center.x, BarRow * 1.5);
    _stepButtons.hidden = YES;

    _back = MakeBarButton(@"Back to Editing", nil, @"Back to editing", 150);
    [_back addTarget:self action:@selector(tapTry) forControlEvents:UIControlEventTouchUpInside];
    _back.hidden = YES;

    _bar = [[UIView alloc] init];
    for (UIView* part in @[ _mainButtons, _stepButtons, _back ]) {
        [_bar addSubview:part];
    }
    _bar.backgroundColor = BarColor();
    _bar.layer.cornerRadius = 12;
    [_bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                       action:@selector(dragBar:)]];
    [self addSubview:_bar];
}

- (void)setLocked:(BOOL)locked {
    _locked = locked;
    [_cover removeFromSuperview];
    _cover = nil;
    if (locked) {
        _editor.Deselect();
        _cover = [self makeCover];
        [self insertSubview:_cover belowSubview:_bar];
    }
    [self refresh];
}

- (UIView*)makeCover {
    UIView* cover = [[UIView alloc] initWithFrame:self.bounds];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];

    UILabel* text = [[UILabel alloc] init];
    text.text = @"Currently running the default honeycomb. Editing will create a new honeycomb.";
    text.textColor = UIColor.whiteColor;
    text.textAlignment = NSTextAlignmentCenter;
    text.numberOfLines = 0;
    text.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];

    UIButton* go = [UIButton buttonWithType:UIButtonTypeSystem];
    [go setTitle:@"Continue" forState:UIControlStateNormal];
    [go setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
    go.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    go.backgroundColor = MarkColor();
    go.layer.cornerRadius = 10;
    [go addTarget:self action:@selector(tapContinue) forControlEvents:UIControlEventTouchUpInside];

    UIStackView* column = [[UIStackView alloc] initWithArrangedSubviews:@[ text, go ]];
    column.axis = UILayoutConstraintAxisVertical;
    column.alignment = UIStackViewAlignmentCenter;
    column.spacing = 18;
    column.translatesAutoresizingMaskIntoConstraints = NO;
    [cover addSubview:column];
    [NSLayoutConstraint activateConstraints:@[
        [column.centerXAnchor constraintEqualToAnchor:cover.centerXAnchor],
        [column.centerYAnchor constraintEqualToAnchor:cover.centerYAnchor],
        [column.widthAnchor constraintLessThanOrEqualToConstant:320],
        [column.widthAnchor constraintLessThanOrEqualToAnchor:cover.widthAnchor constant:-40],
        [go.widthAnchor constraintEqualToConstant:180],
        [go.heightAnchor constraintEqualToConstant:46],
    ]];
    return cover;
}

- (void)tapContinue {
    if (self.continueTapped) {
        self.continueTapped();
    }
}

- (void)fitBar {
    const CGPoint top = CGPointMake(CGRectGetMidX(_bar.frame), CGRectGetMinY(_bar.frame));
    const CGFloat width = (_back.hidden ? _mainButtons : _back).frame.size.width;
    const CGFloat height = _stepButtons.hidden ? BarRow : 2 * BarRow;
    _bar.frame = CGRectMake(top.x - width / 2, top.y, width, height);
    KeepInside(_bar, self.bounds);
}

- (void)placeBarIn:(CGRect)area {
    if (!_barMoved) {
        CGRect frame = _bar.frame;
        frame.origin.x = CGRectGetMidX(area) - frame.size.width / 2;
        frame.origin.y = CGRectGetMinY(area) + 6;
        _bar.frame = frame;
    }
    [self fitBar];
}

- (void)dragBar:(UIPanGestureRecognizer*)pan {
    _barMoved = true;
    const CGPoint moved = [pan translationInView:self];
    [pan setTranslation:CGPointZero inView:self];
    _bar.center = CGPointMake(_bar.center.x + moved.x, _bar.center.y + moved.y);
    KeepInside(_bar, self.bounds);
}

- (void)tapExit {
    if (_editor.GetOpenStack()) {
        _editor.CloseStack();
        [self finishChange];
    } else {
        self.exitTapped();
    }
}

- (void)tapTry {
    self.tryTapped();
}

- (void)tapOptions {
    self.optionsTapped();
}

- (void)tapList {
    self.listTapped();
}

- (void)tapUndo {
    _editor.Undo();
    [self finishChange];
}

- (void)tapStep:(UIButton*)button {
    static constexpr int steps[4][2] = {{-1, 0}, {0, -1}, {0, 1}, {1, 0}};
    const int* const step = steps[button.tag];
    _editor.Nudge(step[0], step[1]);
    [self finishChange];
}

- (void)tapRaise {
    _editor.ChangeLayer(true);
    [self finishChange];
}

- (void)tapLower {
    _editor.ChangeLayer(false);
    [self finishChange];
}

- (void)setTrying:(BOOL)trying {
    _trying = trying;
    _editor.LetGo();
    [self refresh];
}

// What the menus do ---------------------------------------------------------------------------

- (void)addCell:(CellType)type invisible:(bool)invisible {
    if (type == CellType::Image) {
        self.addImageTapped(); // It needs a picture first.
        return;
    }
    _editor.Add(type, invisible);
    [self finishChange];
}

- (void)deleteSelection {
    _editor.Delete();
    [self finishChange];
}

- (void)unstack {
    _editor.Unstack();
    [self finishChange];
}

/// An entry of a menu that changes something
- (UIAction*)makeAction:(NSString*)title symbol:(NSString*)symbol then:(void (^)(Editor&))then {
    __weak EditorView* weak_self = self;
    return [UIAction actionWithTitle:title
                               image:symbol ? [UIImage systemImageNamed:symbol] : nil
                          identifier:nil
                             handler:^(UIAction*) {
                               if (EditorView* const view = weak_self) {
                                   then(view.editor);
                                   [view finishChange];
                               }
                             }];
}

/// The stacks that the selection can be moved to
- (UIMenu*)makeTargets {
    NSMutableArray<UIAction*>* targets = [NSMutableArray array];
    for (const std::size_t stack : _editor.GetTargets()) {
        NSString* const name = @(_editor.Get().stacks[stack].name.c_str()) ?: @"Stack";
        [targets addObject:[self makeAction:name
                                     symbol:nil
                                       then:^(Editor& editor) {
                                         editor.MoveToStack(stack);
                                       }]];
    }
    return [UIMenu menuWithTitle:@"Add to Stack"
                           image:[UIImage systemImageNamed:@"square.stack.3d.down.right"]
                      identifier:nil
                         options:0
                        children:targets];
}

- (void)makeMenus {
    __weak EditorView* weak_self = self;
    NSMutableArray<UIAction*>* add = [NSMutableArray array];
    if (_editor.CanAddStack()) {
        UIAction* stack = [self makeAction:@"Stack"
                                    symbol:@"square.stack.3d.up"
                                      then:^(Editor& editor) {
                                        editor.AddStack();
                                      }];
        if (@available(iOS 15.0, *)) {
            stack.subtitle = @"A folder for cells";
        }
        [add addObject:stack];
    }
    [add addObjectsFromArray:MakeTypeActions(_editor, ^(CellType type, bool invisible) {
           [weak_self addCell:type invisible:invisible];
         })];
    if (!_editor.HasStats() && !_editor.GetOpenStack()) {
        [add addObject:[self makeAction:@"Speed"
                                 symbol:@"speedometer"
                                   then:^(Editor& editor) {
                                     editor.AddStats();
                                   }]];
    }
    _add.menu = [UIMenu menuWithTitle:@"" children:add];

    NSMutableArray<UIMenuElement*>* actions = [NSMutableArray array];
    const bool is_stack = _editor.GetSelectedStack().has_value();
    if (is_stack) {
        [actions addObject:[self makeAction:@"Open"
                                     symbol:@"folder"
                                       then:^(Editor& editor) {
                                         editor.OpenStack();
                                       }]];
    }
    if (_editor.HasSettings()) {
        [actions addObject:[UIAction actionWithTitle:@"Settings"
                                               image:[UIImage systemImageNamed:@"gearshape"]
                                          identifier:nil
                                             handler:^(UIAction*) {
                                               weak_self.settingsTapped();
                                             }]];
    }
    if (_editor.GetSelection().size() > 1 && _editor.CanStack()) {
        [actions addObject:[self makeAction:@"New Stack"
                                     symbol:@"square.stack.3d.up"
                                       then:^(Editor& editor) {
                                         editor.StackSelection();
                                       }]];
    }
    if (UIMenu* const targets = [self makeTargets]; targets.children.count > 0) {
        [actions addObject:targets];
    }
    if (_editor.CanLeaveStack()) {
        [actions addObject:[self makeAction:@"Remove from Stack"
                                     symbol:@"arrow.up.square"
                                       then:^(Editor& editor) {
                                         editor.LeaveStack();
                                       }]];
    }
    if (_editor.CanCopy()) {
        [actions addObject:[self makeAction:@"Copy"
                                     symbol:@"plus.square.on.square"
                                       then:^(Editor& editor) {
                                         editor.Copy();
                                       }]];
    }
    if (is_stack) {
        UIAction* unstack = [UIAction actionWithTitle:@"Unstack"
                                                image:[UIImage systemImageNamed:@"square.grid.2x2"]
                                           identifier:nil
                                              handler:^(UIAction*) {
                                                [weak_self askIfNeeded:true
                                                                  what:@"Unstack"
                                                                  then:^{
                                                                    [weak_self unstack];
                                                                  }];
                                              }];
        [actions addObject:unstack];
    }
    if (_editor.CanDelete()) {
        UIAction* remove = [UIAction actionWithTitle:@"Delete"
                                               image:[UIImage systemImageNamed:@"trash"]
                                          identifier:nil
                                             handler:^(UIAction*) {
                                               [weak_self askIfNeeded:false
                                                                 what:@"Delete"
                                                                 then:^{
                                                                   [weak_self deleteSelection];
                                                                 }];
                                             }];
        remove.attributes = UIMenuElementAttributesDestructive;
        [actions addObject:remove];
    }
    _menu.menu = [UIMenu menuWithTitle:@"" children:actions];
}

/// @param only_stacks Whether the cells in selected stacks stay
- (void)askIfNeeded:(bool)only_stacks what:(NSString*)what then:(void (^)(void))then {
    if (_editor.IsNeeded(only_stacks)) {
        self.needsAnswer(what, then);
    } else {
        then();
    }
}

// Drawing -------------------------------------------------------------------------------------

- (void)finishChange {
    if (self.changed) {
        self.changed(false);
    }
    [self refresh];
}

- (void)refresh {
    const bool dragging = _editor.IsDragging();
    const bool selected = !_trying && !_editor.GetSelection().empty();

    [CATransaction begin];
    [CATransaction setDisableActions:YES]; // Layers would follow the finger with a delay.
    UIBezierPath* const stacks = [UIBezierPath bezierPath];
    UIBezierPath* const faint = [UIBezierPath bezierPath];
    const auto open = _editor.GetOpenStack();
    for (std::size_t i = 0; i < _editor.Get().stacks.size() && !_trying; ++i) {
        if (!_editor.IsShown({true, i})) {
            continue;
        }
        const bool inside = open == i || _editor.IsInOpenStack({true, i});
        AddStackOutline(inside ? stacks : faint, _editor.GetRect(Editor::StackItem(i)));
    }
    _stacks.path = stacks.CGPath;
    _faintStacks.path = faint.CGPath;
    UIBezierPath* const outlines = [UIBezierPath bezierPath];
    if (selected) {
        for (const Editor::Item item : _editor.GetSelection()) {
            [outlines appendPath:[UIBezierPath bezierPathWithRect:ToCGRect(_editor.GetRect(item))]];
        }
        if (_editor.GetSelection().size() > 1) {
            [outlines appendPath:[UIBezierPath
                                     bezierPathWithRect:CGRectInset(ToCGRect(*_editor.GetBounds()),
                                                                    -4, -4)]];
        }
    }
    _outlines.path = outlines.CGPath;
    UIBezierPath* const guides = [UIBezierPath bezierPath];
    for (const Editor::Line& line : _editor.GetGuides()) {
        [guides moveToPoint:CGPointMake(line.from.x, line.from.y)];
        [guides addLineToPoint:CGPointMake(line.to.x, line.to.y)];
    }
    _guides.path = guides.CGPath;
    [CATransaction commit];

    _handle.hidden = !selected;
    _menu.hidden = !selected || dragging;
    if (selected) {
        const Editor::Point handle = *_editor.GetHandle();
        const Editor::Point menu = *_editor.GetMenuButton();
        _handle.center = CGPointMake(handle.x, handle.y);
        _menu.center = CGPointMake(menu.x, menu.y);
    }
    const auto arrows = _editor.GetArrows();
    _arrows.hidden = !selected || dragging || !arrows;
    if (!_arrows.hidden) {
        _arrows.frame = ToCGRect(*arrows);
        const CGFloat width = arrows->width;
        const CGFloat height = arrows->height / 2;
        _raise.frame = CGRectMake(0, 0, width, height);
        _lower.frame = CGRectMake(0, height, width, height);
        _raise.enabled = _editor.CanChangeLayer(true);
        _lower.enabled = _editor.CanChangeLayer(false);
    }
    _bar.alpha = dragging ? 0.2 : 1;
    if (dragging) {
        return;
    }
    if (_shownSelection != _editor.GetSelection()) {
        _shownSelection = _editor.GetSelection();
        if (self.selectionChanged) {
            self.selectionChanged();
        }
    }

    _undo.enabled = _editor.CanUndo() && !_locked;
    for (UIButton* button in _lockedButtons) {
        button.enabled = !_locked;
    }
    [_exit setTitle:open ? @"Back" : @"Exit" forState:UIControlStateNormal];
    [_exit setImage:open ? [UIImage systemImageNamed:@"chevron.left"] : nil
           forState:UIControlStateNormal];
    _exit.tintColor = open ? MarkColor() : UIColor.whiteColor;
    _exit.accessibilityLabel = open ? @"Back" : @"Exit edit mode";
    [self makeMenus];
    const bool steps = selected;
    if (_mainButtons.hidden != static_cast<bool>(_trying) || _stepButtons.hidden == steps) {
        _mainButtons.hidden = _trying;
        _back.hidden = !_trying;
        _stepButtons.hidden = !steps;
        [self fitBar];
    }
}

// Fingers -------------------------------------------------------------------------------------

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* const hit = [super hitTest:point withEvent:event];
    if (hit == self && !_trying && !_menu.hidden &&
        std::hypot(point.x - _menu.center.x, point.y - _menu.center.y) < 20) {
        return _menu; // It's smaller than a finger.
    }
    return hit == self && _trying ? nil : hit;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* touch in touches) {
        const CGPoint point = [touch locationInView:self];
        _editor.Down(IdOf(touch), static_cast<float>(point.x), static_cast<float>(point.y));
    }
    [self refresh];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* touch in touches) {
        const CGPoint point = [touch locationInView:self];
        _editor.Move(IdOf(touch), static_cast<float>(point.x), static_cast<float>(point.y));
    }
    if (_editor.IsDragging()) {
        self.changed(true);
        [self refresh];
    }
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    const bool dragged = _editor.IsDragging();
    for (UITouch* touch in touches) {
        _editor.Up(IdOf(touch));
    }
    if (dragged && !_editor.IsDragging()) {
        [self finishChange];
    } else {
        [self refresh];
    }
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [self touchesEnded:touches withEvent:event];
}

@end

// ---------------------------------------------------------------------------------------------

@implementation SectionView {
    CGRect _screen;
    CGRect _section; // In this view
    bool _spot;
    void (^_then)(bool done, Honeybee::Rect section);

    CAShapeLayer* _mark;
    UIButton* _done;
    CGPoint _start;
    CGRect _sectionBefore;
    bool _moving;
}

- (instancetype)initWithFrame:(CGRect)frame
                       screen:(CGRect)screen
                        title:(NSString*)title
                      section:(std::optional<Honeybee::Rect>)section
                         spot:(bool)spot
                         then:(void (^)(bool done, Honeybee::Rect section))then {
    self = [super initWithFrame:frame];
    self.backgroundColor = UIColor.clearColor;
    _screen = screen;
    _spot = spot;
    _then = [then copy];
    if (section) {
        const CGFloat scale = screen.size.width / 320;
        _section =
            CGRectMake(screen.origin.x + section->x * scale, screen.origin.y + section->y * scale,
                       section->width * scale, section->height * scale);
    }

    _mark = [CAShapeLayer layer];
    _mark.strokeColor = MarkColor().CGColor;
    _mark.fillColor = [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:0.2].CGColor;
    _mark.lineWidth = 2;
    [self.layer addSublayer:_mark];

    const CGFloat width = MIN(MAX(screen.size.width, 300), frame.size.width - 10);
    UIView* bar = MakeQuestionBar(self, title, width, &_done);
    _done.enabled = section.has_value();
    _mark.hidden = !section;
    bar.frame =
        CGRectMake(CGRectGetMidX(screen) - width / 2, CGRectGetMinY(screen) - 50, width, BarRow);
    [self addSubview:bar];
    [self draw];
    return self;
}

- (void)draw {
    UIBezierPath* path;
    if (_spot) {
        path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(_section.origin.x - 14,
                                                                 _section.origin.y - 14, 28, 28)];
        [path appendPath:[UIBezierPath
                             bezierPathWithOvalInRect:CGRectMake(_section.origin.x - 2,
                                                                 _section.origin.y - 2, 4, 4)]];
    } else {
        path = [UIBezierPath bezierPathWithRect:_section];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _mark.path = path.CGPath;
    [CATransaction commit];
}

- (CGPoint)keepOnScreen:(CGPoint)point {
    return CGPointMake(MAX(MIN(point.x, CGRectGetMaxX(_screen)), CGRectGetMinX(_screen)),
                       MAX(MIN(point.y, CGRectGetMaxY(_screen)), CGRectGetMinY(_screen)));
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    _start = [touches.anyObject locationInView:self];
    _sectionBefore = _section;
    _moving = !_spot && CGRectContainsPoint(_section, _start) &&
              !CGRectContainsRect(CGRectInset(_section, 2, 2), _screen) &&
              _section.size.width < _screen.size.width * 0.98;
    [self touchesMoved:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    const CGPoint point = [touches.anyObject locationInView:self];
    if (_spot) {
        _section.origin = [self keepOnScreen:point];
        _mark.hidden = NO;
        _done.enabled = YES;
    } else if (_moving) {
        _section.origin.x = MAX(MIN(_sectionBefore.origin.x + point.x - _start.x,
                                    CGRectGetMaxX(_screen) - _section.size.width),
                                CGRectGetMinX(_screen));
        _section.origin.y = MAX(MIN(_sectionBefore.origin.y + point.y - _start.y,
                                    CGRectGetMaxY(_screen) - _section.size.height),
                                CGRectGetMinY(_screen));
    } else {
        const CGPoint from = [self keepOnScreen:_start];
        const CGPoint to = [self keepOnScreen:point];
        const CGRect box = CGRectMake(MIN(from.x, to.x), MIN(from.y, to.y), std::abs(to.x - from.x),
                                      std::abs(to.y - from.y));
        const CGFloat smallest = 8 * _screen.size.width / 320;
        if (box.size.width >= smallest && box.size.height >= smallest) {
            _section = box;
        }
    }
    [self draw];
}

- (void)cancel {
    _then(false, {});
}

- (void)finish {
    // Whole pixels of the 3DS
    const CGFloat scale = _screen.size.width / 320;
    const auto pixel = [scale](CGFloat position, CGFloat begin, float most) {
        return std::clamp(static_cast<float>(std::round((position - begin) / scale)), 0.0f, most);
    };
    const float left = pixel(CGRectGetMinX(_section), _screen.origin.x, _spot ? 319 : 312);
    const float top = pixel(CGRectGetMinY(_section), _screen.origin.y, _spot ? 239 : 232);
    Honeybee::Rect section{left, top, 0, 0};
    if (!_spot) {
        section.width =
            std::max(pixel(CGRectGetMaxX(_section), _screen.origin.x, 320) - left, 8.0f);
        section.height =
            std::max(pixel(CGRectGetMaxY(_section), _screen.origin.y, 240) - top, 8.0f);
    }
    _then(true, section);
}

@end

// ---------------------------------------------------------------------------------------------

@implementation ButtonsView {
    std::vector<Honeybee::Key> _keys;
    std::vector<bool> _chosen;
    NSMutableArray<UILabel*>* _labels;
    UIButton* _done;
    void (^_then)(bool done, const std::vector<Honeybee::Button>& buttons);
}

- (instancetype)initWithFrame:(CGRect)frame
                         keys:(const std::vector<Honeybee::Key>&)keys
                        scale:(CGFloat)scale
                        title:(NSString*)title
                       chosen:(const std::vector<Honeybee::Button>&)chosen
                         then:(void (^)(bool done,
                                        const std::vector<Honeybee::Button>& buttons))then {
    self = [super initWithFrame:frame];
    self.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1];
    _keys = keys;
    _then = [then copy];
    _labels = [NSMutableArray array];
    CGFloat top = frame.size.height;
    for (const Honeybee::Key& key : keys) {
        UILabel* label = [[UILabel alloc] initWithFrame:ToCGRect(key.rect)];
        label.text = @(key.text.c_str());
        label.textAlignment = NSTextAlignmentCenter;
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:key.text_size * scale weight:UIFontWeightSemibold];
        label.adjustsFontSizeToFitWidth = YES;
        label.clipsToBounds = YES;
        label.layer.cornerRadius = key.round ? label.frame.size.width / 2 : 7 * scale;
        [self addSubview:label];
        [_labels addObject:label];
        _chosen.push_back(std::ranges::find(chosen, key.button) != chosen.end());
        top = MIN(top, CGRectGetMinY(label.frame));
    }
    const CGFloat width = MIN(380, frame.size.width - 10);
    UIView* bar = MakeQuestionBar(self, title, width, &_done);
    bar.frame = CGRectMake((frame.size.width - width) / 2, MAX(top - 70, 0), width, BarRow);
    [self addSubview:bar];
    [self draw];
    return self;
}

- (void)draw {
    for (std::size_t i = 0; i < _keys.size(); ++i) {
        _labels[i].backgroundColor =
            _chosen[i] ? MarkColor() : [UIColor colorWithWhite:0.22 alpha:1];
    }
    _done.enabled = std::ranges::find(_chosen, true) != _chosen.end();
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* touch in touches) {
        const CGPoint point = [touch locationInView:self];
        const auto x = static_cast<float>(point.x);
        const auto y = static_cast<float>(point.y);
        for (const float margin : {0.0f, 4.0f}) {
            const auto it = std::ranges::find_if(_keys, [&](const Honeybee::Key& key) {
                return key.rect.Grown(margin).Contains(x, y);
            });
            if (it != _keys.end()) {
                const auto index = static_cast<std::size_t>(it - _keys.begin());
                _chosen[index] = !_chosen[index];
                break;
            }
        }
    }
    [self draw];
}

- (void)cancel {
    _then(false, {});
}

- (void)finish {
    std::vector<Honeybee::Button> buttons;
    for (std::size_t i = 0; i < _keys.size(); ++i) {
        if (_chosen[i]) {
            buttons.push_back(_keys[i].button);
        }
    }
    _then(true, buttons);
}

@end

// ---------------------------------------------------------------------------------------------

@implementation PickerView {
    const Editor* _editor;
    std::optional<Honeybee::Thing> _thing;
    std::optional<Honeybee::ElementPicker> _elements;
    Honeybee::Look _look;
    Honeybee::BothScreens _screens;
    bool (^_allowed)(Honeybee::Thing thing);
    void (^_turned)(void);
    void (^_then)(bool done);

    CAShapeLayer* _stacks;
    CAShapeLayer* _mark;
    UIView* _bar;
    UIButton* _done;
}

- (instancetype)initWithFrame:(CGRect)frame
                       editor:(const Honeybee::Editor*)editor
                         area:(const Honeybee::Rect&)area
                         look:(Honeybee::Look)look
                       chosen:(const std::string&)chosen
                    showsGame:(bool)showsGame
                      allowed:(bool (^)(Honeybee::Thing thing))allowed
                       turned:(void (^)(void))turned
                         then:(void (^)(bool done))then {
    self = [super initWithFrame:frame];
    self.backgroundColor = UIColor.clearColor;
    _editor = editor;
    _showsGame = showsGame;
    _allowed = [allowed copy];
    _turned = [turned copy];
    _then = [then copy];
    constexpr float above = BarRow + 12; // For the bar
    _screens = Honeybee::PlaceBothScreens(
        {area.x, area.y + above, area.width, std::max(area.height - above, 1.0f)});
    _look = std::move(look);
    _elements.emplace(_screens, _look.screens);
    if (const Honeybee::GameThing* const thing = Honeybee::FindGameThing(editor->Get(), chosen)) {
        _elements->Choose(*thing);
    }
    _thing = Honeybee::FindThing(editor->Get(), chosen);
    if (const Honeybee::GameThing* const thing = Honeybee::FindGameThing(editor->Get(), chosen);
        thing && thing->in_memory) {
        _inMemory = _showsGame = true;
        _chosenMemory = chosen;
    }

    _stacks = MakeStackLayer();
    UIBezierPath* const stacks = [UIBezierPath bezierPath];
    for (std::size_t i = 0; i < editor->Get().stacks.size(); ++i) {
        AddStackOutline(stacks, editor->GetRect(Editor::StackItem(i)));
    }
    _stacks.path = stacks.CGPath;
    [self.layer addSublayer:_stacks];
    _mark = [CAShapeLayer layer];
    _mark.strokeColor = MarkColor().CGColor;
    _mark.lineWidth = 2;
    [self.layer addSublayer:_mark];

    const CGFloat width = std::min(430.0f, area.width - 10);
    _bar = MakeQuestionBar(self, nil, width, &_done);
    _bar.frame = CGRectMake(area.x + (area.width - width) / 2, area.y + 6, width, BarRow);
    UISegmentedControl* const views =
        [[UISegmentedControl alloc] initWithItems:@[ @"Game", @"Controller", @"Memory" ]];
    views.frame = CGRectInset(_bar.bounds, 82, 7);
    views.selectedSegmentIndex = _inMemory ? 2 : showsGame ? 0 : 1;
    [views addTarget:self action:@selector(turn:) forControlEvents:UIControlEventValueChanged];
    [_bar addSubview:views];
    [_bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                       action:@selector(dragBar:)]];
    [self addSubview:_bar];
    [self draw];
    return self;
}

- (const Honeybee::BothScreens&)screens {
    return _screens;
}

- (std::optional<Honeybee::Thing>)thing {
    return _showsGame ? std::nullopt : _thing;
}

- (std::optional<Honeybee::GameThing>)gameThing {
    const auto& choice = _elements->GetChoice();
    if (!_showsGame || _inMemory || !choice) {
        return std::nullopt;
    }
    const std::size_t screen = choice->top ? 0 : 1;
    return Honeybee::MakeGameThing(choice->top, _look.screens[screen].elements, choice->elements,
                                   choice->tapped, _look.pixels[screen]);
}

- (void)turn:(UISegmentedControl*)views {
    _inMemory = views.selectedSegmentIndex == 2;
    _showsGame = views.selectedSegmentIndex != 1;
    [self draw];
    _turned();
}

- (void)dragBar:(UIPanGestureRecognizer*)pan {
    const CGPoint moved = [pan translationInView:self];
    [pan setTranslation:CGPointZero inView:self];
    _bar.center = CGPointMake(_bar.center.x + moved.x, _bar.center.y + moved.y);
    KeepInside(_bar, self.bounds);
}

- (void)draw {
    UIBezierPath* path = nil;
    if (_inMemory) {
        // Nothing to point at
    } else if (_showsGame) {
        if (_elements->GetChoice()) {
            const CGRect rect = ToCGRect(_elements->GetRect().Grown(2));
            path = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:3];
        }
    } else if (const auto thing = self.thing) {
        const auto item = thing->is_stack ? Editor::StackItem(thing->index) : thing->index;
        path = [UIBezierPath bezierPathWithRoundedRect:ToCGRect(_editor->GetRect(item))
                                          cornerRadius:7];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _stacks.hidden = _showsGame;
    // What's in the box should be seen as it is.
    _mark.fillColor = _showsGame ? nil : [MarkColor() colorWithAlphaComponent:0.4].CGColor;
    _mark.path = path.CGPath;
    [CATransaction commit];
    _done.enabled = path != nil || _inMemory;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    const CGPoint point = [touches.anyObject locationInView:self];
    const auto x = static_cast<float>(point.x);
    const auto y = static_cast<float>(point.y);
    if (_inMemory) {
        return;
    }
    if (_showsGame) {
        _elements->Down(x, y);
        [self draw];
        return;
    }
    const auto thing = _editor->FindThingAt(x, y);
    if (thing && _allowed(*thing)) {
        _thing = thing;
        [self draw];
    }
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_showsGame && !_inMemory) {
        const CGPoint point = [touches.anyObject locationInView:self];
        _elements->Move(static_cast<float>(point.x), static_cast<float>(point.y));
        [self draw];
    }
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_showsGame && !_inMemory) {
        _elements->Up();
        [self draw];
    }
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [self touchesEnded:touches withEvent:event];
}

- (void)cancel {
    _then(false);
}

- (void)finish {
    _then(true);
}

@end

// ---------------------------------------------------------------------------------------------

@implementation CellList {
    __weak EditorView* _view;
    std::vector<Editor::ListRow> _all;
    std::vector<std::size_t> _rows; ///< Those of _all that are shown
    std::set<Editor::Item> _open;   ///< Stacks that show what's in them
}

- (instancetype)initWithEditor:(EditorView*)editor {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _view = editor;
    self.title = @"Cells";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(close)];
    // What's selected can be seen.
    const Editor& edited = editor.editor;
    std::vector<Editor::Item> stacks; // Around the row, one for each depth
    for (const Editor::ListRow& row : edited.GetList()) {
        stacks.resize(row.depth);
        const auto& selection = edited.GetSelection();
        if (std::ranges::find(selection, row.item) != selection.end()) {
            _open.insert(stacks.begin(), stacks.end());
        }
        stacks.push_back(row.item);
    }
    [self load];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.editing = YES; // For moving rows
    self.tableView.allowsSelectionDuringEditing = YES;
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)load {
    _all = _view.editor.GetList();
    _rows.clear();
    std::size_t closed_below = ~std::size_t{0}; // Rows deeper than that are in a closed stack.
    for (std::size_t i = 0; i < _all.size(); ++i) {
        const Editor::ListRow& row = _all[i];
        if (row.depth > closed_below) {
            continue;
        }
        closed_below = ~std::size_t{0};
        _rows.push_back(i);
        if (row.item >= Editor::FirstStackItem && !_open.contains(row.item)) {
            closed_below = row.depth;
        }
    }
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return static_cast<NSInteger>(_rows.size());
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    const Editor::ListRow& row = _all[_rows[static_cast<std::size_t>(indexPath.row)]];
    const bool is_stack = row.item >= Editor::FirstStackItem;
    UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    cell.textLabel.text = @(row.label.c_str()) ?: @"";
    cell.indentationLevel = static_cast<NSInteger>(row.depth);
    cell.indentationWidth = 24;
    const Honeybee::Honeycomb& honeycomb = _view.editor.Get();
    NSString* const symbol = is_stack ? @"square.stack" : SymbolOf(honeycomb.cells[row.item]);
    cell.imageView.image = [UIImage systemImageNamed:symbol];
    const auto& selection = _view.editor.GetSelection();
    if (std::ranges::find(selection, row.item) != selection.end()) {
        cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        cell.textLabel.textColor = MarkColor();
    } else if (row.hidden) {
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
        cell.imageView.alpha = 0.4;
    }
    if (is_stack) {
        const bool open = _open.contains(row.item);
        UIButton* fold = [UIButton buttonWithType:UIButtonTypeSystem];
        [fold setImage:[UIImage systemImageNamed:open ? @"chevron.down" : @"chevron.right"]
              forState:UIControlStateNormal];
        fold.frame = CGRectMake(0, 0, 44, 44);
        fold.accessibilityLabel = open ? @"Close" : @"Open";
        const Editor::Item item = row.item;
        __weak CellList* weak_self = self;
        [fold addAction:[UIAction actionWithHandler:^(UIAction*) {
                [weak_self fold:item];
              }]
            forControlEvents:UIControlEventTouchUpInside];
        cell.editingAccessoryView = fold;
    }
    return cell;
}

- (void)fold:(Editor::Item)stack {
    if (!_open.erase(stack)) {
        _open.insert(stack);
    }
    [self load];
    [self.tableView reloadData];
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
    _view.editor.Select(_all[_rows[static_cast<std::size_t>(indexPath.row)]].item);
    [_view finishChange];
    [self close];
}

- (UITableViewCellEditingStyle)tableView:(UITableView*)tableView
           editingStyleForRowAtIndexPath:(NSIndexPath*)indexPath {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView*)tableView
    shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath*)path {
    return NO;
}

- (BOOL)tableView:(UITableView*)tableView canMoveRowAtIndexPath:(NSIndexPath*)indexPath {
    return YES;
}

/// Where a row can be moved to, and the place among those next to it that it gets there
- (std::vector<std::pair<NSInteger, std::size_t>>)placesFor:(NSInteger)source {
    const std::size_t from = _rows[static_cast<std::size_t>(source)];
    const std::size_t depth = _all[from].depth;
    // Those next to it are between the rows that are less deep.
    std::size_t first = from;
    while (first > 0 && _all[first - 1].depth >= depth) {
        --first;
    }
    std::size_t end = from + 1;
    while (end < _all.size() && _all[end].depth >= depth) {
        ++end;
    }
    const auto shown = [&](std::size_t index) {
        return std::ranges::find(_rows, index) - _rows.begin();
    };
    std::vector<std::pair<NSInteger, std::size_t>> places;
    std::size_t position = 0;
    for (std::size_t i = first; i < end; ++i) {
        if (_all[i].depth != depth) {
            continue;
        }
        if (i == from) {
            places.push_back({source, position});
            continue;
        }
        const NSInteger row = shown(i);
        places.push_back({row > source ? row - 1 : row, position});
        ++position;
    }
    // Below the last one, and what's in it
    const NSInteger after = end < _all.size() ? shown(end) : static_cast<NSInteger>(_rows.size());
    places.push_back({after > source ? after - 1 : after, position});
    return places;
}

- (NSIndexPath*)tableView:(UITableView*)tableView
    targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath*)source
                         toProposedIndexPath:(NSIndexPath*)proposed {
    NSInteger best = source.row;
    for (const auto& [row, position] : [self placesFor:source.row]) {
        if (std::abs(row - proposed.row) < std::abs(best - proposed.row)) {
            best = row;
        }
    }
    return [NSIndexPath indexPathForRow:best inSection:0];
}

- (void)tableView:(UITableView*)tableView
    moveRowAtIndexPath:(NSIndexPath*)source
           toIndexPath:(NSIndexPath*)destination {
    // Stacks may get other numbers, but their names stay.
    std::vector<std::string> open;
    for (const Editor::Item stack : _open) {
        open.push_back(_view.editor.Get().stacks[stack - Editor::FirstStackItem].name);
    }
    for (const auto& [row, position] : [self placesFor:source.row]) {
        if (row == destination.row) {
            _view.editor.MoveInList(_all[_rows[static_cast<std::size_t>(source.row)]].item,
                                    position);
            break;
        }
    }
    _open.clear();
    const auto& stacks = _view.editor.Get().stacks;
    for (std::size_t i = 0; i < stacks.size(); ++i) {
        if (std::ranges::find(open, stacks[i].name) != open.end()) {
            _open.insert(Editor::StackItem(i));
        }
    }
    // A moved stack takes what's in it along.
    __weak CellList* weak_self = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weak_self afterMove];
    });
}

- (void)afterMove {
    [_view finishChange];
    [self load];
    [self.tableView reloadData];
}

@end
