// This file is part of the mcl project.
// Copyright (c) 2022 merryhime
// SPDX-License-Identifier: MIT

#include "mcl/assert.hpp"

#include <cstdio>
#include <exception>
#include <string>

#include <fmt/format.h>

namespace mcl {

namespace {
thread_local bool assertions_throw = false;
}  // namespace

AssertionsThrow::AssertionsThrow()
        : previous(assertions_throw)
{
    assertions_throw = true;
}

AssertionsThrow::~AssertionsThrow()
{
    assertions_throw = previous;
}

}  // namespace mcl

namespace mcl::detail {

[[noreturn]] void assert_terminate_impl(const char* expr_str, fmt::string_view msg, fmt::format_args args)
{
    if (assertions_throw) {
        throw assertion_failure{fmt::format("assertion failed: {}: {}", expr_str, fmt::vformat(msg, args))};
    }
    fmt::print(stderr, "assertion failed: {}\nMessage:", expr_str);
    fmt::vprint(stderr, msg, args);
    std::fflush(stderr);
    std::terminate();
}

}  // namespace mcl::detail
