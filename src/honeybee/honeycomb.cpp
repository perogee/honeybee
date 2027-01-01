// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <map>
#include <set>
#include <stdexcept>
#include <string_view>
#include <json.hpp>
#include <lodepng.h>
#include "honeybee/archive.h"
#include "honeybee/honeycomb.h"

namespace Honeybee {
namespace {

using Json = nlohmann::ordered_json;

constexpr int Format = 5;
constexpr int FormatWithoutNewCells = 4; ///< No asset mirrors and touch menus
constexpr int FormatWithoutGameThings = 3;
constexpr const char* ArchiveText = "honeycomb.json"; ///< The rest are its images and fonts

/// The message is for the user.
using Problem = std::runtime_error;

bool IsStickCell(CellType type) {
    return type == CellType::Stick || type == CellType::SmartJoystick ||
           type == CellType::TrackpadJoystick;
}

/// Where the finger moves something, and a double tap that's held presses buttons too
bool HasTapAndHold(CellType type) {
    return type == CellType::TouchRegion || type == CellType::TrackpadJoystick;
}

template <typename T>
struct Named {
    std::string_view name;
    T value;
};

constexpr std::array Types{
    Named<CellType>{"button", CellType::Button},
    Named<CellType>{"d-pad", CellType::DPad},
    Named<CellType>{"stick", CellType::Stick},
    Named<CellType>{"smart joystick", CellType::SmartJoystick},
    Named<CellType>{"trackpad joystick", CellType::TrackpadJoystick},
    Named<CellType>{"touch region", CellType::TouchRegion},
    Named<CellType>{"mirror", CellType::Mirror},
    Named<CellType>{"gestures", CellType::Gestures},
    Named<CellType>{"image", CellType::Image},
    Named<CellType>{"text", CellType::Text},
    Named<CellType>{"asset mirror", CellType::AssetMirror},
    Named<CellType>{"touch menu", CellType::TouchMenu},
};

constexpr std::array Interactions{
    Named<InteractionKind>{"press", InteractionKind::Press},
    Named<InteractionKind>{"toggle", InteractionKind::Toggle},
    Named<InteractionKind>{"tap", InteractionKind::Tap},
    Named<InteractionKind>{"double tap", InteractionKind::DoubleTap},
    Named<InteractionKind>{"triple tap", InteractionKind::TripleTap},
    Named<InteractionKind>{"hold", InteractionKind::Hold},
    Named<InteractionKind>{"swipe up", InteractionKind::SwipeUp},
    Named<InteractionKind>{"swipe down", InteractionKind::SwipeDown},
    Named<InteractionKind>{"swipe left", InteractionKind::SwipeLeft},
    Named<InteractionKind>{"swipe right", InteractionKind::SwipeRight},
    Named<InteractionKind>{"drag", InteractionKind::Drag},
};

constexpr std::array Buttons{
    Named<Button>{"A", Button::A},         Named<Button>{"B", Button::B},
    Named<Button>{"X", Button::X},         Named<Button>{"Y", Button::Y},
    Named<Button>{"Up", Button::Up},       Named<Button>{"Down", Button::Down},
    Named<Button>{"Left", Button::Left},   Named<Button>{"Right", Button::Right},
    Named<Button>{"L", Button::L},         Named<Button>{"R", Button::R},
    Named<Button>{"ZL", Button::ZL},       Named<Button>{"ZR", Button::ZR},
    Named<Button>{"Start", Button::Start}, Named<Button>{"Select", Button::Select},
    Named<Button>{"Home", Button::Home},
};

/// The roots that are only a name, except for the buttons.
constexpr std::array SimpleRoots{
    Named<RootKind>{"D-pad", RootKind::DPad},
    Named<RootKind>{"Circle Pad", RootKind::CirclePad},
    Named<RootKind>{"C-Stick", RootKind::CStick},
    Named<RootKind>{"itself", RootKind::Itself},
    Named<RootKind>{"what it shows", RootKind::Shown},
};

constexpr std::array Checks{
    Named<CheckKind>{"is there", CheckKind::IsThere},
    Named<CheckKind>{"isn't there", CheckKind::IsNotThere},
    Named<CheckKind>{"is pressed", CheckKind::IsPressed},
    Named<CheckKind>{"is on", CheckKind::IsOn},
    Named<CheckKind>{"is off", CheckKind::IsOff},
    Named<CheckKind>{"looks the same", CheckKind::LooksTheSame},
    Named<CheckKind>{"looks different", CheckKind::LooksDifferent},
    Named<CheckKind>{"number is", CheckKind::NumberIs},
    Named<CheckKind>{"number is above", CheckKind::NumberIsAbove},
    Named<CheckKind>{"number is below", CheckKind::NumberIsBelow},
    Named<CheckKind>{"amount is", CheckKind::AmountIs},
    Named<CheckKind>{"amount is above", CheckKind::AmountIsAbove},
    Named<CheckKind>{"amount is below", CheckKind::AmountIsBelow},
    Named<CheckKind>{"bar is above", CheckKind::BarIsAbove},
    Named<CheckKind>{"bar is below", CheckKind::BarIsBelow},
};

constexpr std::array Horizontal{
    Named<Align>{"left", Align::Start},
    Named<Align>{"middle", Align::Middle},
    Named<Align>{"right", Align::End},
};

constexpr std::array Vertical{
    Named<Align>{"top", Align::Start},
    Named<Align>{"middle", Align::Middle},
    Named<Align>{"bottom", Align::End},
};

bool IsStick(RootKind root) {
    return root == RootKind::CirclePad || root == RootKind::CStick;
}

/// What a type of cell can do.
bool Fits(CellType type, InteractionKind interaction) {
    using Kind = InteractionKind;
    switch (type) {
    case CellType::Button:
        return interaction <= Kind::Hold; // See TidyTaps
    case CellType::Mirror:
        return interaction <= Kind::Hold || interaction == Kind::Drag;
    case CellType::DPad:
        return interaction == Kind::Press;
    case CellType::Gestures:
        return interaction >= Kind::Tap && interaction <= Kind::SwipeRight;
    case CellType::Stick:
    case CellType::SmartJoystick: // Pressing while it's touched
        return interaction == Kind::Drag || interaction == Kind::Press;
    case CellType::TrackpadJoystick:
    case CellType::TouchRegion: // A double tap that's held or that switches, or pressing on touch
        return interaction == Kind::Drag || interaction == Kind::DoubleTap ||
               interaction == Kind::Toggle || interaction == Kind::Press;
    case CellType::Image:
    case CellType::Text:
    case CellType::AssetMirror:
    case CellType::TouchMenu:
        return false;
    }
    return false;
}

bool Fits(CellType type, RootKind root) {
    switch (type) {
    case CellType::DPad:
        return root == RootKind::DPad;
    case CellType::Stick:
    case CellType::SmartJoystick:
    case CellType::TrackpadJoystick:
        return IsStick(root);
    case CellType::TouchRegion:
        return root == RootKind::Touch;
    default:
        return root != RootKind::DPad && !IsStick(root) &&
               (root != RootKind::Shown || type == CellType::Mirror);
    }
}

/// On a touch region only dragging touches the screen, because the 3DS has one touch. A joystick
/// presses buttons while it's touched.
bool Fits(CellType type, InteractionKind interaction, RootKind root) {
    if (!KeepsDrag(type) || interaction == InteractionKind::Drag) {
        return Fits(type, root);
    }
    return Fits(CellType::Button, root) &&
           (type != CellType::TouchRegion || root != RootKind::Touch);
}

/// These make no sense if they're only there to look at.
bool NeedsInteraction(CellType type) {
    return type != CellType::Button && !IsMirror(type) && type != CellType::Image &&
           type != CellType::Text && type != CellType::TouchMenu;
}

const Json& Get(const Json& object, const char* key) {
    if (!object.is_object() || !object.contains(key)) {
        throw Problem{std::string{"\""} + key + "\" is missing."};
    }
    return object[key];
}

std::string GetText(const Json& value, const char* what) {
    if (!value.is_string()) {
        throw Problem{std::string{"\""} + what + "\" isn't a text."};
    }
    return value.get<std::string>();
}

int GetInteger(const Json& value, const char* what, int min, int max) {
    if (!value.is_number_integer() || value < min || value > max) {
        throw Problem{std::string{"\""} + what + "\" has a number that isn't possible."};
    }
    return value.get<int>();
}

float GetNumber(const Json& value, const char* what, float min, float max) {
    const double number = value.is_number() ? value.get<double>() : NAN;
    if (!(number >= min && number <= max)) { // NaN too
        throw Problem{std::string{"\""} + what + "\" isn't a number, or one that makes no sense."};
    }
    return static_cast<float>(number);
}

template <typename T, std::size_t N>
T Find(const std::array<Named<T>, N>& list, const std::string& name) {
    const auto it = std::ranges::find(list, name, &Named<T>::name);
    if (it == list.end()) {
        throw Problem{"Honeybee doesn't know \"" + name + "\"."};
    }
    return it->value;
}

template <typename T, std::size_t N>
std::string_view NameOf(const std::array<Named<T>, N>& list, const T& value) {
    return std::ranges::find(list, value, &Named<T>::value)->name;
}

/// Without the digits that come from how computers store numbers.
double Tidy(float number) {
    return std::round(static_cast<double>(number) * 1000) / 1000;
}

/// "left top", "middle bottom", ...
void ReadAlign(const std::string& text, Place& place) {
    const std::size_t space = text.find(' ');
    if (space == std::string::npos) {
        throw Problem{"Honeybee doesn't know \"" + text + "\"."};
    }
    place.horizontal = Find(Horizontal, text.substr(0, space));
    place.vertical = Find(Vertical, text.substr(space + 1));
}

Place ReadPlace(const Json& json) {
    const Json& rect = Get(json, "place");
    if (!rect.is_array() || rect.size() != 4) {
        throw Problem{"\"place\" needs four numbers."};
    }
    Place place;
    place.rect = {GetNumber(rect[0], "place", -10000, 10000),
                  GetNumber(rect[1], "place", -10000, 10000), GetNumber(rect[2], "place", 1, 10000),
                  GetNumber(rect[3], "place", 1, 10000)};
    if (json.contains("align")) {
        ReadAlign(GetText(json["align"], "align"), place);
    }
    if (json.contains("opacity")) {
        place.opacity = GetNumber(json["opacity"], "opacity", 0, 1);
    }
    return place;
}

Json WritePlace(const Place& place) {
    Json json;
    json["place"] = {Tidy(place.rect.x), Tidy(place.rect.y), Tidy(place.rect.width),
                     Tidy(place.rect.height)};
    json["align"] = std::string{NameOf(Horizontal, place.horizontal)} + " " +
                    std::string{NameOf(Vertical, place.vertical)};
    if (place.opacity != 1) {
        json["opacity"] = Tidy(place.opacity);
    }
    return json;
}

/// A part of a screen. A spot only has a position.
Rect ReadSection(const Json& json, const char* what, bool can_be_spot) {
    const bool spot = can_be_spot && json.is_array() && json.size() == 2;
    if (!spot && (!json.is_array() || json.size() != 4)) {
        throw Problem{std::string{"\""} + what + "\" needs four numbers."};
    }
    Rect rect{GetNumber(json[0], what, 0, BottomScreenWidth),
              GetNumber(json[1], what, 0, ScreenHeight)};
    if (!spot) {
        rect.width = GetNumber(json[2], what, 1, BottomScreenWidth);
        rect.height = GetNumber(json[3], what, 1, ScreenHeight);
    }
    if (rect.x + rect.width > BottomScreenWidth || rect.y + rect.height > ScreenHeight) {
        throw Problem{std::string{"\""} + what + "\" is bigger than the screen."};
    }
    return rect;
}

Json WriteSection(const Rect& rect) {
    if (rect.width == 0) {
        return {Tidy(rect.x), Tidy(rect.y)};
    }
    return {Tidy(rect.x), Tidy(rect.y), Tidy(rect.width), Tidy(rect.height)};
}

std::vector<Root> ReadRoots(const Json& json, bool in_macro);

std::vector<Step> ReadMacro(const Json& json) {
    if (!json.is_array() || json.empty() || json.size() > MaxMacroSteps) {
        throw Problem{"A macro isn't a list of steps, or it's too long."};
    }
    std::vector<Step> steps;
    for (const Json& entry : json) {
        Step& step = steps.emplace_back();
        if (entry.is_object() && entry.contains("wait")) {
            step.seconds = GetNumber(entry["wait"], "wait", 0, 60);
        } else {
            step.roots = ReadRoots(Get(entry, "press"), true);
            step.seconds = entry.contains("seconds")
                               ? GetNumber(entry["seconds"], "seconds", 0.02f, 60)
                               : 0.1f;
        }
    }
    return steps;
}

Root ReadRoot(const Json& json, bool in_macro) {
    Root root;
    if (json.is_string()) {
        const std::string name = json.get<std::string>();
        if (const auto it = std::ranges::find(Buttons, name, &Named<Button>::name);
            it != Buttons.end()) {
            root.button = it->value;
        } else {
            root.kind = Find(SimpleRoots, name);
        }
    } else if (json.is_object() && json.size() == 1) {
        const std::string& what = json.begin().key();
        const Json& value = json.begin().value();
        if (what == "touch") {
            root.kind = RootKind::Touch;
            root.touch = ReadSection(value, "touch", true);
        } else if (what == "turn on" || what == "turn off") {
            root.kind = what == "turn on" ? RootKind::TurnOn : RootKind::TurnOff;
            root.cell = GetText(value, what.c_str());
        } else if (what == "macro" && !in_macro) {
            root.kind = RootKind::Macro;
            root.macro = ReadMacro(value);
        } else {
            throw Problem{"Honeybee doesn't know \"" + what + "\", or it can't be used there."};
        }
    } else {
        throw Problem{"What a cell sets off has to be a name, or one thing in braces."};
    }
    if (in_macro && (root.kind == RootKind::DPad || IsStick(root.kind) ||
                     root.kind == RootKind::Itself || root.kind == RootKind::Shown)) {
        throw Problem{"\"" + json.get<std::string>() + "\" can't be used in a macro."};
    }
    return root;
}

/// One root, or a list of those that are set off together.
std::vector<Root> ReadRoots(const Json& json, bool in_macro) {
    std::vector<Root> roots;
    if (!json.is_array()) {
        roots.push_back(ReadRoot(json, in_macro));
        return roots;
    }
    if (json.empty() || json.size() > MaxRoots) {
        throw Problem{"A cell sets off nothing, or too much at once."};
    }
    for (const Json& entry : json) {
        roots.push_back(ReadRoot(entry, in_macro));
    }
    return roots;
}

Json WriteRoots(const std::vector<Root>& roots);

Json WriteRoot(const Root& root) {
    Json json;
    switch (root.kind) {
    case RootKind::Button:
        return NameOf(Buttons, root.button);
    case RootKind::Touch:
        json["touch"] = WriteSection(root.touch);
        return json;
    case RootKind::TurnOn:
        json["turn on"] = root.cell;
        return json;
    case RootKind::TurnOff:
        json["turn off"] = root.cell;
        return json;
    case RootKind::Macro:
        json["macro"] = Json::array();
        for (const Step& step : root.macro) {
            Json entry;
            if (step.roots.empty()) {
                entry["wait"] = Tidy(step.seconds);
            } else {
                entry["press"] = WriteRoots(step.roots);
                entry["seconds"] = Tidy(step.seconds);
            }
            json["macro"].push_back(std::move(entry));
        }
        return json;
    default:
        return NameOf(SimpleRoots, root.kind);
    }
}

Json WriteRoots(const std::vector<Root>& roots) {
    if (roots.size() == 1) {
        return WriteRoot(roots[0]);
    }
    Json json = Json::array();
    for (const Root& root : roots) {
        json.push_back(WriteRoot(root));
    }
    return json;
}

/**
 * {"all": [["Menu", "is on"], ...]}, "any" or "groups": [[check, ...], ...], which are all needed,
 * while one check of each is enough
 */
Hook ReadLine(const Json& line, const char* what) {
    Hook hook;
    if (!line.is_object() || line.size() != 1 ||
        !(line.contains("all") || line.contains("any") || line.contains("groups"))) {
        throw Problem{std::string{"\""} + what + "\" needs \"all\", \"any\" or \"groups\"."};
    }
    const bool any = line.contains("any");
    std::vector<Json> checks;
    std::vector<bool> ors;
    if (line.contains("groups")) {
        const Json& groups = line["groups"];
        if (!groups.is_array()) {
            throw Problem{std::string{"\""} + what + "\" has no list of groups."};
        }
        for (const Json& group : groups) {
            if (!group.is_array() || group.empty() || group.size() > MaxRoots) {
                throw Problem{std::string{"\""} + what +
                              "\" has an empty group, or one that's too big."};
            }
            for (std::size_t i = 0; i < group.size() && checks.size() <= MaxRoots; ++i) {
                checks.push_back(group[i]);
                ors.push_back(i > 0);
            }
        }
    } else if (const Json& list = line.begin().value(); list.is_array()) {
        for (std::size_t i = 0; i < list.size() && checks.size() <= MaxRoots; ++i) {
            checks.push_back(list[i]);
            ors.push_back(any && i > 0);
        }
    }
    if (checks.empty() || checks.size() > MaxRoots) {
        throw Problem{std::string{"\""} + what + "\" has no checks, or too many."};
    }
    for (const Json& check : checks) {
        if (!check.is_array() || check.size() < 2) {
            throw Problem{"A check needs a name and what to check."};
        }
        Check result{GetText(check[0], what), Find(Checks, GetText(check[1], what))};
        if (check.size() != (NeedsNumber(result.kind) ? 3 : 2)) {
            throw Problem{"A check has the wrong length."};
        }
        if (NeedsNumber(result.kind)) {
            result.number = GetInteger(check[2], what, 0, MaxNumber);
        }
        result.or_before = ors[hook.checks.size()];
        hook.checks.push_back(std::move(result));
    }
    return hook;
}

Hook ReadHook(const Json& json) {
    return json.contains("show when") ? ReadLine(json["show when"], "show when") : Hook{};
}

/// "triggers": [{"toggle off": {"all": [["Items", "is pressed"], ...]}}, ...]
std::vector<Trigger> ReadTriggers(const Json& json) {
    std::vector<Trigger> triggers;
    if (!json.contains("triggers")) {
        return triggers;
    }
    const Json& list = json["triggers"];
    if (!list.is_array() || list.size() > MaxTriggers) {
        throw Problem{"\"triggers\" isn't a list, or it's too long."};
    }
    for (const Json& entry : list) {
        const bool on = entry.is_object() && entry.contains("toggle on");
        const char* const what = on ? "toggle on" : "toggle off";
        triggers.push_back({on, ReadLine(Get(entry, what), what)});
    }
    return triggers;
}

Json WriteLine(const Hook& hook) {
    Json groups = Json::array();
    bool has_or = false;
    bool has_and = false;
    for (std::size_t i = 0; i < hook.checks.size(); ++i) {
        const Check& check = hook.checks[i];
        Json entry = Json::array({check.thing, std::string{NameOf(Checks, check.kind)}});
        if (NeedsNumber(check.kind)) {
            entry.push_back(check.number);
        }
        if (i == 0 || !check.or_before) {
            groups.push_back(Json::array());
        }
        groups.back().push_back(std::move(entry));
        has_or = has_or || (i > 0 && check.or_before);
        has_and = has_and || (i > 0 && !check.or_before);
    }
    Json json;
    if (has_or && has_and) {
        json["groups"] = std::move(groups);
    } else if (has_or) {
        json["any"] = std::move(groups[0]);
    } else {
        Json checks = Json::array();
        for (Json& group : groups) {
            checks.push_back(std::move(group[0]));
        }
        json["all"] = std::move(checks);
    }
    return json;
}

void WriteHook(Json& json, const Hook& hook) {
    if (!hook.checks.empty()) {
        json["show when"] = WriteLine(hook);
    }
}

/**
 * Buttons are pressed or switched, and only pressing has double and triple taps. Files can still
 * have more than that.
 */
void TidyTaps(std::vector<Interaction>& interactions) {
    using Kind = InteractionKind;
    const auto find = [&](Kind kind) {
        return std::ranges::find(interactions, kind, &Interaction::kind);
    };
    const auto remove = [&](Kind kind) {
        std::erase_if(interactions,
                      [kind](const Interaction& interaction) { return interaction.kind == kind; });
    };
    for (const Kind kind : {Kind::Tap, Kind::Hold}) {
        if (const auto it = find(kind); it != interactions.end() &&
                                        find(Kind::Press) == interactions.end() &&
                                        find(Kind::Toggle) == interactions.end()) {
            it->kind = Kind::Press;
        }
        remove(kind);
    }
    if (find(Kind::Toggle) != interactions.end()) {
        remove(Kind::DoubleTap);
        remove(Kind::TripleTap);
    }
}

std::vector<Interaction> ReadInteractions(const Json& json, CellType type) {
    std::vector<Interaction> interactions;
    if (json.contains("interactions")) {
        const Json& list = json["interactions"];
        if (!list.is_object()) {
            throw Problem{"\"interactions\" isn't a list of them."};
        }
        for (const auto& [name, value] : list.items()) {
            Interaction& interaction = interactions.emplace_back();
            interaction.kind = Find(Interactions, name);
            if (!Fits(type, interaction.kind)) {
                throw Problem{"\"" + name + "\" doesn't work with that type of cell."};
            }
            interaction.roots = ReadRoots(value, false);
            for (const Root& root : interaction.roots) {
                if (!Fits(type, interaction.kind, root.kind)) {
                    throw Problem{"A \"" + std::string{NameOf(Types, type)} +
                                  "\" can't set that off."};
                }
            }
        }
    }
    const auto has = [&](InteractionKind kind) {
        return std::ranges::find(interactions, kind, &Interaction::kind) != interactions.end();
    };
    if (has(InteractionKind::Press) && has(InteractionKind::Toggle)) {
        throw Problem{"A cell can't have both \"press\" and \"toggle\"."};
    }
    if (KeepsDrag(type)) {
        if (!has(InteractionKind::Drag)) {
            // Honeybee 1.0.19 and 1.0.20 lost it when a tap modifier was set, so it comes back.
            Root root;
            root.kind = type == CellType::TouchRegion        ? RootKind::Touch
                        : type == CellType::TrackpadJoystick ? RootKind::CStick
                                                             : RootKind::CirclePad;
            root.touch = Rect{0, 0, 320, 240};
            interactions.push_back({InteractionKind::Drag, {root}});
            std::ranges::sort(interactions, {}, &Interaction::kind);
        }
        if (has(InteractionKind::Toggle) || // It has one tap modifier.
            (HasTapAndHold(type) && has(InteractionKind::Press))) {
            std::erase_if(interactions, [](const Interaction& interaction) {
                return interaction.kind == InteractionKind::DoubleTap;
            });
        }
    } else if (has(InteractionKind::Drag) && interactions.size() > 1) {
        throw Problem{"\"drag\" doesn't work together with other interactions."};
    }
    if (interactions.empty() && NeedsInteraction(type)) {
        throw Problem{"\"interactions\" is missing."};
    }
    if (type == CellType::Button || type == CellType::Mirror) {
        TidyTaps(interactions);
    }
    return interactions;
}

Rect ReadBox(const Json& json, const char* what);
Json WriteBox(const Rect& rect);

Cell ReadCell(const Json& json) {
    Cell cell;
    cell.type = Find(Types, GetText(Get(json, "type"), "type"));
    if (json.contains("name")) {
        cell.name = GetText(json["name"], "name");
        cell.named = json.contains("named") && json["named"].is_boolean() &&
                     json["named"].get<bool>() && !cell.name.empty();
    }
    cell.place = ReadPlace(json);
    cell.interactions = ReadInteractions(json, cell.type);
    cell.hook = ReadHook(json);
    if (std::ranges::find(cell.interactions, InteractionKind::Toggle, &Interaction::kind) !=
        cell.interactions.end()) {
        cell.triggers = ReadTriggers(json);
    }

    if (json.contains("image")) {
        cell.image = GetText(json["image"], "image");
    } else if (cell.type == CellType::Image) {
        throw Problem{"\"image\" is missing."};
    }
    if (IsMirror(cell.type) || cell.type == CellType::TouchMenu) {
        // Nothing is written on those.
    } else if (json.contains("text")) {
        cell.text = GetText(json["text"], "text");
    } else if (cell.type == CellType::Button && cell.image.empty() && !cell.interactions.empty()) {
        const Root& root = cell.interactions[0].roots[0];
        cell.text =
            root.kind == RootKind::Button ? std::string{NameOf(Buttons, root.button)} : cell.name;
    }
    if (json.contains("text size")) {
        cell.text_size = GetNumber(json["text size"], "text size", 1, 500);
    }
    if (json.contains("font") && !IsMirror(cell.type) && cell.type != CellType::TouchMenu) {
        cell.font = GetText(json["font"], "font");
    }
    cell.round = (cell.type == CellType::Button || cell.type == CellType::Mirror) &&
                 json.contains("round") && json["round"] == true;
    cell.invisible =
        cell.type == CellType::Button && json.contains("invisible") && json["invisible"] == true;
    cell.no_background = cell.type == CellType::Button && !cell.invisible &&
                         json.contains("no background") && json["no background"] == true;
    if (cell.type == CellType::Mirror) {
        cell.shows = ReadSection(Get(json, "shows"), "shows", false);
        if (json.contains("softness")) {
            cell.softness = GetNumber(json["softness"], "softness", 0, 1);
        }
        if (json.contains("fade")) {
            cell.fade = GetNumber(json["fade"], "fade", 0, 1);
        }
        if (json.contains("mask")) {
            cell.mask = GetText(json["mask"], "mask");
        }
    }
    if (cell.type == CellType::AssetMirror) {
        cell.shows = ReadBox(Get(json, "shows"), "shows");
        if (json.contains("asset")) {
            cell.asset = GetText(json["asset"], "asset");
        }
    }
    if (cell.type == CellType::TouchMenu) {
        SetGrid(cell, GetInteger(Get(json, "columns"), "columns", 1, MaxSquares),
                GetInteger(Get(json, "rows"), "rows", 1, MaxSquares));
        // [[column, row, line], ...]
        if (json.contains("squares")) {
            const Json& squares = json["squares"];
            if (!squares.is_array() || squares.size() > cell.squares.size()) {
                throw Problem{"\"squares\" isn't a list, or it's too long."};
            }
            for (const Json& square : squares) {
                if (!square.is_array() || square.size() != 3) {
                    throw Problem{"A square needs a column, a row and when it's selected."};
                }
                const int column = GetInteger(square[0], "squares", 1, cell.columns);
                const int row = GetInteger(square[1], "squares", 1, cell.rows);
                cell.squares[static_cast<std::size_t>((row - 1) * cell.columns + column - 1)] =
                    ReadLine(square[2], "squares");
            }
        }
    }
    if (IsStickCell(cell.type) && json.contains("curve")) {
        cell.curve = GetNumber(json["curve"], "curve", 0.25f, 4);
    }
    if (cell.type == CellType::TrackpadJoystick && json.contains("sensitivity")) {
        cell.sensitivity = GetNumber(json["sensitivity"], "sensitivity", 0.25f, 4);
    }
    if (cell.type == CellType::TrackpadJoystick && json.contains("bleed-off")) {
        cell.bleed_off = GetNumber(json["bleed-off"], "bleed-off", 0, 5);
    }
    if (json.contains("joystick size")) {
        cell.joystick_size = GetNumber(json["joystick size"], "joystick size", 20, 1000);
    }
    return cell;
}

Json WriteCell(const Cell& cell) {
    Json json;
    json["type"] = NameOf(Types, cell.type);
    if (!cell.name.empty()) {
        json["name"] = cell.name;
        if (cell.named) {
            json["named"] = true;
        }
    }
    for (const Interaction& interaction : cell.interactions) {
        json["interactions"][std::string{NameOf(Interactions, interaction.kind)}] =
            WriteRoots(interaction.roots);
    }
    WriteHook(json, cell.hook);
    for (const Trigger& trigger : cell.triggers) {
        Json entry;
        entry[trigger.on ? "toggle on" : "toggle off"] = WriteLine(trigger.hook);
        json["triggers"].push_back(std::move(entry));
    }
    if (cell.type == CellType::Mirror) {
        json["shows"] = WriteSection(cell.shows);
        if (cell.softness > 0) {
            json["softness"] = Tidy(cell.softness);
        }
        if (cell.fade != 1) {
            json["fade"] = Tidy(cell.fade);
        }
        if (!cell.mask.empty()) {
            json["mask"] = cell.mask;
        }
    }
    if (cell.type == CellType::AssetMirror) {
        json["shows"] = WriteBox(cell.shows);
        if (!cell.asset.empty()) {
            json["asset"] = cell.asset;
        }
    }
    if (cell.type == CellType::TouchMenu) {
        json["columns"] = cell.columns;
        json["rows"] = cell.rows;
        for (std::size_t i = 0; i < cell.squares.size(); ++i) {
            if (!cell.squares[i].checks.empty()) {
                const int index = static_cast<int>(i);
                json["squares"].push_back(Json::array({index % cell.columns + 1,
                                                       index / cell.columns + 1,
                                                       WriteLine(cell.squares[i])}));
            }
        }
    }
    json.update(WritePlace(cell.place));
    if (cell.type == CellType::Button || !cell.text.empty()) {
        json["text"] = cell.text;
        json["text size"] = Tidy(cell.text_size);
    }
    if (!cell.font.empty() && (cell.type == CellType::Button || cell.type == CellType::Text)) {
        json["font"] = cell.font;
    }
    if (!cell.image.empty()) {
        json["image"] = cell.image;
    }
    if (cell.round) {
        json["round"] = true;
    }
    if (cell.invisible && cell.type == CellType::Button) {
        json["invisible"] = true;
    } else if (cell.no_background && cell.type == CellType::Button) {
        json["no background"] = true;
    }
    if (cell.type == CellType::SmartJoystick) {
        json["joystick size"] = Tidy(cell.joystick_size);
    }
    if (IsStickCell(cell.type) && cell.curve != 1) {
        json["curve"] = Tidy(cell.curve);
    }
    if (cell.type == CellType::TrackpadJoystick && cell.sensitivity != 1) {
        json["sensitivity"] = Tidy(cell.sensitivity);
    }
    if (cell.type == CellType::TrackpadJoystick && cell.bleed_off != 0.3f) {
        json["bleed-off"] = Tidy(cell.bleed_off);
    }
    return json;
}

/// The cells, and stacks with more of them.
void ReadCells(const Json& json, std::optional<std::size_t> parent, std::size_t depth,
               Honeycomb& honeycomb) {
    if (!json.is_array() || depth > MaxDepth) {
        throw Problem{"\"cells\" isn't a list, or there are too many stacks in each other."};
    }
    for (const Json& entry : json) {
        if (entry.is_object() && entry.contains("stack")) {
            if (honeycomb.stacks.size() >= MaxStacks) {
                throw Problem{"There are too many stacks."};
            }
            const std::size_t index = honeycomb.stacks.size();
            Stack stack;
            stack.name = GetText(entry["stack"], "stack");
            stack.hook = ReadHook(entry);
            stack.parent = parent;
            stack.begin = honeycomb.cells.size();
            if (entry.contains("opacity")) {
                stack.opacity = GetNumber(entry["opacity"], "opacity", 0, 1);
            }
            if (entry.contains("place")) {
                stack.place = ReadPlace(entry);
                stack.place->opacity = 1;
            }
            honeycomb.stacks.push_back(std::move(stack));
            ReadCells(Get(entry, "cells"), index, depth + 1, honeycomb);
            honeycomb.stacks[index].end = honeycomb.cells.size();
        } else {
            if (honeycomb.cells.size() >= MaxCells) {
                throw Problem{"There are too many cells."};
            }
            honeycomb.cells.push_back(ReadCell(entry));
        }
    }
}

Json WriteCells(const Honeycomb& honeycomb, std::optional<std::size_t> parent, std::size_t begin,
                std::size_t end) {
    Json json = Json::array();
    std::size_t cell = begin;
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        const Stack& stack = honeycomb.stacks[i];
        if (stack.parent != parent) {
            continue;
        }
        for (; cell < stack.begin; ++cell) {
            json.push_back(WriteCell(honeycomb.cells[cell]));
        }
        Json entry;
        entry["stack"] = stack.name;
        WriteHook(entry, stack.hook);
        if (stack.place && stack.begin == stack.end) {
            entry.update(WritePlace(*stack.place));
        }
        if (stack.opacity != 1) {
            entry["opacity"] = Tidy(stack.opacity);
        }
        entry["cells"] = WriteCells(honeycomb, i, stack.begin, stack.end);
        json.push_back(std::move(entry));
        cell = stack.end;
    }
    for (; cell < end; ++cell) {
        json.push_back(WriteCell(honeycomb.cells[cell]));
    }
    return json;
}

constexpr std::string_view Base64Digits =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string ToBase64(const std::string& bytes) {
    std::string text;
    text.reserve((bytes.size() + 2) / 3 * 4);
    for (std::size_t i = 0; i < bytes.size(); i += 3) {
        u32 group = 0;
        for (std::size_t k = 0; k < 3; ++k) {
            group =
                group << 8 | (i + k < bytes.size() ? static_cast<unsigned char>(bytes[i + k]) : 0);
        }
        for (std::size_t k = 0; k < 4; ++k) {
            text += i + k > bytes.size() ? '=' : Base64Digits[group >> (18 - 6 * k) & 63];
        }
    }
    return text;
}

std::string FromBase64(const std::string& text) {
    std::string bytes;
    u32 group = 0;
    int bits = 0;
    for (const char digit : text.substr(0, text.find('='))) {
        const std::size_t value = Base64Digits.find(digit);
        if (value == std::string_view::npos) {
            throw Problem{"\"pixels\" aren't Base64."};
        }
        group = group << 6 | static_cast<u32>(value);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            bytes += static_cast<char>(group >> bits & 255);
        }
    }
    return bytes;
}

/// Skips what isn't a Base64 digit
std::string FromLooseBase64(const std::string& text) {
    std::string bytes;
    bytes.reserve(text.size() / 4 * 3);
    u32 group = 0;
    int bits = 0;
    for (const char digit : text.substr(0, text.find('='))) {
        const std::size_t value = Base64Digits.find(digit);
        if (value == std::string_view::npos) {
            continue;
        }
        group = group << 6 | static_cast<u32>(value);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            bytes += static_cast<char>(group >> bits & 255);
        }
    }
    return bytes;
}

std::string ToHex(u64 value) {
    std::array<char, 17> text{};
    std::snprintf(text.data(), text.size(), "%016llx", static_cast<unsigned long long>(value));
    return text.data();
}

u64 FromHex(const std::string& text) {
    if (text.size() != 16 || text.find_first_not_of("0123456789abcdef") != std::string::npos) {
        throw Problem{"\"" + text + "\" isn't a piece of a texture."};
    }
    return std::stoull(text, nullptr, 16);
}

/// [x, y, width, height], which can be partly outside of the screen
Rect ReadBox(const Json& json, const char* what) {
    if (!json.is_array() || json.size() != 4) {
        throw Problem{std::string{"\""} + what + "\" needs four numbers."};
    }
    return {GetNumber(json[0], what, -1000, 1000), GetNumber(json[1], what, -1000, 1000),
            GetNumber(json[2], what, 0.1f, 1000), GetNumber(json[3], what, 0.1f, 1000)};
}

Json WriteBox(const Rect& rect) {
    return {Tidy(rect.x), Tidy(rect.y), Tidy(rect.width), Tidy(rect.height)};
}

/// [texels, format, texture width, texture height, width, height]
TexturePiece ReadPiece(const Json& json) {
    if (!json.is_array() || json.size() != 6) {
        throw Problem{"A \"piece\" needs six things."};
    }
    const auto get = [&](std::size_t i) {
        return static_cast<unsigned>(GetInteger(json[i], "piece", 0, 1024));
    };
    return {FromHex(GetText(json[0], "piece")), get(1), get(2), get(3), get(4), get(5)};
}

Json WritePiece(const TexturePiece& piece) {
    return {ToHex(piece.texels),  piece.format, piece.texture_width,
            piece.texture_height, piece.width,  piece.height};
}

constexpr int MaxAddress = 0x3FFFFFFF;

void ReadValuePlaces(const Json& json, GameThing& thing) {
    if (!json.contains("memory")) {
        return;
    }
    const Json& places = json["memory"];
    if (!places.is_array() || places.size() > MaxValuePlaces) {
        throw Problem{"\"memory\" isn't a list, or it's too long."};
    }
    for (const Json& entry : places) {
        if (!entry.is_array() || entry.size() < 2 || entry.size() > 2 + MaxTrailSteps) {
            throw Problem{"A place in the memory has the wrong length."};
        }
        ValuePlace place;
        place.kind = static_cast<ValueKind>(GetInteger(entry[0], "memory", 0, 6));
        place.address = static_cast<u32>(GetInteger(entry[1], "memory", 0, MaxAddress));
        for (std::size_t i = 2; i < entry.size(); ++i) {
            place.steps.push_back(static_cast<u32>(GetInteger(entry[i], "memory", 0, MaxAddress)));
        }
        thing.value_places.push_back(std::move(place));
    }
}

/**
 * {"name": ..., "screen": "top", "parts": [{"piece": ..., "place": ..., "from": [x, y],
 * "color": [...]}, ...], "tapped": 0,
 * "digits": [[piece, value], ...], "number place": ..., "memory": [[kind, address, step, ...],
 * ...], "bar level": ..., "picture": [width, height, pixels]}
 * Or for one that's only in the memory: {"name": ..., "screen": "memory", "memory": [...]}
 */
GameThing ReadGameThing(const Json& json) {
    GameThing thing;
    thing.name = GetText(Get(json, "name"), "name");
    const std::string screen = GetText(Get(json, "screen"), "screen");
    if (thing.name.empty() || (screen != "top" && screen != "bottom" && screen != "memory")) {
        throw Problem{"Something in the game needs a name and a screen."};
    }
    thing.top = screen == "top";
    thing.in_memory = screen == "memory";
    if (thing.in_memory) {
        ReadValuePlaces(json, thing);
        return thing;
    }
    if (json.contains("pixel")) {
        const Json& pixel = json["pixel"];
        const Json& color = Get(json, "color");
        if (!pixel.is_array() || pixel.size() != 2 || !color.is_array() || color.size() != 3) {
            throw Problem{"\"pixel\" or \"color\" has the wrong length."};
        }
        thing.is_pixel = true;
        thing.pixel_x = static_cast<unsigned>(
            GetInteger(pixel[0], "pixel", 0,
                       static_cast<int>(thing.top ? TopScreenWidth : BottomScreenWidth) - 1));
        thing.pixel_y = static_cast<unsigned>(
            GetInteger(pixel[1], "pixel", 0, static_cast<int>(ScreenHeight) - 1));
        for (std::size_t i = 0; i < thing.color.size(); ++i) {
            thing.color[i] = static_cast<unsigned char>(GetInteger(color[i], "color", 0, 255));
        }
        if (json.contains("precision")) {
            thing.precision = GetInteger(json["precision"], "precision", MinPrecision, 100);
        }
        return thing;
    }

    const Json& parts = Get(json, "parts");
    if (!parts.is_array() || parts.empty() || parts.size() > MaxParts) {
        throw Problem{"\"parts\" isn't a list, or it has the wrong length."};
    }
    for (const Json& entry : parts) {
        GameThing::Part part;
        part.piece = ReadPiece(Get(entry, "piece"));
        part.place = ReadBox(Get(entry, "place"), "place");
        const Json& from = Get(entry, "from");
        const Json& color = Get(entry, "color");
        if (!from.is_array() || from.size() != 2 || !color.is_array() ||
            color.size() != part.color.size()) {
            throw Problem{"\"from\" or \"color\" has the wrong length."};
        }
        part.texture_x = GetInteger(from[0], "from", -10000, 10000);
        part.texture_y = GetInteger(from[1], "from", -10000, 10000);
        for (std::size_t i = 0; i < part.color.size(); ++i) {
            part.color[i] = static_cast<unsigned char>(GetInteger(color[i], "color", 0, 255));
        }
        thing.parts.push_back(part);
    }
    thing.tapped = static_cast<std::size_t>(
        GetInteger(Get(json, "tapped"), "tapped", 0, static_cast<int>(thing.parts.size()) - 1));

    if (json.contains("digits")) {
        const Json& digits = json["digits"];
        if (!digits.is_array() || digits.empty() || digits.size() > MaxKnownDigits) {
            throw Problem{"\"digits\" isn't a list, or it has the wrong length."};
        }
        for (const Json& digit : digits) {
            if (!digit.is_array() || digit.size() != 2) {
                throw Problem{"A digit needs a piece and what it is."};
            }
            thing.digits.push_back({ReadPiece(digit[0]), GetInteger(digit[1], "digits", -1, 9)});
        }
        thing.number_place = ReadBox(Get(json, "number place"), "number place");
    }
    ReadValuePlaces(json, thing);
    if (json.contains("bar level")) {
        thing.bar_level = GetNumber(json["bar level"], "bar level", 0.001f, 1);
        if (json.contains("bar full")) {
            thing.bar_full = GetNumber(json["bar full"], "bar full", 0.0001f, 1e9f);
        }
    }

    const Json& picture = Get(json, "picture");
    if (!picture.is_array() || picture.size() != 3) {
        throw Problem{"\"picture\" needs a width, a height and pixels."};
    }
    thing.picture_width = static_cast<unsigned>(GetInteger(picture[0], "picture", 1, 400));
    thing.picture_height = static_cast<unsigned>(GetInteger(picture[1], "picture", 1, 240));
    thing.pixels = FromBase64(GetText(picture[2], "picture"));
    const std::size_t count = std::size_t{thing.picture_width} * thing.picture_height;
    if (static_cast<float>(count) > MaxPicturePixels || thing.pixels.size() != count * 3) {
        throw Problem{"A picture has the wrong size."};
    }
    return thing;
}

Json WriteValuePlaces(const GameThing& thing) {
    Json json = Json::array();
    for (const ValuePlace& place : thing.value_places) {
        Json entry = {static_cast<int>(place.kind), place.address};
        for (const u32 step : place.steps) {
            entry.push_back(step);
        }
        json.push_back(std::move(entry));
    }
    return json;
}

Json WriteGameThing(const GameThing& thing) {
    Json json;
    json["name"] = thing.name;
    json["screen"] = thing.in_memory ? "memory" : thing.top ? "top" : "bottom";
    if (thing.in_memory) {
        if (!thing.value_places.empty()) {
            json["memory"] = WriteValuePlaces(thing);
        }
        return json;
    }
    if (thing.is_pixel) {
        json["pixel"] = {thing.pixel_x, thing.pixel_y};
        json["color"] = {thing.color[0], thing.color[1], thing.color[2]};
        json["precision"] = thing.precision;
        return json;
    }
    for (const GameThing::Part& part : thing.parts) {
        Json entry;
        entry["piece"] = WritePiece(part.piece);
        entry["place"] = WriteBox(part.place);
        entry["from"] = {part.texture_x, part.texture_y};
        for (const unsigned char color : part.color) {
            entry["color"].push_back(int{color});
        }
        json["parts"].push_back(std::move(entry));
    }
    json["tapped"] = thing.tapped;
    for (const GameThing::Digit& digit : thing.digits) {
        json["digits"].push_back(Json::array({WritePiece(digit.piece), digit.value}));
    }
    if (!thing.digits.empty()) {
        json["number place"] = WriteBox(thing.number_place);
    }
    if (!thing.value_places.empty()) {
        json["memory"] = WriteValuePlaces(thing);
    }
    if (thing.bar_level > 0) {
        json["bar level"] = Tidy(thing.bar_level);
        if (thing.bar_full > 0) {
            json["bar full"] = std::round(double{thing.bar_full} * 1000) / 1000;
        }
    }
    json["picture"] = {thing.picture_width, thing.picture_height, ToBase64(thing.pixels)};
    return json;
}

/// Names that don't exist, and things that are only there if they are there.
void CheckNames(const Honeycomb& honeycomb) {
    std::set<std::string> names;
    const auto add = [&](const std::string& name) {
        if (!name.empty() && !names.insert(name).second) {
            throw Problem{"Two things are called \"" + name + "\"."};
        }
    };
    for (const Cell& cell : honeycomb.cells) {
        add(cell.name);
        for (const std::string* const image : {&cell.image, &cell.mask}) {
            if (!image->empty() && !honeycomb.images.contains(*image)) {
                throw Problem{"There's no image called \"" + *image + "\"."};
            }
        }
    }
    for (const Stack& stack : honeycomb.stacks) {
        add(stack.name);
    }
    for (const GameThing& thing : honeycomb.game_things) {
        add(thing.name);
    }

    const auto need = [&](const std::string& name, bool only_cells) {
        const auto thing = FindThing(honeycomb, name);
        if (!thing || (only_cells && thing->is_stack)) {
            throw Problem{"There's no cell called \"" + name + "\"."};
        }
        return *thing;
    };
    const auto check_hook = [&](const Hook& hook) {
        for (const Check& check : hook.checks) {
            const bool is_for_cells =
                check.kind >= CheckKind::IsPressed && check.kind <= CheckKind::IsOff;
            const GameThing* const thing = FindGameThing(honeycomb, check.thing);
            if (!thing) {
                need(check.thing, check.kind == CheckKind::IsOn || check.kind == CheckKind::IsOff);
            }
            if (thing ? is_for_cells : check.kind > CheckKind::IsOff) {
                throw Problem{"\"" + check.thing + "\" has a check that isn't possible."};
            }
        }
    };
    const auto check_roots = [&](const std::vector<Root>& roots, const auto& self) -> void {
        for (const Root& root : roots) {
            if (root.kind == RootKind::TurnOn || root.kind == RootKind::TurnOff) {
                need(root.cell, true);
            }
            for (const Step& step : root.macro) {
                self(step.roots, self);
            }
        }
    };
    for (const Cell& cell : honeycomb.cells) {
        check_hook(cell.hook);
        for (const Trigger& trigger : cell.triggers) {
            check_hook(trigger.hook);
        }
        for (const Hook& square : cell.squares) {
            check_hook(square);
        }
        if (!cell.asset.empty()) {
            const GameThing* const asset = FindGameThing(honeycomb, cell.asset);
            if (!asset || asset->parts.empty()) {
                throw Problem{"There's nothing to mirror called \"" + cell.asset + "\"."};
            }
        }
        for (const Interaction& interaction : cell.interactions) {
            check_roots(interaction.roots, check_roots);
        }
    }
    for (const Stack& stack : honeycomb.stacks) {
        check_hook(stack.hook);
    }

    enum class Mark : char { New, Open, Done };
    std::array marks{std::vector<Mark>(honeycomb.cells.size()),
                     std::vector<Mark>(honeycomb.stacks.size())};
    const auto visit = [&](Thing thing, const auto& self) -> void {
        Mark& mark = marks[thing.is_stack][thing.index];
        if (mark == Mark::Done) {
            return;
        }
        const Hook& hook =
            thing.is_stack ? honeycomb.stacks[thing.index].hook : honeycomb.cells[thing.index].hook;
        if (mark == Mark::Open) {
            throw Problem{"Some things in it are only there if they are there themselves."};
        }
        mark = Mark::Open;
        for (const Check& check : hook.checks) {
            const auto needed = FindThing(honeycomb, check.thing);
            if (needed &&
                (check.kind == CheckKind::IsThere || check.kind == CheckKind::IsNotThere)) {
                self(*needed, self);
            }
        }
        const auto outer =
            thing.is_stack ? honeycomb.stacks[thing.index].parent : StackOf(honeycomb, thing.index);
        if (outer) {
            self({true, *outer}, self);
        }
        mark = Mark::Done;
    };
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        visit({false, i}, visit);
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        visit({true, i}, visit);
    }
}

/// All that's part of a layout. The checks come later, once the game things are there.
void ReadLayout(const Json& json, Honeycomb& honeycomb) {
    const std::string orientation = GetText(Get(json, "orientation"), "orientation");
    if (orientation != "portrait" && orientation != "landscape") {
        throw Problem{"Honeybee doesn't know \"" + orientation + "\"."};
    }
    honeycomb.landscape = orientation == "landscape";

    const Json& size = Get(json, "size");
    if (!size.is_array() || size.size() != 2) {
        throw Problem{"\"size\" needs two numbers."};
    }
    honeycomb.width = GetNumber(size[0], "size", 100, 10000);
    honeycomb.height = GetNumber(size[1], "size", 100, 10000);

    const Json& screens = Get(json, "screens");
    if (screens.contains("top")) {
        honeycomb.top_screen = ReadPlace(screens["top"]);
    }
    if (screens.contains("bottom")) {
        honeycomb.bottom_screen = ReadPlace(screens["bottom"]);
    }
    if (!honeycomb.top_screen && !honeycomb.bottom_screen) {
        throw Problem{"It has no screen."};
    }
    honeycomb.menu = ReadPlace(Get(json, "menu"));
    if (json.contains("stats")) {
        honeycomb.stats = ReadPlace(json["stats"]);
    }

    ReadCells(Get(json, "cells"), std::nullopt, 0, honeycomb);
}

Honeycomb Read(const std::string& bytes) {
    // An archive has its images and fonts as files next to the honeycomb. Old honeycombs are only
    // its text, with them inside as Base64.
    std::map<std::string, std::string> files;
    if (IsArchive(bytes)) {
        std::string error;
        auto archive = ReadArchive(bytes, MaxFileSize, error);
        if (!archive) {
            throw Problem{error};
        }
        for (ArchiveFile& file : *archive) {
            files[file.name] = std::move(file.data);
        }
        if (!files.contains(ArchiveText)) {
            throw Problem{"This isn't a honeycomb."};
        }
    } else if (bytes.size() > MaxFileSize * 3 / 2) {
        throw Problem{"The file is too big."};
    }
    const bool archive = !files.empty();
    const Json json = Json::parse(archive ? files[ArchiveText] : bytes, nullptr, false);
    const auto file_data = [&](const Json& value, const char* what) {
        std::string text = GetText(value, what);
        if (!archive) {
            return text;
        }
        const auto file = files.find(text);
        if (file == files.end() || text == ArchiveText) {
            throw Problem{"\"" + text + "\" is missing from the archive."};
        }
        return ToBase64(file->second);
    };
    if (!json.is_object() || !json.contains("honeycomb")) {
        throw Problem{"This isn't a honeycomb."};
    }
    if (GetNumber(json["honeycomb"], "honeycomb", 1, 1000000) > Format) {
        throw Problem{"This was made with a newer version of Honeybee."};
    }

    Honeycomb honeycomb;
    honeycomb.name = GetText(Get(json, "name"), "name");
    if (json.contains("description")) {
        honeycomb.description =
            CutText(GetText(json["description"], "description"), MaxDescription);
    }
    if (json.contains("game")) {
        const std::string game = GetText(json["game"], "game");
        if (game.size() != 16 || game.find_first_not_of("0123456789ABCDEF") != std::string::npos) {
            throw Problem{"\"game\" isn't a title ID."};
        }
        honeycomb.game = std::stoull(game, nullptr, 16);
    }
    ReadLayout(json, honeycomb);

    if (json.contains("images")) {
        if (!json["images"].is_object()) {
            throw Problem{"\"images\" isn't a list of them."};
        }
        for (const auto& [name, data] : json["images"].items()) {
            honeycomb.images[name] = file_data(data, "images");
            if (const std::string problem =
                    ProblemWithImage(FromLooseBase64(honeycomb.images[name]));
                !problem.empty()) {
                throw Problem{"The image \"" + name + "\" " + problem};
            }
        }
    }
    if (json.contains("fonts")) {
        if (!json["fonts"].is_object()) {
            throw Problem{"\"fonts\" isn't a list of them."};
        }
        for (const auto& [name, data] : json["fonts"].items()) {
            honeycomb.fonts[name] = file_data(data, "fonts");
            if (const std::string problem = ProblemWithFont(FromLooseBase64(honeycomb.fonts[name]));
                !problem.empty()) {
                throw Problem{"The font \"" + name + "\" " + problem};
            }
        }
    }
    if (json.contains("game things")) {
        const Json& things = json["game things"];
        if (!things.is_array() || things.size() > MaxGameThings) {
            throw Problem{"\"game things\" isn't a list, or it's too long."};
        }
        for (const Json& thing : things) {
            honeycomb.game_things.push_back(ReadGameThing(thing));
        }
    }
    CheckNames(honeycomb);

    if (json.contains("other layouts")) {
        const Json& layouts = json["other layouts"];
        if (!layouts.is_array() || layouts.size() >= NumArrangements) {
            throw Problem{"\"other layouts\" isn't a list, or it's too long."};
        }
        for (const Json& entry : layouts) {
            Honeycomb other;
            ReadLayout(entry, other);
            // It shares those.
            other.images.swap(honeycomb.images);
            other.game_things.swap(honeycomb.game_things);
            CheckNames(other);
            other.images.swap(honeycomb.images);
            other.game_things.swap(honeycomb.game_things);
            const Arrangement arrangement = ArrangementOf(other);
            if (arrangement == ArrangementOf(honeycomb) ||
                !honeycomb.layouts.emplace(arrangement, LayoutOf(other)).second) {
                throw Problem{"Two layouts show the screens the same way."};
            }
        }
    }
    if (json.contains("controller")) {
        if (!json["controller"].is_boolean()) {
            throw Problem{"\"controller\" isn't true or false."};
        }
        honeycomb.controller = json["controller"].get<bool>();
    }
    if (json.contains("other set")) {
        const Json& layouts = json["other set"];
        if (!layouts.is_array() || layouts.size() > NumArrangements) {
            throw Problem{"\"other set\" isn't a list, or it's too long."};
        }
        std::set<Arrangement> seen;
        for (const Json& entry : layouts) {
            Honeycomb other;
            ReadLayout(entry, other);
            other.images.swap(honeycomb.images);
            other.game_things.swap(honeycomb.game_things);
            CheckNames(other);
            other.images.swap(honeycomb.images);
            other.game_things.swap(honeycomb.game_things);
            if (!seen.insert(ArrangementOf(other)).second) {
                throw Problem{"Two layouts show the screens the same way."};
            }
            honeycomb.other_set.push_back(LayoutOf(other));
        }
    }
    return honeycomb;
}

bool Overlap(const Rect& a, const Rect& b) {
    return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height &&
           b.y < a.y + a.height;
}

} // Anonymous namespace

namespace {

float ToLinear(unsigned char value) {
    const float v = value / 255.0f;
    return v <= 0.04045f ? v / 12.92f : std::pow((v + 0.055f) / 1.055f, 2.4f);
}

unsigned char FromLinear(float value) {
    const float v =
        value <= 0.0031308f ? 12.92f * value : 1.055f * std::pow(value, 1 / 2.4f) - 0.055f;
    return static_cast<unsigned char>(std::lround(std::clamp(v, 0.0f, 1.0f) * 255));
}

} // Anonymous namespace

Lab ToLab(const Color& color) {
    const float r = ToLinear(color[0]);
    const float g = ToLinear(color[1]);
    const float b = ToLinear(color[2]);
    const float l = std::cbrt(0.4122214708f * r + 0.5363325363f * g + 0.0514459929f * b);
    const float m = std::cbrt(0.2119034982f * r + 0.6806995451f * g + 0.1073969566f * b);
    const float s = std::cbrt(0.0883024619f * r + 0.2817188376f * g + 0.6299787005f * b);
    return {0.2104542553f * l + 0.7936177850f * m - 0.0040720468f * s,
            1.9779984951f * l - 2.4285922050f * m + 0.4505937099f * s,
            0.0259040371f * l + 0.7827717662f * m - 0.8086757660f * s};
}

Color FromLab(const Lab& lab) {
    const auto cube = [](float v) { return v * v * v; };
    const float l = cube(lab[0] + 0.3963377774f * lab[1] + 0.2158037573f * lab[2]);
    const float m = cube(lab[0] - 0.1055613458f * lab[1] - 0.0638541728f * lab[2]);
    const float s = cube(lab[0] - 0.0894841775f * lab[1] - 1.2914855480f * lab[2]);
    return {FromLinear(4.0767416621f * l - 3.3077115913f * m + 0.2309699292f * s),
            FromLinear(-1.2684380046f * l + 2.6097574011f * m - 0.3413193965f * s),
            FromLinear(-0.0041960863f * l - 0.7034186147f * m + 1.7076147010f * s)};
}

float ReachOf(int precision) {
    // At 90% that's about what a fade does in its first moments, at 50% a lot.
    return (100 - std::clamp(precision, MinPrecision, 100)) / 100.0f * 0.5f;
}

bool IsColorClose(const Color& color, const Color& target, int precision) {
    if (color == target) {
        return true;
    }
    const Lab a = ToLab(color);
    const Lab b = ToLab(target);
    const float distance = std::hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
    return distance <= ReachOf(precision) + 1e-4f;
}

Arrangement ArrangementOf(const Honeycomb& honeycomb) {
    if (!honeycomb.landscape) {
        return Arrangement::Portrait;
    }
    if (!honeycomb.top_screen || !honeycomb.bottom_screen) {
        return Arrangement::OneScreen;
    }
    const Rect& top = honeycomb.top_screen->rect;
    const Rect& bottom = honeycomb.bottom_screen->rect;
    return top.y + top.height <= bottom.y + 1 ? Arrangement::Stacked : Arrangement::SideBySide;
}

Arrangement ArrangementOf(const Layout& layout) {
    Honeycomb shown;
    Show(shown, layout);
    return ArrangementOf(shown);
}

std::vector<const Layout*> HiddenLayouts(const Honeycomb& honeycomb) {
    std::vector<const Layout*> hidden;
    for (const auto& [arrangement, layout] : honeycomb.layouts) {
        hidden.push_back(&layout);
    }
    for (const Layout& layout : honeycomb.other_set) {
        hidden.push_back(&layout);
    }
    return hidden;
}

Layout EmptyLayout(const Honeycomb& model) {
    Layout layout = LayoutOf(model);
    layout.cells.clear();
    layout.stacks.clear();
    return layout;
}

void UseControllerLayouts(Honeycomb& honeycomb, bool controller, const Honeycomb& model) {
    if (honeycomb.controller == controller) {
        return;
    }
    std::vector<Layout> left{LayoutOf(honeycomb)};
    for (auto& [arrangement, layout] : honeycomb.layouts) {
        left.push_back(std::move(layout));
    }
    honeycomb.layouts.clear();
    std::vector<Layout> next = std::move(honeycomb.other_set);
    if (next.empty()) {
        Show(honeycomb, controller ? EmptyLayout(model) : LayoutOf(model));
    } else {
        Show(honeycomb, std::move(next.front()));
        for (std::size_t i = 1; i < next.size(); ++i) {
            const Arrangement arrangement = ArrangementOf(next[i]);
            honeycomb.layouts.emplace(arrangement, std::move(next[i]));
        }
    }
    honeycomb.other_set = std::move(left);
    honeycomb.controller = controller;
}

void Arrange(Honeycomb& honeycomb, const Honeycomb& model) {
    const bool resized = honeycomb.width != model.width || honeycomb.height != model.height;
    const float scale_x = honeycomb.width > 0 ? model.width / honeycomb.width : 1;
    const float scale_y = honeycomb.height > 0 ? model.height / honeycomb.height : 1;
    const auto move = [&](Place& place) {
        if (!resized) {
            return;
        }
        Rect& rect = place.rect;
        rect.width = std::min(rect.width, model.width);
        rect.height = std::min(rect.height, model.height);
        const float center_x = (rect.x + rect.width / 2) * scale_x;
        const float center_y = (rect.y + rect.height / 2) * scale_y;
        rect.x = std::clamp(center_x - rect.width / 2, 0.0f, model.width - rect.width);
        rect.y = std::clamp(center_y - rect.height / 2, 0.0f, model.height - rect.height);
    };
    for (Cell& cell : honeycomb.cells) {
        move(cell.place);
    }
    for (Stack& stack : honeycomb.stacks) {
        if (stack.place) {
            move(*stack.place);
        }
    }
    const auto on_screen = [&](const Place& place) {
        return (model.top_screen && Overlap(place.rect, model.top_screen->rect)) ||
               (model.bottom_screen && Overlap(place.rect, model.bottom_screen->rect));
    };
    move(honeycomb.menu);
    if (on_screen(honeycomb.menu)) {
        honeycomb.menu = model.menu;
    }
    if (honeycomb.stats) {
        move(*honeycomb.stats);
        if (on_screen(*honeycomb.stats) && model.stats) {
            honeycomb.stats = model.stats;
        }
    }
    honeycomb.landscape = model.landscape;
    honeycomb.width = model.width;
    honeycomb.height = model.height;
    honeycomb.top_screen = model.top_screen;
    honeycomb.bottom_screen = model.bottom_screen;
}

Layout LayoutOf(const Honeycomb& honeycomb) {
    return {honeycomb.landscape,  honeycomb.width,         honeycomb.height,
            honeycomb.top_screen, honeycomb.bottom_screen, honeycomb.menu,
            honeycomb.stats,      honeycomb.cells,         honeycomb.stacks};
}

void Show(Honeycomb& honeycomb, Layout layout) {
    honeycomb.landscape = layout.landscape;
    honeycomb.width = layout.width;
    honeycomb.height = layout.height;
    honeycomb.top_screen = std::move(layout.top_screen);
    honeycomb.bottom_screen = std::move(layout.bottom_screen);
    honeycomb.menu = std::move(layout.menu);
    honeycomb.stats = std::move(layout.stats);
    honeycomb.cells = std::move(layout.cells);
    honeycomb.stacks = std::move(layout.stacks);
}

void SwitchLayout(Honeycomb& honeycomb, const Honeycomb& model, bool import) {
    const Arrangement from = ArrangementOf(honeycomb);
    const Arrangement to = ArrangementOf(model);
    if (from == to) {
        return;
    }
    Layout left = LayoutOf(honeycomb);
    if (const auto it = honeycomb.layouts.find(to); it != honeycomb.layouts.end()) {
        Show(honeycomb, std::move(it->second));
        honeycomb.layouts.erase(it);
    } else if (import) {
        Arrange(honeycomb, model);
    } else {
        Show(honeycomb, honeycomb.controller ? EmptyLayout(model) : LayoutOf(model));
    }
    honeycomb.layouts.insert_or_assign(from, std::move(left));
}

bool HasOwnCells(const Honeycomb& honeycomb, const Honeycomb& model) {
    // What a cell is, without where it is
    const auto key = [](const Cell& cell) {
        std::string text = std::to_string(static_cast<int>(cell.type)) + '|' + cell.text + '|' +
                           cell.image + '|' + cell.mask + '|' + (cell.invisible ? "i" : "") +
                           (cell.no_background ? "n" : "") + '|' + cell.font + '|' +
                           std::to_string(cell.hook.checks.size()) + '|' +
                           std::to_string(cell.triggers.size());
        for (const Interaction& interaction : cell.interactions) {
            text += '|' + std::to_string(static_cast<int>(interaction.kind)) + ':' +
                    Describe(interaction.roots);
        }
        return text;
    };
    std::multiset<std::string> theirs;
    for (const Cell& cell : model.cells) {
        theirs.insert(key(cell));
    }
    for (const Cell& cell : honeycomb.cells) {
        const auto it = theirs.find(key(cell));
        if (it == theirs.end()) {
            return true;
        }
        theirs.erase(it);
    }
    return honeycomb.stacks.size() > model.stacks.size();
}

namespace {

float Snap(float value, float grid) {
    return std::round(value / grid) * grid;
}

} // Anonymous namespace

Rect ResizeSection(const Rect& section, unsigned edges, float dx, float dy, float grid) {
    float left = section.x;
    float right = section.x + section.width;
    float top = section.y;
    float bottom = section.y + section.height;
    const float smallest = std::max(SmallestSection, grid);
    if (edges & LeftEdge) {
        left = std::clamp(Snap(left + dx, grid), 0.0f, std::max(right - smallest, 0.0f));
    }
    if (edges & RightEdge) {
        right = std::clamp(Snap(right + dx, grid), std::min(left + smallest, BottomScreenWidth),
                           BottomScreenWidth);
    }
    if (edges & TopEdge) {
        top = std::clamp(Snap(top + dy, grid), 0.0f, std::max(bottom - smallest, 0.0f));
    }
    if (edges & BottomEdge) {
        bottom = std::clamp(Snap(bottom + dy, grid), std::min(top + smallest, ScreenHeight),
                            ScreenHeight);
    }
    return {left, top, right - left, bottom - top};
}

Rect MoveSection(const Rect& section, float dx, float dy, float grid) {
    return {std::clamp(Snap(section.x + dx, grid), 0.0f, BottomScreenWidth - section.width),
            std::clamp(Snap(section.y + dy, grid), 0.0f, ScreenHeight - section.height),
            section.width, section.height};
}

std::optional<Rect> DrawSection(float x0, float y0, float x1, float y1, float grid) {
    const auto x = [grid](float value) {
        return std::clamp(Snap(value, grid), 0.0f, BottomScreenWidth);
    };
    const auto y = [grid](float value) {
        return std::clamp(Snap(value, grid), 0.0f, ScreenHeight);
    };
    const Rect section{std::min(x(x0), x(x1)), std::min(y(y0), y(y1)), std::abs(x(x1) - x(x0)),
                       std::abs(y(y1) - y(y0))};
    if (section.width < SmallestSection || section.height < SmallestSection) {
        return std::nullopt;
    }
    return section;
}

std::vector<Rect> CutOut(const Rect& rect, const std::vector<Rect>& holes) {
    std::vector<Rect> pieces{rect};
    for (const Rect& hole : holes) {
        std::vector<Rect> left;
        for (const Rect& piece : pieces) {
            const auto add = [&left](float x, float y, float right, float bottom) {
                if (right > x && bottom > y) {
                    left.push_back({x, y, right - x, bottom - y});
                }
            };
            const float right = piece.x + piece.width;
            const float bottom = piece.y + piece.height;
            const float hole_left = std::clamp(hole.x, piece.x, right);
            const float hole_top = std::clamp(hole.y, piece.y, bottom);
            const float hole_right = std::clamp(hole.x + hole.width, piece.x, right);
            const float hole_bottom = std::clamp(hole.y + hole.height, piece.y, bottom);
            add(piece.x, piece.y, right, hole_top);
            add(piece.x, hole_top, hole_left, hole_bottom);
            add(hole_right, hole_top, right, hole_bottom);
            add(piece.x, hole_bottom, right, bottom);
        }
        pieces = std::move(left);
    }
    return pieces;
}

bool KeepsDrag(CellType type) {
    return HasTapAndHold(type) || type == CellType::SmartJoystick || type == CellType::Stick;
}

bool IsRegion(const Cell& cell) {
    switch (cell.type) {
    case CellType::Stick:
    case CellType::SmartJoystick:
    case CellType::TrackpadJoystick:
    case CellType::TouchRegion:
    case CellType::Gestures:
    case CellType::TouchMenu:
        return true;
    case CellType::Mirror: // As a piece of the touch screen
        return !cell.interactions.empty() && cell.interactions[0].kind == InteractionKind::Drag;
    default:
        return false;
    }
}

namespace {

u32 Big32(std::string_view bytes, std::size_t at) {
    u32 value = 0;
    for (std::size_t i = 0; i < 4; ++i) {
        value = value << 8 | static_cast<unsigned char>(bytes[at + i]);
    }
    return value;
}

u32 Big16(std::string_view bytes, std::size_t at) {
    return static_cast<u32>(static_cast<unsigned char>(bytes[at]) << 8 |
                            static_cast<unsigned char>(bytes[at + 1]));
}

constexpr u32 Tag(const char (&text)[5]) {
    return static_cast<u32>(static_cast<unsigned char>(text[0])) << 24 |
           static_cast<u32>(static_cast<unsigned char>(text[1])) << 16 |
           static_cast<u32>(static_cast<unsigned char>(text[2])) << 8 |
           static_cast<unsigned char>(text[3]);
}

/// A TrueType or OpenType font at `at`: its tables have to be inside the file.
bool IsSoundFont(std::string_view bytes, std::size_t at) {
    if (at + 12 > bytes.size()) {
        return false;
    }
    const std::size_t tables = Big16(bytes, at + 4);
    if (tables == 0 || tables > 256 || at + 12 + tables * 16 > bytes.size()) {
        return false;
    }
    for (std::size_t i = 0; i < tables; ++i) {
        const std::size_t record = at + 12 + i * 16;
        const u64 offset = Big32(bytes, record + 8);
        const u64 length = Big32(bytes, record + 12);
        if (offset + length > bytes.size()) {
            return false;
        }
    }
    return true;
}

} // Anonymous namespace

std::string ProblemWithImage(std::string_view bytes) {
    if (bytes.substr(0, 8) != std::string_view{"\x89PNG\r\n\x1a\n", 8}) {
        return "isn't a PNG.";
    }
    // Chunks of a length, a type, the data and a checksum, from the size to the end. Nothing may
    // come after the end.
    std::size_t at = 8;
    bool first = true;
    bool pixels = false;
    while (at + 12 <= bytes.size()) {
        const std::size_t length = Big32(bytes, at);
        const std::string_view type = bytes.substr(at + 4, 4);
        if (length > bytes.size() - at - 12 ||
            !std::ranges::all_of(type, [](char c) { return std::isalpha(c & 0xff) != 0; })) {
            break;
        }
        const std::string_view checked = bytes.substr(at + 4, 4 + length);
        if (lodepng_crc32(reinterpret_cast<const unsigned char*>(checked.data()), checked.size()) !=
            Big32(bytes, at + 8 + length)) {
            break;
        }
        if (first) {
            if (type != "IHDR" || length != 13) {
                break;
            }
            const u32 width = Big32(bytes, at + 8);
            const u32 height = Big32(bytes, at + 12);
            if (width == 0 || height == 0) {
                break;
            }
            if (width > MaxImageSide || height > MaxImageSide) {
                return "is too big.";
            }
            first = false;
        }
        pixels |= type == "IDAT";
        at += 12 + length;
        if (type == "IEND") {
            if (at == bytes.size() && pixels) {
                return {};
            }
            break;
        }
    }
    return "is broken.";
}

std::string ProblemWithFont(std::string_view bytes) {
    if (bytes.size() < 12) {
        return "isn't a font.";
    }
    const u32 tag = Big32(bytes, 0);
    if (tag == 0x00010000 || tag == Tag("true") || tag == Tag("OTTO")) {
        return IsSoundFont(bytes, 0) ? std::string{} : "is broken.";
    }
    if (tag == Tag("ttcf")) {
        const std::size_t count = Big32(bytes, 8);
        if (count == 0 || count > 256 || 12 + count * 4 > bytes.size()) {
            return "is broken.";
        }
        for (std::size_t i = 0; i < count; ++i) {
            if (!IsSoundFont(bytes, Big32(bytes, 12 + i * 4))) {
                return "is broken.";
            }
        }
        return {};
    }
    if (tag == Tag("wOFF") || tag == Tag("wOF2")) {
        const std::size_t tables = Big16(bytes, 12);
        return Big32(bytes, 8) == bytes.size() && tables > 0 && tables <= 256 ? std::string{}
                                                                              : "is broken.";
    }
    return "isn't a font.";
}

std::optional<Honeycomb> ReadHoneycomb(const std::string& text, std::string& error) {
    try {
        return Read(text);
    } catch (const std::exception& e) {
        error = e.what();
        return std::nullopt;
    }
}

namespace {

void WriteLayout(Json& json, const Honeycomb& honeycomb) {
    json["orientation"] = honeycomb.landscape ? "landscape" : "portrait";
    json["size"] = {Tidy(honeycomb.width), Tidy(honeycomb.height)};
    if (honeycomb.top_screen) {
        json["screens"]["top"] = WritePlace(*honeycomb.top_screen);
    }
    if (honeycomb.bottom_screen) {
        json["screens"]["bottom"] = WritePlace(*honeycomb.bottom_screen);
    }
    json["menu"] = WritePlace(honeycomb.menu);
    if (honeycomb.stats) {
        json["stats"] = WritePlace(*honeycomb.stats);
    }
    json["cells"] = WriteCells(honeycomb, std::nullopt, 0, honeycomb.cells.size());
}

} // Anonymous namespace

float MirrorEdge(float x, float y, float width, float height, float radius, float fade,
                 bool round) {
    const float half_width = width / 2;
    const float half_height = height / 2;
    const float px = x - half_width;
    const float py = y - half_height;
    const float shorter = std::min(half_width, half_height);
    radius = std::clamp(radius, 0.0f, shorter);
    float distance; // From the edge, below 0 inside
    if (round) {
        const float nx = px / std::max(half_width, 1e-4f);
        const float ny = py / std::max(half_height, 1e-4f);
        distance = (std::sqrt(nx * nx + ny * ny) - 1) * shorter;
    } else {
        const float qx = std::abs(px) - half_width + radius;
        const float qy = std::abs(py) - half_height + radius;
        const float outside = std::hypot(std::max(qx, 0.0f), std::max(qy, 0.0f));
        distance = outside + std::min(std::max(qx, qy), 0.0f) - radius;
    }
    const float edge = std::clamp(0.5f - distance, 0.0f, 1.0f);
    float soft = 1;
    if (radius > 0) {
        const float t = std::clamp(-distance / radius, 0.0f, 1.0f);
        soft = t * t * (3 - 2 * t);
    }
    return edge * (1 + (soft - 1) * std::clamp(fade, 0.0f, 1.0f));
}

std::string CutText(const std::string& text, std::size_t count) {
    std::size_t at = 0;
    for (std::size_t characters = 0; at < text.size() && characters < count; ++characters) {
        // Past the bytes that continue this character
        ++at;
        while (at < text.size() && (static_cast<unsigned char>(text[at]) & 0xC0) == 0x80) {
            ++at;
        }
    }
    return text.substr(0, at);
}

std::string WriteHoneycomb(const Honeycomb& honeycomb) {
    Json json;
    const bool has_game_things = std::ranges::any_of(
        honeycomb.game_things, [&](const GameThing& thing) { return IsUsed(honeycomb, thing); });
    const auto has_new_cells = [](const std::vector<Cell>& cells) {
        return std::ranges::any_of(cells, [](const Cell& cell) {
            return cell.type == CellType::AssetMirror || cell.type == CellType::TouchMenu;
        });
    };
    const bool is_new =
        has_new_cells(honeycomb.cells) ||
        std::ranges::any_of(HiddenLayouts(honeycomb), [&](const Layout* layout) {
            return has_new_cells(layout->cells);
        });
    json["honeycomb"] = is_new            ? Format
                        : has_game_things ? FormatWithoutNewCells
                                          : FormatWithoutGameThings;
    json["name"] = honeycomb.name;
    if (!honeycomb.description.empty()) {
        json["description"] = honeycomb.description;
    }
    if (honeycomb.game != 0) {
        std::array<char, 17> game{};
        std::snprintf(game.data(), game.size(), "%016llX",
                      static_cast<unsigned long long>(honeycomb.game));
        json["game"] = game.data();
    }
    WriteLayout(json, honeycomb);
    for (const auto& [arrangement, layout] : honeycomb.layouts) {
        Honeycomb other;
        Show(other, layout);
        Json entry;
        WriteLayout(entry, other);
        json["other layouts"].push_back(std::move(entry));
    }
    if (honeycomb.controller) {
        json["controller"] = true;
    }
    for (const Layout& layout : honeycomb.other_set) {
        Honeycomb other;
        Show(other, layout);
        Json entry;
        WriteLayout(entry, other);
        json["other set"].push_back(std::move(entry));
    }
    std::vector<ArchiveFile> files(1);
    for (const auto& [name, data] : honeycomb.images) {
        const auto uses_it = [&name](const std::vector<Cell>& cells) {
            return std::ranges::any_of(cells, [&name](const Cell& cell) {
                return cell.image == name || cell.mask == name;
            });
        };
        if (uses_it(honeycomb.cells) ||
            std::ranges::any_of(HiddenLayouts(honeycomb),
                                [&](const Layout* layout) { return uses_it(layout->cells); })) {
            // Only sound PNGs are read, so they're packed already.
            const std::string path = "images/" + std::to_string(files.size()) + ".png";
            json["images"][name] = path;
            files.push_back({path, FromLooseBase64(data), false});
        }
    }
    for (const auto& [name, data] : honeycomb.fonts) {
        const auto uses_it = [&name](const std::vector<Cell>& cells) {
            return std::ranges::find(cells, name, &Cell::font) != cells.end();
        };
        if (uses_it(honeycomb.cells) ||
            std::ranges::any_of(HiddenLayouts(honeycomb),
                                [&](const Layout* layout) { return uses_it(layout->cells); })) {
            const std::string path = "fonts/" + std::to_string(files.size());
            json["fonts"][name] = path;
            files.push_back({path, FromLooseBase64(data)});
        }
    }
    for (const GameThing& thing : honeycomb.game_things) {
        if (IsUsed(honeycomb, thing)) {
            json["game things"].push_back(WriteGameThing(thing));
        }
    }
    // Broken characters in a name shouldn't make it impossible to save.
    files[0] = {std::string{ArchiveText},
                json.dump(2, ' ', false, Json::error_handler_t::replace) + "\n"};
    return WriteArchive(files);
}

const std::vector<std::pair<std::string, Button>>& GetButtonNames() {
    static const auto names = [] {
        std::vector<std::pair<std::string, Button>> list;
        for (const auto& [name, button] : Buttons) {
            list.emplace_back(name, button);
        }
        return list;
    }();
    return names;
}

std::string Describe(const std::vector<Root>& roots) {
    std::string text;
    for (const Root& root : roots) {
        text += text.empty() ? "" : " + ";
        switch (root.kind) {
        case RootKind::Button:
            text += NameOf(Buttons, root.button);
            break;
        case RootKind::DPad:
            text += "D-pad";
            break;
        case RootKind::CirclePad:
            text += "Circle Pad";
            break;
        case RootKind::CStick:
            text += "C-Stick";
            break;
        case RootKind::Touch:
            text += "Touchscreen";
            break;
        case RootKind::Shown:
            text += "what it shows";
            break;
        case RootKind::Itself:
            text += "only for other cells";
            break;
        case RootKind::TurnOn:
            text += "turns on " + root.cell;
            break;
        case RootKind::TurnOff:
            text += "turns off " + root.cell;
            break;
        case RootKind::Macro:
            text += "a macro";
            break;
        }
    }
    return text;
}

const char* NameOf(CellType type) {
    switch (type) {
    case CellType::Button:
        return "Button";
    case CellType::DPad:
        return "D-Pad";
    case CellType::Stick:
        return "Stick";
    case CellType::SmartJoystick:
        return "Smart Joystick";
    case CellType::TrackpadJoystick:
        return "Trackpad Joystick";
    case CellType::TouchRegion:
        return "Touch Region";
    case CellType::Mirror:
        return "Mirror";
    case CellType::Gestures:
        return "Gestures";
    case CellType::Image:
        return "Image";
    case CellType::Text:
        return "Text";
    case CellType::AssetMirror:
        return "Asset Mirror";
    case CellType::TouchMenu:
        return "Touch Menu";
    }
    return "";
}

void SetGrid(Cell& cell, int columns, int rows) {
    columns = std::clamp(columns, 1, MaxSquares);
    rows = std::clamp(rows, 1, MaxSquares);
    std::vector<Hook> squares(static_cast<std::size_t>(columns * rows));
    for (int row = 0; row < std::min(rows, cell.rows); ++row) {
        for (int column = 0; column < std::min(columns, cell.columns); ++column) {
            const auto from = static_cast<std::size_t>(row * cell.columns + column);
            if (from < cell.squares.size()) {
                squares[static_cast<std::size_t>(row * columns + column)] =
                    std::move(cell.squares[from]);
            }
        }
    }
    cell.columns = columns;
    cell.rows = rows;
    cell.squares = std::move(squares);
}

void RemoveCheck(Hook& hook, std::size_t check) {
    if (check >= hook.checks.size()) {
        return;
    }
    if (check + 1 < hook.checks.size()) {
        hook.checks[check + 1].or_before =
            hook.checks[check + 1].or_before && hook.checks[check].or_before;
    }
    hook.checks.erase(hook.checks.begin() + static_cast<std::ptrdiff_t>(check));
}

std::optional<Thing> FindThing(const Honeycomb& honeycomb, const std::string& name) {
    if (name.empty()) {
        return std::nullopt;
    }
    if (const auto it = std::ranges::find(honeycomb.cells, name, &Cell::name);
        it != honeycomb.cells.end()) {
        return Thing{false, static_cast<std::size_t>(it - honeycomb.cells.begin())};
    }
    if (const auto it = std::ranges::find(honeycomb.stacks, name, &Stack::name);
        it != honeycomb.stacks.end()) {
        return Thing{true, static_cast<std::size_t>(it - honeycomb.stacks.begin())};
    }
    return std::nullopt;
}

const GameThing* FindGameThing(const Honeycomb& honeycomb, const std::string& name) {
    const auto it = std::ranges::find(honeycomb.game_things, name, &GameThing::name);
    return it == honeycomb.game_things.end() ? nullptr : &*it;
}

namespace {

bool Uses(const std::vector<Cell>& cells, const std::vector<Stack>& stacks,
          const GameThing& thing) {
    const auto uses_it = [&](const Hook& hook) {
        return std::ranges::find(hook.checks, thing.name, &Check::thing) != hook.checks.end();
    };
    if (!thing.name.empty() &&
        (std::ranges::find(cells, thing.name, &Cell::name) != cells.end() ||
         std::ranges::find(stacks, thing.name, &Stack::name) != stacks.end())) {
        return false; // That goes first. It only happens if something got its old name back.
    }
    return std::ranges::any_of(cells,
                               [&](const Cell& cell) {
                                   return cell.asset == thing.name || uses_it(cell.hook) ||
                                          std::ranges::any_of(cell.squares, uses_it) ||
                                          std::ranges::any_of(cell.triggers, uses_it,
                                                              &Trigger::hook);
                               }) ||
           std::ranges::any_of(stacks, uses_it, &Stack::hook);
}

} // Anonymous namespace

bool IsUsed(const Honeycomb& honeycomb, const GameThing& thing) {
    return IsUsedHere(honeycomb, thing) ||
           std::ranges::any_of(HiddenLayouts(honeycomb), [&](const Layout* layout) {
               return Uses(layout->cells, layout->stacks, thing);
           });
}

bool IsUsedHere(const Honeycomb& honeycomb, const GameThing& thing) {
    return Uses(honeycomb.cells, honeycomb.stacks, thing);
}

std::optional<Rect> FindAsset(const Honeycomb& honeycomb, const Cell& cell,
                              const std::vector<GameReading>& readings) {
    const GameThing* const thing =
        cell.asset.empty() ? nullptr : FindGameThing(honeycomb, cell.asset);
    if (!thing) {
        return std::nullopt;
    }
    const auto index = static_cast<std::size_t>(thing - honeycomb.game_things.data());
    if (index >= readings.size() || !readings[index].place) {
        return std::nullopt;
    }
    // It can hang over the edge of its screen.
    const Rect& place = *readings[index].place;
    const float left = std::max(place.x, 0.0f);
    const float top = std::max(place.y, 0.0f);
    const float right =
        std::min(place.x + place.width, thing->top ? TopScreenWidth : BottomScreenWidth);
    const float bottom = std::min(place.y + place.height, ScreenHeight);
    if (right - left < 1 || bottom - top < 1) {
        return std::nullopt;
    }
    return Rect{left, top, right - left, bottom - top};
}

Rect FitInside(const Rect& rect, float width, float height) {
    if (width <= 0 || height <= 0) {
        return rect;
    }
    const float size = std::min(rect.width / width, rect.height / height);
    return {rect.x + (rect.width - width * size) / 2, rect.y + (rect.height - height * size) / 2,
            width * size, height * size};
}

std::optional<std::size_t> StackOf(const Honeycomb& honeycomb, std::size_t cell) {
    std::optional<std::size_t> result;
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        if (cell >= honeycomb.stacks[i].begin && cell < honeycomb.stacks[i].end) {
            result = i; // Those inside of others come after them.
        }
    }
    return result;
}

bool DependsOn(const Honeycomb& honeycomb, Thing thing, Thing other) {
    std::array seen{std::vector<bool>(honeycomb.cells.size()),
                    std::vector<bool>(honeycomb.stacks.size())};
    const auto search = [&](Thing at, const auto& self) -> bool {
        if (at == other) {
            return true;
        }
        if (seen[at.is_stack][at.index]) {
            return false;
        }
        seen[at.is_stack][at.index] = true;
        const auto outer =
            at.is_stack ? honeycomb.stacks[at.index].parent : StackOf(honeycomb, at.index);
        if (outer && self(Thing{true, *outer}, self)) {
            return true;
        }
        const Hook& hook =
            at.is_stack ? honeycomb.stacks[at.index].hook : honeycomb.cells[at.index].hook;
        return std::ranges::any_of(hook.checks, [&](const Check& check) {
            if (check.kind != CheckKind::IsThere && check.kind != CheckKind::IsNotThere) {
                return false;
            }
            const auto next = FindThing(honeycomb, check.thing);
            return next && self(*next, self);
        });
    };
    return search(thing, search);
}

float OpacityOf(const Honeycomb& honeycomb, std::size_t cell) {
    float opacity = honeycomb.cells[cell].place.opacity;
    for (const Stack& stack : honeycomb.stacks) {
        opacity *= cell >= stack.begin && cell < stack.end ? stack.opacity : 1;
    }
    return opacity;
}

Sheet::Sheet(const Honeycomb& honeycomb, const Rect& area_) : area{area_} {
    scale = std::min(area.width / honeycomb.width, area.height / honeycomb.height);
    spare_width = area.width - honeycomb.width * scale;
    spare_height = area.height - honeycomb.height * scale;
}

Rect Sheet::Fit(const Place& place) const {
    const auto shift = [](Align align, float spare) {
        return align == Align::Start ? 0.0f : align == Align::Middle ? spare / 2 : spare;
    };
    return {area.x + place.rect.x * scale + shift(place.horizontal, spare_width),
            area.y + place.rect.y * scale + shift(place.vertical, spare_height),
            place.rect.width * scale, place.rect.height * scale};
}

Rect Sheet::ToSheet(const Rect& rect, Align horizontal, Align vertical) const {
    Place origin;
    origin.horizontal = horizontal;
    origin.vertical = vertical;
    const Rect zero = Fit(origin);
    return {(rect.x - zero.x) / scale, (rect.y - zero.y) / scale, rect.width / scale,
            rect.height / scale};
}

Surface PlaceScreens(const Honeycomb& honeycomb, const Sheet& sheet, float density,
                     const std::function<bool(std::size_t cell)>& is_shown,
                     const std::vector<GameReading>& readings, bool whole_area) {
    /// Whole pixels: left, top, right, bottom
    using Edges = std::array<long, 4>;
    const auto to_pixels = [&](const Rect& rect) {
        const auto pixel = [density](float position) { return std::lround(position * density); };
        return Edges{pixel(rect.x), pixel(rect.y), pixel(rect.x + rect.width),
                     pixel(rect.y + rect.height)};
    };

    const auto find = [&](const Place& place) { return to_pixels(sheet.Fit(place)); };

    std::optional<Edges> all;
    const auto include = [&all](const Edges& edges) {
        if (!all) {
            all = edges;
        }
        for (const std::size_t i : {0, 1}) {
            (*all)[i] = std::min((*all)[i], edges[i]);
            (*all)[i + 2] = std::max((*all)[i + 2], edges[i + 2]);
        }
    };
    if (whole_area) {
        include(to_pixels(sheet.GetArea()));
    }
    for (const auto& place : {honeycomb.top_screen, honeycomb.bottom_screen}) {
        if (place) {
            include(find(*place));
        }
    }
    for (const Cell& cell : honeycomb.cells) {
        if (IsMirror(cell.type)) {
            include(find(cell.place));
        }
    }
    if (!all) {
        return {};
    }

    const auto box_of = [&](const Rect& rect) {
        const Edges edges = to_pixels(rect);
        return Screens::Box{static_cast<unsigned>(edges[0] - (*all)[0]),
                            static_cast<unsigned>(edges[1] - (*all)[1]),
                            static_cast<unsigned>(std::max(edges[2] - edges[0], 1L)),
                            static_cast<unsigned>(std::max(edges[3] - edges[1], 1L))};
    };
    const auto box = [&](const Place& place) { return box_of(sheet.Fit(place)); };
    Surface surface;
    surface.rect = {static_cast<float>((*all)[0]) / density,
                    static_cast<float>((*all)[1]) / density,
                    static_cast<float>((*all)[2] - (*all)[0]) / density,
                    static_cast<float>((*all)[3] - (*all)[1]) / density};
    Screens& screens = surface.screens;
    screens.width = static_cast<unsigned>(std::max((*all)[2] - (*all)[0], 1L));
    screens.height = static_cast<unsigned>(std::max((*all)[3] - (*all)[1], 1L));
    if (honeycomb.top_screen) {
        screens.top = box(*honeycomb.top_screen);
    }
    if (honeycomb.bottom_screen) {
        screens.bottom = box(*honeycomb.bottom_screen);
    }
    // The others are below those.
    std::size_t first_mirror = honeycomb.cells.size();
    for (std::size_t count = 0; first_mirror > 0 && count < MaxShownMirrors;) {
        --first_mirror;
        count += honeycomb.cells[first_mirror].type == CellType::Mirror && is_shown(first_mirror);
    }
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        const Cell& cell = honeycomb.cells[i];
        if (cell.type == CellType::Mirror && i < first_mirror) {
            continue;
        }
        if (IsMirror(cell.type) && is_shown(i)) {
            // While a honeycomb is edited, one has to see where it is.
            const float opacity =
                whole_area ? std::max(OpacityOf(honeycomb, i), 0.25f) : OpacityOf(honeycomb, i);
            if (cell.type == CellType::AssetMirror) {
                const auto shows = FindAsset(honeycomb, cell, readings);
                const GameThing* const thing = FindGameThing(honeycomb, cell.asset);
                if (!shows ||
                    readings[static_cast<std::size_t>(thing - honeycomb.game_things.data())]
                        .has_look) {
                    continue; // Then the app draws it.
                }
                const bool top = thing->top;
                const float width = top ? TopScreenWidth : BottomScreenWidth;
                Screens::Mirror& mirror = screens.mirrors.emplace_back(Screens::Mirror{
                    box_of(FitInside(sheet.Fit(cell.place), shows->width, shows->height)),
                    {shows->x / width, shows->y / ScreenHeight, (shows->x + shows->width) / width,
                     (shows->y + shows->height) / ScreenHeight},
                    opacity});
                mirror.top = top;
                continue;
            }
            Screens::Mirror& mirror = screens.mirrors.emplace_back(
                Screens::Mirror{box(cell.place),
                                {cell.shows.x / BottomScreenWidth, cell.shows.y / ScreenHeight,
                                 (cell.shows.x + cell.shows.width) / BottomScreenWidth,
                                 (cell.shows.y + cell.shows.height) / ScreenHeight},
                                opacity,
                                cell.round});
            mirror.radius = cell.softness *
                            static_cast<float>(std::min(mirror.box.width, mirror.box.height)) / 2;
            mirror.fade = cell.fade;
            mirror.mask_image = cell.mask;
        }
    }
    return surface;
}

} // namespace Honeybee
