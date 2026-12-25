// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <Foundation/Foundation.h>

// The sounds and the music of the menus. The silent switch turns them off, and music from other
// apps goes on playing.

typedef NS_ENUM(NSInteger, MenuSound) {
    SoundTap,     ///< A button
    SoundConfirm, ///< The button that goes on
    SoundSelect,  ///< Something in a list was chosen
    SoundBack,    ///< Going back, or closing something
    SoundDial,    ///< One step of something that's turned or scrolled
};

void PlaySound(MenuSound sound);

/// Plays the music until it's stopped, unless it's turned off.
void StartMenuMusic();
void StopMenuMusic();

bool MenuMusicOn();
void SetMenuMusicOn(bool on);
bool MenuSoundsOn();
void SetMenuSoundsOn(bool on);
