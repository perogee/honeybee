// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cmath>
#include <tuple>
#include "honeybee/asset_painter.h"

namespace Honeybee {

namespace {

using Pica::ElementPicture;
using Pica::ElementRecipe;

constexpr float MostPixels = 1024;     ///< Of a picture, on each side
constexpr float MostSharpness = 4;     ///< Pixels for each of the 3DS's
constexpr std::size_t MostParts = 256; ///< That are kept in case they're needed again

using Pixel = std::array<float, 4>;

/// A spot of a picture, from 0 to 1. Its pixels are mixed, and it ends at its edges.
Pixel Sample(const ElementPicture& picture, float x, float y) {
    const auto find = [](float place, u32 size) {
        const float at = place * static_cast<float>(size) - 0.5f;
        const float first = std::floor(at);
        const auto last = static_cast<int>(size) - 1;
        return std::tuple{std::clamp(static_cast<int>(first), 0, last),
                          std::clamp(static_cast<int>(first) + 1, 0, last), at - first};
    };
    const auto [left, right, part_x] = find(x, picture.width);
    const auto [top, bottom, part_y] = find(y, picture.height);
    const auto get = [&picture](int column, int row, std::size_t i) {
        const auto index =
            static_cast<std::size_t>(row) * picture.width + static_cast<std::size_t>(column);
        return static_cast<float>(picture.pixels[index * 4 + i]);
    };
    Pixel result;
    for (std::size_t i = 0; i < result.size(); ++i) {
        const float above = get(left, top, i) * (1 - part_x) + get(right, top, i) * part_x;
        const float below = get(left, bottom, i) * (1 - part_x) + get(right, bottom, i) * part_x;
        result[i] = above * (1 - part_y) + below * part_y;
    }
    return result;
}

/// Whether both look the same. The place on the screen doesn't matter.
bool LooksLike(const SeenAsset& a, const SeenAsset& b) {
    const auto is_near = [](float x, float y) { return std::abs(x - y) < 1.0f / 16; };
    return is_near(a.place.width, b.place.width) && is_near(a.place.height, b.place.height) &&
           std::ranges::equal(a.parts, b.parts, [&](const auto& one, const auto& other) {
               return one.look == other.look &&
                      is_near(one.place.x - a.place.x, other.place.x - b.place.x) &&
                      is_near(one.place.y - a.place.y, other.place.y - b.place.y) &&
                      is_near(one.place.width, other.place.width) &&
                      is_near(one.place.height, other.place.height);
           });
}

} // Anonymous namespace

ElementPicture PaintAsset(const SeenAsset& asset,
                          const std::function<std::shared_ptr<const ElementPicture>(
                              const std::shared_ptr<const ElementRecipe>&)>& paint) {
    std::vector<std::shared_ptr<const ElementPicture>> pictures;
    float sharpness = 1;
    for (const auto& [place, look] : asset.parts) {
        const auto& picture = pictures.emplace_back(look.recipe ? paint(look.recipe) : nullptr);
        if (picture && place.width > 0 && place.height > 0) {
            const auto wide = static_cast<float>(look.swapped ? picture->height : picture->width);
            const auto high = static_cast<float>(look.swapped ? picture->width : picture->height);
            sharpness = std::max({sharpness, wide / place.width, high / place.height});
        }
    }
    const float biggest = std::max({asset.place.width, asset.place.height, 1.0f});
    sharpness = std::min({sharpness, MostSharpness, MostPixels / biggest});
    const auto to_size = [sharpness](float size) {
        return static_cast<u32>(std::max(std::ceil(size * sharpness - 0.05f), 1.0f));
    };
    ElementPicture result{to_size(asset.place.width), to_size(asset.place.height), {}};
    result.pixels.resize(std::size_t{result.width} * result.height * 4);

    const float scale_x = static_cast<float>(result.width) / std::max(asset.place.width, 0.01f);
    const float scale_y = static_cast<float>(result.height) / std::max(asset.place.height, 0.01f);
    for (std::size_t i = 0; i < pictures.size(); ++i) {
        const auto& [place, look] = asset.parts[i];
        if (!pictures[i] || place.width <= 0 || place.height <= 0) {
            continue;
        }
        const float left = (place.x - asset.place.x) * scale_x;
        const float top = (place.y - asset.place.y) * scale_y;
        const float width = place.width * scale_x;
        const float height = place.height * scale_y;
        const auto first = [](float from) {
            return static_cast<u32>(std::max(std::ceil(from - 0.5f), 0.0f));
        };
        const u32 end_x = std::min(first(left + width), result.width);
        const u32 end_y = std::min(first(top + height), result.height);
        for (u32 y = first(top); y < end_y; ++y) {
            for (u32 x = first(left); x < end_x; ++x) {
                const auto [across, down] = look.Find((static_cast<float>(x) + 0.5f - left) / width,
                                                      (static_cast<float>(y) + 0.5f - top) / height);
                const Pixel color = Sample(*pictures[i], across, down);
                u8* const pixel = &result.pixels[(std::size_t{y} * result.width + x) * 4];
                for (std::size_t part = 0; part < color.size(); ++part) {
                    const float below = static_cast<float>(pixel[part]) * (1 - color[3] / 255);
                    pixel[part] = static_cast<u8>(std::min(color[part] + below, 255.0f) + 0.5f);
                }
            }
        }
    }
    return result;
}

AssetPainter::AssetPainter() : thread{[this] { Run(); }} {}

AssetPainter::~AssetPainter() {
    {
        std::scoped_lock lock{mutex};
        stop = true;
    }
    changed.notify_all();
    thread.join();
}

void AssetPainter::Show(const std::string& name, const SeenAsset& asset) {
    {
        std::scoped_lock lock{mutex};
        Job& job = jobs[name];
        if (LooksLike(job.asset, asset)) {
            return;
        }
        job.asset = asset;
        job.waiting = true;
        job.is_current = false;
    }
    changed.notify_all();
}

std::shared_ptr<const ElementPicture> AssetPainter::Get(const std::string& name) const {
    std::scoped_lock lock{mutex};
    const auto it = jobs.find(name);
    return it == jobs.end() ? nullptr : it->second.picture;
}

bool AssetPainter::IsCurrent(const std::string& name) const {
    std::scoped_lock lock{mutex};
    const auto it = jobs.find(name);
    return it != jobs.end() && it->second.is_current;
}

void AssetPainter::Forget(const std::string& name) {
    std::scoped_lock lock{mutex};
    jobs.erase(name);
}

void AssetPainter::Finish() {
    std::unique_lock lock{mutex};
    changed.wait(lock, [this] {
        return !busy &&
               std::ranges::none_of(jobs, [](const auto& job) { return job.second.waiting; });
    });
}

void AssetPainter::Run() {
    std::map<std::shared_ptr<const ElementRecipe>, std::shared_ptr<const ElementPicture>> parts;
    const auto paint = [&parts](const std::shared_ptr<const ElementRecipe>& recipe) {
        auto& picture = parts[recipe];
        if (!picture) {
            picture = std::make_shared<const ElementPicture>(Pica::Paint(*recipe));
        }
        return picture;
    };
    std::unique_lock lock{mutex};
    while (true) {
        auto next = jobs.end();
        changed.wait(lock, [&] {
            next = std::ranges::find_if(jobs, [](const auto& job) { return job.second.waiting; });
            return stop || next != jobs.end();
        });
        if (stop) {
            return;
        }
        const std::string name = next->first;
        const SeenAsset asset = next->second.asset;
        next->second.waiting = false;
        busy = true;
        lock.unlock();
        if (parts.size() > MostParts) {
            parts.clear();
        }
        auto picture = std::make_shared<const ElementPicture>(PaintAsset(asset, paint));
        lock.lock();
        busy = false;
        // It can be forgotten by now, or be another one.
        if (const auto it = jobs.find(name); it != jobs.end()) {
            it->second.picture = std::move(picture);
            it->second.is_current = !it->second.waiting;
        }
        changed.notify_all();
    }
}

} // namespace Honeybee
