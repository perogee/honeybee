// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <iterator>
#include <utility>
#include "video_core/cover_all.h"
#include "video_core/right_eye_flow.h"

namespace VideoCore {

namespace {
using Range = RightEyeFlow::Range;

/// Of rows, far less than one
constexpr double Rounding = 0.01;

bool IsEmpty(const Range& range) {
    return range.start >= range.end;
}

bool Overlap(const Range& a, const Range& b) {
    return std::max(a.start, b.start) < std::min(a.end, b.end);
}

bool Contains(const Range& a, const Range& b) {
    return a.start <= b.start && b.end <= a.end;
}

Range Both(const Range& a, const Range& b) {
    const Range both{std::max(a.start, b.start), std::min(a.end, b.end)};
    return IsEmpty(both) ? Range{} : both;
}

/// The range from the first to the last of them
Range Joined(const Range& a, const Range& b) {
    return IsEmpty(a)   ? b
           : IsEmpty(b) ? a
                        : Range{std::min(a.start, b.start), std::max(a.end, b.end)};
}

/// What's left of it without the other, the bigger part if that's two
Range Without(const Range& range, const Range& other) {
    if (!Overlap(range, other)) {
        return IsEmpty(range) ? Range{} : range;
    }
    const Range before{range.start, std::max(range.start, other.start)};
    const Range after{std::min(range.end, other.end), range.end};
    const Range& bigger = before.end - before.start > after.end - after.start ? before : after;
    return IsEmpty(bigger) ? Range{} : bigger;
}

Range Outward(PAddr start, u32 unit, Range range) {
    if (unit == 0 || IsEmpty(range)) {
        return range;
    }
    return {start + (range.start - start) / unit * unit,
            start + (range.end - start + unit - 1) / unit * unit};
}

u64 Mix(u64 hash, u64 value) {
    hash ^= value + 0x9E3779B97F4A7C15ULL + (hash << 6) + (hash >> 2);
    return hash * 0xFF51AFD7ED558CCDULL;
}
} // Anonymous namespace

Range RightEyeFlow::Content::Skip() const {
    return Overlap(skip, needed) ? Range{} : skip;
}

Range RightEyeFlow::Content::Rows(Range range) const {
    return Outward(start, Row(), range);
}

Range RightEyeFlow::Content::Blocks(Range range) const {
    return Outward(start, Row() * 8, range);
}

Range RightEyeFlow::Through(const Source& source, Range dest) {
    const Range part = Both(source.dest, dest);
    if (IsEmpty(part) || source.scale == 0) {
        return IsEmpty(part) ? Range{} : source.read;
    }
    const double a = source.scale * part.start + source.offset;
    const double b = source.scale * part.end + source.offset;
    // Less than a byte is only rounding.
    const double first = std::ceil(std::min(a, b) - 0.5);
    const double last = std::floor(std::max(a, b) + 0.5);
    const auto within = [&](double address) {
        return static_cast<PAddr>(std::clamp<double>(address, source.read.start, source.read.end));
    };
    return Both(source.content->Rows({within(first), within(last)}), source.read);
}

Range RightEyeFlow::Reach(const Content& content, const Source& source, Range part) {
    const Range read = Both(source.read, part);
    if (IsEmpty(read)) {
        return {};
    }
    if (source.scale == 1 && source.offset == 0) {
        return Both(content.Rows(read), source.dest);
    }
    if (source.scale == 0 || content.Row() == 0) {
        return source.dest;
    }
    // The way back, with a bit more on both sides, then without the rows that don't read any of it
    const double row = content.Row();
    const double a = (static_cast<double>(read.start) - source.offset) / source.scale;
    const double b = (static_cast<double>(read.end) - source.offset) / source.scale;
    const auto within = [&](double address) {
        return static_cast<PAddr>(std::clamp<double>(address, source.dest.start, source.dest.end));
    };
    Range reach =
        content.Rows({within(std::min(a, b) - row * 2), within(std::max(a, b) + row * 2)});
    const auto reads = [&](PAddr start) {
        return Overlap(Through(source, {start, start + content.Row()}), read);
    };
    while (!IsEmpty(reach) && !reads(reach.start)) {
        reach.start += content.Row();
    }
    while (!IsEmpty(reach) && !reads(reach.end - content.Row())) {
        reach.end -= content.Row();
    }
    return Both(reach, source.dest);
}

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

RightEyeFlow::ContentPtr RightEyeFlow::NewContent(PAddr start, u32 width, u32 bytes, u64 lineage) {
    Changed();
    auto content = std::make_shared<Content>();
    content->start = start;
    content->width = width;
    content->bytes = bytes;
    content->frame = frame;
    content->serial = ++serials;
    content->key = Mix(Mix(Mix(Mix(start, width), bytes), begun[start]++), lineage);
    if (const auto it = history.find(content->key); it != history.end()) {
        const History& past = it->second;
        if (past.agreed >= AgreeingTimes && frame - past.last <= ProofFrames &&
            frame >= past.drawn_until && frame >= paused_until) {
            Range part = past.parts[0];
            for (const Range& other : past.parts) {
                part = Both(part, other);
            }
            // What only some frames need of it is drawn in all of them, if that's just a few rows.
            const Range always = Without(part, past.ever_needed);
            const u32 size = part.end - part.start;
            content->skip = always.end - always.start >= size - size / 16 ? always : part;
        }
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

bool RightEyeFlow::MadeFrom(const ContentPtr& content, const ContentPtr& other) const {
    std::vector<const Content*> next{content.get()};
    for (std::size_t i = 0; i < next.size(); ++i) {
        if (next[i] == other.get()) {
            return true;
        }
        for (const Source& source : next[i]->sources) {
            const Content* const from = source.content.get();
            if (from->frame == frame && std::find(next.begin(), next.end(), from) == next.end()) {
                next.push_back(from);
            }
        }
    }
    return false;
}

RightEyeFlow::ContentPtr RightEyeFlow::ContentOf(const Target& target, std::span<const Source> read,
                                                 bool starts, Range& within) {
    const u32 row = target.width * target.bytes;
    const Range whole{target.start, target.start + row * target.height};
    if (whole.start == 0 || IsEmpty(whole)) {
        return nullptr;
    }
    const u32 height = target.height;
    const u32 first = std::min(target.first_row, height);
    const u32 last = std::clamp(target.last_row, first, height);
    within = {whole.start + first * row, whole.start + last * row};
    // 8 rows are stored together: all that may be drawn to, and what surely is
    const Range may{whole.start + first / 8 * 8 * row,
                    std::min(whole.start + (last + 7) / 8 * 8 * row, whole.end)};
    const Range surely{whole.start + (first + 7) / 8 * 8 * row, whole.start + last / 8 * 8 * row};

    ContentPtr content;
    std::vector<Source> under;
    if (target.replaces) {
        // It's known by what it's made from too, so it isn't taken for another step of an effect.
        Remove(may);
        u64 lineage = 0;
        for (const Source& source : read) {
            lineage += source.content->key;
        }
        content = NewContent(target.start, target.width, target.bytes, lineage);
    } else {
        for (const Place& place : places) {
            const Content& there = *place.content;
            if (Overlap(place.range, may) && there.start == target.start &&
                there.width == target.width && there.bytes == target.bytes &&
                there.frame == frame && (!content || content->serial < there.serial)) {
                content = place.content;
            }
        }
        // What was made from it doesn't change with it, so from here on it's another one.
        if (content && ((starts && content->was_copied) ||
                        std::any_of(read.begin(), read.end(), [&](const Source& source) {
                            return MadeFrom(source.content, content);
                        }))) {
            content = nullptr;
        }
    }
    for (const Place& place : places) {
        if (place.content != content && Overlap(place.range, may)) {
            const Range part = Both(place.range, may);
            under.push_back({place.content, part, part, 1.0, 0.0, true});
        }
    }
    if (!content) {
        content = NewContent(target.start, target.width, target.bytes, 0);
    }
    // What it's drawn over is part of it now, and what it surely covers is gone.
    std::erase_if(places, [&](const Place& place) {
        return place.content != content && Contains(may, place.range);
    });
    Remove(surely);
    bool placed = false;
    for (Place& place : places) {
        if (place.content == content && place.range.start <= may.end &&
            may.start <= place.range.end) {
            if (!Contains(place.range, may)) {
                Changed();
                place.range = Joined(place.range, may);
            }
            placed = true;
            break;
        }
    }
    if (!placed) {
        Changed();
        places.push_back({may, content});
    }
    for (Source& source : under) {
        AddSource(content, std::move(source));
    }
    for (const Range& picture : shown) {
        Need(content, content->Blocks(Both(may, picture)), false);
    }
    return content;
}

void RightEyeFlow::AddMissing(const ContentPtr& content, Range part, bool under) {
    if (!under) {
        content->own_missing = Joined(content->own_missing, part);
    }
    const Range missing = Joined(content->missing, part);
    if (missing != content->missing) {
        Changed();
        content->missing = missing;
    }
}

void RightEyeFlow::Replace(const ContentPtr& content, Range rows, std::span<const Box> boxes,
                           bool keeps_alpha) {
    const auto is_gone = [&](const Source& source) {
        return source.under && Contains(rows, source.dest);
    };
    auto& replaced = content->replaced;
    if (boxes.empty() || content->was_read ||
        std::none_of(content->sources.begin(), content->sources.end(), is_gone)) {
        return;
    }
    if (content->replaced_rows != rows) {
        content->replaced_rows = rows;
        content->replaced_color_only = false;
        replaced.clear();
    }
    content->replaced_color_only |= keeps_alpha;
    for (const Box& box : boxes) {
        if (replaced.size() < replaced.capacity()) {
            replaced.push_back(box);
        }
    }
    if (!CoverAll(replaced, CoverEdge, CoverEdge)) {
        return;
    }
    Changed();
    replaced.clear();
    if (std::exchange(content->replaced_color_only, false)) {
        std::copy_if(content->sources.begin(), content->sources.end(),
                     std::back_inserter(content->alpha_from), is_gone);
    }
    std::erase_if(content->sources, is_gone);
    content->missing = content->own_missing;
    for (const Source& source : content->sources) {
        if (source.under) {
            AddMissing(content, Reach(*content, source, source.content->missing), true);
        }
    }
}

void RightEyeFlow::AddSource(const ContentPtr& content, Source source) {
    if (content == source.content || IsEmpty(source.dest) || IsEmpty(source.read)) {
        return;
    }
    source.content->was_read = true;
    AddMissing(content, Reach(*content, source, source.content->missing), source.under);
    std::size_t count = 0;
    for (const Source& known_source : content->sources) {
        if (known_source.content != source.content) {
            continue;
        }
        const bool same =
            known_source.scale == source.scale && known_source.offset == source.offset;
        if ((same || known_source.scale == 0) && Contains(known_source.dest, source.dest) &&
            Contains(known_source.read, source.read) && (!known_source.under || source.under)) {
            return;
        }
        ++count;
    }
    Changed();
    if (count >= MaxPlacesRead) {
        source.scale = 0;
        source.under = false;
        std::erase_if(content->sources, [&](const Source& other) {
            if (other.content != source.content) {
                return false;
            }
            source.dest = Joined(source.dest, other.dest);
            source.read = Joined(source.read, other.read);
            return true;
        });
    }
    content->sources.push_back(source);
    Need(source.content, Through(source, content->needed),
         source.under ? content->alpha_needed : source.alpha);
    ForRight(source.content, Through(source, content->right));
}

bool RightEyeFlow::Need(const ContentPtr& content, Range part, bool alpha) {
    struct Needed {
        ContentPtr content;
        Range part;
        bool alpha;
    };
    bool alpha_missing = false;
    std::vector<Needed> next{{content, part, alpha}};
    while (!next.empty()) {
        const auto [current, more, with_alpha] = std::move(next.back());
        next.pop_back();
        const bool more_alpha = (with_alpha || current->uses_alpha) && !current->alpha_needed;
        if (IsEmpty(more) || (Contains(current->needed, more) && !more_alpha)) {
            continue;
        }
        const bool was_missing = Overlap(current->missing, current->needed);
        if (more_alpha) {
            current->alpha_needed = true;
            for (const Source& source : std::exchange(current->alpha_from, {})) {
                const Range missing = Reach(*current, source, source.content->missing);
                alpha_missing |= Overlap(missing, Joined(current->needed, more));
                AddMissing(current, missing, true);
                current->sources.push_back(source);
            }
        }
        current->needed = Joined(current->needed, more);
        Changed();
        const bool is_missing = !was_missing && Overlap(current->missing, current->needed);
        if (current->width != 0 || is_missing) {
            History& past = history[current->key];
            past.ever_needed = Joined(past.ever_needed, current->needed);
            if (std::any_of(past.parts.begin(), past.parts.end(), [&](const Range& known_part) {
                    return Overlap(known_part, current->needed);
                })) {
                past.agreed = 0;
                past.parts = {};
                past.needed_in = std::max(past.needed_in, current->frame);
            }
            if (is_missing) {
                past.drawn_until = frame + (WrongFrames << past.wrong);
                past.wrong = std::min(past.wrong + 1, MaxWrong);
                if (frame >= paused_until) {
                    wrong_until = frame + SettledFrames;
                }
                paused_until = frame + PauseFrames;
            }
        }
        for (const Source& source : current->sources) {
            next.push_back({source.content, Through(source, current->needed),
                            source.under ? current->alpha_needed : source.alpha});
        }
    }
    return alpha_missing;
}

void RightEyeFlow::ForRight(const ContentPtr& content, Range part) {
    std::vector<std::pair<ContentPtr, Range>> next{{content, part}};
    while (!next.empty()) {
        const auto [current, more] = std::move(next.back());
        next.pop_back();
        if (IsEmpty(more) || Contains(current->right, more)) {
            continue;
        }
        current->right = Joined(current->right, more);
        for (const Source& source : current->sources) {
            next.emplace_back(source.content, Through(source, current->right));
        }
    }
}

bool RightEyeFlow::NeedRange(Range range, bool alpha) {
    bool missing = false;
    for (const Place& place : places) {
        const Range part = place.content->Blocks(Both(place.range, range));
        if (!IsEmpty(part)) {
            missing |= Overlap(place.content->missing, part);
            missing |= Need(place.content, part, alpha);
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
        return Overlap(place.content->missing, Both(place.range, range));
    });
}

bool RightEyeFlow::Knows(Range range) const {
    return std::any_of(places.begin(), places.end(),
                       [&](const Place& place) { return Overlap(place.range, range); });
}

RightEyeFlow::Plan RightEyeFlow::OnDraw(const Targets& targets, std::span<const Texture> textures,
                                        std::span<const Box> boxes) {
    if (!Following()) {
        return {};
    }
    for (std::size_t i = 0; i < num_known && boxes.empty(); ++i) {
        const Known& draw = known[i];
        if (targets == draw.targets && std::equal(textures.begin(), textures.end(),
                                                  draw.textures.begin(), draw.textures.end())) {
            return draw.plan;
        }
    }
    // What it reads, for now with target rows instead of addresses. Before the targets: a draw that
    // replaces one may read what was there.
    std::vector<Source> read;
    for (const Texture& texture : textures) {
        Range range = texture.range;
        if (texture.row != 0) {
            // Also the ones next to them, if they are mixed in and it isn't known where
            const double more = texture.smooth && texture.scale == 0 ? 1 : 0;
            const auto at = [&](double row) {
                const double rows = (range.end - range.start) / texture.row;
                return texture.range.start +
                       static_cast<u32>(std::clamp(row, 0.0, rows)) * texture.row;
            };
            const PAddr first = at(std::floor(texture.first_row + Rounding) - more);
            range = {first, at(std::ceil(texture.last_row - Rounding) + more)};
        }
        for (const Place& place : places) {
            const Range part = place.content->Blocks(Both(place.range, range));
            if (!IsEmpty(part)) {
                read.push_back({place.content,
                                {},
                                Both(part, range),
                                texture.scale * texture.row,
                                texture.offset * texture.row + texture.range.start});
            }
        }
    }
    const auto range_of = [](const Target& target) {
        return Range{target.start, target.start + target.width * target.height * target.bytes};
    };
    for (const auto& target : targets) {
        if (target && !target->writes) {
            // Row by row, like a depth test
            for (const Place& place : places) {
                const Range part = Both(place.range, range_of(*target));
                if (!IsEmpty(part)) {
                    read.push_back({place.content,
                                    {},
                                    part,
                                    static_cast<double>(target->width * target->bytes),
                                    static_cast<double>(target->start)});
                }
            }
        }
    }
    const bool shows_edges = targets[0] && targets[0]->replaces && !targets[0]->to_edge &&
                             AnyMissing(range_of(*targets[0]));

    std::array<ContentPtr, 2> made;
    std::array<Range, 2> within;
    // The rows to draw
    u32 first_row = ~0u;
    u32 last_row = 0;
    u32 end_row = 0;
    for (std::size_t i = 0; i < targets.size(); ++i) {
        if (!targets[i] || !targets[i]->writes) {
            continue;
        }
        made[i] = ContentOf(*targets[i], read, i == 0 && !boxes.empty(), within[i]);
        if (!made[i]) {
            continue;
        }
        const Content& content = *made[i];
        const Range skip = Both(content.Skip(), within[i]);
        Range keep = Without(within[i], skip);
        if (!IsEmpty(skip) && skip.start != within[i].start && skip.end != within[i].end) {
            keep = within[i]; // Between rows to draw
        }
        if (!IsEmpty(keep)) {
            first_row = std::min(first_row, (keep.start - content.start) / content.Row());
            last_row = std::max(last_row, (keep.end - content.start) / content.Row());
        }
        end_row = std::max(end_row, (within[i].end - within[i].start) / content.Row());
    }
    Plan plan;
    if ((made[0] || made[1]) && end_row != 0) {
        if (first_row >= last_row) {
            plan.fate = Fate::LeaveOut;
        } else if (shows_edges) {
            plan.fate = Fate::FillEdges;
        } else if (last_row - first_row < end_row) {
            plan = {Fate::Narrow, first_row, last_row};
        }
    }
    for (std::size_t i = 0; i < made.size(); ++i) {
        const ContentPtr& content = made[i];
        if (!content) {
            continue;
        }
        const u32 row = content->Row();
        content->stretched = {};
        if (targets[i]->uses_alpha && !content->uses_alpha) {
            content->uses_alpha = true;
            Need(content, content->needed, true);
        }
        if (plan.fate == Fate::LeaveOut) {
            AddMissing(content, within[i]);
        } else if (plan.fate == Fate::Narrow) {
            AddMissing(content, Without(within[i], {content->start + plan.first_row * row,
                                                    content->start + plan.last_row * row}));
        }
        for (Source source : read) {
            source.dest = within[i];
            source.scale /= row;
            source.offset -= source.scale * content->start;
            AddSource(content, std::move(source));
        }
    }
    if (const auto& [color, depth] = made; color && depth) {
        // By its test; the depth doesn't depend on the color.
        const double scale = static_cast<double>(depth->Row()) / color->Row();
        AddSource(color, {depth, within[0], within[1], scale, depth->start - scale * color->start});
    }
    if (made[0] && plan.fate == Fate::Draw) {
        Replace(made[0], within[0], boxes, targets[0]->keeps_alpha);
    }
    if (const auto& target = targets[0] ? targets[0] : targets[1];
        target && plan.fate != Fate::LeaveOut) {
        const bool narrow = plan.fate == Fate::Narrow;
        for (const Texture& texture : textures) {
            AddStretches(plan, texture, narrow ? plan.first_row : target->first_row,
                         narrow ? plan.last_row : target->last_row);
        }
    }
    if ((!targets[0] || !targets[0]->replaces) && boxes.empty() && plan.stretches.empty()) {
        Known& draw = known[next_known];
        next_known = (next_known + 1) % known.size();
        num_known = std::max(num_known, next_known == 0 ? known.size() : next_known);
        draw.targets = targets;
        draw.textures.assign(textures.begin(), textures.end());
        draw.plan = plan;
    }
    return plan;
}

void RightEyeFlow::AddStretches(Plan& plan, const Texture& texture, u32 first_row, u32 last_row) {
    if (!texture.smooth || texture.scale == 0) {
        return;
    }
    const double a = texture.scale * first_row + texture.offset;
    const double b = texture.scale * last_row + texture.offset;
    const auto first = static_cast<s64>(std::floor(std::min(a, b) + Rounding));
    const auto last = static_cast<s64>(std::ceil(std::max(a, b) - Rounding)) - 1;
    const s64 rows = (texture.range.end - texture.range.start) / texture.row;
    for (const auto& [row, to] : {std::pair{first, first - 1}, std::pair{last, last + 1}}) {
        if (row < 0 || to < 0 || row >= rows || to >= rows) {
            continue;
        }
        const auto range_of = [&](s64 index) {
            const PAddr start = texture.range.start + static_cast<u32>(index) * texture.row;
            return Range{start, start + texture.row};
        };
        if (AnyMissing(range_of(row))) {
            continue;
        }
        for (const Place& place : places) {
            const Range part = Both(place.range, range_of(to));
            if (!Overlap(place.content->missing, part) ||
                Contains(place.content->stretched, part) ||
                plan.stretches.size() == plan.stretches.capacity()) {
                continue;
            }
            Changed(); // Anything drawn to it from here on makes it old.
            place.content->stretched = Joined(place.content->stretched, part);
            plan.stretches.push_back({texture.unit, static_cast<u32>(row), static_cast<u32>(to)});
            break;
        }
    }
}

bool RightEyeFlow::OnCopy(Range source, Range dest, bool gaps, bool alpha) {
    if (!Following() || IsEmpty(dest)) {
        return false;
    }
    std::vector<Source> read;
    u64 lineage = 0;
    // Any copy that's needed needs all it reads, so one that reads something left out isn't.
    bool skip = true;
    for (const Place& place : places) {
        const Range part = place.content->Blocks(Both(place.range, source));
        if (!IsEmpty(part)) {
            read.push_back({.content = place.content, .dest = dest, .read = part, .alpha = alpha});
            lineage += place.content->key;
            place.content->was_copied = true;
            skip &= Overlap(place.content->Skip(), part) && Overlap(place.content->missing, part);
        }
    }
    skip &= !read.empty();
    const ContentPtr content = NewContent(dest.start, 0, 0, lineage);
    if (skip) {
        content->skip = dest;
        content->missing = dest;
    }
    if (gaps) {
        for (const Place& place : places) {
            const Range part = Both(place.range, dest);
            if (!IsEmpty(part)) {
                read.push_back({place.content, part, part, 1.0}); // Still there between the lines
            }
        }
    }
    Remove(dest);
    places.push_back({dest, content});
    for (Source& from : read) {
        AddSource(content, std::move(from));
    }
    if (OnScreen(dest)) {
        Need(content, dest, false);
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
        NeedRange(range, true);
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
    const bool missing = NeedRange(left, false);
    if (right.start != 0 && right != left) {
        for (const Place& place : places) {
            ForRight(place.content, place.content->Blocks(Both(place.range, right)));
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
    return NeedRange(picture, false);
}

void RightEyeFlow::EndFrame() {
    Changed();
    while (!recent.empty() && recent.front()->frame + SettledFrames <= frame) {
        const ContentPtr content = std::move(recent.front());
        recent.pop_front();
        if (content->width != 0) {
            History& past = history[content->key];
            past.last = frame;
            const Range part = Without(content->right, content->needed);
            if (IsEmpty(part)) {
                past.agreed = 0;
            } else if (content->frame > past.needed_in) {
                past.parts[past.next_part++ % past.parts.size()] = part;
                past.agreed = std::min(past.agreed + 1, AgreeingTimes);
            }
        }
        settled.push_back(content);
    }
    while (!settled.empty() && settled.front()->frame + KnownFrames <= frame) {
        settled.front()->sources.clear(); // Or they'd keep all earlier ones.
        settled.front()->alpha_from.clear();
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
