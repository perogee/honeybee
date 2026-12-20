// Copyright 2023 Citra Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <boost/predef.h>

#define HONEYBEE_ARCH(NAME) (HONEYBEE_ARCH_##NAME)

#define HONEYBEE_ARCH_x86_64 BOOST_ARCH_X86_64
#define HONEYBEE_ARCH_arm64                                                                        \
    (BOOST_ARCH_ARM >= BOOST_VERSION_NUMBER(8, 0, 0) && BOOST_ARCH_WORD_BITS == 64)

// The CPU and shader JITs. The iPhone app has none (ENABLE_JIT off): apps there can't make machine
// code while they run.
#if (HONEYBEE_ARCH(x86_64) || HONEYBEE_ARCH(arm64)) && !defined(HONEYBEE_NO_JIT)
#define HONEYBEE_HAS_JIT 1
#else
#define HONEYBEE_HAS_JIT 0
#endif
