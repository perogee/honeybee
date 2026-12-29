// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Uses the app by itself, for pictures of its pages. HONEYBEE_STEPS has what to do and when, like
// "3 tap Skip;5.5 tile 2".

#include <cstdlib>
#import <UIKit/UIKit.h>
#import "honeybee/ios/main_screen.h"
#import "honeybee/ios/menu_pad.h"

namespace {

UIView* Find(UIView* view, bool (^fits)(UIView*)) {
    if (view.hidden || view.alpha < 0.01) {
        return nil;
    }
    for (UIView* inner in view.subviews.reverseObjectEnumerator) {
        if (UIView* const found = Find(inner, fits)) {
            return found;
        }
    }
    return fits(view) ? view : nil;
}

UIWindow* Window() {
    UIWindowScene* const scene =
        static_cast<UIWindowScene*>(UIApplication.sharedApplication.connectedScenes.anyObject);
    return scene.windows.firstObject;
}

void Do(NSString* what, NSString* with) {
    UIWindow* const window = Window();
    UINavigationController* const root =
        static_cast<UINavigationController*>(window.rootViewController);
    if ([what isEqualToString:@"tap"]) {
        UIView* const control = Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:UIControl.class] &&
                 ([view.accessibilityLabel hasPrefix:with] ||
                  ([view isKindOfClass:UIButton.class] &&
                   ([static_cast<UIButton*>(view).currentAttributedTitle.string hasPrefix:with] ||
                    [static_cast<UIButton*>(view).currentTitle hasPrefix:with])));
        });
        NSLog(@"LOOK tap %@: %@", with, control);
        [static_cast<UIControl*>(control)
            sendActionsForControlEvents:UIControlEventTouchUpInside];
    } else if ([what isEqualToString:@"touch"]) {
        // The page of the setup or the welcome, anywhere
        [Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:NSClassFromString(@"SetupPage")];
        }) performSelector:NSSelectorFromString(@"tapped")
                withObject:nil
                afterDelay:0];
    } else if ([what isEqualToString:@"leave"]) {
        [root.topViewController.navigationItem.backAction performWithSender:nil target:nil];
    } else if ([what isEqualToString:@"tile"]) {
        UICollectionView* const tiles =
            static_cast<UICollectionView*>(Find(window, ^bool(UIView* view) {
              return [view isKindOfClass:UICollectionView.class];
            }));
        [tiles.delegate collectionView:tiles
            shouldSelectItemAtIndexPath:[NSIndexPath indexPathForItem:with.integerValue
                                                            inSection:0]];
    } else if ([what isEqualToString:@"row"]) {
        UITableView* const table = static_cast<UITableView*>(Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:UITableView.class];
        }));
        [table.delegate tableView:table
            didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:with.integerValue inSection:0]];
    } else if ([what isEqualToString:@"line"]) {
        // A row of any section, by the start of its text
        UITableView* const table = static_cast<UITableView*>(Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:UITableView.class];
        }));
        for (NSInteger section = 0; section < table.numberOfSections; ++section) {
            for (NSInteger row = 0; row < [table numberOfRowsInSection:section]; ++row) {
                NSIndexPath* const path = [NSIndexPath indexPathForRow:row inSection:section];
                UITableViewCell* const cell = [table.dataSource tableView:table
                                                    cellForRowAtIndexPath:path];
                if ([cell.textLabel.text hasPrefix:with]) {
                    [table scrollToRowAtIndexPath:path
                                 atScrollPosition:UITableViewScrollPositionMiddle
                                         animated:NO];
                    [table.delegate tableView:table didSelectRowAtIndexPath:path];
                    return;
                }
            }
        }
        NSLog(@"LOOK no line %@", with);
    } else if ([what isEqualToString:@"pad"]) {
        // A button of a controller
        NSDictionary<NSString*, NSNumber*>* const buttons = @{
            @"up": @(PadUp),
            @"down": @(PadDown),
            @"left": @(PadLeft),
            @"right": @(PadRight),
            @"choose": @(PadChoose),
            @"back": @(PadBack),
            @"start": @(PadStart),
            @"l1": @(PadL1),
            @"r1": @(PadR1),
            @"l2": @(PadL2),
            @"r2": @(PadR2),
        };
        if (NSNumber* const button = buttons[with]) {
            PressMenuPad(static_cast<PadButton>(button.integerValue));
        }
    } else if ([what isEqualToString:@"write"]) {
        // Into the field that's being edited
        UIView* const field = Find(window, ^bool(UIView* view) {
          return view.isFirstResponder && [view conformsToProtocol:@protocol(UIKeyInput)];
        });
        [static_cast<id<UIKeyInput>>(field) insertText:with];
    } else if ([what isEqualToString:@"type"]) {
        UIView* const field = Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:UITextField.class] &&
                 [view.accessibilityLabel isEqualToString:with];
        });
        [field becomeFirstResponder];
    } else if ([what isEqualToString:@"page"]) {
        // A page of the first setup, by the name of the method that shows it
        UINavigationController* const setup =
            static_cast<UINavigationController*>(root.presentedViewController);
        const SEL show = NSSelectorFromString(with);
        if ([setup.topViewController respondsToSelector:show]) {
            [NSObject cancelPreviousPerformRequestsWithTarget:setup.topViewController];
            [setup.topViewController performSelector:show withObject:nil afterDelay:0];
        }
    } else if ([what isEqualToString:@"game"]) {
        // Something the game's screen can do, by the name of the method, and what it's done with
        NSArray<NSString*>* const parts = [with componentsSeparatedByString:@" "];
        const SEL act = NSSelectorFromString(parts.firstObject);
        if ([root.presentedViewController respondsToSelector:act]) {
            [root.presentedViewController performSelector:act
                                               withObject:parts.count > 1 ? parts[1] : nil
                                               afterDelay:0];
        }
    } else if ([what isEqualToString:@"forget"]) {
        // A setting, so it's as if it was never made
        [NSUserDefaults.standardUserDefaults removeObjectForKey:with];
    } else if ([what isEqualToString:@"back"]) {
        [root popViewControllerAnimated:YES];
    } else if ([what isEqualToString:@"import"]) {
        NSString* const documents =
            NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
                .firstObject;
        MainScreen* const main = static_cast<MainScreen*>(root.viewControllers.firstObject);
        [main addFiles:@[
            [NSURL fileURLWithPath:[documents stringByAppendingPathComponent:with]]
        ]
                 then:nil];
    }
}

} // Anonymous namespace

void StartLookDriver() {
    const char* const steps = std::getenv("HONEYBEE_STEPS");
    if (!steps) {
        return;
    }
    for (NSString* step in [@(steps) componentsSeparatedByString:@";"]) {
        NSArray<NSString*>* const words = [step componentsSeparatedByString:@" "];
        if (words.count < 2) {
            continue;
        }
        NSString* const with =
            [[words subarrayWithRange:NSMakeRange(2, words.count - 2)]
                componentsJoinedByString:@" "];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     static_cast<int64_t>(words[0].doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         Do(words[1], with);
                       });
    }
}
