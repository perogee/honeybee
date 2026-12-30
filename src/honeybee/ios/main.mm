// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <UIKit/UIKit.h>
#import "honeybee/ios/diagnostics.h"
#import "honeybee/ios/game_view_controller.h"
#import "honeybee/ios/importer.h"
#import "honeybee/ios/look.h"
#import "honeybee/ios/main_screen.h"
#import "honeybee/ios/menu_pad.h"
#import "honeybee/ios/scouting.h"
#import "honeybee/ios/sounds.h"
#include "honeybee/session.h"

// Only games can be turned. This has to say the same as them while one is there, because the
// keyboard is in a window of its own, which is turned the way this says.
@interface ListNavigation : UINavigationController
@end

@implementation ListNavigation
- (UIViewController*)popViewControllerAnimated:(BOOL)animated {
    PlaySound(SoundBack);
    return [super popViewControllerAnimated:animated];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController* const shown = self.presentedViewController;
    if ([shown isKindOfClass:GameViewController.class] && !shown.beingDismissed) {
        return shown.supportedInterfaceOrientations;
    }
    return Upright();
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    WakeMenuPad();
    GoOnScouting(); // A game may have been in its way.
    // After a game. The main screen does this by itself when it's the one that's there.
    if (self.topViewController != self.viewControllers.firstObject) {
        StartMenuMusic();
    }
}
@end

void StartLookDriver();
void StartMiniTest(NSString* folder);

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
    DeleteHalfGames();
    UseMenuAudio();
    StartScouting();
    StartMiniTest([folder stringByAppendingPathComponent:@"log"]);

    return YES;
}

@end

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow* window;
@end

@implementation SceneDelegate {
    MainScreen* _main;
}

- (void)scene:(UIScene*)scene
    willConnectToSession:(UISceneSession*)session
                 options:(UISceneConnectionOptions*)options {
    _main = [[MainScreen alloc] init];
    self.window = [[UIWindow alloc] initWithWindowScene:static_cast<UIWindowScene*>(scene)];
    self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.window.tintColor = [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:1];
    ListNavigation* const navigation = [[ListNavigation alloc] initWithRootViewController:_main];
    DressBar(navigation.navigationBar);
    self.window.rootViewController = navigation;
    [self.window makeKeyAndVisible];
    StartMenuPad(self.window);
    StartLookDriver();
    [self scene:scene openURLContexts:options.URLContexts];
}

// "Share" or "Open in" from another app.
- (void)scene:(UIScene*)scene openURLContexts:(NSSet<UIOpenURLContext*>*)contexts {
    NSMutableArray<NSURL*>* files = [NSMutableArray array];
    for (UIOpenURLContext* context in contexts) {
        if (context.URL.fileURL) {
            [files addObject:context.URL];
        }
    }
    if (_main.presentedViewController) {
        DeleteSharedCopies(files); // A game or the setup is there.
    } else if (files.count) {
        [_main addFiles:files then:nil];
    }
}

@end

int main(int argc, char* argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
