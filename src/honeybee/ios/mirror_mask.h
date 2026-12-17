// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <memory>
#include <string>
#include <vector>
#import <UIKit/UIKit.h>
#include "common/common_types.h"
#include "honeybee/honeycomb.h"

/**
 * A mirror's mask from one of the honeycomb's images, in Base64: MirrorMaskSize square, the image
 * stretched over it. Where the image is see-through, the mirror is too; an image without
 * see-through parts shows the mirror where it's bright. The same image gives the same mask
 * again, so the game uploads it only once. Nothing if it's no image.
 */
std::shared_ptr<const std::vector<u8>> MirrorMaskOf(const std::string& base64);

/// Where a mirror is over a cell that lies below it
struct MirrorHole {
    CGRect rect; ///< In the cell's points
    CGFloat radius;
    CGFloat fade;
    bool round;
    std::shared_ptr<const std::vector<u8>> mask;
};

/**
 * What's left of a cell where mirrors lie over it, as a mask for its layer: as see-through as
 * the mirrors are seen. Release it.
 */
CGImageRef MakeCutOut(CGSize size, const std::vector<MirrorHole>& holes);
