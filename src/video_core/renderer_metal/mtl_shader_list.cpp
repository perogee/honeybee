// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstring>
#include <memory>
#include <type_traits>
#include "common/file_util.h"
#include "common/hash.h"
#include "video_core/pica/regs_internal.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/renderer_metal/mtl_shader_list.h"

namespace Metal {

namespace {

using Pica::Shader::FSConfig;
using Pica::Shader::Generator::PicaVSConfig;

struct Header {
    std::array<char, 8> name{'H', 'B', 'S', 'H', 'A', 'D', 'E', 'R'};
    u32 version = 1;
    u32 key_size = sizeof(PipelineKey);
    u32 layout_size = sizeof(VertexLayout);
    u32 programs = 0;
    u32 layouts = 0;
    u32 shaders = 0;
    u64 fragment_settings = FSConfig::StructHash();
    u64 vertex_settings = Pica::Shader::Generator::PicaVSConfigState::StructHash();
};

static_assert(std::is_trivially_copyable_v<FSConfig> &&
              std::is_trivially_copyable_v<PipelineKey> &&
              std::is_trivially_copyable_v<VertexLayout>);

/// More than any game has: a damaged file can't ask for all of the memory.
constexpr u32 Most = 1 << 16;

class Writer {
public:
    template <typename T>
    void Put(const T& value) {
        PutBytes(&value, sizeof(value));
    }
    template <typename T>
    void PutAll(const std::vector<T>& values) {
        Put(static_cast<u32>(values.size()));
        PutBytes(values.data(), values.size() * sizeof(T));
    }
    void PutBytes(const void* data, std::size_t size) {
        const u8* const bytes = static_cast<const u8*>(data);
        out.insert(out.end(), bytes, bytes + size);
    }
    std::vector<u8> out;
};

class Reader {
public:
    explicit Reader(const std::vector<u8>& data_) : data{data_} {}

    template <typename T>
    bool Take(T& value) {
        return TakeBytes(&value, sizeof(value));
    }
    template <typename T>
    bool TakeAll(std::vector<T>& values, u32 most) {
        u32 size = 0;
        if (!Take(size) || size > most || size * sizeof(T) > data.size() - at) {
            return false;
        }
        values.resize(size);
        return TakeBytes(values.data(), size * sizeof(T));
    }
    bool TakeBytes(void* to, std::size_t size) {
        if (size > data.size() - at) {
            return false;
        }
        if (size != 0) {
            std::memcpy(to, data.data() + at, size);
        }
        at += size;
        return true;
    }
    bool IsAtEnd() const {
        return at == data.size();
    }

private:
    const std::vector<u8>& data;
    std::size_t at = 0;
};

} // Anonymous namespace

bool ShaderList::Write(const std::string& path) const {
    Writer writer;
    Header header{};
    header.programs = static_cast<u32>(programs.size());
    header.layouts = static_cast<u32>(layouts.size());
    header.shaders = static_cast<u32>(shaders.size());
    writer.Put(header);
    for (const Program& program : programs) {
        writer.Put(program.config.state);
        writer.PutAll(program.code);
        writer.PutAll(program.swizzles);
    }
    for (const VertexLayout& layout : layouts) {
        writer.Put(layout);
    }
    for (const Shader& shader : shaders) {
        writer.Put(shader.config);
        writer.PutAll(shader.keys);
    }
    writer.Put(Common::ComputeHash64(writer.out.data(), writer.out.size()));
    // Under another name until it's whole
    const std::string part = path + ".part";
    {
        FileUtil::IOFile file{part, "wb"};
        if (!file.IsOpen() || file.WriteBytes(writer.out.data(), writer.out.size()) !=
                                  writer.out.size()) {
            return false;
        }
    }
    FileUtil::Delete(path);
    return FileUtil::Rename(part, path);
}

std::optional<ShaderList> ShaderList::Read(const std::string& path) {
    if (!FileUtil::Exists(path)) {
        return std::nullopt;
    }
    std::vector<u8> data;
    {
        FileUtil::IOFile file{path, "rb"};
        if (!file.IsOpen()) {
            return std::nullopt;
        }
        data.resize(file.GetSize());
        if (file.ReadBytes(data.data(), data.size()) != data.size()) {
            return std::nullopt;
        }
    }
    u64 hash = 0;
    if (data.size() < sizeof(hash)) {
        return std::nullopt;
    }
    std::memcpy(&hash, data.data() + data.size() - sizeof(hash), sizeof(hash));
    data.resize(data.size() - sizeof(hash));
    if (hash != Common::ComputeHash64(data.data(), data.size())) {
        return std::nullopt;
    }
    Reader reader{data};
    Header header{};
    const Header mine{};
    if (!reader.Take(header) || header.name != mine.name || header.version != mine.version ||
        header.key_size != mine.key_size || header.layout_size != mine.layout_size ||
        header.fragment_settings != mine.fragment_settings ||
        header.vertex_settings != mine.vertex_settings || header.programs > Most ||
        header.layouts > Most || header.shaders > Most) {
        return std::nullopt;
    }
    ShaderList list;
    for (u32 i = 0; i < header.programs; ++i) {
        Program& program = list.programs.emplace_back();
        if (!reader.Take(program.config.state) ||
            !reader.TakeAll(program.code, Pica::MAX_PROGRAM_CODE_LENGTH) ||
            !reader.TakeAll(program.swizzles, Pica::MAX_SWIZZLE_DATA_LENGTH)) {
            return std::nullopt;
        }
    }
    for (u32 i = 0; i < header.layouts; ++i) {
        if (!reader.Take(list.layouts.emplace_back())) {
            return std::nullopt;
        }
    }
    const auto registers = std::make_unique<Pica::RegsInternal>();
    const FSConfig any{*registers}; // It can't be empty.
    for (u32 i = 0; i < header.shaders; ++i) {
        Shader& shader = list.shaders.emplace_back(Shader{any, {}});
        if (!reader.Take(shader.config) || !reader.TakeAll(shader.keys, Most)) {
            return std::nullopt;
        }
    }
    return reader.IsAtEnd() ? std::optional{std::move(list)} : std::nullopt;
}

} // namespace Metal
