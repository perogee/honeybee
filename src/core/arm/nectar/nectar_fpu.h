// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <bit>
#include <cmath>
#include <limits>
#include <type_traits>
#include "common/arch.h"
#include "common/common_types.h"

#if HONEYBEE_ARCH(x86_64)
#include <xmmintrin.h>
#endif

// The guest's floating-point rules on host arithmetic, with the same results as the JIT.
// Files using this must be compiled without contraction of a * b + c into fused operations.
namespace Core::Fpu {

constexpr u32 FPSCR_DN = 1u << 25;
constexpr u32 FPSCR_FZ = 1u << 24;
constexpr u32 FPSCR_VECTOR = 0x00370000; ///< LEN and STRIDE

/// The host's floating-point control state.
inline u64 HostMode() {
#if HONEYBEE_ARCH(x86_64)
    return _mm_getcsr();
#elif HONEYBEE_ARCH(arm64)
    u64 mode;
    asm volatile("mrs %0, fpcr" : "=r"(mode));
    return mode;
#else
    return 0;
#endif
}

inline void SetHostMode([[maybe_unused]] u64 mode) {
#if HONEYBEE_ARCH(x86_64)
    _mm_setcsr(static_cast<u32>(mode));
#elif HONEYBEE_ARCH(arm64)
    asm volatile("msr fpcr, %0" : : "r"(mode));
#endif
    asm volatile("" : : : "memory"); // Keep arithmetic on its side of the change.
}

/// The host state with the rounding mode and flush-to-zero setting of the guest's FPSCR.
constexpr u64 GuestMode([[maybe_unused]] u32 fpscr) {
#if HONEYBEE_ARCH(x86_64)
    constexpr std::array<u32, 4> rounding{0x0000, 0x4000, 0x2000, 0x6000};
    return 0x1F80 | rounding[(fpscr >> 22) & 3] | ((fpscr & FPSCR_FZ) != 0 ? 0x8040 : 0);
#else
    return fpscr & 0x03C00000; // DN, FZ and RMode are in the same place.
#endif
}

template <typename T>
using Bits = std::conditional_t<sizeof(T) == 4, u32, u64>;

template <typename T>
constexpr Bits<T> QuietBit = sizeof(T) == 4 ? Bits<T>{1} << 22 : static_cast<Bits<T>>(1ULL << 51);

/// The NaN that an operation on a and b gives. Hosts only agree on when the result is a NaN.
template <typename T>
[[gnu::cold, gnu::noinline]] T ResultNaN(u32 fpscr, T a, T b) {
    if ((fpscr & FPSCR_DN) == 0) {
        const auto is_signaling = [](T x) {
            return std::isnan(x) && (std::bit_cast<Bits<T>>(x) & QuietBit<T>) == 0;
        };
        for (const T x : {a, b}) {
            if (is_signaling(x)) {
                return std::bit_cast<T>(std::bit_cast<Bits<T>>(x) | QuietBit<T>);
            }
        }
        for (const T x : {a, b}) {
            if (std::isnan(x)) {
                return x;
            }
        }
    }
    return std::numeric_limits<T>::quiet_NaN();
}

template <typename T>
[[gnu::always_inline]] inline T CheckNaN(u32 fpscr, T result, T a, T b) {
    if (__builtin_expect(std::isnan(result), 0)) {
        return ResultNaN(fpscr, a, b);
    }
    return result;
}

template <typename T>
[[gnu::always_inline]] inline T Add(u32 fpscr, T a, T b) {
    return CheckNaN<T>(fpscr, a + b, a, b);
}
template <typename T>
[[gnu::always_inline]] inline T Sub(u32 fpscr, T a, T b) {
    return CheckNaN<T>(fpscr, a - b, a, b);
}
template <typename T>
[[gnu::always_inline]] inline T Mul(u32 fpscr, T a, T b) {
    return CheckNaN<T>(fpscr, a * b, a, b);
}
template <typename T>
[[gnu::always_inline]] inline T Div(u32 fpscr, T a, T b) {
    return CheckNaN<T>(fpscr, a / b, a, b);
}
template <typename T>
[[gnu::always_inline]] inline T Sqrt(u32 fpscr, T a) {
    return CheckNaN<T>(fpscr, std::sqrt(a), a, a);
}

/// Flips the sign of any value, NaN and denormals included.
template <typename T>
[[gnu::always_inline]] inline T Neg(T a) {
    return std::bit_cast<T>(std::bit_cast<Bits<T>>(a) ^ (Bits<T>{1} << (sizeof(T) * 8 - 1)));
}

template <typename To, typename From>
[[gnu::always_inline]] inline To Convert(u32 fpscr, From a) {
    const To result = static_cast<To>(a);
    if (__builtin_expect(std::isnan(result), 0) && (fpscr & FPSCR_DN) != 0) {
        return std::numeric_limits<To>::quiet_NaN();
    }
    return result;
}

/// Float to integer: saturates, and NaN gives 0.
template <typename Int>
[[gnu::always_inline]] inline u32 ToInt(double a, bool toward_zero) {
    if (!toward_zero) {
        a = std::nearbyint(a); // In the rounding mode of the FPSCR.
    }
    constexpr double low = std::numeric_limits<Int>::min();
    constexpr double high = std::numeric_limits<Int>::max();
    if (__builtin_expect(a >= low && a <= high, 1)) {
        return static_cast<u32>(static_cast<Int>(a));
    }
    if (std::isnan(a)) {
        return 0;
    }
    return static_cast<u32>(a < low ? std::numeric_limits<Int>::min()
                                    : std::numeric_limits<Int>::max());
}

} // namespace Core::Fpu
