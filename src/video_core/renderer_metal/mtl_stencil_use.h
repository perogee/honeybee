// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include "common/common_types.h"
#include "video_core/pica/regs_framebuffer.h"

namespace Metal {

/// The depth and stencil tests, which Metal keeps in an object of their own.
struct DepthStencilKey { // No padding: hashed as bytes
    using CompareFunc = Pica::FramebufferRegs::CompareFunc;
    using StencilAction = Pica::FramebufferRegs::StencilAction;

    u8 depth_test = 0; ///< Off means always passing and never writing.
    u8 depth_write = 0;
    u8 stencil_test = 0;
    u8 read_mask = 0;
    u8 write_mask = 0;
    u8 pad[3]{};
    CompareFunc depth_func{};
    CompareFunc stencil_func{};
    StencilAction stencil_fail{};
    StencilAction depth_fail{};
    StencilAction depth_pass{};

    bool operator==(const DepthStencilKey&) const = default;

    /// The bits of the stencil buffer that a draw may change
    u8 BitsWritten() const {
        const bool writes = stencil_test && (stencil_fail != StencilAction::Keep ||
                                             depth_fail != StencilAction::Keep ||
                                             depth_pass != StencilAction::Keep);
        return writes ? write_mask : 0;
    }

    /// Those it reads, or leaves something other than zeros in
    u8 BitsNeeded(u8 reference) const {
        if (!stencil_test) {
            return 0;
        }
        u8 bits = stencil_func == CompareFunc::Always || stencil_func == CompareFunc::Never
                      ? 0
                      : read_mask;
        for (const StencilAction action : {stencil_fail, depth_fail, depth_pass}) {
            switch (action) {
            case StencilAction::Keep:
            case StencilAction::Zero:
                break;
            case StencilAction::Replace:
                bits |= reference & write_mask;
                break;
            case StencilAction::Increment:
            case StencilAction::Decrement:
                return 0xFF; // They stop at the ends of the whole value.
            default:
                bits |= write_mask;
                break;
            }
        }
        return bits;
    }

    /// Also leaves out what is marked with one of the bits, which the draw itself doesn't use.
    /// Returns false if one test can't do both.
    bool LeaveOutMarked(u8 mark, u8 all_marks, u8& reference) {
        if (!stencil_test) {
            *this = {.depth_test = depth_test,
                     .depth_write = depth_write,
                     .stencil_test = 1,
                     .read_mask = mark,
                     .depth_func = depth_func,
                     .stencil_func = CompareFunc::Equal};
            reference = 0;
            return true;
        }
        if (((BitsWritten() | BitsNeeded(reference)) & all_marks) != 0) {
            return false;
        }
        if (stencil_func == CompareFunc::Always) {
            read_mask = 0;
            stencil_fail = StencilAction::Keep; // Nothing failed before.
        } else if (stencil_func != CompareFunc::Equal || stencil_fail != StencilAction::Keep) {
            return false;
        }
        stencil_func = CompareFunc::Equal;
        read_mask |= mark;
        reference &= ~all_marks;
        return true;
    }
};

/// Which of the stencil buffer's bits the game has no use for, so that they can mark pixels.
class StencilUse {
public:
    void Use(u8 bits, u64 frame) {
        for (u32 i = 0; i < 8; ++i) {
            if ((bits >> i & 1) != 0) {
                last_used[i] = frame;
            }
        }
    }

    /// How many of the top bits weren't used for a while
    u32 FreeBits(u64 frame) const {
        constexpr u64 Unused = 300; // Frames
        u32 free = 0;
        while (free < 8 && frame >= last_used[7 - free] + Unused) {
            ++free;
        }
        return free;
    }

private:
    std::array<u64, 8> last_used{};
};

} // namespace Metal
