/* This file is part of the dynarmic project.
 * SPDX-License-Identifier: 0BSD
 */

// Ahead-of-time compilation is only implemented by the x64 backend. Here nothing is ever discovered
// or compiled, so everything is compiled on demand.

#include "dynarmic/interface/A32/a32.h"
#include "dynarmic/interface/compile_stats.h"

namespace Dynarmic {

CompileStats& GetCompileStats() {
    static CompileStats stats;
    return stats;
}

}  // namespace Dynarmic

namespace Dynarmic::A32 {

struct AotCompilerImpl {};

AotCompiler::AotCompiler(std::unique_ptr<AotCompilerImpl> impl_)
        : impl(std::move(impl_)) {}

AotCompiler::~AotCompiler() = default;

bool AotCompiler::Compile(std::uint64_t, std::vector<std::uint64_t>&) {
    return false;
}

std::uint64_t Jit::LocationFor(std::uint32_t, bool) const {
    return 0;
}

std::vector<DiscoveredBlock> Jit::DiscoverBlocks(const std::vector<std::uint64_t>&, std::size_t, const std::function<bool(std::uint64_t)>&) {
    return {};
}

void Jit::SetCompileLog(std::vector<std::uint64_t>*) {}

void Jit::SetMissCallback(MissCallback) {}

std::unique_ptr<AotCompiler> Jit::CreateAotCompiler(std::size_t, TranslateCallbacks*) {
    return std::unique_ptr<AotCompiler>(new AotCompiler(std::make_unique<AotCompilerImpl>()));
}

std::size_t Jit::AdoptAotBlocks(std::size_t) {
    return 0;
}

void Jit::ReserveBlocks(std::size_t) {}

}  // namespace Dynarmic::A32
