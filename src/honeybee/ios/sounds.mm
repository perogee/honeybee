// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import "honeybee/ios/sounds.h"

namespace {

// Stored the other way around, so both are on at first
NSString* const MusicOffKey = @"menu music off";
NSString* const SoundsOffKey = @"menu sounds off";

constexpr float EffectVolume = 0.35f;
constexpr NSUInteger PlayersPerSound = 3; ///< To play a sound again before it ended

AVAudioPlayer* g_music;
bool g_music_wanted;

/// Players can take a moment to start, which the menus shouldn't wait for.
dispatch_queue_t EffectQueue() {
    static const dispatch_queue_t queue = dispatch_queue_create(
        "menu sounds",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
                                                QOS_CLASS_USER_INTERACTIVE, 0));
    return queue;
}

NSString* FileOf(MenuSound sound) {
    switch (sound) {
    case SoundTap:
        return @"bloop1";
    case SoundConfirm:
        return @"bloop3";
    case SoundSelect:
        return @"bloop4";
    case SoundBack:
        return @"back";
    case SoundSwitch:
        return @"bloop2";
    case SoundDial:
        return @"dial";
    case SoundPencil1:
        return @"pencil1";
    case SoundPencil2:
        return @"pencil2";
    case SoundPencil3:
        return @"pencil3";
    case SoundPencil4:
        return @"pencil4";
    }
    return nil;
}

AVAudioPlayer* MakePlayer(NSString* name, NSString* type) {
    NSURL* const url = [NSBundle.mainBundle URLForResource:name withExtension:type];
    return url ? [[AVAudioPlayer alloc] initWithContentsOfURL:url error:nil] : nil;
}

void PlayMusic() {
    if (!g_music_wanted || !MenuMusicOn()) {
        return;
    }
    if (!g_music) {
        g_music = MakePlayer(@"menu_music", @"flac");
        g_music.numberOfLoops = -1;
    }
    if (g_music.playing || AVAudioSession.sharedInstance.secondaryAudioShouldBeSilencedHint) {
        return;
    }
    UseMenuAudio();
    g_music.volume = 0;
    [g_music play];
    [g_music setVolume:1 fadeDuration:1.2];
}

/// iOS stops the music when the app is left, or when a call comes.
void WatchApp() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSNotificationCenter* const center = NSNotificationCenter.defaultCenter;
      [center addObserverForName:UIApplicationDidBecomeActiveNotification
                          object:nil
                           queue:NSOperationQueue.mainQueue
                      usingBlock:^(NSNotification*) {
                        PlayMusic();
                      }];
      [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                          object:nil
                           queue:NSOperationQueue.mainQueue
                      usingBlock:^(NSNotification*) {
                        [g_music pause];
                      }];
    });
}

} // Anonymous namespace

void PlaySound(MenuSound sound) {
    if (!MenuSoundsOn()) {
        return;
    }
    if (sound >= SoundPencil1) {
        // Drawn by itself, so there's nothing to feel.
    } else if (sound == SoundDial) {
        static UISelectionFeedbackGenerator* const step =
            [[UISelectionFeedbackGenerator alloc] init];
        [step selectionChanged];
    } else {
        static UIImpactFeedbackGenerator* const tap =
            [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft];
        [tap impactOccurred];
    }
    dispatch_async(EffectQueue(), ^{
      static NSMutableDictionary<NSNumber*, NSArray<AVAudioPlayer*>*>* const all =
          [NSMutableDictionary dictionary];
      static NSUInteger turn = 0;
      NSArray<AVAudioPlayer*>* players = all[@(sound)];
      if (!players) {
          NSMutableArray<AVAudioPlayer*>* const made = [NSMutableArray array];
          for (NSUInteger i = 0; i < PlayersPerSound; ++i) {
              if (AVAudioPlayer* const player = MakePlayer(FileOf(sound), @"wav")) {
                  player.volume = EffectVolume;
                  [player prepareToPlay];
                  [made addObject:player];
              }
          }
          players = made;
          all[@(sound)] = players;
      }
      if (players.count == 0) {
          return;
      }
      AVAudioPlayer* const player = players[turn++ % players.count];
      player.currentTime = 0;
      [player play];
    });
}

void UseMenuAudio() {
    [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryAmbient error:nil];
}

void StartMenuMusic() {
    WatchApp();
    UseMenuAudio();
    g_music_wanted = true;
    PlayMusic();
}

void StopMenuMusic() {
    g_music_wanted = false;
    [g_music stop];
    g_music.currentTime = 0;
}

bool MenuMusicOn() {
    return ![NSUserDefaults.standardUserDefaults boolForKey:MusicOffKey];
}

void SetMenuMusicOn(bool on) {
    [NSUserDefaults.standardUserDefaults setBool:!on forKey:MusicOffKey];
    if (on) {
        PlayMusic();
    } else {
        [g_music pause];
    }
}

bool MenuSoundsOn() {
    return ![NSUserDefaults.standardUserDefaults boolForKey:SoundsOffKey];
}

void SetMenuSoundsOn(bool on) {
    [NSUserDefaults.standardUserDefaults setBool:!on forKey:SoundsOffKey];
}
