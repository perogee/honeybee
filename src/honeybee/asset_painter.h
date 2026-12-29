// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <condition_variable>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>
#include "honeybee/game_things.h"
#include "video_core/pica/element_look.h"

namespace Honeybee {

/**
 * Makes one picture of an asset, with nothing behind it.
 * @param paint Makes the picture of one of its parts
 */
Pica::ElementPicture PaintAsset(
    const SeenAsset& asset,
    const std::function<std::shared_ptr<const Pica::ElementPicture>(
        const std::shared_ptr<const Pica::ElementRecipe>&)>& paint);

/// The pictures of asset mirrors. They're made on a thread of its own.
class AssetPainter {
public:
    AssetPainter();
    ~AssetPainter();

    /// Asks for a picture of an asset as it is now. Nothing happens if it's the same as before.
    void Show(const std::string& name, const SeenAsset& asset);
    /// The newest one that's done. Nothing until the first one is.
    std::shared_ptr<const Pica::ElementPicture> Get(const std::string& name) const;
    /// Whether that one shows what was asked for last
    bool IsCurrent(const std::string& name) const;
    /// For when the name belongs to something else now
    void Forget(const std::string& name);
    /// Waits until all of them are done.
    void Finish();

private:
    void Run();

    struct Job {
        SeenAsset asset;
        bool waiting = false;
        bool is_current = false;
        std::shared_ptr<const Pica::ElementPicture> picture;
    };

    mutable std::mutex mutex;
    std::condition_variable changed;
    std::map<std::string, Job> jobs;
    bool busy = false;
    bool stop = false;
    std::thread thread;
};

} // namespace Honeybee
