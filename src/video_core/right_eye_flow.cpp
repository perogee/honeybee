// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include "video_core/right_eye_flow.h"

namespace VideoCore {

namespace {
using Range = RightEyeFlow::Range;

bool Overlap(const Range& a, const Range& b) {
    return a.start < b.end && b.start < a.end;
}

u64 Mix(u64 hash, u64 value) {
    hash ^= value + 0x9E3779B97F4A7C15ULL + (hash << 6) + (hash >> 2);
    return hash * 0xFF51AFD7ED558CCDULL;
}
} // Anonymous namespace

void RightEyeFlow::SetEnabled(bool enabled_) {
    if (enabled != enabled_) {
        Reset();
        following_until = 0;
        enabled = enabled_;
    }
}

void RightEyeFlow::Reset() {
    places.clear();
    recent.clear();
    history.clear();
    settled.clear();
    begun.clear();
    shown = {};
    Changed();
}

RightEyeFlow::ContentPtr RightEyeFlow::NewContent(PAddr start, u32 width, u32 bytes,
                                                 u64 lineage) {
    Changed();
    auto content = std::make_shared<Content>();
    content->start = start;
    content->width = width;
    content->bytes = bytes;
    content->frame = frame;
    content->key = Mix(Mix(Mix(Mix(start, width), bytes), begun[start]++), lineage);
    if (const auto it = history.find(content->key); it != history.end()) {
        const History& past = it->second;
        content->skip = past.agreed >= AgreeingTimes && frame - past.last <= ProofFrames &&
                        frame >= past.drawn_until && frame >= paused_until;
    }
    recent.push_back(content);
    return content;
}

void RightEyeFlow::Remove(Range range) {
    if (range.start >= range.end) {
        return;
    }
    const std::size_t count = places.size();
    for (std::size_t i = 0; i < count; ++i) {
        Place& place = places[i];
        if (!Overlap(place.range, range)) {
            continue;
        }
        const Range after{range.end, place.range.end};
        const bool before = place.range.start < range.start;
        if (before) {
            place.range.end = range.start;
        }
        if (after.start < after.end) {
            if (before) {
                const ContentPtr content = place.content;
                places.push_back({after, content});
            } else {
                place.range = after;
            }
        } else if (!before) {
            place.content = nullptr;
        }
    }
    std::erase_if(places, [](const Place& place) { return !place.content; });
}

RightEyeFlow::ContentPtr RightEyeFlow::ContentOf(const Target& target,
                                                const std::vector<ContentPtr>& read) {
    const u32 row = target.width * target.bytes;
    const Range whole{target.start, target.start + row * target.height};
    if (whole.start == 0 || whole.start >= whole.end) {
        return nullptr;
    }
    // The rows it reaches, counted from the top or from the bottom: all that may be drawn to, and
    // what surely is
    const u32 height = target.height;
    const u32 first = std::min(target.first_row, height);
    const u32 last = std::clamp(target.last_row, first, height);
    const Range may{whole.start + std::min(first, height - last) * row,
                    whole.start + std::max(last, height - first) * row};
    const Range surely{whole.start + std::max(first, height - last) * row,
                       whole.start + std::min(last, height - first) * row};

    ContentPtr content;
    std::vector<ContentPtr> under;
    if (target.replaces) {
        // It's known by what it's made from too, so it isn't taken for another step of an effect.
        Remove(may);
        u64 lineage = 0;
        for (const ContentPtr& source : read) {
            lineage += source->key;
        }
        content = NewContent(target.start, target.width, target.bytes, lineage);
    }
    for (const Place& place : places) {
        if (!Overlap(place.range, may)) {
            continue;
        }
        const Content& there = *place.content;
        if (!content && there.start == target.start && there.width == target.width &&
            there.bytes == target.bytes && there.frame == frame) {
            content = place.content;
        } else if (std::find(under.begin(), under.end(), place.content) == under.end()) {
            under.push_back(place.content);
        }
    }
    if (!content) {
        content = NewContent(target.start, target.width, target.bytes, 0);
    }
    // What it's drawn over is part of it now, and what it surely covers is gone.
    std::erase_if(places, [&](const Place& place) {
        return may.start <= place.range.start && place.range.end <= may.end &&
               std::find(under.begin(), under.end(), place.content) != under.end();
    });
    Remove(surely);
    bool placed = false;
    for (Place& place : places) {
        if (place.content == content && place.range.start <= may.end &&
            may.start <= place.range.end) {
            if (may.start < place.range.start || place.range.end < may.end) {
                Changed();
                place.range = {std::min(place.range.start, may.start),
                               std::max(place.range.end, may.end)};
            }
            placed = true;
            break;
        }
    }
    if (!placed) {
        Changed();
        places.push_back({may, content});
    }
    for (const ContentPtr& source : under) {
        AddSource(content, source);
    }
    if (OnScreen(may)) {
        Need(content);
    }
    return content;
}

void RightEyeFlow::AddSource(const ContentPtr& content, const ContentPtr& source) {
    if (content == source) {
        return;
    }
    content->missing |= source->missing;
    if (std::find(content->sources.begin(), content->sources.end(), source) !=
        content->sources.end()) {
        return;
    }
    Changed();
    content->sources.push_back(source);
    if (content->needed) {
        Need(source);
    }
    if (content->right) {
        ForRight(source);
    }
}

void RightEyeFlow::Need(const ContentPtr& content) {
    std::vector<ContentPtr> next{content};
    while (!next.empty()) {
        const ContentPtr current = std::move(next.back());
        next.pop_back();
        if (current->needed) {
            continue;
        }
        current->needed = true;
        Changed();
        History& past = history[current->key];
        past.agreed = 0;
        past.needed_in = std::max(past.needed_in, current->frame);
        if (current->missing) {
            past.drawn_until = frame + (WrongFrames << past.wrong);
            past.wrong = std::min(past.wrong + 1, MaxWrong);
            if (frame >= paused_until) {
                wrong_until = frame + SettledFrames;
            }
            paused_until = frame + PauseFrames;
        }
        next.insert(next.end(), current->sources.begin(), current->sources.end());
    }
}

void RightEyeFlow::ForRight(const ContentPtr& content) {
    std::vector<ContentPtr> next{content};
    while (!next.empty()) {
        const ContentPtr current = std::move(next.back());
        next.pop_back();
        if (!current->right) {
            current->right = true;
            next.insert(next.end(), current->sources.begin(), current->sources.end());
        }
    }
}

bool RightEyeFlow::NeedRange(Range range) {
    bool missing = false;
    for (const Place& place : places) {
        if (Overlap(place.range, range)) {
            missing |= place.content->missing;
            Need(place.content);
        }
    }
    // What stays from long ago isn't worth holding a picture for.
    return missing && frame <= wrong_until;
}

bool RightEyeFlow::OnScreen(Range range) const {
    return std::any_of(shown.begin(), shown.end(),
                       [&](const Range& picture) { return Overlap(picture, range); });
}

bool RightEyeFlow::AnyMissing(Range range) const {
    return std::any_of(places.begin(), places.end(), [&](const Place& place) {
        return place.content->missing && Overlap(place.range, range);
    });
}

RightEyeFlow::Fate RightEyeFlow::OnDraw(const Targets& targets, std::span<const Range> textures) {
    if (!Following()) {
        return Fate::Draw;
    }
    for (std::size_t i = 0; i < num_known; ++i) {
        const Known& draw = known[i];
        if (targets == draw.targets && std::equal(textures.begin(), textures.end(),
                                                  draw.textures.begin(), draw.textures.end())) {
            return draw.fate;
        }
    }
    std::vector<ContentPtr> read;
    const auto reads = [&](const Range& range) {
        for (const Place& place : places) {
            if (Overlap(place.range, range)) {
                read.push_back(place.content);
            }
        }
    };
    // Before the targets: a draw that replaces one may read what was there.
    std::for_each(textures.begin(), textures.end(), reads);
    const auto range_of = [](const Target& target) {
        return Range{target.start, target.start + target.width * target.height * target.bytes};
    };
    const bool shows_edges = targets[0] && targets[0]->replaces && !targets[0]->to_edge &&
                             AnyMissing(range_of(*targets[0]));
    std::array<ContentPtr, 2> made;
    for (std::size_t i = 0; i < targets.size(); ++i) {
        if (!targets[i]) {
            continue;
        }
        const Target& target = *targets[i];
        if (target.writes) {
            made[i] = ContentOf(target, read);
        } else {
            reads(range_of(target));
        }
    }
    const auto& [color, depth] = made;
    bool skip = color || depth;
    for (const ContentPtr& content : made) {
        skip &= !content || (content->skip && !content->needed);
    }
    for (const ContentPtr& content : made) {
        if (!content) {
            continue;
        }
        if (skip && !content->missing) {
            Changed();
            content->missing = true;
        }
        for (const ContentPtr& source : read) {
            AddSource(content, source);
        }
    }
    if (color && depth) {
        AddSource(color, depth); // By its test; the depth doesn't depend on the color.
    }
    const Fate fate = skip ? Fate::LeaveOut : shows_edges ? Fate::FillEdges : Fate::Draw;
    if (!targets[0] || !targets[0]->replaces) {
        Known& draw = known[next_known];
        next_known = (next_known + 1) % known.size();
        num_known = std::max(num_known, next_known == 0 ? known.size() : next_known);
        draw.targets = targets;
        draw.textures.assign(textures.begin(), textures.end());
        draw.fate = fate;
    }
    return fate;
}

bool RightEyeFlow::OnCopy(Range source, Range dest, bool gaps) {
    if (!Following() || dest.start >= dest.end) {
        return false;
    }
    std::vector<ContentPtr> read;
    for (const Place& place : places) {
        if (Overlap(place.range, source)) {
            read.push_back(place.content);
        }
    }
    const bool skip = !read.empty() && std::all_of(read.begin(), read.end(), [](const auto& c) {
        return c->skip && c->missing && !c->needed;
    });
    u64 lineage = 0;
    for (const ContentPtr& from : read) {
        lineage += from->key;
    }
    const ContentPtr content = NewContent(dest.start, 0, 0, lineage);
    content->skip = skip;
    content->missing = skip;
    if (gaps) {
        for (const Place& place : places) {
            if (Overlap(place.range, dest)) {
                read.push_back(place.content); // Still there between the lines
            }
        }
    }
    Remove(dest);
    places.push_back({dest, content});
    for (const ContentPtr& from : read) {
        AddSource(content, from);
    }
    if (OnScreen(dest)) {
        Need(content);
    }
    return skip;
}

void RightEyeFlow::OnFill(Range range) {
    if (Following()) {
        Changed();
        Remove(range);
    }
}

void RightEyeFlow::OnRead(Range range) {
    if (Following()) {
        NeedRange(range);
    }
}

void RightEyeFlow::OnWrite(Range range) {
    if (Following() && std::any_of(places.begin(), places.end(), [&](const Place& place) {
            return Overlap(place.range, range);
        })) {
        Changed();
        Remove(range);
    }
}

bool RightEyeFlow::OnTopScreen(Range left, Range right) {
    if (!enabled) {
        return false;
    }
    const bool followed = Following();
    if (right.start != 0 && right != left) {
        following_until = frame + FollowFrames;
    }
    if (!followed) {
        ++frame;
        if (!places.empty()) {
            Reset();
        }
        return false;
    }
    const bool missing = NeedRange(left);
    if (right.start != 0 && right != left) {
        for (const Place& place : places) {
            if (Overlap(place.range, right)) {
                ForRight(place.content);
            }
        }
    }
    shown[next_top++ % 2] = left;
    EndFrame();
    return missing;
}

bool RightEyeFlow::OnLowerScreen(Range picture) {
    if (!Following()) {
        return false;
    }
    shown[2 + next_lower++ % 2] = picture;
    return NeedRange(picture);
}

void RightEyeFlow::EndFrame() {
    Changed();
    while (!recent.empty() && recent.front()->frame + SettledFrames <= frame) {
        const ContentPtr content = std::move(recent.front());
        recent.pop_front();
        if (content->width != 0) {
            History& past = history[content->key];
            past.last = frame;
            if (content->needed || !content->right) {
                past.agreed = 0;
            } else if (content->frame > past.needed_in) {
                past.agreed = std::min(past.agreed + 1, AgreeingTimes);
            }
        }
        settled.push_back(content);
    }
    while (!settled.empty() && settled.front()->frame + KnownFrames <= frame) {
        settled.front()->sources.clear(); // Or they'd keep all earlier ones.
        settled.pop_front();
    }
    ++frame;
    begun.clear();
    if (frame % 1024 == 0) {
        std::erase_if(history, [&](const auto& entry) {
            return entry.second.last + (WrongFrames << MaxWrong) < frame;
        });
    }
}

} // namespace VideoCore
