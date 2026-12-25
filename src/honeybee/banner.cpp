// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string_view>
#include "core/loader/loader.h"
#include "honeybee/banner.h"
#include "video_core/texture/texture_decode.h"

namespace Honeybee {

namespace {

using Vec3 = std::array<float, 3>;
/// Three rows of four
using Matrix = std::array<float, 12>;

// Far more than any banner has. They keep damaged ones from taking forever.
constexpr u32 MostEntries = 1024;
constexpr u32 MostCorners = 65536;
constexpr std::size_t MostMeshes = 256;
constexpr std::size_t MostAttributes = 16;
constexpr std::size_t MostKeys = 65536;
constexpr std::size_t MostLightCurves = 1024;
constexpr std::size_t MostLetters = 256;
constexpr std::size_t MostWork = 128 * 1024 * 1024; ///< About as many bytes of results

// Reading -----------------------------------------------------------------------------------------

/// Reads anywhere in the data. What's outside of it is zero.
class Reader {
public:
    explicit Reader(const std::vector<u8>& data_) : data{data_} {}

    template <typename T>
    T Get(std::size_t at) const {
        T value{};
        if (at < data.size() && data.size() - at >= sizeof(T)) {
            std::memcpy(&value, data.data() + at, sizeof(T));
        }
        return value;
    }
    u32 Word(std::size_t at) const {
        return Get<u32>(at);
    }
    float Float(std::size_t at) const {
        const float value = Get<float>(at);
        return std::isfinite(value) ? value : 0;
    }
    template <std::size_t N>
    std::array<float, N> Floats(std::size_t at) const {
        std::array<float, N> values;
        for (std::size_t i = 0; i < N; ++i) {
            values[i] = Float(at + 4 * i);
        }
        return values;
    }
    /// Takes from what a scene may cost in all, since its lists can name the same thing again and
    /// again. False once that's used up.
    bool Spend(std::size_t work) const {
        left = work <= left ? left - work : 0;
        return left > 0;
    }
    /// Offsets count from where they are. 0 is nothing.
    std::size_t Follow(std::size_t at) const {
        const s32 offset = Get<s32>(at);
        return offset == 0 ? 0 : at + offset;
    }
    std::string Text(std::size_t at) const {
        std::string text;
        while (at != 0 && at < data.size() && data[at] != 0 && text.size() < MostLetters) {
            text.push_back(static_cast<char>(data[at++]));
        }
        return text;
    }
    /// A count and an offset to as many offsets
    std::vector<std::size_t> List(std::size_t at) const {
        std::vector<std::size_t> items;
        const u32 count = Word(at);
        const std::size_t first = Follow(at + 4);
        if (first != 0 && count <= MostEntries && Spend(count * sizeof(items[0]))) {
            for (u32 i = 0; i < count; ++i) {
                items.push_back(Follow(first + 4 * i));
            }
        }
        return items;
    }
    struct Named {
        std::string name;
        std::size_t at;
    };
    /// A count and an offset to a dictionary
    std::vector<Named> Dictionary(std::size_t at) const {
        std::vector<Named> items;
        const u32 count = Word(at);
        const std::size_t start = Follow(at + 4);
        if (start != 0 && count <= MostEntries && Is(start, "DICT") &&
            Spend(count * (sizeof(Named) + MostLetters))) {
            for (u32 i = 0; i < count; ++i) {
                const std::size_t entry = start + 0x1C + 0x10 * i;
                items.push_back({Text(Follow(entry + 8)), Follow(entry + 12)});
            }
        }
        return items;
    }
    bool Is(std::size_t at, std::string_view magic) const {
        return at < data.size() && data.size() - at >= magic.size() &&
               std::memcmp(data.data() + at, magic.data(), magic.size()) == 0;
    }
    /// How many bytes there are from there on
    std::size_t Left(std::size_t at) const {
        return at < data.size() ? data.size() - at : 0;
    }
    const u8* Bytes(std::size_t at, std::size_t size) const {
        return at <= data.size() && data.size() - at >= size ? data.data() + at : nullptr;
    }

private:
    const std::vector<u8>& data;
    mutable std::size_t left = MostWork;
};

/// Undoes the compression of a banner's scenes; empty if something's wrong with it.
std::vector<u8> Unpack(const std::vector<u8>& data, std::size_t at) {
    constexpr u32 MostBytes = 16 * 1024 * 1024;
    const Reader in{data};
    const u32 head = in.Word(at);
    const u32 size = head >> 8;
    if ((head & 0xFF) != 0x11 || size == 0 || size > MostBytes) {
        return {};
    }
    at += 4;
    std::vector<u8> out;
    out.reserve(size);
    while (out.size() < size && at < data.size()) {
        const u8 flags = data[at++];
        for (int bit = 7; bit >= 0 && out.size() < size && at < data.size(); --bit) {
            if (!((flags >> bit) & 1)) {
                out.push_back(data[at++]);
                continue;
            }
            const auto byte = [&](int i) -> u32 { return in.Get<u8>(at + i); };
            u32 length;
            u32 back;
            switch (byte(0) >> 4) {
            case 0:
                length = ((byte(0) << 4) | (byte(1) >> 4)) + 0x11;
                back = (((byte(1) & 0xF) << 8) | byte(2)) + 1;
                at += 3;
                break;
            case 1:
                length = (((byte(0) & 0xF) << 12) | (byte(1) << 4) | (byte(2) >> 4)) + 0x111;
                back = (((byte(2) & 0xF) << 8) | byte(3)) + 1;
                at += 4;
                break;
            default:
                length = (byte(0) >> 4) + 1;
                back = (((byte(0) & 0xF) << 8) | byte(1)) + 1;
                at += 2;
                break;
            }
            if (back > out.size()) {
                return {};
            }
            for (u32 i = 0; i < length && out.size() < size; ++i) {
                out.push_back(out[out.size() - back]);
            }
        }
    }
    return out.size() == size ? out : std::vector<u8>{};
}

std::optional<BannerTexture> ReadTexture(const Reader& in, std::size_t at,
                                         const std::string& name) {
    constexpr u32 Image = 0x20000011;
    constexpr u32 Cube = 0x20000009;
    constexpr u32 LargestSide = 1024;
    const u32 type = in.Word(at);
    if ((type != Image && type != Cube) || !in.Is(at + 4, "TXOB")) {
        return std::nullopt;
    }
    Pica::Texture::TextureInfo info{};
    info.height = in.Word(at + 0x18);
    info.width = in.Word(at + 0x1C);
    const u32 format = in.Word(at + 0x34);
    const auto is_side = [](u32 side) {
        return side >= 8 && side <= LargestSide && (side & (side - 1)) == 0;
    };
    if (!is_side(info.width) || !is_side(info.height) || format > 13) {
        return std::nullopt;
    }
    info.format = static_cast<Pica::TexturingRegs::TextureFormat>(format);
    info.SetDefaultStride();
    BannerTexture texture{name, static_cast<int>(info.width), static_cast<int>(info.height),
                          type == Image ? 1 : 6, {}};
    const std::size_t size = std::size_t{4} * info.width * info.height * texture.sides;
    if (!in.Spend(size)) {
        return std::nullopt;
    }
    texture.rgba.reserve(size);
    for (int side = 0; side < texture.sides; ++side) {
        const std::size_t pixels = type == Image ? at + 0x3C : in.Follow(at + 0x38 + 4 * side);
        const std::size_t start = in.Follow(pixels + 0x0C);
        const u8* const source =
            start == 0 ? nullptr : in.Bytes(start, info.stride * (info.height / 8));
        if (!source) {
            return std::nullopt;
        }
        for (u32 y = 0; y < info.height; ++y) {
            for (u32 x = 0; x < info.width; ++x) {
                const auto color =
                    Pica::Texture::LookupTexture(source, x, info.height - 1 - y, info);
                texture.rgba.insert(texture.rgba.end(),
                                    {color.r(), color.g(), color.b(), color.a()});
            }
        }
    }
    return texture;
}

/// The chip's settings, with the chip's numbers
BannerMaterial::Light ReadMaterialLight(const Reader& in, std::size_t shader,
                                        const std::vector<BannerLightCurve>& curves) {
    using Light = BannerMaterial::Light;
    Light light;
    const u32 flags = in.Word(shader + 0x10);
    const u32 config = in.Word(shader + 0x14);
    const u32 edges = in.Word(shader + 0x18);
    light.edge_of_light = edges & 1;
    light.edge_of_shine = edges & 2;
    light.shine_needs_light = flags & 1;
    light.soft_shine0 = flags & 8;
    light.soft_shine1 = flags & 0x10;
    if (in.Word(shader + 0x20) == 1) {
        light.bumps = std::min<u32>(in.Word(shader + 0x1C), 2);
        light.bumps_need_height = in.Word(shader + 0x24) != 0;
    }
    // Not every curve works with every setting.
    const bool all_colors = config == 4 || config == 5 || config >= 7;
    const bool colors = flags & 0x20;
    const std::array<bool, Light::CurveCount> works{
        colors && config != 3,
        colors && all_colors,
        colors && all_colors,
        (flags & 2) && config != 1,
        (flags & 4) && config != 0 && config != 1 && config != 5,
        config != 0 && config != 2 && config != 4,
    };
    const std::size_t list = in.Follow(shader + 0x28);
    for (std::size_t i = 0; list != 0 && i < works.size(); ++i) {
        const std::size_t use = in.Follow(list + 4 * i);
        const std::size_t table = use == 0 ? 0 : in.Follow(use + 8);
        if (!works[i] || table == 0) {
            continue;
        }
        const std::string name =
            in.Text(in.Follow(table + 4)) + "/" + in.Text(in.Follow(table + 8));
        const auto found = std::ranges::find(curves, name, &BannerLightCurve::name);
        if (found == curves.end()) {
            continue;
        }
        constexpr std::array<float, 8> Scales{1, 2, 4, 8, 1, 1, 0.25f, 0.5f};
        light.curves[i] = {static_cast<int>(found - curves.begin()),
                           static_cast<int>(in.Word(use)), Scales[in.Word(use + 4) & 7]};
    }
    return light;
}

BannerMaterial ReadMaterial(const Reader& in, std::size_t at, const std::string& name,
                            const Banner& banner) {
    const auto& textures = banner.textures;
    BannerMaterial material;
    material.name = name;
    const u32 flags = in.Word(at + 0x18);
    material.lit = flags & 1;
    material.lit_by_sky = flags & 4;
    material.coordinates_style = in.Word(at + 0x1C);
    material.layer = in.Word(at + 0x20);
    for (std::size_t i = 0; i < material.colors.size(); ++i) {
        material.colors[i] = in.Floats<4>(at + 0x24 + 16 * i);
    }
    const u32 culling = in.Word(at + 0x108);
    material.cull = culling == 0 ? 1 : culling == 1 ? 2 : 0;
    const u32 depth = in.Word(at + 0x118);
    material.depth_test = depth & 1;
    material.depth_write = depth & 2;
    material.depth_compare = (in.Word(at + 0x11C) >> 4) & 7;
    material.blends = in.Word(at + 0x12C) != 0;
    material.blend_factors = in.Word(at + 0x148);
    material.blend_equation = material.blend_factors & 0x707;

    const u32 used = std::min<u32>(in.Word(at + 0x168), 3);
    for (u32 i = 0; i < used; ++i) {
        const std::size_t place = at + 0x16C + 0x58 * i;
        auto& coordinates = material.coordinates[i];
        coordinates.source = std::min<u32>(in.Word(place), 2);
        coordinates.mapping = in.Word(place + 4);
        coordinates.scale = in.Floats<2>(place + 0x10);
        coordinates.turn = in.Float(place + 0x18);
        coordinates.shift = in.Floats<2>(place + 0x1C);
    }
    if (used < 3) {
        material.texture_coordinates[2] = 1; // The chip has the last two textures share them.
    }
    for (std::size_t i = 0; i < 3; ++i) {
        const std::size_t mapper = in.Follow(at + 0x274 + 4 * i);
        const std::size_t texture = mapper == 0 ? 0 : in.Follow(mapper + 8);
        if (texture == 0) {
            continue;
        }
        const std::string wanted = in.Text(in.Follow(texture + 0x18));
        const auto found = std::ranges::find(textures, wanted, &BannerTexture::name);
        if (found != textures.end()) {
            material.textures[i].index = static_cast<int>(found - textures.begin());
        }
        // The chip's commands for the texture: the third value is its settings.
        material.textures[i].config = in.Word(mapper + 0x24);
    }

    const std::size_t shader = in.Follow(at + 0x288);
    if (shader != 0) {
        for (std::size_t i = 0; i < material.stages.size(); ++i) {
            const std::size_t place = shader + 0x2C + 0x1C * i;
            // In the file, the constants come first, then the others.
            constexpr std::array<int, 11> Which{5, 6, 7, 8, 9, 10, 0, 1, 2, 3, 4};
            material.stages[i] = {in.Word(place + 4), in.Word(place + 0xC), in.Word(place + 0x10),
                                  in.Word(place + 0x18), Which[std::min<u32>(in.Word(place), 10)]};
        }
        material.alpha_test = in.Word(shader + 0xD4);
        material.buffer_color = in.Word(shader + 0xDC);
        material.buffer_updates = in.Word(shader + 0xE4);
        material.light = ReadMaterialLight(in, shader, banner.light_curves);
    }
    return material;
}

/// One kind of value for all corners
struct Attribute {
    u32 name = 0;
    u32 type = 0;
    u32 count = 0;
    float scale = 1;
    std::size_t start = 0;
    std::size_t step = 0; ///< 0: the same for every corner

    void Read(const Reader& in, u32 corner, float* out, u32 most) const {
        const std::size_t at = start + step * corner;
        for (u32 i = 0; i < std::min(count, most); ++i) {
            switch (type) {
            case 0x1400:
                out[i] = in.Get<s8>(at + i) * scale;
                break;
            case 0x1401:
                out[i] = in.Get<u8>(at + i) * scale;
                break;
            case 0x1402:
                out[i] = in.Get<s16>(at + 2 * i) * scale;
                break;
            case 0x1403:
                out[i] = in.Get<u16>(at + 2 * i) * scale;
                break;
            default:
                out[i] = in.Float(at + 4 * i) * scale;
                break;
            }
        }
    }
    std::size_t Size() const {
        const std::size_t one = type <= 0x1401 ? 1 : type <= 0x1403 ? 2 : 4;
        return one * count;
    }
};

struct Corners {
    std::vector<Attribute> attributes;
    u32 count = 0;
};

Corners ReadAttributes(const Reader& in, std::size_t at) {
    constexpr u32 Alone = 0x40000001;
    constexpr u32 Interleaved = 0x40000002;
    constexpr u32 Fixed = 0x80000000;
    Corners corners;
    const auto count = [&](std::size_t start, std::size_t bytes, std::size_t step) {
        if (step != 0) {
            const std::size_t there = std::min(bytes, in.Left(start)) / step;
            corners.count = std::max(corners.count, static_cast<u32>(there));
        }
    };
    const auto one = [&](std::size_t place) {
        return Attribute{in.Word(place + 4), in.Word(place + 0x24), in.Word(place + 0x28),
                         in.Float(place + 0x2C)};
    };
    for (const std::size_t buffer : in.List(at)) {
        switch (in.Word(buffer)) {
        case Interleaved: {
            const std::size_t start = in.Follow(buffer + 0x18);
            const u32 step = in.Word(buffer + 0x24);
            for (const std::size_t place : in.List(buffer + 0x28)) {
                Attribute attribute = one(place);
                attribute.start = start + in.Word(place + 0x30);
                attribute.step = step;
                corners.attributes.push_back(attribute);
            }
            count(start, in.Word(buffer + 0x14), step);
            break;
        }
        case Alone: {
            Attribute attribute = one(buffer);
            attribute.start = in.Follow(buffer + 0x18);
            attribute.step = attribute.Size();
            corners.attributes.push_back(attribute);
            count(attribute.start, in.Word(buffer + 0x14), attribute.step);
            break;
        }
        case Fixed: // Always numbers with a fraction
            corners.attributes.push_back({in.Word(buffer + 4), 0x1406, in.Word(buffer + 0x18), 1,
                                          in.Follow(buffer + 0x1C), 0});
            break;
        }
    }
    corners.count = std::min(corners.count, MostCorners);
    corners.attributes.resize(std::min(corners.attributes.size(), MostAttributes));
    return corners;
}

void ReadShape(const Reader& in, std::size_t at, BannerMesh& mesh) {
    if (!in.Is(at + 4, "SOBJ")) {
        return;
    }
    const Vec3 offset = in.Floats<3>(at + 0x20);
    const Corners corners = ReadAttributes(in, at + 0x38);
    if (!in.Spend(corners.count * sizeof(BannerCorner))) {
        return;
    }
    mesh.corners.resize(corners.count);
    enum { Position, Normal, Tangent, Color, Uv0, Uv1, Uv2, Bones, Weights };
    bool has_bones = false;
    for (const Attribute& attribute : corners.attributes) {
        mesh.has_colors |= attribute.name == Color;
        has_bones |= attribute.name == Bones;
        for (u32 i = 0; i < corners.count; ++i) {
            BannerCorner& corner = mesh.corners[i];
            switch (attribute.name) {
            case Position:
                attribute.Read(in, i, corner.position.data(), 3);
                for (int k = 0; k < 3; ++k) {
                    corner.position[k] += offset[k];
                }
                break;
            case Normal:
                attribute.Read(in, i, corner.normal.data(), 3);
                break;
            case Tangent:
                attribute.Read(in, i, corner.tangent.data(), 3);
                break;
            case Color:
                attribute.Read(in, i, corner.color.data(), 4);
                break;
            case Uv0:
            case Uv1:
            case Uv2:
                attribute.Read(in, i, corner.uvs[attribute.name - Uv0].data(), 2);
                break;
            case Bones: {
                std::array<float, 4> bones{};
                attribute.Read(in, i, bones.data(), 4);
                for (int k = 0; k < 4; ++k) {
                    corner.bones[k] = static_cast<u8>(std::clamp(bones[k], 0.0f, 255.0f));
                }
                break;
            }
            case Weights:
                corner.weights = {};
                attribute.Read(in, i, corner.weights.data(), 4);
                break;
            }
        }
    }
    for (const std::size_t group : in.List(at + 0x2C)) {
        // A group of triangles has a list of the bones it uses, which its corners count in.
        std::vector<u8> bones;
        const std::size_t list = in.Follow(group + 4);
        for (u32 i = 0; i < std::min<u32>(in.Word(group), 256); ++i) {
            bones.push_back(static_cast<u8>(in.Word(list + 4 * i)));
        }
        mesh.skin = static_cast<BannerMesh::Skin>(std::min<u32>(in.Word(group + 8), 2));
        std::vector<bool> renamed(mesh.corners.size());
        const auto rename = [&](u32 index) {
            if (renamed[index] || bones.empty()) {
                return;
            }
            renamed[index] = true;
            for (u8& bone : mesh.corners[index].bones) {
                bone = has_bones && bone < bones.size() ? bones[bone] : bones[0];
            }
        };
        for (const std::size_t face : in.List(group + 0xC)) {
            for (const std::size_t run : in.List(face)) {
                const bool wide = in.Word(run) == 0x1403;
                const u32 mode = in.Get<u8>(run + 4);
                const std::size_t start = in.Follow(run + 0xC);
                const u32 bytes =
                    static_cast<u32>(std::min<std::size_t>(in.Word(run + 8), in.Left(start)));
                const u32 count = bytes / (wide ? 2 : 1);
                if (!in.Spend(count)) {
                    return;
                }
                const auto index = [&](u32 i) -> u32 {
                    return wide ? in.Get<u16>(start + 2 * i) : in.Get<u8>(start + i);
                };
                // 0 = triangles, 1 = a strip of them, 2 = a fan
                const u32 step = mode == 0 ? 3 : 1;
                for (u32 i = 0; i + 2 < count; i += step) {
                    const bool other_way = mode == 1 && i % 2 == 1;
                    const u32 a = mode == 2 ? index(0) : index(i);
                    const u32 b = index(i + (other_way ? 2 : 1));
                    const u32 c = index(i + (other_way ? 1 : 2));
                    if (std::max({a, b, c}) >= mesh.corners.size()) {
                        continue;
                    }
                    if (mesh.triangles.size() >= 3 * std::size_t{MostCorners}) {
                        return;
                    }
                    for (const u32 corner : {a, b, c}) {
                        rename(corner);
                        mesh.triangles.push_back(static_cast<u16>(corner));
                    }
                }
            }
        }
    }
}

void ReadBones(const Reader& in, std::size_t at, BannerModel& model) {
    if (at == 0 || !in.Is(at + 4, "SOBJ")) {
        return;
    }
    const auto entries = in.Dictionary(at + 0x18);
    model.bones.resize(entries.size());
    for (const auto& [name, place] : entries) {
        const u32 index = in.Word(place + 8);
        if (index >= model.bones.size()) {
            continue;
        }
        BannerBone& bone = model.bones[index];
        bone.name = name;
        // Parents come before their children; anything else would never end.
        const s32 parent = in.Get<s32>(place + 0xC);
        bone.parent = parent < static_cast<s32>(index) ? parent : -1;
        bone.still = in.Floats<9>(place + 0x20);
        bone.back = in.Floats<12>(place + 0x44 + 0x60);
        bone.billboard = in.Word(place + 0x44 + 0x90);
    }
}

BannerModel ReadModel(const Reader& in, std::size_t at, const Banner& banner) {
    BannerModel model;
    if (!in.Is(at + 4, "CMDL")) {
        return model;
    }
    constexpr u32 HasBones = 0x80;
    model.stand = in.Floats<9>(at + 0x30);
    for (const auto& [name, place] : in.Dictionary(at + 0xBC)) {
        model.materials.push_back(ReadMaterial(in, place, name, banner));
    }
    const auto shapes = in.List(at + 0xC4);
    std::vector<bool> shown;
    for (const auto& [name, place] : in.Dictionary(at + 0xCC)) {
        shown.push_back(in.Word(place + 4) & 1);
    }
    std::size_t corners = 0;
    for (const std::size_t place : in.List(at + 0xB4)) {
        if (model.meshes.size() >= MostMeshes || corners >= MostCorners) {
            break;
        }
        BannerMesh mesh;
        const u32 shape = in.Word(place + 0x18);
        mesh.material = in.Word(place + 0x1C);
        mesh.visible = in.Get<u8>(place + 0x24) & 1;
        mesh.priority = in.Get<u8>(place + 0x25);
        const u16 node = in.Get<u16>(place + 0x26);
        if (node < shown.size()) {
            mesh.visible = mesh.visible && shown[node];
        }
        if (shape < shapes.size() && static_cast<std::size_t>(mesh.material) <
                                         model.materials.size()) {
            ReadShape(in, shapes[shape], mesh);
            corners += mesh.corners.size() + mesh.triangles.size() / 3;
            model.meshes.push_back(std::move(mesh));
        }
    }
    if (in.Word(at) & HasBones) {
        ReadBones(in, in.Follow(at + 0xE0), model);
    }
    return model;
}

// Animations --------------------------------------------------------------------------------------

BannerCurve ReadCurve(const Reader& in, std::size_t at) {
    BannerCurve curve;
    constexpr u32 Constant = 1;
    if (in.Word(at + 0xC) & Constant) {
        curve.keys.push_back({0, in.Float(at + 0x10), 0, 0});
        return curve;
    }
    const auto sign = [](u32 value, int bits) {
        return static_cast<float>(static_cast<s32>(value << (32 - bits)) >> (32 - bits));
    };
    const u32 pieces = std::min(in.Word(at + 0x10), MostEntries);
    for (u32 piece = 0; piece < pieces; ++piece) {
        const std::size_t place = in.Follow(at + 0x14 + 4 * piece);
        const u32 flags = in.Word(place + 8);
        const float start = in.Float(place);
        if (flags & Constant) {
            curve.keys.push_back({start, in.Float(place + 0xC), 0, 0});
            continue;
        }
        curve.between = static_cast<BannerCurve::Between>(std::min<u32>((flags >> 2) & 3, 2));
        const u32 packing = (flags >> 5) & 7;
        const std::size_t keys = place + 0x14;
        const u32 count = static_cast<u32>(
            std::min<std::size_t>(in.Word(place + 0xC), in.Left(keys) / sizeof(u32)));
        if (!in.Spend(count * sizeof(BannerCurve::Key))) {
            return curve;
        }
        const float scale = in.Float(keys);
        const float offset = in.Float(keys + 4);
        for (u32 i = 0; i < count; ++i) {
            BannerCurve::Key key{};
            switch (packing) {
            case 0: {
                const auto v = in.Floats<4>(keys + 16 * i);
                key = {v[0], v[1], v[2], v[3]};
                break;
            }
            case 1: {
                const std::size_t k = keys + 8 + 8 * i;
                const u32 v = in.Word(k);
                key = {static_cast<float>(v & 0xFFF), (v >> 12) * scale + offset,
                       in.Get<s16>(k + 4) / 256.0f, in.Get<s16>(k + 6) / 256.0f};
                break;
            }
            case 2: {
                const std::size_t k = keys + 8 + 6 * i;
                const u32 slopes = in.Get<u8>(k + 3) | (in.Get<u16>(k + 4) << 8);
                key = {static_cast<float>(in.Get<u8>(k)), in.Get<u16>(k + 1) * scale + offset,
                       sign(slopes & 0xFFF, 12) / 32, sign(slopes >> 12, 12) / 32};
                break;
            }
            case 3: {
                const auto v = in.Floats<3>(keys + 12 * i);
                key = {v[0], v[1], v[2], v[2]};
                break;
            }
            case 4: {
                const std::size_t k = keys + 8 + 6 * i;
                const float slope = in.Get<s16>(k + 4) / 256.0f;
                key = {in.Get<u16>(k) / 32.0f, in.Get<u16>(k + 2) * scale + offset, slope, slope};
                break;
            }
            case 5: {
                const u32 v = in.Word(keys + 8 + 4 * i);
                const float slope = sign(v >> 20, 12) / 32;
                key = {static_cast<float>(v & 0xFF), ((v >> 8) & 0xFFF) * scale + offset, slope,
                       slope};
                break;
            }
            case 6: {
                const auto v = in.Floats<2>(keys + 8 * i);
                key = {v[0], v[1], 0, 0};
                break;
            }
            default: {
                const u32 v = in.Word(keys + 8 + 4 * i);
                key = {static_cast<float>(v & 0xFFF), (v >> 12) * scale + offset, 0, 0};
                break;
            }
            }
            curve.keys.push_back(key);
            if (curve.keys.size() >= MostKeys) {
                return curve;
            }
        }
    }
    return curve;
}

/// A value of an element that has several, each with a curve, a number or nothing, by its flags
BannerCurve ReadValue(const Reader& in, std::size_t element, std::size_t at, int constant_bit,
                      int missing_bit) {
    const u32 flags = in.Word(element);
    if ((flags >> missing_bit) & 1) {
        return {};
    }
    if ((flags >> constant_bit) & 1) {
        return {BannerCurve::Between::Steps, {{0, in.Float(at), 0, 0}}};
    }
    const std::size_t place = in.Follow(at);
    return place == 0 ? BannerCurve{} : ReadCurve(in, place);
}

/// Turns around x, y and z for one that's written as four numbers
Vec3 TurnsOf(const std::array<float, 4>& q) {
    const auto [x, y, z, w] = q;
    return {std::atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y)),
            std::asin(std::clamp(2 * (w * y - z * x), -1.0f, 1.0f)),
            std::atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z))};
}

/// The turns, place and scale of a bone for each frame, with a mark after each
void ReadBakedBone(const Reader& in, std::size_t element, BannerBone& bone) {
    constexpr std::array<int, 3> Which{1, 2, 0}; // As in the bone's values
    for (int i = 0; i < 3; ++i) {
        const std::size_t list = in.Follow(element + 0x14 + 4 * i);
        if (list == 0) {
            continue;
        }
        const bool turns = i == 0;
        const bool constant = in.Word(list + 8) & 1;
        const float length = in.Float(list + 4) - in.Float(list);
        const auto most = static_cast<float>(in.Left(list) / 0x10);
        const u32 frames =
            constant ? 1 : static_cast<u32>(std::clamp(length, 1.0f, std::max(most, 1.0f)));
        if (!in.Spend(frames * sizeof(Vec3))) {
            return;
        }
        std::vector<Vec3> values;
        for (u32 frame = 0; frame < frames; ++frame) {
            if (turns) {
                const auto q = in.Floats<4>(list + 0xC + 0x14 * frame);
                if (std::abs(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3] - 1) > 0.02f) {
                    values.clear(); // Not a turn. The bone stays as it is.
                    break;
                }
                values.push_back(TurnsOf(q));
            } else {
                values.push_back(in.Floats<3>(list + 0xC + 0x10 * frame));
            }
        }
        bone.baked[Which[i]] = std::move(values);
    }
}

void ReadBoneCurves(const Reader& in, std::size_t at, BannerModel& model) {
    constexpr u32 Moves = 5;
    constexpr u32 Baked = 8;
    for (const auto& [name, element] : in.Dictionary(at + 0x18)) {
        const auto bone = std::ranges::find(model.bones, name, &BannerBone::name);
        if (bone == model.bones.end()) {
            continue;
        }
        const u32 type = in.Word(element + 0x10);
        if (type == Moves) {
            for (int i = 0; i < 9; ++i) {
                const int slot = i < 6 ? i : i + 1; // The turns have a fourth value, unused.
                bone->curves[i] = ReadValue(in, element, element + 0x14 + 4 * slot, 6 + slot,
                                            16 + slot);
            }
        } else if (type == Baked) {
            ReadBakedBone(in, element, *bone);
        }
    }
}

void ReadMaterialCurves(const Reader& in, std::size_t at, BannerModel& model) {
    using What = BannerModel::MaterialCurves::What;
    for (const auto& [name, element] : in.Dictionary(at + 0x18)) {
        // Such as Materials["name"].TextureCoordinators[0].Translate
        const std::size_t open = name.find("[\"");
        const std::size_t close = name.find("\"].");
        if (open == std::string::npos || close == std::string::npos || close < open) {
            continue;
        }
        const auto material = std::ranges::find(
            model.materials, name.substr(open + 2, close - open - 2), &BannerMaterial::name);
        if (material == model.materials.end()) {
            continue;
        }
        const std::string_view target = std::string_view{name}.substr(close + 3);
        BannerModel::MaterialCurves curves{
            static_cast<int>(material - model.materials.begin()), What::Color, 0, {}};
        int values = 4;
        constexpr std::string_view Colors = "MaterialColor.";
        constexpr std::string_view Coordinates = "TextureCoordinators[";
        if (target.starts_with(Colors)) {
            constexpr std::array<std::string_view, 11> Names{
                "Emission",  "Ambient",   "Diffuse",   "Specular0", "Specular1", "Constant0",
                "Constant1", "Constant2", "Constant3", "Constant4", "Constant5"};
            const auto color = std::ranges::find(Names, target.substr(Colors.size()));
            if (color == Names.end()) {
                continue;
            }
            curves.index = static_cast<int>(color - Names.begin());
        } else if (target.starts_with(Coordinates) && target.size() > Coordinates.size() + 3) {
            curves.index = target[Coordinates.size()] - '0';
            const std::string_view what = target.substr(Coordinates.size() + 3);
            curves.what = what == "Scale"    ? What::Scale
                          : what == "Rotate" ? What::Turn
                                             : What::Shift;
            values = curves.what == What::Turn ? 1 : 2;
            if (curves.index < 0 || curves.index > 2 ||
                (what != "Scale" && what != "Rotate" && what != "Translate")) {
                continue;
            }
        } else {
            continue;
        }
        for (int i = 0; i < values; ++i) {
            curves.curves[i] = ReadValue(in, element, element + 0x14 + 4 * i, values + i, i);
        }
        model.material_curves.push_back(std::move(curves));
    }
}

std::optional<BannerLight> ReadLight(const Reader& in, std::size_t at) {
    BannerLight light;
    if (in.Is(at + 4, "CFLT")) {
        light.ambient = in.Floats<4>(at + 0xBC);
        light.diffuse = in.Floats<4>(at + 0xCC);
        light.shine0 = in.Floats<4>(at + 0xDC);
        light.shine1 = in.Floats<4>(at + 0xEC);
        if (in.Word(at + 0xB8) == 0) {
            const Vec3 away = in.Floats<3>(at + 0x10C);
            light.place = {-away[0], -away[1], -away[2]};
        } else {
            light.kind = BannerLight::Kind::Near;
            light.place = in.Floats<3>(at + 0x48);
        }
    } else if (in.Is(at + 4, "CALT")) {
        light.kind = BannerLight::Kind::Ambient;
        light.ambient = in.Floats<4>(at + 0xB8);
    } else if (in.Is(at + 4, "CHLT")) {
        // From below, from above, and which way above is
        light.kind = BannerLight::Kind::Sky;
        light.ambient = in.Floats<4>(at + 0xB8);
        light.diffuse = in.Floats<4>(at + 0xC8);
        light.place = in.Floats<3>(at + 0xD8);
    } else {
        return std::nullopt;
    }
    return light;
}

/// The lists in a scene's file, by their order
enum Contents {
    Models = 0,
    Textures = 1,
    LightCurves = 2,
    Lights = 6,
    BoneAnimations = 9,
    MaterialAnimations = 10,
};
std::size_t ListAt(int which) {
    return 0x1C + 8 * which;
}

void ReadTextures(const Reader& in, std::vector<BannerTexture>& textures) {
    for (const auto& [name, place] : in.Dictionary(ListAt(Textures))) {
        auto texture = ReadTexture(in, place, name);
        if (!texture) {
            continue;
        }
        const auto same = std::ranges::find(textures, name, &BannerTexture::name);
        if (same == textures.end()) {
            textures.push_back(std::move(*texture));
        } else {
            *same = std::move(*texture);
        }
    }
}

void ReadLightCurves(const Reader& in, std::vector<BannerLightCurve>& curves) {
    for (const auto& [set, list] : in.Dictionary(ListAt(LightCurves))) {
        for (const auto& [name, place] : in.Dictionary(list + 0x18)) {
            if (curves.size() >= MostLightCurves) {
                return;
            }
            BannerLightCurve curve{set + "/" + name, in.Word(place + 8) != 0, {}};
            const u32 words = std::min(in.Word(place + 0xC) / 4, MostEntries);
            const std::size_t commands = in.Follow(place + 0x10);
            // They are the chip's commands: a value, what it's for, and maybe more values. Commands
            // take an even number of words.
            std::size_t index = 0;
            const auto keep = [&](u32 value) {
                if (index < curve.values.size()) {
                    const float step = static_cast<float>((value >> 12) & 0x7FF) / 2047;
                    curve.values[index++] = {static_cast<float>(value & 0xFFF) / 4095,
                                             (value >> 23) & 1 ? -step : step};
                }
            };
            for (u32 i = 0; commands != 0 && i + 1 < words;) {
                const u32 what = in.Word(commands + 4 * (i + 1));
                const u32 more = (what >> 20) & 0xFF;
                constexpr u32 FirstOfCurve = 0x1C8;
                if ((what & 0xFFF8) == FirstOfCurve) {
                    keep(in.Word(commands + 4 * i));
                    for (u32 k = 0; k < more; ++k) {
                        keep(in.Word(commands + 4 * (i + 2 + k)));
                    }
                }
                i += 2 + more + more % 2;
            }
            curves.push_back(std::move(curve));
        }
    }
}

void ReadScene(const Reader& in, Banner& banner) {
    for (const auto& [name, place] : in.Dictionary(ListAt(Models))) {
        BannerModel model = ReadModel(in, place, banner);
        for (const int which : {BoneAnimations, MaterialAnimations}) {
            for (const auto& [animation, at] : in.Dictionary(ListAt(which))) {
                if (!in.Is(at, "CANM")) {
                    continue;
                }
                banner.frames = std::max(banner.frames, in.Float(at + 0x14));
                if (which == BoneAnimations) {
                    ReadBoneCurves(in, at, model);
                } else {
                    ReadMaterialCurves(in, at, model);
                }
            }
        }
        banner.models.push_back(std::move(model));
    }
    for (const auto& [name, place] : in.Dictionary(ListAt(Lights))) {
        if (const auto light = ReadLight(in, place)) {
            banner.lights.push_back(*light);
        }
    }
}

// Moving ------------------------------------------------------------------------------------------

Matrix Times(const Matrix& a, const Matrix& b) {
    Matrix result;
    for (int row = 0; row < 3; ++row) {
        for (int column = 0; column < 4; ++column) {
            float sum = column == 3 ? a[row * 4 + 3] : 0;
            for (int k = 0; k < 3; ++k) {
                sum += a[row * 4 + k] * b[k * 4 + column];
            }
            result[row * 4 + column] = sum;
        }
    }
    return result;
}

Vec3 Apply(const Matrix& m, const Vec3& v, float w) {
    Vec3 result;
    for (int row = 0; row < 3; ++row) {
        result[row] = m[row * 4] * v[0] + m[row * 4 + 1] * v[1] + m[row * 4 + 2] * v[2] +
                      m[row * 4 + 3] * w;
    }
    return result;
}

float Dot(const Vec3& a, const Vec3& b) {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

Vec3 Unit(const Vec3& v) {
    const float length = std::sqrt(Dot(v, v));
    return length > 0 ? Vec3{v[0] / length, v[1] / length, v[2] / length} : Vec3{0, 0, 1};
}

/// Scale, then turns around x, y and z, then the place
Matrix MatrixOf(const std::array<float, 9>& v) {
    const float cx = std::cos(v[3]), sx = std::sin(v[3]);
    const float cy = std::cos(v[4]), sy = std::sin(v[4]);
    const float cz = std::cos(v[5]), sz = std::sin(v[5]);
    return {cz * cy * v[0], (cz * sy * sx - sz * cx) * v[1], (cz * sy * cx + sz * sx) * v[2], v[6],
            sz * cy * v[0], (sz * sy * sx + cz * cx) * v[1], (sz * sy * cx - cz * sx) * v[2], v[7],
            -sy * v[0],     cy * sx * v[1],                  cy * cx * v[2],                  v[8]};
}

/// Makes a bone face the viewer: its directions become the viewer's, and it keeps its size, its
/// place and its own turn.
void Face(Matrix& m, const std::array<float, 9>& own, bool only_around) {
    std::array<float, 3> size;
    for (int column = 0; column < 3; ++column) {
        size[column] = std::hypot(m[column], m[4 + column], m[8 + column]);
    }
    std::array<float, 9> values{size[0], size[1], size[2], 0, 0, own[5], m[3], m[7], m[11]};
    if (only_around) {
        // Its height stays as it is. The rest follows from that and the viewer's direction.
        const Vec3 up = Unit({m[1], m[5], m[9]});
        const Vec3 side = Unit({up[1], -up[0], 0});
        const Vec3 front{side[1] * up[2] - side[2] * up[1], side[2] * up[0] - side[0] * up[2],
                         side[0] * up[1] - side[1] * up[0]};
        for (int row = 0; row < 3; ++row) {
            m[row * 4] = side[row] * size[0];
            m[row * 4 + 1] = up[row] * size[1];
            m[row * 4 + 2] = front[row] * size[2];
        }
        return;
    }
    m = MatrixOf(values);
}

/// Where a picture's coordinates end up. The programs that scenes are made with disagree on what
/// scaling, turning and moving a picture means.
std::array<float, 6> UvMatrix(const BannerMaterial::Coordinates& c, int style) {
    const float ca = std::cos(c.turn), sa = std::sin(c.turn);
    const auto [sx, sy] = c.scale;
    const auto [tx, ty] = c.shift;
    std::array<float, 6> m{sx * ca, sx * sa, 0, -sy * sa, sy * ca, 0};
    switch (style) {
    case 1: // 3ds Max
        m[2] = sx * ca * (-tx - 0.5f) + sx * sa * (-ty - 0.5f) + 0.5f;
        m[5] = -sy * sa * (-tx - 0.5f) + sy * ca * (-ty - 0.5f) + 0.5f;
        break;
    case 2: // Softimage
        m[2] = sx * (-ca * tx - sa * ty);
        m[5] = sy * (sa * tx - ca * ty);
        break;
    default: // Maya
        m[2] = sx * (0.5f * sa - 0.5f * ca + 0.5f - tx);
        m[5] = sy * (-0.5f * sa - 0.5f * ca + 0.5f - ty);
        break;
    }
    return m;
}

Matrix FromViewer(const BannerView& view) {
    return {1, 0, 0, 0, 0, 1, 0, -view.height, 0, 0, 1, -view.distance};
}

} // Anonymous namespace

float BannerCurve::At(float frame) const {
    if (keys.empty()) {
        return 0;
    }
    if (frame <= keys.front().frame) {
        return keys.front().value;
    }
    const auto next = std::ranges::upper_bound(keys, frame, {}, &Key::frame);
    if (next == keys.end()) {
        return keys.back().value;
    }
    const Key& a = *(next - 1);
    const Key& b = *next;
    const float length = b.frame - a.frame;
    const float t = length > 0 ? (frame - a.frame) / length : 0;
    switch (between) {
    case Between::Steps:
        return a.value;
    case Between::Lines:
        return a.value + (b.value - a.value) * t;
    default: {
        const float t2 = t * t;
        const float t3 = t2 * t;
        return (2 * t3 - 3 * t2 + 1) * a.value + (3 * t2 - 2 * t3) * b.value +
               ((t3 - 2 * t2 + t) * a.slope_out + (t3 - t2) * b.slope_in) * length;
    }
    }
}

std::vector<BannerPart> BannerAt(const Banner& banner, float seconds, const BannerView& view) {
    constexpr float FramesPerSecond = 60;
    const float frame = banner.frames > 0 ? std::fmod(seconds * FramesPerSecond, banner.frames) : 0;
    // The scene is turned, the viewer and the lights stay.
    const Matrix seen = Times(FromViewer(view),
                              Times(MatrixOf({1, 1, 1, view.turns[1], 0, 0, 0, 0, 0}),
                                    MatrixOf({1, 1, 1, 0, view.turns[0], 0, 0, 0, 0})));
    const auto sky = std::ranges::find(banner.lights, BannerLight::Kind::Sky, &BannerLight::kind);
    const bool has_sky = sky != banner.lights.end();
    std::vector<BannerPart> parts;
    for (const BannerModel& model : banner.models) {
        const Matrix root = Times(seen, MatrixOf(model.stand));
        std::vector<Matrix> bones;
        std::vector<Matrix> skins;
        for (const BannerBone& bone : model.bones) {
            auto values = bone.still;
            for (std::size_t i = 0; i < values.size(); ++i) {
                if (!bone.curves[i].keys.empty()) {
                    values[i] = bone.curves[i].At(frame);
                }
            }
            for (std::size_t i = 0; i < bone.baked.size(); ++i) {
                if (const auto& baked = bone.baked[i]; !baked.empty()) {
                    const auto now = std::min(static_cast<std::size_t>(frame), baked.size() - 1);
                    std::ranges::copy(baked[now], values.begin() + 3 * i);
                }
            }
            Matrix placed = Times(bone.parent < 0 ? root : bones[bone.parent], MatrixOf(values));
            if (bone.billboard != 0) {
                Face(placed, values, bone.billboard >= 5);
            }
            bones.push_back(placed);
            skins.push_back(Times(placed, bone.back));
        }

        std::vector<BannerMaterial::Coordinates> moved(model.materials.size() * 3);
        std::vector<std::array<Color4, BannerMaterial::ColorCount>> colors;
        for (std::size_t i = 0; i < model.materials.size(); ++i) {
            colors.push_back(model.materials[i].colors);
            std::ranges::copy(model.materials[i].coordinates, moved.begin() + 3 * i);
        }
        for (const auto& change : model.material_curves) {
            using What = BannerModel::MaterialCurves::What;
            const int which = change.what == What::Color ? 0 : change.index;
            auto& coordinates = moved[change.material * 3 + which];
            for (std::size_t i = 0; i < change.curves.size(); ++i) {
                if (change.curves[i].keys.empty()) {
                    continue;
                }
                const float value = change.curves[i].At(frame);
                switch (change.what) {
                case What::Color:
                    colors[change.material][change.index][i] = value;
                    break;
                case What::Scale:
                    coordinates.scale[i] = value;
                    break;
                case What::Turn:
                    coordinates.turn = value;
                    break;
                case What::Shift:
                    coordinates.shift[i] = value;
                    break;
                }
            }
        }

        for (const BannerMesh& mesh : model.meshes) {
            if (!mesh.visible || mesh.triangles.empty()) {
                continue;
            }
            const BannerMaterial& material = model.materials[mesh.material];
            BannerPart part{&material, &mesh, colors[mesh.material], {}};
            const auto& own = part.colors;
            std::array<std::array<float, 6>, 3> uv_matrices;
            for (int i = 0; i < 3; ++i) {
                uv_matrices[i] =
                    UvMatrix(moved[mesh.material * 3 + i], material.coordinates_style);
            }
            part.points.reserve(mesh.corners.size());
            for (const BannerCorner& corner : mesh.corners) {
                Vec3 position{};
                Vec3 normal{};
                Vec3 tangent{};
                const bool smooth = mesh.skin == BannerMesh::Skin::Smooth;
                for (int i = 0; i < (smooth ? 4 : 1); ++i) {
                    const float weight = smooth ? corner.weights[i] : 1;
                    if (weight == 0) {
                        continue;
                    }
                    const std::size_t bone = corner.bones[i];
                    const Matrix& m = bone >= bones.size() ? root
                                      : smooth             ? skins[bone]
                                                           : bones[bone];
                    const Vec3 p = Apply(m, corner.position, 1);
                    const Vec3 n = Apply(m, corner.normal, 0);
                    const Vec3 t = Apply(m, corner.tangent, 0);
                    for (int k = 0; k < 3; ++k) {
                        position[k] += p[k] * weight;
                        normal[k] += n[k] * weight;
                        tangent[k] += t[k] * weight;
                    }
                }
                normal = Unit(normal);
                const Vec3 to_viewer = Unit({-position[0], -position[1], -position[2]});
                const float twice = 2 * Dot(normal, to_viewer);
                const Vec3 mirrored{twice * normal[0] - to_viewer[0],
                                    twice * normal[1] - to_viewer[1],
                                    twice * normal[2] - to_viewer[2]};
                BannerPoint point{position, normal, Unit(tangent), mirrored,
                                  mesh.has_colors ? corner.color : own[BannerMaterial::Diffuse],
                                  {}};
                if (material.lit_by_sky && has_sky) {
                    const float up = 0.5f + 0.5f * Dot(normal, Unit(sky->place));
                    for (int k = 0; k < 3; ++k) {
                        point.color[k] = own[BannerMaterial::Emission][k] +
                                         own[BannerMaterial::Diffuse][k] *
                                             std::lerp(sky->ambient[k], sky->diffuse[k], up);
                    }
                }
                std::array<std::array<float, 2>, 3> uvs;
                for (int i = 0; i < 3; ++i) {
                    const auto& c = material.coordinates[i];
                    std::array<float, 2> uv = corner.uvs[c.source];
                    if (c.mapping == 2) {
                        const Vec3 ball = Unit({mirrored[0], mirrored[1], mirrored[2] + 1});
                        uv = {0.5f + 0.5f * ball[0], 0.5f + 0.5f * ball[1]};
                    } else if (c.mapping == 3) {
                        const float away = std::max(-position[2], 0.01f);
                        uv = {0.5f + position[0] / away, 0.5f + position[1] / away};
                    }
                    const auto& m = uv_matrices[i];
                    uvs[i] = {m[0] * uv[0] + m[1] * uv[1] + m[2],
                              m[3] * uv[0] + m[4] * uv[1] + m[5]};
                }
                for (int i = 0; i < 3; ++i) {
                    point.uvs[i] = uvs[material.texture_coordinates[i]];
                }
                part.points.push_back(point);
            }
            parts.push_back(std::move(part));
        }
    }
    // Solid parts first, then the see-through ones from the back to the front
    const auto depth = [](const BannerPart& part) {
        float sum = 0;
        for (const BannerPoint& point : part.points) {
            sum += point.position[2];
        }
        return sum / static_cast<float>(part.points.size());
    };
    std::vector<std::pair<std::array<float, 3>, std::size_t>> order;
    for (std::size_t i = 0; i < parts.size(); ++i) {
        const int layer = parts[i].material->layer;
        order.push_back({{static_cast<float>(layer), static_cast<float>(parts[i].mesh->priority),
                          layer == 0 ? 0 : depth(parts[i])},
                         i});
    }
    std::ranges::stable_sort(order, {}, [](const auto& entry) { return entry.first; });
    std::vector<BannerPart> sorted;
    for (const auto& [key, index] : order) {
        sorted.push_back(std::move(parts[index]));
    }
    return sorted;
}

std::vector<BannerLight> BannerLightsAt(const Banner& banner, const BannerView& view) {
    std::vector<BannerLight> lights;
    for (BannerLight light : banner.lights) {
        if (light.kind == BannerLight::Kind::Near) {
            light.place = Apply(FromViewer(view), light.place, 1);
        } else if (light.kind == BannerLight::Kind::FarAway) {
            light.place = Unit(light.place);
        }
        if (light.kind != BannerLight::Kind::Sky) {
            lights.push_back(light);
        }
    }
    // The edges of things follow the last light, which has to come from somewhere for that.
    std::ranges::stable_partition(lights, [](const BannerLight& light) {
        return light.kind != BannerLight::Kind::FarAway && light.kind != BannerLight::Kind::Near;
    });
    return lights;
}

BannerExtent MeasureBanner(const Banner& banner, float distance) {
    const int moments = banner.frames > 0 ? 16 : 1;
    constexpr float FramesPerSecond = 60;
    BannerExtent extent;
    for (int i = 0; i < moments; ++i) {
        std::array<float, 2> low{INFINITY, INFINITY};
        std::array<float, 2> high{-INFINITY, -INFINITY};
        const float seconds = banner.frames / FramesPerSecond * static_cast<float>(i) / moments;
        for (const BannerPart& part : BannerAt(banner, seconds, {distance})) {
            for (const u16 corner : part.mesh->triangles) {
                const Vec3& position = part.points[corner].position;
                const float nearer = distance / std::max(-position[2], 1.0f);
                for (int k = 0; k < 2; ++k) {
                    low[k] = std::min(low[k], position[k] * nearer);
                    high[k] = std::max(high[k], position[k] * nearer);
                }
            }
        }
        for (int k = 0; k < 2 && low[0] <= high[0]; ++k) {
            extent.middle[k] += (low[k] + high[k]) / 2 / moments;
            extent.half[k] += (high[k] - low[k]) / 2 / moments;
        }
    }
    return extent;
}

std::optional<Banner> ReadBanner(const std::vector<u8>& data, GameRegion region) {
    const Reader head{data};
    if (!head.Is(0, "CBMD")) {
        return std::nullopt;
    }
    const auto unpack = [&](int which) {
        const u32 at = head.Word(8 + 4 * which);
        std::vector<u8> scene = at == 0 ? std::vector<u8>{} : Unpack(data, at);
        if (!Reader{scene}.Is(0, "CGFX") || !Reader{scene}.Is(0x14, "DATA")) {
            scene.clear();
        }
        return scene;
    };
    // The first scene is for everyone. Of the others, which are for a region and language each,
    // one adds to it or replaces some of its textures.
    const std::vector<u8> common = unpack(0);
    enum { EnglishInEurope = 1, Japanese = 9, EnglishInAmerica = 10 };
    std::vector<int> choices{EnglishInAmerica, EnglishInEurope, Japanese};
    if (region == GameRegion::Japan) {
        choices = {Japanese};
    } else if (region == GameRegion::Europe || region == GameRegion::Australia) {
        choices = {EnglishInEurope, EnglishInAmerica};
    }
    std::vector<u8> own;
    for (const int choice : choices) {
        if (own.empty()) {
            own = unpack(choice);
        }
    }
    Banner banner;
    if (!common.empty()) {
        ReadTextures(Reader{common}, banner.textures);
        ReadLightCurves(Reader{common}, banner.light_curves);
    }
    if (!own.empty()) {
        ReadTextures(Reader{own}, banner.textures);
        ReadLightCurves(Reader{own}, banner.light_curves);
    }
    if (!common.empty()) {
        ReadScene(Reader{common}, banner);
    }
    if (!own.empty()) {
        ReadScene(Reader{own}, banner);
    }
    const bool shows_something = std::ranges::any_of(
        banner.models, [](const BannerModel& model) { return !model.meshes.empty(); });
    return shows_something ? std::optional{std::move(banner)} : std::nullopt;
}

std::optional<Banner> ReadGameBanner(const std::string& path) {
    const auto loader = Loader::GetLoader(path);
    std::vector<u8> data;
    if (!loader || loader->ReadBanner(data) != Loader::ResultStatus::Success) {
        return std::nullopt;
    }
    const auto info = ReadGameInfo(path);
    return ReadBanner(data, info ? info->region : GameRegion::Unknown);
}

} // namespace Honeybee
