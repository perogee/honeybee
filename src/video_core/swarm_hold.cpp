// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <utility>
#include "video_core/perf_counters.h"
#include "video_core/swarm_hold.h"

namespace VideoCore {

bool SwarmHold::Touches(const Regions& regions, PAddr start, PAddr end) {
    return start < end && boost::icl::intersects(regions, Interval{start, end});
}

bool SwarmHold::Touches(const Picture& picture, PAddr start, PAddr end) {
    return Touches(picture.written, start, end) ||
           std::any_of(picture.lines.begin(), picture.lines.end(), [&](const Lines& lines) {
               return start < lines.range.end && lines.range.start < end;
           });
}

bool SwarmHold::AllDropped(const Fates& fates) {
    return !fates.empty() && std::all_of(fates.begin(), fates.end(),
                                         [](const FatePtr& fate) { return fate && fate->drop; });
}

void SwarmHold::AddWritten(Picture& picture, PAddr start, PAddr end) {
    picture.written.add(Interval{start, end});
    MarkPages(start, end);
}

void SwarmHold::MarkPages(PAddr start, PAddr end) {
    for (PAddr page = start >> PageBits; page <= (end - 1) >> PageBits; ++page) {
        written_pages.set(page % written_pages.size());
    }
}

bool SwarmHold::MayBeWritten(PAddr start, PAddr end) const {
    for (PAddr page = start >> PageBits; page <= (end - 1) >> PageBits; ++page) {
        if (written_pages.test(page % written_pages.size())) {
            return true;
        }
    }
    return false;
}

SwarmHold::Picture* SwarmHold::Current() {
    if (current_id == 0 || pictures.empty() || pictures.back().id != current_id) {
        return nullptr;
    }
    return &pictures.back();
}

SwarmHold::FatePtr SwarmHold::OnList(ListKind kind, bool allowed, bool may_hold) {
    in_picture_list = kind != ListKind::Other;
    seen.clear();
    if (Picture* const picture = Current(); picture && kind == ListKind::Picture && allowed) {
        picture->left_out = false;
    }
    if (kind == ListKind::NewPicture) {
        constexpr std::size_t Kept = 24;
        const auto undecided =
            std::count_if(pictures.begin(), pictures.end(),
                          [](const Picture& p) { return !p.decided && p.draws != 0; });
        Picture& picture = pictures.emplace_back();
        picture.id = next_id++;
        picture.key = (history & 0xFF) << 3 | static_cast<u32>(std::min<long long>(undecided, 7));
        picture.refresh = refreshes;
        picture.left_out = !allowed;
        current_id = picture.id;
        // While one waits, so does everything after it: those may turn out dead as well.
        if (allowed && may_hold && cooldown == 0 && proof >= MinProof &&
            (holding || waits[picture.key] || refreshes <= scene_until)) {
            picture.fate = std::make_shared<Fate>();
            if (!holding) {
                holding = true;
                held_refreshes = 0;
                held_writes.clear();
            }
            Bump(g_perf_counters.swarm_held);
        }
        if (pictures.size() > Kept) {
            pictures.pop_front();
        }
    }
    const Picture* const picture = in_picture_list ? Current() : nullptr;
    return picture ? picture->fate : nullptr;
}

void SwarmHold::OnListLeftOut(Range target) {
    Picture* const picture = in_picture_list ? Current() : nullptr;
    if (picture && picture->left_out && target.start < target.end) {
        // What an earlier picture left there isn't part of this one.
        Overwrite(target.start, target.end);
        AddWritten(*picture, target.start, target.end);
    }
}

void SwarmHold::OnListEnd(std::size_t draws) {
    if (Picture* const picture = in_picture_list ? Current() : nullptr) {
        picture->draws += draws;
        refresh_draws += draws;
        const float now = static_cast<float>(refresh_draws);
        if (refresh_draws >= MinDraws &&
            (static_cast<float>(last_draws) < usual_draws * 0.25f || now > usual_draws * 2.0f)) {
            scene_until = refreshes + SceneRefreshes;
        }
    }
    in_picture_list = false;
}

void SwarmHold::LateUse(const Picture& picture) {
    if (picture.dropped) {
        Bump(g_perf_counters.swarm_late);
    }
    proof = 0;
    cooldown = Cooldown;
}

void SwarmHold::Use(PAddr start, PAddr end, bool by_current) {
    for (Picture& picture : pictures) {
        if ((by_current && picture.id == current_id) || !Touches(picture, start, end)) {
            continue;
        }
        if (picture.dead && !picture.used) {
            LateUse(picture);
        }
        if (!by_current || picture.dead) {
            picture.used = true;
        } else if (std::find(picture.readers.begin(), picture.readers.end(), current_id) ==
                   picture.readers.end()) {
            picture.readers.push_back(current_id);
        }
    }
}

void SwarmHold::Overwrite(PAddr start, PAddr end) {
    if (start >= end) {
        return;
    }
    for (Picture& picture : pictures) {
        if (Touches(picture.written, start, end)) {
            picture.written.subtract(Interval{start, end});
        }
        std::erase_if(picture.lines, [&](const Lines& lines) {
            return lines.range.start >= start && lines.range.end <= end;
        });
    }
}

bool SwarmHold::OnlyScreensLeft(const Picture& picture) const {
    // Not only those shown lately: one may be for pictures that are never shown.
    const auto is_current = [this](const Screen& screen) {
        const u64 last_new = new_screens[screen.place];
        return screen.range.start < screen.range.end &&
               (screen.change >= last_new ||
                shown_changes[screen.place] - last_new < ScreenChanges);
    };
    Regions left = picture.written;
    for (const Screen& screen : screens) {
        if (is_current(screen)) {
            left.subtract(Interval{screen.range.start, screen.range.end});
        }
    }
    return left.empty() &&
           std::all_of(picture.lines.begin(), picture.lines.end(), [&](const Lines& lines) {
               return std::any_of(screens.begin(), screens.end(), [&](const Screen& screen) {
                   return is_current(screen) && screen.range.start < lines.range.end &&
                          lines.range.start < screen.range.end;
               });
           });
}

void SwarmHold::ForgetScreens(PAddr start, PAddr end) {
    for (Screen& screen : screens) {
        if (screen.range.start < end && start < screen.range.end) {
            screen = {};
        }
    }
}

void SwarmHold::OnTarget(PAddr addr, u32 size) {
    if (addr == 0 || size == 0 || !seen.insert(u64{addr} << 32 | size).second) {
        return;
    }
    Picture* const picture = in_picture_list ? Current() : nullptr;
    ForgetScreens(addr, addr + size);
    // Whatever wasn't cleared may still show through.
    Use(addr, addr + size, picture != nullptr);
    if (picture) {
        AddWritten(*picture, addr, addr + size);
    }
    if (holding) {
        held_writes.add(Interval{addr, addr + size});
    }
}

void SwarmHold::OnTexture(PAddr addr, u32 size) {
    // Addresses are multiples of 8: the lowest bit tells textures from targets.
    if (addr != 0 && size != 0 && seen.insert(u64{addr | 1} << 32 | size).second) {
        ForgetScreens(addr, addr + size);
        Use(addr, addr + size, in_picture_list && Current() != nullptr);
    }
}

void SwarmHold::OnFill(Range filled) {
    Overwrite(filled.start, filled.end);
    if (holding && filled.start < filled.end) {
        held_writes.add(Interval{filled.start, filled.end});
    }
}

void SwarmHold::Replace(const Lines& to) {
    // Some games draw their pictures in parts and copy them next to each other, so between the
    // lines is something else. Only the same lines are overwritten then.
    if (to.gap == 0) {
        Overwrite(to.range.start, to.range.end);
        return;
    }
    for (Picture& picture : pictures) {
        std::erase(picture.lines, to);
    }
}

void SwarmHold::AddCopied(Picture& picture, const Lines& to) {
    if (to.range.start >= to.range.end) {
        return;
    }
    if (to.gap == 0) {
        AddWritten(picture, to.range.start, to.range.end);
    } else {
        picture.lines.push_back(to);
        MarkPages(to.range.start, to.range.end);
    }
}

void SwarmHold::OnCopyLeftOut(Range source, const Lines& to) {
    Picture* const picture = Current();
    if (picture && picture->left_out && Touches(*picture, source.start, source.end)) {
        Replace(to);
        AddCopied(*picture, to);
    }
}

SwarmHold::Fates SwarmHold::OnCopy(Range source, const Lines& to) {
    const Range dest = to.range;
    if (holding && dest.start < dest.end) {
        held_writes.add(Interval{dest.start, dest.end});
    }
    std::vector<Picture*> copied;
    for (Picture& picture : pictures) {
        if (Touches(picture, source.start, source.end)) {
            copied.push_back(&picture);
        }
    }
    Replace(to);
    Fates fates;
    for (Picture* const picture : copied) {
        for (const Picture* const other : copied) {
            if (other != picture && std::find(picture->together.begin(), picture->together.end(),
                                              other->id) == picture->together.end()) {
                picture->together.push_back(other->id);
            }
        }
        if (picture->dead && !picture->used) {
            LateUse(*picture);
            picture->used = true;
        }
        AddCopied(*picture, to);
        if (!picture->left_out) {
            fates.push_back(picture->fate);
        }
    }
    return fates;
}

void SwarmHold::OnCpuRead(PAddr addr, u32 size) {
    if (size != 0 && MayBeWritten(addr, addr + size)) {
        Use(addr, addr + size, false);
    }
}

void SwarmHold::OnCpuWrite(PAddr addr, u32 size) {
    if (size == 0) {
        return;
    }
    if (MayBeWritten(addr, addr + size)) {
        Overwrite(addr, addr + size);
    }
    if (holding) {
        held_writes.add(Interval{addr, addr + size}); // The cache hears of it in order.
    }
}

SwarmHold::Refresh SwarmHold::OnRefresh(const std::array<Range, 4>& shown) {
    ++refreshes;
    const float drawn = static_cast<float>(refresh_draws);
    usual_draws = usual_draws == 0.0f ? drawn : usual_draws * 0.9f + drawn * 0.1f;
    last_draws = std::exchange(refresh_draws, 0);
    if (cooldown > 0) {
        --cooldown;
    }
    Refresh result{};
    for (std::size_t i = 0; i < shown.size(); ++i) {
        if (shown[i] != last_shown[i]) {
            last_shown[i] = shown[i];
            ++shown_changes[i];
        }
        if (shown[i].start >= shown[i].end) {
            continue;
        }
        const auto known = std::find_if(screens.begin(), screens.end(), [&](const Screen& screen) {
            return screen.range == shown[i];
        });
        if (known != screens.end()) {
            *known = {shown[i], i, shown_changes[i]};
        } else {
            screens[next_screen++ % screens.size()] = {shown[i], i, shown_changes[i]};
            new_screens[i] = shown_changes[i];
        }
    }

    // The newest picture on the top screen. Older ones that aren't on a screen never will be.
    u64 newest = 0;
    for (Picture& picture : pictures) {
        const bool shown_before = picture.shown;
        for (std::size_t i = 0; i < shown.size(); ++i) {
            if (!Touches(picture, shown[i].start, shown[i].end)) {
                continue;
            }
            if (picture.dead && !picture.used) {
                LateUse(picture);
                picture.used = true;
            }
            picture.shown = true;
            if (i < 2) {
                newest = std::max(newest, picture.id);
                result.late_shown[i] |= picture.dropped && !shown_before;
            }
        }
    }

    // From the newest back: a picture is dead when it wasn't shown, all that read it are dead and
    // nothing of it is left for others.
    const auto alive = [this](u64 id) {
        const auto it = std::find_if(pictures.begin(), pictures.end(),
                                     [id](const Picture& p) { return p.id == id; });
        return it == pictures.end() || !it->dead;
    };
    bool held_decided = false;
    for (auto it = pictures.rbegin(); it != pictures.rend(); ++it) {
        Picture& picture = *it;
        if (picture.decided || picture.id > newest) {
            continue;
        }
        picture.dead = !picture.shown && !picture.used && OnlyScreensLeft(picture) &&
                       std::none_of(picture.readers.begin(), picture.readers.end(), alive);
        held_decided |= picture.fate != nullptr;
    }
    for (Picture& picture : pictures) {
        if (picture.decided || picture.id > newest) {
            continue;
        }
        picture.decided = true;
        picture.refresh = refreshes;
        if (picture.draws != 0) {
            waits[picture.key] = picture.dead && picture.draws >= MinDraws;
            history = history << 1 | (picture.dead ? 1 : 0);
        }
    }

    // Dead pictures nothing asked for since are the proof that leaving them out is safe.
    for (Picture& picture : pictures) {
        if (picture.dead && !picture.used && !picture.proven && picture.draws >= MinDraws &&
            refreshes - picture.refresh >= ProofRefreshes) {
            picture.proven = true;
            proof = std::min(proof + 1, MinProof);
        }
    }

    // The pages again, without those nothing is left on
    written_pages.reset();
    for (const Picture& picture : pictures) {
        for (const auto& region : picture.written) {
            MarkPages(region.lower(), region.upper());
        }
        for (const Lines& lines : picture.lines) {
            MarkPages(lines.range.start, lines.range.end);
        }
    }

    if (!holding) {
        return result;
    }
    ++held_refreshes;
    result.release = held_decided || held_refreshes >= MaxHeldRefreshes ||
                     std::any_of(shown.begin(), shown.end(), [this](const Range& range) {
                         return Touches(held_writes, range.start, range.end);
                     });
    if (result.release) {
        if (proof >= MinProof && cooldown == 0) {
            DropDead();
        }
        for (Picture& picture : pictures) {
            picture.fate = nullptr;
        }
        holding = false;
        releases_in_a_row = 0;
    }
    return result;
}

void SwarmHold::DropDead() {
    for (Picture& picture : pictures) {
        picture.dropped |= picture.fate && picture.dead;
    }
    // One that is drawn keeps those it belongs to, and they keep theirs.
    for (bool again = true; again;) {
        again = false;
        for (Picture& picture : pictures) {
            if (!picture.dropped || !picture.fate) {
                continue;
            }
            const bool drawn = std::any_of(
                picture.together.begin(), picture.together.end(), [this](u64 id) {
                    const auto it = std::find_if(pictures.begin(), pictures.end(),
                                                 [id](const Picture& p) { return p.id == id; });
                    return it != pictures.end() && !it->dropped && !it->left_out;
                });
            if (drawn) {
                picture.dropped = false;
                again = true;
            }
        }
    }
    for (const Picture& picture : pictures) {
        if (picture.dropped && picture.fate) {
            picture.fate->drop = true;
            Bump(g_perf_counters.swarm_dropped);
            Bump(g_perf_counters.swarm_dropped_draws, picture.draws);
        }
    }
}

void SwarmHold::Release() {
    if (!holding) {
        return;
    }
    Bump(g_perf_counters.swarm_forced);
    for (Picture& picture : pictures) {
        picture.fate = nullptr; // Drawn
    }
    holding = false;
    // Waiting only costs time in a game that keeps asking for the work.
    if (++releases_in_a_row >= 4) {
        cooldown = Cooldown;
        releases_in_a_row = 0;
    }
}

} // namespace VideoCore
