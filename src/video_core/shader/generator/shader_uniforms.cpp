// Copyright 2023-2025 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <bit>
#include <cstring>
#include <utility>
#include "video_core/pica/shader_setup.h"
#include "video_core/shader/generator/shader_uniforms.h"

namespace Pica::Shader::Generator {

void VSPicaUniformData::SetFromRegs(const Pica::ShaderSetup& setup) {
    b = 0;
    for (u32 j = 0; j < setup.uniforms.b.size(); j++) {
        b |= setup.uniforms.b[j] << j;
    }
    for (u32 j = 0; j < setup.uniforms.i.size(); j++) {
        const auto& value = setup.uniforms.i[j];
        i[j] = Common::MakeVec<u32>(value.x, value.y, value.z, value.w);
    }
    for (u32 j = 0; j < setup.uniforms.f.size(); j++) {
        const auto& value = setup.uniforms.f[j];
        f[j] = Common::MakeVec<f32>(value.x.ToFloat32(), value.y.ToFloat32(), value.z.ToFloat32(),
                                    value.w.ToFloat32());
    }
}

bool VSPicaUniformData::SetWritten(Pica::ShaderSetup& setup) {
    bool changed = false;
    // As bits: -0 is another number than 0 to a program.
    const auto set = [&changed](auto& to, const auto& value) {
        static_assert(sizeof(to) == sizeof(value));
        if (std::memcmp(&to, &value, sizeof(to)) != 0) {
            to = value;
            changed = true;
        }
    };
    if (std::exchange(setup.others_written, false)) {
        u32 bits = 0;
        for (u32 j = 0; j < setup.uniforms.b.size(); j++) {
            bits |= u32{setup.uniforms.b[j]} << j;
        }
        set(b, bits);
        for (u32 j = 0; j < setup.uniforms.i.size(); j++) {
            const auto& value = setup.uniforms.i[j];
            set(i[j], Common::MakeVec<u32>(value.x, value.y, value.z, value.w));
        }
    }
    for (u32 word = 0; word < setup.floats_written.size(); ++word) {
        for (u64 written = std::exchange(setup.floats_written[word], 0); written != 0;
             written &= written - 1) {
            const u32 j = word * 64 + static_cast<u32>(std::countr_zero(written));
            if (j >= f.size()) {
                break;
            }
            const auto& value = setup.uniforms.f[j];
            set(f[j], Common::MakeVec<f32>(value.x.ToFloat32(), value.y.ToFloat32(),
                                           value.z.ToFloat32(), value.w.ToFloat32()));
        }
    }
    return changed;
}

} // namespace Pica::Shader::Generator
