// Copyright 2024 Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstring>
#include "common/settings.h"
#include "right_eye_disabler.h"
#include "video_core/gpu.h"
#include "video_core/gpu_impl.h"

namespace VideoCore {

bool RightEyeDisabler::ShouldAllowCmdQueueTrigger(PAddr addr, u32 size) {
    list_skipped = false;
    last_list = SwarmHold::ListKind::Other;
    if (!enabled || !enable_for_frame)
        return true;

    constexpr u32 top_screen_size = 0x00469000;
    constexpr u32 bottom_screen_size = 0x00464000;

    if (report_end_frame_pending) {
        ReportEndFrame();
        report_end_frame_pending = false;
    }
    cmd_queue_trigger_happened = true;

    auto guess = gpu.impl->front.GuessCmdRenderProperties(addr, size);
    // Both rules see every list.
    const bool seen = UnseenRenderList(size, guess.vp_height == top_screen_size, guess.paddr);
    if (guess.vp_height == top_screen_size && !top_screen_blocked) {
        if (!top_screen_transfered &&
            std::find(top_screen_bufs.begin(), top_screen_bufs.end(), guess.paddr) ==
                top_screen_bufs.end() &&
            top_screen_bufs.size() < top_screen_bufs.capacity()) {
            top_screen_bufs.push_back(guess.paddr);
        }
        top_screen_drawn = true;
        // Once last frame showed that it's the right eye, and only into the picture's buffers.
        if (top_screen_transfered && right_eye_follows &&
            std::find(top_screen_bufs.begin(), top_screen_bufs.end(), guess.paddr) !=
                top_screen_bufs.end()) {
            cmd_trigger_blocked = true;
            return false;
        }
    } else if (guess.vp_height == bottom_screen_size && top_screen_transfered &&
               !top_screen_blocked && guess.paddr == top_screen_buf) {
        other_drawing = true;
    }

    cmd_trigger_blocked = !seen;
    list_skipped = !seen;
    return seen;
}
bool RightEyeDisabler::ShouldAllowDisplayTransfer(PAddr src_address, size_t size, u64 output) {
    const u32 output_size = static_cast<u32>(output);
    if (!enabled || !enable_for_frame)
        return true;

    if (size >= 400 && !top_screen_blocked) {
        if (top_screen_transfered && src_address == top_screen_buf) {
            // The picture's buffer again: the right eye, or something else that's drawn there.
            // The right eye is copied like the left one; a copy of another size (the lower
            // screen, drawn in the same buffer at the same viewport) isn't it, and neither is one
            // in another format (the picture again, to piece it together).
            const bool was_blocking = right_eye_follows;
            right_eye_follows = !other_drawing && output == top_screen_output;
            top_screen_blocked = true; // Whatever comes next stays.
            if (was_blocking && right_eye_follows) {
                return false;
            }
        } else if (top_screen_drawn && !top_screen_transfered &&
                   std::find(top_screen_bufs.begin(), top_screen_bufs.end(), src_address) !=
                       top_screen_bufs.end()) {
            top_screen_buf = src_address;
            top_screen_output = output;
            top_screen_transfered = true;
        }
    }

    if (cmd_queue_trigger_happened)
        display_tranfer_happened = true;
    return true;
}
bool RightEyeDisabler::UnseenRenderList(u32 size, bool top_screen, PAddr color) {
    if (!top_screen) {
        if (in_render && color == render_color) {
            if (color_cleared) {
                in_render = false; // Something else is drawn in that buffer now.
            } else if (Render* render = FindRender(frame_number, 0xffffffff)) {
                render->used = true; // Drawn over: what it drew may still show.
            }
        }
        return true;
    }
    auto& renders = frame_renders.back().second;
    last_list = SwarmHold::ListKind::Picture;
    if (!in_render || color != render_color || color_cleared) {
        last_list = SwarmHold::ListKind::NewPicture;
        const u32 index = static_cast<u32>(renders.size());
        skipping = cooldown == 0 && index < skip_plan.size() && skip_plan[index] == size;
        renders.push_back({.first_size = size, .skipped = skipping});
        in_render = true;
        render_color = color;
        color_cleared = false;
    }
    return !skipping;
}

RightEyeDisabler::Render* RightEyeDisabler::FindRender(u64 frame, u32 index) {
    for (auto& [number, renders] : frame_renders) {
        if (number == frame && !renders.empty()) {
            return index == 0xffffffff ? &renders.back()
                                       : (index < renders.size() ? &renders[index] : nullptr);
        }
    }
    return nullptr;
}

bool RightEyeDisabler::MarkOutputs(PAddr start, PAddr end, Mark mark) {
    bool skipped_shown = false;
    const auto& current = frame_renders.back();
    const bool by_render = mark == Mark::Read && in_render && !current.second.empty();
    const std::pair<u64, u32> reader{current.first, static_cast<u32>(current.second.size()) - 1};
    for (const Output& output : outputs) {
        if (output.start < end && start < output.end) {
            const std::pair<u64, u32> owner{output.frame, output.render};
            Render* render = FindRender(owner.first, owner.second);
            if (!render || (by_render && owner == reader)) {
                continue; // Its own pictures, read again to make the next ones
            }
            if (by_render) {
                if (std::find(render->users.begin(), render->users.end(), reader) ==
                    render->users.end()) {
                    render->users.push_back(reader);
                }
                continue;
            }
            const bool shown = mark == Mark::Shown;
            (shown ? render->shown : render->used) = true;
            if (shown && render->skipped) {
                // A skipped picture is shown after all, as in some transitions: draw everything
                // until the frames settle again.
                cooldown = SettledFrames + AgreeingFrames + 1;
                skip_plan.clear();
                skipped_shown = true;
            }
        }
    }
    return skipped_shown;
}

void RightEyeDisabler::HoldPicture(PAddr from, PAddr to, u32 size) {
    gpu.ReleaseHeldWork(); // It's shown at the next refresh, so it can't wait.
    gpu.Hold(from, size, Pica::RegionUse::CopySource);
    gpu.Hold(to, size, Pica::RegionUse::Output);
    gpu.PushWork([this, from, to, size] {
        auto* rasterizer = gpu.impl->rasterizer;
        rasterizer->FlushRegion(from, size);
        rasterizer->FlushRegion(to, size);
        u8* const dst = gpu.impl->memory.GetPhysicalPointer(to);
        const u8* const src = gpu.impl->memory.GetPhysicalPointer(from);
        if (dst && src) {
            std::memcpy(dst, src, size);
            rasterizer->InvalidateRegion(to, size);
        }
    });
}

void RightEyeDisabler::OnDraw(const std::array<PAddr, 3>& textures) {
    for (const PAddr texture : textures) {
        if (texture != 0) {
            MarkOutputs(texture, texture + 1, Mark::Read);
        }
    }
}

void RightEyeDisabler::OnRead(PAddr addr, u32 size) {
    MarkOutputs(addr, addr + size, Mark::CpuRead);
}

void RightEyeDisabler::OnFill(PAddr start, PAddr end) {
    if (in_render && start <= render_color && render_color < end) {
        color_cleared = true;
    }
    std::erase_if(outputs, [&](const Output& o) { return start <= o.start && o.end <= end; });
}

void RightEyeDisabler::OnCopy(PAddr src_start, PAddr src_end, PAddr dst_start, PAddr dst_end) {
    MarkOutputs(src_start, src_end, Mark::Read);
    // Copies made by a render of this frame, kept in video memory or not
    if (!in_render || frame_renders.back().second.empty()) {
        return;
    }
    std::erase_if(outputs,
                  [&](const Output& o) { return dst_start <= o.start && o.end <= dst_end; });
    auto& renders = frame_renders.back().second;
    renders.back().has_output = true;
    outputs.push_back({dst_start, dst_end, frame_number, static_cast<u32>(renders.size() - 1)});
    if (outputs.size() > 64) {
        outputs.pop_front();
    }
}

void RightEyeDisabler::OnSwap(u32 screen, PAddr left, PAddr right, u32 stride, u32 format) {
    const u32 height = screen == 0 ? 400 : 320;
    const u32 size = stride * height;
    if (screen == 0) {
        skipped_made.clear();
    }
    bool skipped_shown = MarkOutputs(left, left + size, Mark::Shown);
    if (right != 0 && right != left) {
        skipped_shown |= MarkOutputs(right, right + size, Mark::Shown);
    }
    if (screen == 0) {
        flow.SetEnabled(enabled && Settings::values.disable_right_eye_render.GetValue());
        const PAddr right_end = right != 0 ? right + size : 0;
        skipped_shown |= flow.OnTopScreen({left, left + size}, {right, right_end});
    } else {
        if (flow.OnLowerScreen({left, left + size}) && shown_lower != 0 &&
            shown_lower_size == size &&
            (shown_lower + size <= left || left + size <= shown_lower)) {
            HoldPicture(shown_lower, left, size);
        }
        shown_lower = left;
        shown_lower_size = size;
    }
    if (screen == 0) {
        // The picture it holds wasn't drawn: show the last one again instead, as a frame that
        // took longer.
        if (skipped_shown && shown_left != 0 && shown_stride == stride && shown_format == format &&
            (shown_left + size <= left || left + size <= shown_left)) {
            HoldPicture(shown_left, left, size);
            if (right != 0 && right != left) {
                HoldPicture(shown_left, right, size);
            }
        }
        shown_left = left;
        shown_stride = stride;
        shown_format = format;
        EndUnseenFrame();
    }
}

bool RightEyeDisabler::SkipCopy(PAddr src_start, PAddr src_end, PAddr dst_start, PAddr dst_end) {
    if (skipped_made.empty()) {
        return false;
    }
    const bool skipped = std::any_of(skipped_made.begin(), skipped_made.end(), [&](const auto& m) {
        return m.first < src_end && src_start < m.second;
    });
    if (skipped && skipped_made.size() < 64) {
        skipped_made.emplace_back(dst_start, dst_end);
    }
    return skipped;
}

void RightEyeDisabler::OnListRan(PAddr color_start, PAddr color_end) {
    if (list_skipped && skipped_made.size() < 64) {
        skipped_made.emplace_back(color_start, color_end);
    }
}

void RightEyeDisabler::OnList() {
    if (!list_skipped) {
        skipped_made.clear();
    }
}

bool RightEyeDisabler::Unseen(u64 frame, u32 index, int depth) {
    const Render* render = FindRender(frame, index);
    if (!render || depth > 8 || !render->has_output || render->shown || render->used) {
        return false;
    }
    for (const auto& [user_frame, user_index] : render->users) {
        if (!Unseen(user_frame, user_index, depth + 1)) {
            return false;
        }
    }
    return true;
}

void RightEyeDisabler::EndUnseenFrame() {
    constexpr std::size_t Kept = 7;
    if (cooldown > 0) {
        --cooldown;
    }
    in_render = false;
    skipping = false;
    skip_plan.clear();
    if (frame_renders.size() >= SettledFrames + AgreeingFrames) {
        // Renders that were copied out, then never shown nor read, in the same place of several
        // settled frames in a row, began by the same list
        const std::size_t newest = frame_renders.size() - 1 - SettledFrames;
        const auto& model = frame_renders[newest].second;
        for (std::size_t i = 0; i < model.size(); ++i) {
            bool unseen = true;
            for (std::size_t f = newest + 1 - AgreeingFrames; f <= newest && unseen; ++f) {
                const auto& renders = frame_renders[f].second;
                unseen = renders.size() == model.size() && renders[i].draws >= MinDraws &&
                         Unseen(frame_renders[f].first, static_cast<u32>(i), 0) &&
                         renders[i].first_size == model[i].first_size;
            }
            skip_plan.push_back(unseen ? model[i].first_size : 0);
        }
    }
    ++frame_number;
    frame_renders.emplace_back(frame_number, std::vector<Render>{});
    if (frame_renders.size() > Kept) {
        frame_renders.pop_front();
    }
    const u64 oldest = frame_renders.front().first;
    std::erase_if(outputs, [&](const Output& o) { return o.frame < oldest; });
}

void RightEyeDisabler::ReportEndFrame() {
    if (!enabled)
        return;

    enable_for_frame = Settings::values.disable_right_eye_render.GetValue();

    if (display_tranfer_happened) {
        top_screen_drawn = false;
        top_screen_transfered = false;
        top_screen_blocked = false;
        cmd_queue_trigger_happened = false;
        cmd_trigger_blocked = false;
        display_tranfer_happened = false;
        top_screen_buf = 0;
        top_screen_bufs.clear();
        other_drawing = false;
    } else {
        report_end_frame_pending = true;
    }
}
} // namespace VideoCore
