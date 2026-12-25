// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#import <Foundation/Foundation.h>

// The sounds and the music of the menus. The silent switch turns them off.

typedef NS_ENUM(NSInteger, MenuSound) {
    SoundTap,     ///< A button
    SoundConfirm, ///< The button that goes on
    SoundSelect,  ///< Something in a list was chosen
    SoundBack,    ///< Going back, or closing something
    SoundSwitch,  ///< Something was turned on or off
    SoundDial,    ///< One step of something that's turned or scrolled
    SoundPencil1, ///< Something is drawn; 1 is the longest and 4 the shortest
    SoundPencil2,
    SoundPencil3,
    SoundPencil4,
};

void PlaySound(MenuSound sound);

/// Plays the music until it's stopped, unless it's turned off.
void StartMenuMusic();
void StopMenuMusic();

bool MenuMusicOn();
void SetMenuMusicOn(bool on);
bool MenuSoundsOn();
void SetMenuSoundsOn(bool on);
