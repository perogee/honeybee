// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Uses the app by itself, for pictures of its pages. HONEYBEE_STEPS has what to do and when, like
// "3 tap Skip;5.5 tile 2".

#include <cstdlib>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "honeybee/ios/main_screen.h"
#import "honeybee/ios/menu_pad.h"

// A finger where the view asks for it
@interface LookTouch : UITouch
@property(nonatomic) CGPoint point; ///< In the window
@property(nonatomic) NSTimeInterval time;
@end

@implementation LookTouch

- (CGPoint)locationInView:(UIView*)view {
    return view ? [view convertPoint:self.point fromView:nil] : self.point;
}

- (NSTimeInterval)timestamp {
    return self.time;
}

@end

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
    } else if ([what isEqualToString:@"finger"]) {
        // On a cell, at a place in the window from 0 to 1
        NSArray<NSString*>* const parts = [with componentsSeparatedByString:@" "];
        UIView* const cells = Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:NSClassFromString(@"ControlsView")];
        });
        LookTouch* const touch = [[LookTouch alloc] init];
        touch.point = CGPointMake(parts.firstObject.doubleValue * window.bounds.size.width,
                                  parts.lastObject.doubleValue * window.bounds.size.height);
        touch.time = NSProcessInfo.processInfo.systemUptime;
        NSSet<UITouch*>* const touches = [NSSet setWithObject:touch];
        NSLog(@"LOOK finger %@: %@", with, cells);
        [cells touchesBegan:touches withEvent:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10),
                       dispatch_get_main_queue(), ^{
                         touch.time = NSProcessInfo.processInfo.systemUptime;
                         [cells touchesEnded:touches withEvent:nil];
                       });
    } else if ([what isEqualToString:@"swipe"]) {
        // What a row's button does that a swipe shows: "<row> <text of the button>"
        NSArray<NSString*>* const parts = [with componentsSeparatedByString:@" "];
        UITableView* const table = static_cast<UITableView*>(Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:UITableView.class];
        }));
        UISwipeActionsConfiguration* const swipe =
            [table.delegate tableView:table
                trailingSwipeActionsConfigurationForRowAtIndexPath:
                    [NSIndexPath indexPathForRow:parts.firstObject.integerValue inSection:0]];
        for (UIContextualAction* action in swipe.actions) {
            if ([action.title isEqualToString:parts.lastObject]) {
                action.handler(action, table,
                               ^(BOOL done) {
                                 NSLog(@"LOOK swipe %@: %d", with, done);
                               });
            }
        }
    } else if ([what isEqualToString:@"pick"]) {
        // A file of the documents, as if it was picked for this page
        UIViewController<UIDocumentPickerDelegate>* const page =
            static_cast<UIViewController<UIDocumentPickerDelegate>*>(root.topViewController);
        if ([page respondsToSelector:@selector(documentPicker:didPickDocumentsAtURLs:)]) {
            NSString* const documents =
                NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
                    .firstObject;
            UIDocumentPickerViewController* const picker = [[UIDocumentPickerViewController alloc]
                initForOpeningContentTypes:@[ UTTypeData ]];
            NSURL* const file =
                [NSURL fileURLWithPath:[documents stringByAppendingPathComponent:with]];
            [page documentPicker:picker didPickDocumentsAtURLs:@[ file ]];
        }
    } else if ([what isEqualToString:@"wheel"]) {
        // To a row of a picker
        UIPickerView* const picker = static_cast<UIPickerView*>(Find(window, ^bool(UIView* view) {
          return [view isKindOfClass:UIPickerView.class];
        }));
        [picker selectRow:with.integerValue inComponent:0 animated:YES];
        [picker.delegate pickerView:picker didSelectRow:with.integerValue inComponent:0];
    } else if ([what isEqualToString:@"turn"]) {
        // The right stick for half a second
        UIViewController<PadPage>* const page =
            static_cast<UIViewController<PadPage>*>(root.topViewController);
        if ([page respondsToSelector:@selector(padTurned:seconds:)]) {
            [page padTurned:CGPointMake(with.doubleValue, 0) seconds:0.5];
        }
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
