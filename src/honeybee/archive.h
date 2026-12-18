// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstddef>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace Honeybee {

/// One file in a zip archive
struct ArchiveFile {
    std::string name;
    std::string data;
    bool compress = true; ///< False for what's packed already, like PNG images
};

/// Whether `bytes` start like a zip archive
bool IsArchive(std::string_view bytes);

/// A zip archive of the files, in that order
std::string WriteArchive(const std::vector<ArchiveFile>& files);

/**
 * The files in a zip archive, unpacked. Returns nothing if it's broken, or if they'd be bigger than
 * `max_size` together, and why in `error`.
 */
std::optional<std::vector<ArchiveFile>> ReadArchive(std::string_view bytes, std::size_t max_size,
                                                    std::string& error);

} // namespace Honeybee
