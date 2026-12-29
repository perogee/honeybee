// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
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
        {CellType::AssetMirror, @"Asset Mirror", @"Non-interactable Mirrored Asset",
         @"photo.on.rectangle"},
        {CellType::TouchRegion, @"Touch Region",
         @"Map region of the screen to a section of the touchscreen", @"hand.tap"},
        {CellType::Gestures, @"Gestures", @"Map region of the screen to detect gestures",
         @"hand.draw"},
        {CellType::TouchMenu, @"Touch Menu",
         @"Simulate smart touch menu by emulating dpad inputs", @"square.grid.2x2"},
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
constexpr CGFloat LoupeSize = 110; ///< Shows the pixels around a chosen one
constexpr int LoupePixels = 11;    ///< Across, with the chosen one in the middle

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
    UILabel* _controllerSign; ///< While the layouts for a controller are edited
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

    _controllerSign = [[UILabel alloc] init];
    UIFont* const font = [UIFont systemFontOfSize:13];
    NSMutableAttributedString* const sign =
        [[NSMutableAttributedString alloc] initWithString:@"Controller Mode "
                                               attributes:@{NSFontAttributeName : font}];
    [sign appendAttributedString:[[NSAttributedString alloc]
                                     initWithString:@"Enabled"
                                         attributes:@{
                                             NSFontAttributeName : [UIFont boldSystemFontOfSize:13]
                                         }]];
    _controllerSign.attributedText = sign;
    _controllerSign.textColor = UIColor.whiteColor;
    _controllerSign.textAlignment = NSTextAlignmentCenter;
    _controllerSign.backgroundColor = BarColor();
    _controllerSign.layer.cornerRadius = 10;
    _controllerSign.layer.masksToBounds = YES;
    _controllerSign.userInteractionEnabled = NO;
    _controllerSign.hidden = YES;
    [self addSubview:_controllerSign];
}

/// At the bottom in the middle
- (void)placeControllerSign {
    const CGSize text = [_controllerSign intrinsicContentSize];
    const CGFloat width = text.width + 24;
    const CGFloat height = text.height + 10;
    const CGFloat bottom = CGRectGetMaxY(self.bounds) - MAX(self.safeAreaInsets.bottom, 8) - 6;
    _controllerSign.frame =
        CGRectMake(CGRectGetMidX(self.bounds) - width / 2, bottom - height, width, height);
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
    [self barMoved];
}

/// The selection's handle, menu button and arrows stay off the bar.
- (void)barMoved {
    const CGRect bar = _bar.frame;
    _editor.SetObstacle(
        Honeybee::Rect{static_cast<float>(bar.origin.x), static_cast<float>(bar.origin.y),
                       static_cast<float>(bar.size.width), static_cast<float>(bar.size.height)});
    if (self.window) {
        [self refresh];
    }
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
    [self barMoved];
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
        [actions addObject:[self makeAction:@"Duplicate"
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
    _controllerSign.hidden = _trying || !_editor.Get().controller;
    if (!_controllerSign.hidden) {
        [self placeControllerSign];
    }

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

namespace {

NSString* const GridKey = @"SectionGrid";
constexpr std::array<float, 4> Grids{1, 4, 8, 16}; ///< The first is just whole pixels
constexpr CGFloat HandleSize = 10;

} // Anonymous namespace

@implementation SectionView {
    CGRect _screen;
    CGFloat _scale; // Points per pixel of the bottom screen
    bool _spot;
    void (^_then)(bool done, Honeybee::Rect section);

    bool _has;
    Honeybee::Rect _box; // In pixels, a spot only has a position.
    float _grid;

    CAShapeLayer* _mark;
    CAShapeLayer* _handles;
    UIImageView* _moveSign;
    UILabel* _readout;
    UIButton* _done;

    // While dragging
    Honeybee::Rect _before;
    CGPoint _start;
    unsigned _edges; // Of a handle
    bool _moving;
    bool _ignoring; // A touch on the bar or the panel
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
    _scale = screen.size.width / Honeybee::BottomScreenWidth;
    _spot = spot;
    _then = [then copy];
    _has = section.has_value();
    _box = section.value_or(Honeybee::Rect{});
    const NSInteger grid = [NSUserDefaults.standardUserDefaults integerForKey:GridKey];
    _grid = Grids[static_cast<std::size_t>(std::clamp<NSInteger>(grid, 0, Grids.size() - 1))];

    _mark = [CAShapeLayer layer];
    _mark.strokeColor = MarkColor().CGColor;
    _mark.fillColor = [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:0.2].CGColor;
    _mark.lineWidth = 2;
    [self.layer addSublayer:_mark];
    _handles = [CAShapeLayer layer];
    _handles.fillColor = MarkColor().CGColor;
    _handles.strokeColor = UIColor.blackColor.CGColor;
    _handles.lineWidth = 1;
    [self.layer addSublayer:_handles];
    _moveSign = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"arrow.up.and.down.and.arrow.left.and.right"]];
    _moveSign.tintColor = [UIColor colorWithWhite:1 alpha:0.8];
    _moveSign.userInteractionEnabled = NO;
    [self addSubview:_moveSign];

    const CGFloat width = MIN(MAX(screen.size.width, 300), frame.size.width - 10);
    UIView* bar = MakeQuestionBar(self, title, width, &_done);
    bar.frame =
        CGRectMake(CGRectGetMidX(screen) - width / 2, CGRectGetMinY(screen) - 50, width, BarRow);
    [self addSubview:bar];
    if (!spot) {
        [self addPanel];
    }
    [self draw];
    return self;
}

/// Next to the screen if there's room: the grid, where the section is, and Clear
- (void)addPanel {
    constexpr CGFloat width = 136;
    UILabel* grid_label = [[UILabel alloc] init];
    grid_label.text = @"Grid";
    grid_label.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    grid_label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];

    UISegmentedControl* grid =
        [[UISegmentedControl alloc] initWithItems:@[ @"Off", @"4", @"8", @"16" ]];
    grid.selectedSegmentIndex = std::ranges::find(Grids, _grid) - Grids.begin();
    grid.selectedSegmentTintColor = MarkColor();
    [grid setTitleTextAttributes:@{NSForegroundColorAttributeName : UIColor.whiteColor}
                        forState:UIControlStateNormal];
    [grid setTitleTextAttributes:@{NSForegroundColorAttributeName : UIColor.blackColor}
                        forState:UIControlStateSelected];
    __weak SectionView* weak_self = self;
    [grid addAction:[UIAction actionWithHandler:^(UIAction* action) {
            const NSInteger index =
                static_cast<UISegmentedControl*>(action.sender).selectedSegmentIndex;
            [weak_self setGridIndex:index];
          }]
        forControlEvents:UIControlEventValueChanged];

    _readout = [[UILabel alloc] init];
    _readout.numberOfLines = 2;
    _readout.textAlignment = NSTextAlignmentCenter;
    _readout.textColor = UIColor.whiteColor;
    _readout.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];

    UIButton* clear = [UIButton buttonWithType:UIButtonTypeSystem];
    [clear setTitle:@"Clear" forState:UIControlStateNormal];
    clear.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    clear.tintColor = UIColor.whiteColor;
    [clear addTarget:self action:@selector(clear) forControlEvents:UIControlEventTouchUpInside];

    UIStackView* stack =
        [[UIStackView alloc] initWithArrangedSubviews:@[ grid_label, grid, _readout, clear ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView* panel = [[UIView alloc] init];
    panel.backgroundColor = BarColor();
    panel.layer.cornerRadius = 12;
    [panel addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:10],
        [stack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-10],
        [stack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:10],
        [stack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-10],
        [panel.widthAnchor constraintEqualToConstant:width],
    ]];
    [_readout.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    const CGFloat height = [panel systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height;

    const CGRect room = self.bounds;
    CGPoint origin;
    if (CGRectGetMaxX(room) - CGRectGetMaxX(_screen) >= width + 16) {
        origin = CGPointMake(CGRectGetMaxX(_screen) + 12, CGRectGetMidY(_screen) - height / 2);
    } else if (CGRectGetMaxY(room) - CGRectGetMaxY(_screen) >= height + 16) {
        origin = CGPointMake(CGRectGetMidX(_screen) - width / 2, CGRectGetMaxY(_screen) + 12);
    } else if (CGRectGetMinX(_screen) - CGRectGetMinX(room) >= width + 16) {
        origin =
            CGPointMake(CGRectGetMinX(_screen) - 12 - width, CGRectGetMidY(_screen) - height / 2);
    } else {
        origin = CGPointMake(CGRectGetMaxX(room) - width - 6, CGRectGetMaxY(room) - height - 6);
    }
    panel.translatesAutoresizingMaskIntoConstraints = YES;
    panel.frame = CGRectMake(origin.x, origin.y, width, height);
    [self addSubview:panel];
}

- (void)setGridIndex:(NSInteger)index {
    const auto i = static_cast<std::size_t>(std::clamp<NSInteger>(index, 0, Grids.size() - 1));
    _grid = Grids[i];
    [NSUserDefaults.standardUserDefaults setInteger:static_cast<NSInteger>(i) forKey:GridKey];
}

- (void)clear {
    _has = false;
    [self draw];
}

/// On this view
- (CGRect)boxRect {
    return CGRectMake(_screen.origin.x + _box.x * _scale, _screen.origin.y + _box.y * _scale,
                      _box.width * _scale, _box.height * _scale);
}

/// Where the handles are, with the edges that each moves
- (std::array<std::pair<CGPoint, unsigned>, 8>)handlesOf:(CGRect)box {
    using namespace Honeybee;
    const CGFloat left = CGRectGetMinX(box);
    const CGFloat right = CGRectGetMaxX(box);
    const CGFloat top = CGRectGetMinY(box);
    const CGFloat bottom = CGRectGetMaxY(box);
    const CGFloat x = CGRectGetMidX(box);
    const CGFloat y = CGRectGetMidY(box);
    return {{
        {{left, top}, LeftEdge | TopEdge},
        {{right, top}, RightEdge | TopEdge},
        {{left, bottom}, LeftEdge | BottomEdge},
        {{right, bottom}, RightEdge | BottomEdge},
        {{x, top}, TopEdge},
        {{x, bottom}, BottomEdge},
        {{left, y}, LeftEdge},
        {{right, y}, RightEdge},
    }};
}

- (void)draw {
    UIBezierPath* path = [UIBezierPath bezierPath];
    UIBezierPath* handles = [UIBezierPath bezierPath];
    const CGRect box = [self boxRect];
    if (_spot) {
        const CGPoint at = box.origin;
        [path appendPath:[UIBezierPath
                             bezierPathWithOvalInRect:CGRectMake(at.x - 14, at.y - 14, 28, 28)]];
        [path appendPath:[UIBezierPath
                             bezierPathWithOvalInRect:CGRectMake(at.x - 2, at.y - 2, 4, 4)]];
    } else if (_has) {
        [path appendPath:[UIBezierPath bezierPathWithRect:box]];
        for (const auto& [point, edges] : [self handlesOf:box]) {
            [handles
                appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(point.x - HandleSize / 2,
                                                                       point.y - HandleSize / 2,
                                                                       HandleSize, HandleSize)]];
        }
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _mark.path = path.CGPath;
    _handles.path = handles.CGPath;
    [CATransaction commit];
    _mark.hidden = !_has;
    _handles.hidden = !_has;
    _done.enabled = _has;
    _moveSign.hidden = _spot || !_has || box.size.width < 70 || box.size.height < 70;
    _moveSign.center = CGPointMake(CGRectGetMidX(box), CGRectGetMidY(box));
    if (_has) {
        _readout.text =
            [NSString stringWithFormat:@"X %d  Y %d\n%d × %d", static_cast<int>(std::round(_box.x)),
                                       static_cast<int>(std::round(_box.y)),
                                       static_cast<int>(std::round(_box.width)),
                                       static_cast<int>(std::round(_box.height))];
    } else {
        _readout.text = @"";
    }
}

/// In pixels of the bottom screen
- (CGPoint)pixelsOf:(CGPoint)point {
    return CGPointMake((point.x - _screen.origin.x) / _scale,
                       (point.y - _screen.origin.y) / _scale);
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    _ignoring = touches.anyObject.view != self;
    if (_ignoring) {
        return;
    }
    _start = [touches.anyObject locationInView:self];
    _before = _box;
    _edges = 0;
    _moving = false;
    if (!_spot && _has) {
        // Small enough that the middle of a small box is still for moving it
        const CGRect box = [self boxRect];
        const CGFloat reach =
            std::clamp(std::min(box.size.width, box.size.height) / 3, CGFloat{10}, CGFloat{22});
        CGFloat nearest = reach;
        for (const auto& [point, edges] : [self handlesOf:box]) {
            const CGFloat distance = std::hypot(point.x - _start.x, point.y - _start.y);
            if (distance <= nearest) {
                nearest = distance;
                _edges = edges;
            }
        }
        _moving = !_edges && CGRectContainsPoint(box, _start);
    }
    [self touchesMoved:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_ignoring) {
        return;
    }
    const CGPoint point = [touches.anyObject locationInView:self];
    const float dx = static_cast<float>((point.x - _start.x) / _scale);
    const float dy = static_cast<float>((point.y - _start.y) / _scale);
    if (_spot) {
        const CGPoint at = [self pixelsOf:point];
        _box.x = std::clamp(static_cast<float>(at.x), 0.0f, Honeybee::BottomScreenWidth - 1);
        _box.y = std::clamp(static_cast<float>(at.y), 0.0f, Honeybee::ScreenHeight - 1);
        _has = true;
    } else if (_edges) {
        _box = Honeybee::ResizeSection(_before, _edges, dx, dy, _grid);
    } else if (_moving) {
        _box = Honeybee::MoveSection(_before, dx, dy, _grid);
    } else {
        const CGPoint from = [self pixelsOf:_start];
        const CGPoint to = [self pixelsOf:point];
        if (const auto box =
                Honeybee::DrawSection(static_cast<float>(from.x), static_cast<float>(from.y),
                                      static_cast<float>(to.x), static_cast<float>(to.y), _grid)) {
            _box = *box;
            _has = true;
        }
    }
    [self draw];
}

- (void)cancel {
    _then(false, {});
}

- (void)finish {
    if (!_has) {
        return;
    }
    // Whole pixels of the 3DS
    const auto whole = [](float value, float most) {
        return std::clamp(std::round(value), 0.0f, most);
    };
    Honeybee::Rect section{whole(_box.x, Honeybee::BottomScreenWidth - (_spot ? 1 : 8)),
                           whole(_box.y, Honeybee::ScreenHeight - (_spot ? 1 : 8)), 0, 0};
    if (!_spot) {
        section.width =
            std::max(whole(_box.x + _box.width, Honeybee::BottomScreenWidth) - section.x, 8.0f);
        section.height =
            std::max(whole(_box.y + _box.height, Honeybee::ScreenHeight) - section.y, 8.0f);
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
    UISegmentedControl* _views;

    bool _color; ///< A pixel's color is chosen
    std::optional<Honeybee::ScreenPixel> _pixel;
    int _precision;
    UIImageView* _loupe; ///< The pixels around it, bigger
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
    _precision = Honeybee::DefaultPrecision;
    if (const Honeybee::GameThing* const thing = Honeybee::FindGameThing(editor->Get(), chosen);
        thing && thing->is_pixel) {
        _color = _showsGame = true;
        _pixel = Honeybee::ScreenPixel{thing->top, thing->pixel_x, thing->pixel_y};
        _precision = thing->precision;
    }
    _loupe = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, LoupeSize, LoupeSize)];
    _loupe.layer.magnificationFilter = kCAFilterNearest;
    _loupe.layer.cornerRadius = LoupeSize / 2;
    _loupe.layer.borderColor = UIColor.whiteColor.CGColor;
    _loupe.layer.borderWidth = 2;
    _loupe.clipsToBounds = YES;
    _loupe.userInteractionEnabled = NO;
    CALayer* const middle = [CALayer layer];
    const CGFloat cell = LoupeSize / LoupePixels;
    middle.frame =
        CGRectMake((LoupeSize - cell) / 2 - 1, (LoupeSize - cell) / 2 - 1, cell + 2, cell + 2);
    middle.borderColor = MarkColor().CGColor;
    middle.borderWidth = 2;
    [_loupe.layer addSublayer:middle];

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
        [[UISegmentedControl alloc] initWithItems:@[ @"Game", @"Controller", @"Memory", @"Color" ]];
    views.frame = CGRectInset(_bar.bounds, 82, 7);
    views.selectedSegmentIndex = _color ? 3 : _inMemory ? 2 : _showsGame ? 0 : 1;
    views.apportionsSegmentWidthsByContent = YES;
    [views addTarget:self action:@selector(turn:) forControlEvents:UIControlEventValueChanged];
    [_bar addSubview:views];
    _views = views;
    [_bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                       action:@selector(dragBar:)]];
    [self addSubview:_loupe];
    [self addSubview:_bar];
    [self draw];
    return self;
}

- (const Honeybee::BothScreens&)screens {
    return _screens;
}

- (void)setOnlyPictures:(bool)onlyPictures {
    _onlyPictures = onlyPictures;
    _views.hidden = onlyPictures;
}

- (std::optional<Honeybee::Thing>)thing {
    return _showsGame ? std::nullopt : _thing;
}

/// Of the chosen pixel, if the game could be looked at
- (std::optional<Honeybee::Color>)pixelColor {
    if (!_pixel) {
        return std::nullopt;
    }
    const std::string& pixels = _look.pixels[_pixel->top ? 0 : 1];
    const unsigned width = _pixel->top ? 400 : 320;
    const std::size_t at = (std::size_t{_pixel->y} * width + _pixel->x) * 3;
    if (pixels.size() != std::size_t{width} * 240 * 3) {
        return std::nullopt;
    }
    return Honeybee::Color{static_cast<unsigned char>(pixels[at]),
                           static_cast<unsigned char>(pixels[at + 1]),
                           static_cast<unsigned char>(pixels[at + 2])};
}

- (std::optional<Honeybee::GameThing>)gameThing {
    if (_color) {
        const auto color = self.pixelColor;
        if (!_showsGame || !color) {
            return std::nullopt;
        }
        Honeybee::GameThing thing =
            Honeybee::MakePixelThing(_pixel->top, _pixel->x, _pixel->y, *color);
        thing.precision = _precision;
        return thing;
    }
    const auto& choice = _elements->GetChoice();
    if (!_showsGame || _inMemory || !choice) {
        return std::nullopt;
    }
    const std::size_t screen = choice->top ? 0 : 1;
    return Honeybee::MakeGameThing(choice->top, _look.screens[screen].elements, choice->elements,
                                   choice->tapped, _look.pixels[screen]);
}

- (void)turn:(UISegmentedControl*)views {
    _color = views.selectedSegmentIndex == 3;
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
    [self showLoupe];
    if (_inMemory) {
        // Nothing to point at
    } else if (_color) {
        if (_pixel && self.pixelColor) {
            const CGRect rect = ToCGRect(Honeybee::PlaceOf(_screens, *_pixel).Grown(4));
            path = [UIBezierPath bezierPathWithOvalInRect:rect];
        }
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
    if (_color) {
        [self pointAt:point];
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
    if (_color) {
        [self pointAt:[touches.anyObject locationInView:self]];
        return;
    }
    if (_showsGame && !_inMemory) {
        const CGPoint point = [touches.anyObject locationInView:self];
        _elements->Move(static_cast<float>(point.x), static_cast<float>(point.y));
        [self draw];
    }
}

- (void)pointAt:(CGPoint)point {
    if (auto pixel = Honeybee::FindPixel(_screens, static_cast<float>(point.x),
                                         static_cast<float>(point.y))) {
        _pixel = pixel;
        [self draw];
    }
}

/// Over the chosen pixel, or below it if there's no room
- (void)showLoupe {
    const auto color = self.pixelColor;
    _loupe.hidden = !_color || !color;
    if (_loupe.hidden) {
        return;
    }
    const std::string& pixels = _look.pixels[_pixel->top ? 0 : 1];
    const int width = _pixel->top ? 400 : 320;
    std::vector<unsigned char> rgba(LoupePixels * LoupePixels * 4, 0);
    for (int row = 0; row < LoupePixels; ++row) {
        for (int column = 0; column < LoupePixels; ++column) {
            const int x = static_cast<int>(_pixel->x) + column - LoupePixels / 2;
            const int y = static_cast<int>(_pixel->y) + row - LoupePixels / 2;
            unsigned char* const out = &rgba[(row * LoupePixels + column) * 4];
            if (x >= 0 && y >= 0 && x < width && y < 240) {
                const std::size_t at = (static_cast<std::size_t>(y) * width + x) * 3;
                out[0] = static_cast<unsigned char>(pixels[at]);
                out[1] = static_cast<unsigned char>(pixels[at + 1]);
                out[2] = static_cast<unsigned char>(pixels[at + 2]);
            }
            out[3] = 255;
        }
    }
    CGColorSpaceRef const space = CGColorSpaceCreateDeviceRGB();
    CGContextRef const context =
        CGBitmapContextCreate(rgba.data(), LoupePixels, LoupePixels, 8, LoupePixels * 4, space,
                              kCGImageAlphaPremultipliedLast);
    CGImageRef const image = context ? CGBitmapContextCreateImage(context) : nullptr;
    _loupe.image = image ? [UIImage imageWithCGImage:image] : nil;
    if (image) {
        CGImageRelease(image);
    }
    if (context) {
        CGContextRelease(context);
    }
    CGColorSpaceRelease(space);

    const CGRect at = ToCGRect(Honeybee::PlaceOf(_screens, *_pixel));
    CGFloat top = CGRectGetMidY(at) - LoupeSize - 30;
    if (top < CGRectGetMaxY(_bar.frame) + 4) {
        top = CGRectGetMidY(at) + 30;
    }
    _loupe.frame = CGRectMake(CGRectGetMidX(at) - LoupeSize / 2, top, LoupeSize, LoupeSize);
    KeepInside(_loupe, self.bounds);
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_color) {
        return;
    }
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

@interface CellList () <UIGestureRecognizerDelegate>
@end

@implementation CellList {
    __weak EditorView* _view;
    std::vector<Editor::ListRow> _all;
    std::vector<std::size_t> _rows; ///< Those of _all that are shown
    std::set<Editor::Item> _open;   ///< Stacks that show what's in them
    NSInteger _holding;             ///< The row a finger holds, so taps select more; or -1
    NSInteger _held;                ///< The row just held, which isn't selected by letting go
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
    self.tableView.multipleTouchEnabled = YES;
    _holding = _held = -1;
    // A tap on a row's handle shows the menu; holding it still moves the row.
    UITapGestureRecognizer* const tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tap:)];
    tap.cancelsTouchesInView = NO;
    tap.delegate = self;
    [self.tableView addGestureRecognizer:tap];
    // While a finger holds a row, tapping others selects them too, as on the honeycomb.
    UILongPressGestureRecognizer* const hold =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)];
    hold.minimumPressDuration = 0.3;
    hold.cancelsTouchesInView = NO;
    hold.delegate = self;
    [self.tableView addGestureRecognizer:hold];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other {
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)gesture {
    // Holding the handle moves the row instead.
    return ![gesture isKindOfClass:UILongPressGestureRecognizer.class] ||
           [self handleRowAt:[gesture locationInView:self.tableView]] < 0;
}

/// The row whose handle (the lines for moving it) is at that place, or -1
- (NSInteger)handleRowAt:(CGPoint)point {
    NSIndexPath* const path = [self.tableView indexPathForRowAtPoint:point];
    UITableViewCell* const cell = path ? [self.tableView cellForRowAtIndexPath:path] : nil;
    if (!cell) {
        return -1;
    }
    CGRect handle = CGRectMake(CGRectGetMaxX(cell.bounds) - 56, 0, 56, cell.bounds.size.height);
    for (UIView* part in cell.subviews) {
        if ([NSStringFromClass(part.class) containsString:@"Reorder"]) {
            handle = CGRectInset(part.frame, -6, 0);
        }
    }
    return CGRectContainsPoint(handle, [self.tableView convertPoint:point toView:cell]) ? path.row
                                                                                        : -1;
}

- (void)hold:(UILongPressGestureRecognizer*)hold {
    if (hold.state == UIGestureRecognizerStateBegan) {
        NSIndexPath* const path =
            [self.tableView indexPathForRowAtPoint:[hold locationInView:self.tableView]];
        if (!path) {
            return;
        }
        _holding = _held = path.row;
        const Editor::Item item = [self itemAt:path.row];
        const auto& selection = _view.editor.GetSelection();
        if (std::ranges::find(selection, item) == selection.end()) {
            _view.editor.Select(item);
            [self changed];
        }
    } else if (hold.state == UIGestureRecognizerStateEnded ||
               hold.state == UIGestureRecognizerStateCancelled ||
               hold.state == UIGestureRecognizerStateFailed) {
        _holding = -1;
        dispatch_async(dispatch_get_main_queue(), ^{
          self->_held = -1;
        });
    }
}

- (void)tap:(UITapGestureRecognizer*)tap {
    const CGPoint point = [tap locationInView:self.tableView];
    NSIndexPath* const path = [self.tableView indexPathForRowAtPoint:point];
    if (!path) {
        return;
    }
    if (_holding >= 0) {
        if (path.row != _holding) {
            _view.editor.PickMore([self itemAt:path.row]);
            [self changed];
        }
        return;
    }
    if ([self handleRowAt:point] < 0) {
        return;
    }
    const Editor::Item item = [self itemAt:path.row];
    const auto& selection = _view.editor.GetSelection();
    if (std::ranges::find(selection, item) == selection.end()) {
        _view.editor.Select(item);
        [self changed];
    }
    UITableViewCell* const cell = [self.tableView cellForRowAtIndexPath:path];
    [self showMenuAt:[self.tableView convertPoint:point toView:cell] in:cell];
}

- (Editor::Item)itemAt:(NSInteger)row {
    return _all[_rows[static_cast<std::size_t>(row)]].item;
}

/// The honeycomb shows the new selection; the list too.
- (void)changed {
    [_view finishChange];
    [self load];
    [self.tableView reloadData];
}

/// What the selection's menu on the honeycomb has
- (void)showMenuAt:(CGPoint)point in:(UIView*)view {
    Editor& editor = _view.editor;
    __weak CellList* weak_self = self;
    __weak EditorView* weak_view = _view;
    UIAlertController* const menu =
        [UIAlertController alertControllerWithTitle:nil
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    const auto add = [&](NSString* title, UIAlertActionStyle style, void (^then)(void)) {
        [menu addAction:[UIAlertAction actionWithTitle:title
                                                 style:style
                                               handler:^(UIAlertAction*) {
                                                 then();
                                               }]];
    };
    const auto change = [&](NSString* title, void (^then)(Editor& editor)) {
        add(title, UIAlertActionStyleDefault, ^{
          if (EditorView* const shown = weak_view) {
              then(shown.editor);
              [weak_self changed];
          }
        });
    };
    const bool is_stack = editor.GetSelectedStack().has_value();
    if (is_stack) {
        change(@"Open", ^(Editor& editor) {
          editor.OpenStack();
        });
    }
    if (editor.HasSettings()) {
        add(@"Settings", UIAlertActionStyleDefault, ^{
          [weak_self dismissViewControllerAnimated:YES
                                        completion:^{
                                          if (EditorView* const shown = weak_view) {
                                              shown.settingsTapped();
                                          }
                                        }];
        });
    }
    if (editor.GetSelection().size() > 1 && editor.CanStack()) {
        change(@"New Stack", ^(Editor& editor) {
          editor.StackSelection();
        });
    }
    if (!editor.GetTargets().empty()) {
        add(@"Add to Stack", UIAlertActionStyleDefault, ^{
          [weak_self showStacksAt:point in:view];
        });
    }
    if (editor.CanLeaveStack()) {
        change(@"Remove from Stack", ^(Editor& editor) {
          editor.LeaveStack();
        });
    }
    if (editor.CanCopy()) {
        change(@"Duplicate", ^(Editor& editor) {
          editor.Copy();
        });
    }
    if (is_stack) {
        add(@"Unstack", UIAlertActionStyleDefault, ^{
          [weak_self confirm:@"Unstack"
                  onlyStacks:true
                        then:^(Editor& editor) {
                          editor.Unstack();
                        }];
        });
    }
    if (editor.CanDelete()) {
        add(@"Delete", UIAlertActionStyleDestructive, ^{
          [weak_self confirm:@"Delete"
                  onlyStacks:false
                        then:^(Editor& editor) {
                          editor.Delete();
                        }];
        });
    }
    add(@"Cancel", UIAlertActionStyleCancel,
        ^{
        });
    menu.popoverPresentationController.sourceView = view;
    menu.popoverPresentationController.sourceRect = CGRectMake(point.x, point.y, 1, 1);
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)showStacksAt:(CGPoint)point in:(UIView*)view {
    __weak CellList* weak_self = self;
    __weak EditorView* weak_view = _view;
    UIAlertController* const menu =
        [UIAlertController alertControllerWithTitle:@"Add to Stack"
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    for (const std::size_t stack : _view.editor.GetTargets()) {
        NSString* const name = @(_view.editor.Get().stacks[stack].name.c_str()) ?: @"Stack";
        [menu addAction:[UIAlertAction actionWithTitle:name
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction*) {
                                                 if (EditorView* const shown = weak_view) {
                                                     shown.editor.MoveToStack(stack);
                                                     [weak_self changed];
                                                 }
                                               }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    menu.popoverPresentationController.sourceView = view;
    menu.popoverPresentationController.sourceRect = CGRectMake(point.x, point.y, 1, 1);
    [self presentViewController:menu animated:YES completion:nil];
}

/// Asks first if other cells only work together with the selection.
- (void)confirm:(NSString*)what onlyStacks:(bool)only_stacks then:(void (^)(Editor&))then {
    __weak CellList* weak_self = self;
    __weak EditorView* weak_view = _view;
    void (^const run)(void) = ^{
      if (EditorView* const shown = weak_view) {
          then(shown.editor);
          [weak_self changed];
      }
    };
    if (!_view.editor.IsNeeded(only_stacks)) {
        run();
        return;
    }
    UIAlertController* const question = [UIAlertController
        alertControllerWithTitle:nil
                         message:[NSString stringWithFormat:@"Other cells only work together with "
                                                            @"this. %@ it anyway?",
                                                            what]
                  preferredStyle:UIAlertControllerStyleAlert];
    [question addAction:[UIAlertAction actionWithTitle:what
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction*) {
                                                 run();
                                               }]];
    [question addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                 style:UIAlertActionStyleCancel
                                               handler:nil]];
    [self presentViewController:question animated:YES completion:nil];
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
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    if (_holding >= 0 || _held >= 0) {
        return; // Taps while holding select more (tap:), and letting go selects nothing.
    }
    _view.editor.Select([self itemAt:indexPath.row]);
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
