// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>
#import "honeybee/ios/diagnostics.h"
#import "honeybee/ios/game_list_controller.h"
#import "honeybee/ios/game_view_controller.h"
#include "honeybee/session.h"

std::string RunMetalProbe(const std::string& folder);

// Only games can be turned. This has to say the same as them while one is there, because the
// keyboard is in a window of its own, which is turned the way this says.
@interface ListNavigation : UINavigationController
@end

@implementation ListNavigation
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController* const shown = self.presentedViewController;
    if ([shown isKindOfClass:GameViewController.class] && !shown.beingDismissed) {
        return shown.supportedInterfaceOrientations;
    }
    return UIInterfaceOrientationMaskPortrait;
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication*)application
    didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
    NSString* documents =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString* folder = [documents stringByAppendingPathComponent:@"Honeybee"];
    StartDiagnostics([folder stringByAppendingPathComponent:@"log"]);
    Honeybee::Initialize([folder stringByAppendingString:@"/"].fileSystemRepresentation);

    Honeybee::Log(DescribeApp().UTF8String);
    if (getenv("HONEYBEE_METAL_PROBE")) {
        const std::string report = RunMetalProbe(folder.fileSystemRepresentation);
        [@(report.c_str()) writeToFile:[folder stringByAppendingPathComponent:@"metal_probe.txt"]
                            atomically:YES
                              encoding:NSUTF8StringEncoding
                                 error:nil];
    }

    return YES;
}

@end

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow* window;
@end

@implementation SceneDelegate {
    GameListController* _list;
}

- (void)scene:(UIScene*)scene
    willConnectToSession:(UISceneSession*)session
                 options:(UISceneConnectionOptions*)options {
    _list = [[GameListController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    self.window = [[UIWindow alloc] initWithWindowScene:static_cast<UIWindowScene*>(scene)];
    self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.window.tintColor = [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:1];
    self.window.rootViewController = [[ListNavigation alloc] initWithRootViewController:_list];
    [self.window makeKeyAndVisible];
    [self scene:scene openURLContexts:options.URLContexts];
}

// "Share" or "Open in" from another app.
- (void)scene:(UIScene*)scene openURLContexts:(NSSet<UIOpenURLContext*>*)contexts {
    if (_list.presentedViewController) {
        return;
    }
    NSMutableArray<NSURL*>* files = [NSMutableArray array];
    for (UIOpenURLContext* context in contexts) {
        if (context.URL.fileURL) {
            [files addObject:context.URL];
        }
    }
    if (files.count) {
        [_list addFiles:files];
    }
}

@end

int main(int argc, char* argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
