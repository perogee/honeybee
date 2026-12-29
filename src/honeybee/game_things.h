// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstddef>
#include <functional>
#include <optional>
#include <string>
#include <vector>
#include "common/common_types.h"
#include "honeybee/honeycomb.h"
#include "honeybee/session.h"

// Finds a honeycomb's game things in what the game draws, and reads them.
namespace Honeybee {

/**
 * What belongs together with an element: the whole word or number if it's a letter. From left to
 * right, as indexes.
 */
std::vector<std::size_t> FindGroup(const std::vector<Element>& elements, std::size_t index);

/**
 * @param group From FindGroup
 * @param tapped One of them
 * @param pixels The whole screen, for a small picture. Can be empty.
 */
GameThing MakeGameThing(bool top, const std::vector<Element>& elements,
                        const std::vector<std::size_t>& group, std::size_t tapped,
                        const std::string& pixels);

/// A color at a spot of a screen, at the default precision
GameThing MakePixelThing(bool top, unsigned x, unsigned y, const Color& color);

/// Whether it could be a number
bool CanBeNumber(const GameThing& thing);
/// Whether it's one picture, which can be a bar or be there several times
bool IsSinglePicture(const GameThing& thing);

/// FindOtherPiece, or something like it for tests
using PieceFinder = std::function<std::optional<OtherPiece>(
    const TexturePiece& piece, unsigned texture, int texture_x, int texture_y)>;

/**
 * Learns from what it showed when it was chosen how to read it as a number. Finds the other digits
 * in the font. False if the text can't be right.
 */
bool LearnNumber(GameThing& thing, const std::string& text, const PieceFinder& find);
/// The same without asking, if another one already knows these digits
void LearnNumber(GameThing& thing, const GameThing& from);
/// Where the textures are at the moment, which isn't saved
void FindTextures(GameThing& thing, const GameScreens& screens);
/// The number it showed when it was chosen, if it can be read
std::optional<int> GetShownNumber(const GameThing& thing);
/// Which digits can be read, like "0123456789"
std::string GetKnownDigits(const GameThing& thing);
/// Adds the digits that another one knows, if they look the same.
void ShareDigits(GameThing& thing, const GameThing& from);
/// @param part How full the bar is now, above 0 and up to 1
void LearnBar(GameThing& thing, float part);

/// What the session knows it by, or 0 if it isn't a number
u64 GetNumberIdOf(const GameThing& thing);
/**
 * What has to be known to find the number in the memory, from when it was chosen. Nothing if it
 * isn't read as a number.
 */
std::optional<NumberToFind> GetNumberToFind(const GameThing& thing);
/// Takes over what was found out while playing. False if there's nothing new.
bool Remember(Honeycomb& honeycomb, const std::vector<GameThing>& things);

/// Looks for a thing on its screen. Nothing is known about pixels from that.
GameReading ReadGameThing(const GameThing& thing, const GameScreen& screen);
/// Something in the game, with all it takes to draw it somewhere else
struct SeenAsset {
    struct Part {
        Rect place; ///< On the 3DS's screen
        Pica::ElementLook look;
    };
    Rect place; ///< Around all parts
    std::vector<Part> parts;

    /// Whether at least a part of it can be drawn
    bool HasLook() const;
};

/**
 * Where a thing is, for a mirror of it. If it's nowhere, a number in the same font or something
 * from the same texture at its place counts too, because numbers and bars change.
 */
std::optional<SeenAsset> FindAssetOn(const GameThing& thing, const GameScreen& screen);
/// Whether a pixel has its color. It's "there" if it does.
GameReading ReadPixel(const GameThing& thing, const std::optional<Color>& color);

/// Reads all game things that a honeycomb uses, again and again.
class GameThingReader {
public:
    /// Things that are the same as before are still known.
    void SetHoneycomb(const Honeycomb& honeycomb);
    /// What has to be watched for that
    const std::vector<WatchedPiece>& GetWatched() const {
        return watched;
    }
    /// The same for pixels
    const std::vector<WatchedPixel>& GetWatchedPixels() const {
        return watched_pixels;
    }
    void See(const GameScreens& screens, double now);
    /// In the order of GetWatchedPixels
    void See(const std::vector<std::optional<Color>>& colors, double now);
    /// Something only counts as there, or gone, if it isn't just a flash. So this is needed often.
    void Tick(double now);
    /// Skips that wait.
    void Settle();
    /// What to look for in the memory
    std::vector<NumberToFind> GetNumbersToFind() const;
    /**
     * What was found there counts whenever a number can't be read on the screen. Returns the
     * things that can be read better from now on.
     */
    std::vector<GameThing> Use(const std::vector<FoundNumber>& numbers);
    /// The same for bars
    std::vector<BarToFind> GetBarsToFind() const;
    std::vector<GameThing> Use(const std::vector<FoundBar>& bars);
    /// What an asset mirror of that game thing shows. Nothing while the game doesn't draw it.
    const SeenAsset* GetAsset(const std::string& name) const;
    /// One for each of the honeycomb's game things
    const std::vector<GameReading>& GetReadings() const {
        return readings;
    }

private:
    struct Entry {
        std::size_t index; ///< In the honeycomb
        GameThing thing;
        GameReading seen;
        double since;        ///< When `seen` became different
        double look_since;   ///< The same for how it looks
        double digits_since; ///< The same for the number of digits

        u64 number_id;                         ///< 0 if it isn't a number
        std::vector<TexturePiece> letters;     ///< Of the number that's on the screen
        std::vector<TexturePiece> all_letters; ///< That it ever had
        double letters_seen;                   ///< When that was
        std::optional<int> number_in_memory;
        u64 bar_id; ///< 0 if it isn't a bar
        std::optional<float> level_in_memory;
        std::size_t pixel = 0; ///< In watched_pixels, if it's one
        bool mirrored = false; ///< An asset mirror shows it.
        std::optional<SeenAsset> asset{};
        double asset_seen = 0; ///< When there was one
    };
    void Update(double now, bool at_once);
    /// Takes over what was seen, and notes when that changed.
    void Note(Entry& entry, const GameReading& seen, double now);

    std::vector<Entry> entries;
    std::vector<WatchedPiece> watched;
    std::vector<WatchedPixel> watched_pixels;
    std::vector<GameReading> readings;
};

} // namespace Honeybee
