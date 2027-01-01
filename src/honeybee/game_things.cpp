// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <numeric>
#include <set>
#include "honeybee/game_things.h"

namespace Honeybee {
namespace {

using Part = GameThing::Part;

constexpr float MaxLetterHeight = 32;
constexpr int OtherColor = 40;       ///< Of 255. With more than that it looks different.
constexpr float SamePlace = 2;       ///< In the 3DS's pixels
constexpr float ShakePlace = 8;      ///< How far a hit can move what's always in one place
constexpr double FlashTime = 0.08;   ///< What's shorter doesn't count.
constexpr double ChangeTime = 0.2;   ///< How long a digit can be missing while it changes
constexpr double FadeTime = 0.25;    ///< The same for how something looks
constexpr int NoDigit = -1;          ///< Something that's written next to digits
constexpr std::size_t MaxDigits = 9; ///< Of one number

Rect RectOf(const Element& element) {
    return {element.x, element.y, element.width, element.height};
}

bool IsNear(float a, float b, float by = SamePlace) {
    return std::abs(a - b) <= by;
}

bool HasSameTexture(const TexturePiece& a, const TexturePiece& b) {
    return a.format == b.format && a.texture_width == b.texture_width &&
           a.texture_height == b.texture_height;
}

/// In some fonts a 1 is a bit lower than a 0, because the empty rows are missing.
bool IsSameFont(const TexturePiece& a, const TexturePiece& b) {
    const auto [low, high] = std::minmax(a.height, b.height);
    return HasSameTexture(a, b) && high - low <= std::max(1U, high * 3 / 20);
}

bool IsPlain(const TexturePiece& piece) {
    return piece.format == TexturePiece::NoTexture;
}

bool IsSameColor(const std::array<unsigned char, 4>& a, const std::array<unsigned char, 4>& b) {
    return std::ranges::equal(a, b, [](int x, int y) { return std::abs(x - y) <= OtherColor; });
}

/// Whether the game drew the texture itself, like one with a text or a 3D model
bool IsDrawn(const TexturePiece& piece) {
    return piece.texels == TexturePiece::Drawn && !IsPlain(piece);
}

/// How far the closer one of two ends is from where it was
float EndDistance(float start, float length, float old_start, float old_length) {
    return std::min(std::abs(start - old_start), std::abs(start + length - old_start - old_length));
}

/// What has no texture is only recognized where it was.
bool IsSamePart(const Element& element, const Part& part) {
    const Rect& place = part.place;
    const auto is_at_its_place = [&] {
        return EndDistance(element.x, element.width, place.x, place.width) <= ShakePlace &&
               EndDistance(element.y, element.height, place.y, place.height) <= ShakePlace;
    };
    if (IsPlain(part.piece)) {
        return element.piece == part.piece && IsSameColor(element.color, part.color) &&
               is_at_its_place();
    }
    if (element.piece == part.piece) {
        return true;
    }
    // A text that the game draws has another length every time. Older honeycombs have a hash of
    // what happened to be in the memory.
    return IsDrawn(element.piece) && HasSameTexture(element.piece, part.piece) &&
           is_at_its_place() &&
           (IsDrawn(part.piece) || (element.piece.width == part.piece.width &&
                                    element.piece.height == part.piece.height));
}

bool IsLetter(const TexturePiece& piece, const Rect& rect) {
    return !IsPlain(piece) && rect.height >= 5 && rect.height <= MaxLetterHeight &&
           rect.width >= 2 && rect.width <= rect.height * 1.3f;
}

/**
 * Whether two letters stand next to each other, also if they overlap a bit
 * @param most How much their heights can differ, as a part of the bigger one
 */
bool AreNeighbors(const Rect& a, const Rect& b, float most = 0.15f) {
    const Rect& left = a.x <= b.x ? a : b;
    const Rect& right = a.x <= b.x ? b : a;
    const float gap = right.x - left.x - left.width;
    const float bottom = a.y + a.height - b.y - b.height;
    return IsNear(a.height, b.height, std::max(1.0f, most * std::max(a.height, b.height))) &&
           std::min(std::abs(a.y - b.y), std::abs(bottom)) <= 1.5f && gap <= 0.35f * a.height &&
           gap >= -0.55f * std::min(a.width, b.width) && right.x - left.x >= 2;
}

Rect Around(const std::vector<Rect>& rects) {
    Rect all = rects.front();
    for (const Rect& rect : rects) {
        const float right = std::max(all.x + all.width, rect.x + rect.width);
        const float bottom = std::max(all.y + all.height, rect.y + rect.height);
        all.x = std::min(all.x, rect.x);
        all.y = std::min(all.y, rect.y);
        all.width = right - all.x;
        all.height = bottom - all.y;
    }
    return all;
}

/// Cuts a piece out of a screen's pixels, and makes it smaller if there are too many.
void TakePicture(GameThing& thing, const std::string& pixels) {
    const auto screen_width = static_cast<int>(thing.top ? TopScreenWidth : BottomScreenWidth);
    constexpr auto screen_height = static_cast<int>(ScreenHeight);
    std::vector<Rect> places;
    for (const Part& part : thing.parts) {
        places.push_back(part.place);
    }
    const Rect around = Around(places).Grown(1);
    const int left = std::clamp(static_cast<int>(std::floor(around.x)), 0, screen_width - 1);
    const int top = std::clamp(static_cast<int>(std::floor(around.y)), 0, screen_height - 1);
    const int width = std::clamp(static_cast<int>(std::ceil(around.width)), 1, screen_width - left);
    const int height =
        std::clamp(static_cast<int>(std::ceil(around.height)), 1, screen_height - top);
    int step = 1;
    while ((width / step) * (height / step) > static_cast<int>(MaxPicturePixels)) {
        ++step;
    }
    thing.picture_width = static_cast<unsigned>(std::max(width / step, 1));
    thing.picture_height = static_cast<unsigned>(std::max(height / step, 1));
    thing.pixels.assign(std::size_t{thing.picture_width} * thing.picture_height * 3, '\0');
    if (pixels.size() != static_cast<std::size_t>(screen_width * screen_height * 3)) {
        return;
    }
    std::size_t to = 0;
    for (unsigned y = 0; y < thing.picture_height; ++y) {
        for (unsigned x = 0; x < thing.picture_width; ++x) {
            const int from_x = left + static_cast<int>(x) * step;
            const int from_y = top + static_cast<int>(y) * step;
            const auto from = static_cast<std::size_t>((from_y * screen_width + from_x) * 3);
            for (std::size_t color = 0; color < 3; ++color) {
                thing.pixels[to++] = pixels[from + color];
            }
        }
    }
}

/// Where a thing is, as the elements of its parts. There can be several places.
std::vector<std::vector<const Element*>> FindPlaces(const GameThing& thing,
                                                    const GameScreen& screen) {
    std::vector<std::vector<const Element*>> places;
    const Part& first = thing.parts.front();
    for (const Element& start : screen.elements) {
        if (!IsSamePart(start, first)) {
            continue;
        }
        std::vector<const Element*> found{&start};
        for (std::size_t i = 1; i < thing.parts.size(); ++i) {
            const Part& part = thing.parts[i];
            const float x = start.x + part.place.x - first.place.x;
            const float y = start.y + part.place.y - first.place.y;
            // With a shadow or a glow it's there more than once.
            const Element* best = nullptr;
            for (const Element& element : screen.elements) {
                if (element.piece == part.piece && IsNear(element.x, x) && IsNear(element.y, y) &&
                    (!best || IsSameColor(element.color, part.color))) {
                    best = &element;
                }
            }
            if (!best) {
                break;
            }
            found.push_back(best);
        }
        if (found.size() == thing.parts.size()) {
            places.push_back(std::move(found));
        }
    }
    return places;
}

bool LooksTheSame(const GameThing& thing, const std::vector<const Element*>& place) {
    for (std::size_t i = 0; i < place.size(); ++i) {
        if (!IsSameColor(place[i]->color, thing.parts[i].color)) {
            return false;
        }
    }
    return true;
}

/// How far such a place is from where the thing was chosen
float AwayOf(const GameThing& thing, const std::vector<const Element*>& place) {
    const Rect& chosen = thing.parts.front().place;
    return std::hypot(place.front()->x - chosen.x, place.front()->y - chosen.y);
}

Rect Around(const Rect& a, const Rect& b) {
    const float x = std::min(a.x, b.x);
    const float y = std::min(a.y, b.y);
    return {x, y, std::max(a.x + a.width, b.x + b.width) - x,
            std::max(a.y + a.height, b.y + b.height) - y};
}

struct ShownNumber {
    std::optional<int> value; ///< Nothing if it can't be read completely
    std::array<unsigned char, 4> color{};
    std::vector<TexturePiece> letters; ///< None while they move
};

/// Finds the number that's where it was. It can have more or fewer digits now.
std::optional<ShownNumber> ReadNumber(const GameThing& thing, const GameScreen& screen) {
    if (thing.digits.empty()) {
        return std::nullopt;
    }
    struct Letter {
        Rect rect;
        std::optional<int> value; ///< Nothing if it isn't known
        const Element* element;
    };
    const Rect& place = thing.number_place;
    std::vector<Letter> letters;
    for (const Element& element : screen.elements) {
        const Rect rect = RectOf(element);
        if (!IsSameFont(element.piece, thing.digits.front().piece) ||
            !IsNear(rect.height, place.height, 2) ||
            !IsNear(rect.y, place.y, 0.75f * place.height)) {
            continue;
        }
        // Shadows are the same letters, and drawn before them.
        std::erase_if(letters, [&](const Letter& other) {
            return other.element->piece == element.piece && IsNear(other.rect.x, rect.x, 3) &&
                   IsNear(other.rect.y, rect.y, 3);
        });
        const auto it = std::ranges::find(thing.digits, element.piece, &GameThing::Digit::piece);
        letters.push_back(
            {rect, it == thing.digits.end() ? std::nullopt : std::optional{it->value}, &element});
    }
    std::ranges::stable_sort(letters, {}, [](const Letter& letter) { return letter.rect.x; });

    std::optional<ShownNumber> best;
    float best_overlap = 0;
    std::vector<bool> is_done(letters.size());
    for (std::size_t start = 0; start < letters.size(); ++start) {
        if (is_done[start]) {
            continue;
        }
        // A line of letters. Others can be above or below it.
        std::vector<const Letter*> line;
        for (std::size_t i = start; i < letters.size(); ++i) {
            if (!is_done[i] && (line.empty() || AreNeighbors(line.back()->rect, letters[i].rect))) {
                line.push_back(&letters[i]);
                is_done[i] = true;
            }
        }
        // Between other signs there can be several numbers.
        for (std::size_t i = 0; i < line.size();) {
            if (line[i]->value == NoDigit) {
                ++i;
                continue;
            }
            std::vector<Rect> rects;
            ShownNumber number{0, line[i]->element->color, {}};
            for (; i < line.size() && line[i]->value != NoDigit; ++i) {
                rects.push_back(line[i]->rect);
                number.letters.push_back(line[i]->element->piece);
                if (!line[i]->value || rects.size() > MaxDigits) {
                    number.value.reset();
                } else if (number.value) {
                    number.value = *number.value * 10 + *line[i]->value;
                }
            }
            const Rect around = Around(rects);
            // Digits can move when they change, and then the rest isn't the number.
            const bool is_moving = std::ranges::any_of(letters, [&](const Letter& letter) {
                const Rect& rect = letter.rect;
                const float space = 0.35f * rect.height;
                return letter.value != NoDigit && rect.x < around.x + around.width + space &&
                       rect.x + rect.width > around.x - space &&
                       std::ranges::find(line, &letter) == line.end();
            });
            if (is_moving) {
                number.value.reset();
                number.letters.clear();
            }
            const float more = rects.front().width;
            const float overlap = std::min(around.x + around.width, place.x + place.width + more) -
                                  std::max(around.x, place.x - more);
            if (overlap > best_overlap) {
                best_overlap = overlap;
                best = number;
            }
        }
    }
    return best;
}

struct ShownBar {
    float level; ///< 0 to 1
    std::array<unsigned char, 4> color;
};

std::optional<ShownBar> ReadBar(const GameThing& thing, const GameScreen& screen) {
    if (thing.bar_level <= 0) {
        return std::nullopt;
    }
    const Part& part = thing.parts.front();
    const Rect& place = part.place;
    struct Found {
        float away;
        bool same_color;
        ShownBar bar;
    };
    std::vector<Found> found;
    for (const Element& element : screen.elements) {
        const TexturePiece& piece = element.piece;
        if (piece.format != part.piece.format || piece.texture_width != part.piece.texture_width ||
            piece.texture_height != part.piece.texture_height) {
            continue;
        }
        // One end stays where it is, on the screen and in the texture.
        const auto is_cut = [](int start, unsigned length, int old_start, unsigned old_length) {
            return EndDistance(static_cast<float>(start), static_cast<float>(length),
                               static_cast<float>(old_start), static_cast<float>(old_length)) <= 2;
        };
        const float away_x = EndDistance(element.x, element.width, place.x, place.width);
        const float away_y = EndDistance(element.y, element.height, place.y, place.height);
        const float away = std::max(away_x, away_y);
        const bool is_across =
            IsNear(element.height, place.height, 1) && piece.height == part.piece.height &&
            element.texture_y == part.texture_y &&
            is_cut(element.texture_x, piece.width, part.texture_x, part.piece.width);
        const bool is_down =
            IsNear(element.width, place.width, 1) && piece.width == part.piece.width &&
            element.texture_x == part.texture_x &&
            is_cut(element.texture_y, piece.height, part.texture_y, part.piece.height);
        if (away <= ShakePlace && (is_across || is_down)) {
            const float change =
                is_across ? element.width / place.width : element.height / place.height;
            found.push_back({away,
                             IsSameColor(element.color, part.color),
                             {std::min(thing.bar_level * change, 1.0f), element.color}});
        }
    }
    if (found.empty()) {
        return std::nullopt;
    }
    const float closest = std::ranges::min(found, {}, &Found::away).away;
    std::erase_if(found, [closest](const Found& one) { return one.away > closest + 1; });
    // What's behind a bar can be the same in another color, and bars can change theirs.
    std::optional<ShownBar> longest;
    for (const Found& one : found) {
        if (one.same_color && (!longest || one.bar.level > longest->level)) {
            longest = one.bar;
        }
    }
    return longest.value_or(found.back().bar); // The last one is in front.
}

/// Where a font has its digits
struct DigitPlaces {
    bool across{};  ///< Next to each other, otherwise below each other
    int step{};     ///< From one to the next
    int row_step{}; ///< If they go on in the next row
    int first = 0;  ///< Nearly always 0, but sometimes 1. Then 0 comes after 9.
};

struct FoundDigits {
    std::vector<TexturePiece> pieces; ///< 0 to 9, or nothing if they can't be there
    unsigned ink = 0; ///< How much of them touches the sides. In wrong places it's more.
    bool needs_rows = false;
};

/// Whether a letter has as many holes as that digit. A 4 can be open, and a 0 can have a line.
bool HasHolesOf(int digit, unsigned holes) {
    switch (digit) {
    case 0:
        return holes >= 1;
    case 4:
        return holes <= 1;
    case 6:
    case 9:
        return holes == 1;
    case 8:
        return holes == 2;
    default:
        return holes == 0;
    }
}

/**
 * Looks for all digits next to one that's known.
 * @param most_different How many can have holes that don't fit. Tiny letters aren't clear.
 */
FoundDigits FindDigits(const Part& part, int value, const DigitPlaces& places, int most_different,
                       const PieceFinder& find) {
    const auto to_index = [&](int digit) { return (digit + 10 - places.first) % 10; };
    const int width = static_cast<int>(part.piece.width);
    const int margin = part.texture_x % places.step;
    const int columns =
        (static_cast<int>(part.piece.texture_width) - margin - width) / places.step + 1;
    FoundDigits result;
    int different = 0;
    for (int digit = 0; digit <= 9; ++digit) {
        const int away = to_index(digit) - to_index(value);
        int x = part.texture_x;
        int y = part.texture_y; // From the bottom
        if (places.across) {
            const int column = x / places.step + away;
            const int row = column >= 0 ? column / columns : -1;
            if (row != 0 && places.row_step == 0) {
                return {{}, 0, true};
            }
            if (row > 1 || column < -columns) {
                return {};
            }
            x = margin + (column - row * columns) * places.step;
            y -= row * places.row_step;
        } else {
            y -= away * places.step;
        }
        const auto found = find(part.piece, part.texture, x, y);
        if (!found) {
            return {};
        }
        TexturePiece piece = part.piece;
        piece.texels = found->texels;
        different += HasHolesOf(digit, found->holes) ? 0 : 1;
        if (different > most_different ||
            std::ranges::find(result.pieces, piece) != result.pieces.end()) {
            return {};
        }
        result.pieces.push_back(piece);
        result.ink += places.across ? found->across : found->down;
    }
    return result;
}

} // Anonymous namespace

std::vector<std::size_t> FindGroup(const std::vector<Element>& elements, std::size_t index) {
    std::vector<std::size_t> group{index};
    if (!IsLetter(elements[index].piece, RectOf(elements[index]))) {
        return group;
    }
    const auto is_new = [&](std::size_t i) {
        return std::ranges::none_of(group, [&](std::size_t other) {
            return other == i || (IsNear(elements[other].x, elements[i].x, 1.9f) &&
                                  IsNear(elements[other].y, elements[i].y, 1.5f));
        });
    };
    for (std::size_t done = 0; done < group.size(); ++done) {
        const Element& one = elements[group[done]];
        for (std::size_t i = 0; i < elements.size() && group.size() < MaxParts; ++i) {
            const Element& other = elements[i];
            // Small letters can be a lot lower than the others.
            if (HasSameTexture(one.piece, other.piece) && one.is_flat == other.is_flat &&
                IsLetter(other.piece, RectOf(other)) &&
                AreNeighbors(RectOf(one), RectOf(other), 0.3f) && is_new(i)) {
                group.push_back(i);
            }
        }
    }
    std::ranges::sort(group, {}, [&](std::size_t i) { return elements[i].x; });
    return group;
}

GameThing MakeGameThing(bool top, const std::vector<Element>& elements,
                        const std::vector<std::size_t>& group, std::size_t tapped,
                        const std::string& pixels) {
    GameThing thing;
    thing.top = top;
    for (const std::size_t i : group) {
        const Element& element = elements[i];
        if (i == tapped) {
            thing.tapped = thing.parts.size();
        }
        thing.parts.push_back({element.piece, RectOf(element), element.texture_x, element.texture_y,
                               element.texture, element.color});
    }
    TakePicture(thing, pixels);
    return thing;
}

bool CanBeNumber(const GameThing& thing) {
    return thing.in_memory || (!thing.is_pixel && thing.parts.size() <= 2 * MaxDigits &&
                               std::ranges::all_of(thing.parts, [](const Part& part) {
                                   return IsLetter(part.piece, part.place);
                               }));
}

/// Whether it's made of letters, however many there are
static bool IsText(const GameThing& thing) {
    return !thing.in_memory && !thing.is_pixel && !thing.parts.empty() &&
           std::ranges::all_of(thing.parts, [](const Part& part) {
               return IsLetter(part.piece, part.place);
           });
}

bool IsSinglePicture(const GameThing& thing) {
    return !thing.in_memory && thing.parts.size() == 1;
}

namespace {

/// Which part of a thing stands for which character
struct Meaning {
    std::size_t first;
    std::vector<GameThing::Digit> digits;
};

bool IsDigit(char c) {
    return c >= '0' && c <= '9';
}

/// Nothing if the same digit would look different, or different ones the same.
std::optional<Meaning> Explain(const GameThing& thing, const std::string& typed,
                               std::size_t first) {
    Meaning meaning{first, {}};
    for (std::size_t i = 0; i < typed.size(); ++i) {
        const TexturePiece& piece = thing.parts[first + i].piece;
        const int value = IsDigit(typed[i]) ? typed[i] - '0' : NoDigit;
        for (const GameThing::Digit& known : meaning.digits) {
            if ((known.piece == piece) != (known.value == value) &&
                (known.piece == piece || value != NoDigit)) {
                return std::nullopt;
            }
        }
        meaning.digits.push_back({piece, value});
    }
    return meaning;
}

/// Adds the digits that weren't in the number. Fonts nearly always have them next to each other.
bool FindOtherDigits(const GameThing& thing, Meaning& meaning, const PieceFinder& find) {
    const auto begin = thing.parts.begin() + static_cast<std::ptrdiff_t>(meaning.first);
    const auto known = std::ranges::find_if(
        meaning.digits, [](const GameThing::Digit& digit) { return digit.value != NoDigit; });
    if (known == meaning.digits.end()) {
        return false;
    }
    const Part& part = *(begin + (known - meaning.digits.begin()));
    // Only if the texture still has what it had when it was chosen
    const auto now = find(part.piece, part.texture, part.texture_x, part.texture_y);
    if (!now || now->texels != part.piece.texels) {
        return false;
    }
    const int width = static_cast<int>(part.piece.width);
    const int height = static_cast<int>(part.piece.height);
    const auto fits = [&](const FoundDigits& found) {
        return !found.pieces.empty() &&
               std::ranges::all_of(meaning.digits, [&](const GameThing::Digit& digit) {
                   return digit.value == NoDigit
                              ? std::ranges::find(found.pieces, digit.piece) == found.pieces.end()
                              : found.pieces[static_cast<std::size_t>(digit.value)] == digit.piece;
               });
    };
    // One digit alone would fit nearly anywhere, but three prove where the others are.
    std::set<int> values;
    for (const GameThing::Digit& digit : meaning.digits) {
        values.insert(digit.value);
    }
    values.erase(NoDigit);
    const int most_different = values.size() == 1 ? 1 : values.size() == 2 ? 3 : 10;
    for (const int first : {0, 1}) {
        FoundDigits best;
        for (const bool across : {true, false}) {
            const int size = across ? width : height;
            for (int step = std::max(size - 3, 2); step <= size + 6; ++step) {
                FoundDigits found =
                    FindDigits(part, known->value, {across, step, 0, first}, most_different, find);
                for (int row_step = height; found.needs_rows && row_step <= height + 4;
                     ++row_step) {
                    FoundDigits other = FindDigits(
                        part, known->value, {across, step, row_step, first}, most_different, find);
                    if (fits(other)) {
                        found = std::move(other);
                        break;
                    }
                }
                if (!fits(found)) {
                    continue;
                }
                if (best.pieces.empty() || found.ink < best.ink) {
                    best = std::move(found);
                }
            }
        }
        if (!best.pieces.empty()) {
            for (std::size_t i = 0; i < best.pieces.size(); ++i) {
                meaning.digits.push_back({best.pieces[i], static_cast<int>(i)});
            }
            return true;
        }
    }
    return false;
}

} // Anonymous namespace

bool LearnNumber(GameThing& thing, const std::string& text, const PieceFinder& find) {
    std::string typed;
    std::ranges::copy_if(text, std::back_inserter(typed), [](char c) { return c != ' '; });
    if (std::ranges::none_of(typed, IsDigit) || typed.size() > thing.parts.size()) {
        return false;
    }
    // Something next to the number may be missing in what was typed.
    std::optional<Meaning> best;
    int best_score = 0;
    for (std::size_t first = 0; first + typed.size() <= thing.parts.size(); ++first) {
        auto meaning = Explain(thing, typed, first);
        if (!meaning) {
            continue;
        }
        // What looks like the digits that were typed, and has the one that was tapped
        int score = FindOtherDigits(thing, *meaning, find) ? 100 : 0;
        score += thing.tapped >= first && thing.tapped < first + typed.size() ? 1 : 0;
        for (std::size_t i = 0; i < typed.size(); ++i) {
            const Part& part = thing.parts[first + i];
            const auto found = find(part.piece, part.texture, part.texture_x, part.texture_y);
            if (found && IsDigit(typed[i]) && !HasHolesOf(typed[i] - '0', found->holes)) {
                score -= 4;
            }
        }
        if (!best || score > best_score) {
            best = std::move(meaning);
            best_score = score;
        }
    }
    if (!best) {
        return false;
    }

    // What was typed has a place for the rest too, so that isn't read as a digit that's unknown.
    for (std::size_t i = 0; i < thing.parts.size(); ++i) {
        const TexturePiece& piece = thing.parts[i].piece;
        if ((i < best->first || i >= best->first + typed.size()) &&
            std::ranges::find(best->digits, piece, &GameThing::Digit::piece) ==
                best->digits.end()) {
            best->digits.push_back({piece, NoDigit});
        }
    }
    GameThing learned = thing;
    learned.digits.clear();
    for (const GameThing::Digit& digit : best->digits) {
        if (std::ranges::find(learned.digits, digit.piece, &GameThing::Digit::piece) ==
            learned.digits.end()) {
            learned.digits.push_back(digit);
        }
    }

    // The digits around the one that was tapped are the number.
    const auto is_part_of_number = [&](std::size_t i) {
        return i >= best->first && i < best->first + typed.size() &&
               IsDigit(typed[i - best->first]);
    };
    std::size_t middle = thing.tapped;
    for (std::size_t i = 0; i < thing.parts.size() && !is_part_of_number(middle); ++i) {
        middle = is_part_of_number(i) ? i : middle;
    }
    std::size_t begin = middle;
    std::size_t end = middle + 1;
    while (begin > 0 && is_part_of_number(begin - 1)) {
        --begin;
    }
    while (end < thing.parts.size() && is_part_of_number(end)) {
        ++end;
    }
    std::vector<Rect> places;
    for (std::size_t i = begin; i < end; ++i) {
        places.push_back(thing.parts[i].place);
    }
    learned.number_place = Around(places);

    // It's only a number if it can be read that way.
    const std::string expected = typed.substr(begin - best->first, end - begin);
    if (expected.size() > MaxDigits || GetShownNumber(learned) != std::stoi(expected)) {
        return false;
    }
    thing = std::move(learned);
    return true;
}

void LearnNumber(GameThing& thing, const GameThing& from) {
    if (!CanBeNumber(thing) || !thing.digits.empty()) {
        return;
    }
    std::string text;
    for (const Part& part : thing.parts) {
        const auto it = std::ranges::find(from.digits, part.piece, &GameThing::Digit::piece);
        if (it == from.digits.end()) {
            return;
        }
        text += it->value == NoDigit ? '/' : static_cast<char>('0' + it->value);
    }
    const auto find_nothing = [](const TexturePiece&, unsigned, int, int) {
        return std::optional<OtherPiece>{};
    };
    if (LearnNumber(thing, text, find_nothing)) {
        ShareDigits(thing, from);
    }
}

void FindTextures(GameThing& thing, const GameScreens& screens) {
    for (Part& part : thing.parts) {
        const auto& elements = screens[thing.top ? 0 : 1].elements;
        const auto it = std::ranges::find(elements, part.piece, &Element::piece);
        if (it != elements.end()) {
            part.texture = it->texture;
            part.texture_x = it->texture_x;
            part.texture_y = it->texture_y;
        }
    }
}

std::string GetKnownDigits(const GameThing& thing) {
    std::set<int> values;
    for (const GameThing::Digit& digit : thing.digits) {
        values.insert(digit.value);
    }
    values.erase(NoDigit);
    std::string text;
    for (const int value : values) {
        text += static_cast<char>('0' + value);
    }
    return text;
}

namespace {

/// Reads the thing as it was when it was chosen.
std::optional<ShownNumber> ReadFirstNumber(const GameThing& thing) {
    GameScreen screen{1, {}};
    for (const Part& part : thing.parts) {
        const Rect& place = part.place;
        screen.elements.push_back({.piece = part.piece,
                                   .x = place.x,
                                   .y = place.y,
                                   .width = place.width,
                                   .height = place.height});
    }
    return ReadNumber(thing, screen);
}

template <typename... Values>
u64 Hash(u64 hash, const Values&... values) {
    return ((hash = (hash ^ static_cast<u64>(static_cast<s64>(values))) * 0x9E3779B97F4A7C15ULL,
             hash ^= hash >> 32),
            ...);
}

u64 Hash(u64 hash, const TexturePiece& piece) {
    return Hash(hash, piece.texels, piece.format, piece.texture_width, piece.texture_height,
                piece.width, piece.height);
}

SeenNumber GetSeenNumber(const GameThing& thing, const std::vector<TexturePiece>& letters) {
    SeenNumber seen;
    for (const TexturePiece& letter : letters) {
        const auto it = std::ranges::find(thing.digits, letter, &GameThing::Digit::piece);
        seen.push_back({Hash(1, letter), it == thing.digits.end() ? -1 : it->value});
    }
    return seen;
}

/// The same for the same number, whatever else is known about it
u64 GetNumberId(const GameThing& thing) {
    if (thing.in_memory) {
        u64 hash = 2;
        for (const char letter : thing.name) {
            hash = Hash(hash, letter);
        }
        return hash | 1;
    }
    if (thing.digits.empty()) {
        return 0;
    }
    u64 hash =
        Hash(1, thing.top, thing.number_place.x, thing.number_place.y, thing.number_place.width);
    for (const Part& part : thing.parts) {
        hash = Hash(hash, part.piece);
    }
    return hash | 1;
}

} // Anonymous namespace

std::optional<int> GetShownNumber(const GameThing& thing) {
    const auto shown = ReadFirstNumber(thing);
    return shown ? shown->value : std::nullopt;
}

u64 GetBarId(const GameThing& thing) {
    if (thing.bar_level <= 0 || thing.parts.empty()) {
        return 0;
    }
    return Hash(Hash(3, thing.top), thing.parts.front().piece) | 1;
}

u64 GetNumberIdOf(const GameThing& thing) {
    return GetNumberId(thing);
}

std::optional<NumberToFind> GetNumberToFind(const GameThing& thing) {
    const auto shown = ReadFirstNumber(thing);
    if (!shown || !shown->value) {
        return std::nullopt;
    }
    return NumberToFind{GetNumberId(thing), thing.value_places,
                        GetSeenNumber(thing, shown->letters)};
}

bool Remember(Honeycomb& honeycomb, const std::vector<GameThing>& things) {
    bool is_new = false;
    for (const GameThing& from : things) {
        for (GameThing& thing : honeycomb.game_things) {
            if (thing.name == from.name && GetNumberId(thing) == GetNumberId(from) &&
                thing != from) {
                thing.digits = from.digits;
                thing.value_places = from.value_places;
                thing.bar_full = from.bar_full;
                is_new = true;
            }
        }
    }
    return is_new;
}

void ShareDigits(GameThing& thing, const GameThing& from) {
    if (thing.digits.empty() || from.digits.empty() ||
        !IsSameFont(thing.digits.front().piece, from.digits.front().piece)) {
        return;
    }
    for (const GameThing::Digit& digit : from.digits) {
        const bool is_known = std::ranges::any_of(thing.digits, [&](const auto& known) {
            return known.piece == digit.piece ||
                   (known.value == digit.value && digit.value != NoDigit);
        });
        if (!is_known && thing.digits.size() < MaxKnownDigits) {
            thing.digits.push_back(digit);
        }
    }
}

void LearnBar(GameThing& thing, float part) {
    thing.bar_level = std::clamp(part, 0.01f, 1.0f);
}

GameThing MakePixelThing(bool top, unsigned x, unsigned y, const Color& color) {
    GameThing thing;
    thing.top = top;
    thing.is_pixel = true;
    thing.pixel_x = x;
    thing.pixel_y = y;
    thing.color = color;
    thing.precision = DefaultPrecision;
    return thing;
}

GameReading ReadPixel(const GameThing& thing, const std::optional<Color>& color) {
    GameReading reading;
    if (color) {
        reading.known = true;
        reading.there = IsColorClose(*color, thing.color, thing.precision);
        reading.amount = reading.there ? 1 : 0;
    }
    return reading;
}

GameReading ReadGameThing(const GameThing& thing, const GameScreen& screen) {
    GameReading reading;
    if (screen.pictures == 0 || thing.parts.empty() || thing.is_pixel) {
        return reading;
    }
    const auto places = FindPlaces(thing, screen);
    reading.known = true;
    reading.amount = static_cast<int>(places.size());
    reading.there = !places.empty();
    if (reading.there) {
        reading.same_look = std::ranges::any_of(
            places, [&](const auto& place) { return LooksTheSame(thing, place); });
        for (const auto& place : places) {
            const float away = AwayOf(thing, place);
            reading.away = std::min(reading.away.value_or(away), away);
        }
    }
    if (const auto shown = ReadNumber(thing, screen)) {
        // It's still the same one when it has changed.
        reading.number = shown->value;
        if (!reading.there) {
            reading.there = true;
            reading.amount = 1;
            reading.same_look = IsSameColor(shown->color, thing.parts[thing.tapped].color);
        }
    }
    if (const auto shown = ReadBar(thing, screen)) {
        reading.level = shown->level;
        if (!reading.there) {
            reading.there = true;
            reading.amount = 1;
            reading.same_look = IsSameColor(shown->color, thing.parts.front().color);
        }
    }
    return reading;
}

bool SeenAsset::HasLook() const {
    return std::ranges::any_of(parts, [](const Part& part) { return part.look.recipe != nullptr; });
}

std::optional<SeenAsset> FindAssetOn(const GameThing& thing, const GameScreen& screen) {
    if (screen.pictures == 0 || thing.parts.empty()) {
        return std::nullopt;
    }
    Rect chosen = thing.parts.front().place;
    for (const Part& part : thing.parts) {
        chosen = Around(chosen, part.place);
    }
    const TexturePiece& piece = thing.parts.front().piece;
    const bool letters = !IsPlain(piece) && IsText(thing);
    const auto make = [&screen, letters](const std::vector<std::size_t>& group) {
        SeenAsset asset;
        Rect line = RectOf(screen.elements[group.front()]);
        for (const std::size_t i : group) {
            line = Around(line, RectOf(screen.elements[i]));
        }
        const Element& first = screen.elements[group.front()];
        // Commas and the like aren't letters, but they're in the line or right after it.
        const auto is_in_line = [&](const Element& element) {
            const float more = line.height / 2;
            const float x = element.x + element.width / 2;
            const float y = element.y + element.height / 2;
            return letters && HasSameTexture(element.piece, first.piece) &&
                   element.is_flat == first.is_flat && element.height <= line.height + 1 &&
                   x > line.x - more && x < line.x + line.width + more && y > line.y &&
                   y < line.y + line.height + line.height / 4;
        };
        for (std::size_t i = 0; i < screen.elements.size(); ++i) {
            const Element& element = screen.elements[i];
            // With its shadow or outline, which is the same again right next to it
            constexpr float beside = 3;
            if (std::ranges::any_of(group, [&](std::size_t index) {
                    const Element& one = screen.elements[index];
                    return index == i || (one.piece == element.piece && !IsPlain(one.piece) &&
                                          IsNear(one.x, element.x, beside) &&
                                          IsNear(one.y, element.y, beside) &&
                                          IsNear(one.width, element.width, beside) &&
                                          IsNear(one.height, element.height, beside));
                }) ||
                is_in_line(element)) {
                const Rect rect = RectOf(element);
                asset.place = asset.parts.empty() ? rect : Around(asset.place, rect);
                asset.parts.push_back({rect, element.look});
            }
        }
        return asset;
    };
    const auto exactly = [&]() -> std::optional<SeenAsset> {
        const auto places = FindPlaces(thing, screen);
        if (places.empty()) {
            return std::nullopt;
        }
        const auto& closest = *std::ranges::min_element(
            places, {}, [&](const auto& place) { return AwayOf(thing, place); });
        std::vector<std::size_t> group;
        for (const Element* const element : closest) {
            group.push_back(static_cast<std::size_t>(element - screen.elements.data()));
        }
        // A number can have more digits now.
        return make(letters ? FindGroup(screen.elements, group.front()) : group);
    };
    const auto at_its_place = [&]() -> std::optional<SeenAsset> {
        for (std::size_t i = 0; i < screen.elements.size(); ++i) {
            const Element& element = screen.elements[i];
            const Rect rect = RectOf(element);
            if (letters) {
                const bool touches =
                    rect.x < chosen.x + chosen.width && chosen.x < rect.x + rect.width &&
                    rect.y < chosen.y + chosen.height && chosen.y < rect.y + rect.height;
                if (touches && IsSameFont(element.piece, piece) && IsLetter(element.piece, rect)) {
                    return make(FindGroup(screen.elements, i));
                }
            } else if (HasSameTexture(element.piece, piece) &&
                       EndDistance(rect.x, rect.width, chosen.x, chosen.width) <= ShakePlace &&
                       EndDistance(rect.y, rect.height, chosen.y, chosen.height) <= ShakePlace &&
                       (IsNear(rect.width, chosen.width) || IsNear(rect.height, chosen.height))) {
                SeenAsset asset = make({i});
                asset.place = Around(asset.place, chosen); // A bar gets shorter, not bigger.
                return asset;
            }
        }
        return std::nullopt;
    };
    // One or two digits are likely to be in other numbers as well.
    constexpr std::size_t few = 2;
    if (letters && thing.parts.size() <= few) {
        auto asset = at_its_place();
        return asset ? asset : exactly();
    }
    auto asset = exactly();
    return asset || IsPlain(piece) || (!letters && !IsSinglePicture(thing)) ? asset
                                                                            : at_its_place();
}

const SeenAsset* GameThingReader::GetAsset(const std::string& name) const {
    const auto it = std::ranges::find_if(
        entries, [&name](const Entry& entry) { return entry.thing.name == name; });
    return it != entries.end() && it->asset ? &*it->asset : nullptr;
}

// ---------------------------------------------------------------------------------------------

void GameThingReader::SetHoneycomb(const Honeycomb& honeycomb) {
    const std::vector<Entry> old = std::move(entries);
    const std::vector<GameReading> old_readings = std::move(readings);
    entries.clear();
    watched.clear();
    watched_pixels.clear();
    readings.assign(honeycomb.game_things.size(), {});
    const auto watch = [this](const TexturePiece& piece, bool any_length, bool with_look = false) {
        if (const WatchedPiece one{piece, any_length, with_look};
            std::ranges::find(watched, one) == watched.end()) {
            watched.push_back(one);
        }
    };
    for (std::size_t i = 0; i < honeycomb.game_things.size(); ++i) {
        const GameThing& thing = honeycomb.game_things[i];
        if (!IsUsedHere(honeycomb, thing)) {
            continue;
        }
        const u64 id = GetNumberId(thing);
        entries.push_back({i, thing, {}, 0, 0, 0, id, {}, {}, 0, {}, GetBarId(thing), {}});
        const auto it = std::ranges::find_if(old, [&](const Entry& entry) {
            // A number is still the same when more is known about it.
            return entry.thing == thing ||
                   (id != 0 && entry.number_id == id && entry.thing.bar_level == thing.bar_level);
        });
        if (it != old.end()) {
            entries.back() = *it;
            entries.back().index = i;
            entries.back().thing = thing;
            readings[i] = old_readings[it->index];
        }
        entries.back().mirrored =
            std::ranges::find(honeycomb.cells, thing.name, &Cell::asset) != honeycomb.cells.end();
        if (thing.is_pixel) {
            entries.back().pixel = watched_pixels.size();
            watched_pixels.push_back({thing.top, thing.pixel_x, thing.pixel_y});
            continue;
        }
        for (const Part& part : thing.parts) {
            watch(part.piece, false, entries.back().mirrored);
        }
        if (entries.back().mirrored && !IsPlain(thing.parts.front().piece) &&
            (IsText(thing) || IsSinglePicture(thing))) {
            watch(thing.parts.front().piece, true, true); // See FindAssetOn
        }
        std::set<int> values;
        for (const GameThing::Digit& digit : thing.digits) {
            watch(digit.piece, false);
            values.insert(digit.value);
        }
        values.erase(NoDigit);
        if (!values.empty() && values.size() < 10) {
            // An unknown digit has to be seen too, or 15 would be 1.
            watch(thing.digits.front().piece, true);
        }
        if (thing.bar_level > 0) {
            watch(thing.parts.front().piece, true);
        }
    }
}

namespace {

std::size_t CountDigits(const GameReading& reading) {
    return reading.number ? std::to_string(*reading.number).size() : 0;
}

} // Anonymous namespace

void GameThingReader::See(const GameScreens& screens, double now) {
    for (Entry& entry : entries) {
        const GameReading seen = ReadGameThing(entry.thing, screens[entry.thing.top ? 0 : 1]);
        if (!seen.known) {
            continue;
        }
        if (entry.mirrored) {
            if (auto asset = FindAssetOn(entry.thing, screens[entry.thing.top ? 0 : 1])) {
                entry.asset = std::move(asset);
                entry.asset_seen = now;
            } else if (now - entry.asset_seen >= FlashTime) {
                entry.asset.reset();
            }
        }
        if (const auto shown = entry.number_id != 0
                                   ? ReadNumber(entry.thing, screens[entry.thing.top ? 0 : 1])
                                   : std::nullopt;
            shown && !shown->letters.empty()) {
            entry.letters = shown->letters;
            entry.letters_seen = now;
            for (const TexturePiece& letter : entry.letters) {
                if (entry.all_letters.size() < MaxKnownDigits &&
                    std::ranges::find(entry.all_letters, letter) == entry.all_letters.end()) {
                    entry.all_letters.push_back(letter);
                }
            }
        } else if (now - entry.letters_seen >= FlashTime) {
            entry.letters.clear();
        }
        Note(entry, seen, now);
    }
    Update(now, false);
}

void GameThingReader::See(const std::vector<std::optional<Color>>& colors, double now) {
    for (Entry& entry : entries) {
        if (entry.thing.is_pixel && entry.pixel < colors.size()) {
            if (const GameReading seen = ReadPixel(entry.thing, colors[entry.pixel]); seen.known) {
                Note(entry, seen, now);
            }
        }
    }
    Update(now, false);
}

void GameThingReader::Note(Entry& entry, const GameReading& seen, double now) {
    const GameReading& old = entry.seen;
    if (seen.known != old.known || seen.there != old.there || seen.amount != old.amount ||
        seen.number.has_value() != old.number.has_value() ||
        seen.level.has_value() != old.level.has_value()) {
        entry.since = now;
    }
    if (CountDigits(seen) != CountDigits(old)) {
        entry.digits_since = now;
    }
    if (seen.same_look != old.same_look) {
        entry.look_since = now;
    }
    entry.seen = seen;
}

void GameThingReader::Tick(double now) {
    Update(now, false);
}

void GameThingReader::Settle() {
    Update(0, true);
}

void GameThingReader::Update(double now, bool at_once) {
    for (const Entry& entry : entries) {
        GameReading& reading = readings[entry.index];
        if (!entry.seen.known) {
            continue;
        }
        const GameReading old = reading;
        if (at_once || !old.known || now - entry.since >= FlashTime) {
            reading = entry.seen;
        }
        // It can move all the time.
        if (reading.there && entry.seen.there) {
            reading.away = entry.seen.away;
        }
        reading.place.reset();
        reading.has_look = entry.asset && entry.asset->HasLook();
        if (entry.asset) {
            reading.place = entry.asset->place;
        }
        // Numbers and bars can change all the time.
        if (old.number && entry.seen.number) {
            reading.number = entry.seen.number;
        }
        if (old.level && entry.seen.level) {
            reading.level = entry.seen.level;
        }
        if (at_once || !old.known) {
            continue;
        }
        // Digits that change can be missing for a moment.
        if (old.number && now - entry.digits_since < ChangeTime &&
            CountDigits(entry.seen) < CountDigits(old)) {
            reading.number = old.number;
        }
        // Something that fades in or out doesn't look different.
        if (reading.there && now - entry.look_since < FadeTime) {
            reading.same_look = old.same_look;
        }
    }
    for (const Entry& entry : entries) {
        GameReading& reading = readings[entry.index];
        if (entry.thing.in_memory) {
            // Nothing else is known about it.
            reading = {};
            reading.known = reading.there = entry.number_in_memory.has_value();
            reading.number = entry.number_in_memory;
        } else if (reading.known && !reading.number) {
            reading.number = entry.number_in_memory;
        }
        // An empty bar isn't drawn, but the memory knows.
        if (reading.known && !reading.level) {
            reading.level = entry.level_in_memory;
        }
    }
}

std::vector<NumberToFind> GameThingReader::GetNumbersToFind() const {
    std::vector<NumberToFind> numbers;
    for (const Entry& entry : entries) {
        if (entry.number_id != 0) {
            numbers.push_back({entry.number_id, entry.thing.value_places,
                               GetSeenNumber(entry.thing, entry.letters), entry.thing.in_memory});
        }
    }
    return numbers;
}

std::vector<BarToFind> GameThingReader::GetBarsToFind() const {
    std::vector<BarToFind> bars;
    for (const Entry& entry : entries) {
        if (entry.bar_id == 0) {
            continue;
        }
        const Rect& place = entry.thing.parts.front().place;
        const float length = std::max(place.width, place.height) / entry.thing.bar_level;
        bars.push_back({entry.bar_id, entry.thing.value_places, entry.thing.bar_full,
                        1.5f / std::max(length, 1.0f),
                        entry.seen.known ? entry.seen.level : std::nullopt});
    }
    return bars;
}

std::vector<GameThing> GameThingReader::Use(const std::vector<FoundBar>& bars) {
    std::vector<GameThing> better;
    for (Entry& entry : entries) {
        const auto found = std::ranges::find(bars, entry.bar_id, &FoundBar::id);
        if (entry.bar_id == 0 || found == bars.end()) {
            continue;
        }
        entry.level_in_memory = found->level;
        if (!found->places.empty() &&
            (found->places != entry.thing.value_places || found->full != entry.thing.bar_full)) {
            entry.thing.value_places = found->places;
            entry.thing.bar_full = found->full;
            better.push_back(entry.thing);
        }
    }
    return better;
}

std::vector<GameThing> GameThingReader::Use(const std::vector<FoundNumber>& numbers) {
    std::vector<GameThing> better;
    for (Entry& entry : entries) {
        const auto found = std::ranges::find(numbers, entry.number_id, &FoundNumber::id);
        if (entry.number_id == 0 || found == numbers.end()) {
            continue;
        }
        GameThing& thing = entry.thing;
        const GameThing old = thing;
        entry.number_in_memory = found->number;
        if (!found->places.empty()) {
            thing.value_places = found->places;
        }
        for (const TexturePiece& letter : entry.all_letters) {
            const auto digit = found->digits.find(Hash(1, letter));
            if (digit != found->digits.end() && thing.digits.size() < MaxKnownDigits &&
                std::ranges::find(thing.digits, letter, &GameThing::Digit::piece) ==
                    thing.digits.end()) {
                thing.digits.push_back({letter, digit->second});
            }
        }
        if (thing != old) {
            better.push_back(thing);
        }
    }
    // Others may have the same font.
    const std::size_t num_better = better.size();
    for (Entry& entry : entries) {
        const GameThing old = entry.thing;
        for (std::size_t i = 0; i < num_better; ++i) {
            if (better[i].name != old.name) {
                ShareDigits(entry.thing, better[i]);
            }
        }
        if (entry.thing != old) {
            better.push_back(entry.thing);
        }
    }
    return better;
}

} // namespace Honeybee
