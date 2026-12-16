// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <vector>
#import "honeybee/ios/color_disc.h"

UIImage* MakeColorDisc(const Honeybee::Color& color, int precision, CGFloat size) {
    static NSCache<NSString*, UIImage*>* const made = [[NSCache alloc] init];
    NSString* const key = [NSString
        stringWithFormat:@"%d %d %d %d %g", color[0], color[1], color[2], precision, size];
    if (UIImage* const image = [made objectForKey:key]) {
        return image;
    }
    const CGFloat scale = UIScreen.mainScreen.scale;
    const int pixels = std::max(static_cast<int>(std::lround(size * scale)), 2);
    const Honeybee::Lab middle = Honeybee::ToLab(color);
    const float reach = Honeybee::ReachOf(precision);
    // Sideways, the hue turns: across the direction of the color. Grays have none, so they go
    // from green to red there.
    const float chroma = std::hypot(middle[1], middle[2]);
    const float across_a = chroma > 0.02f ? -middle[2] / chroma : 1;
    const float across_b = chroma > 0.02f ? middle[1] / chroma : 0;

    std::vector<unsigned char> rgba(static_cast<std::size_t>(pixels) * pixels * 4, 0);
    const float radius = pixels / 2.0f;
    for (int y = 0; y < pixels; ++y) {
        for (int x = 0; x < pixels; ++x) {
            const float dx = (x + 0.5f - radius) / radius;
            const float dy = (radius - y - 0.5f) / radius; // Up is lighter.
            const float distance = std::hypot(dx, dy);
            if (distance > 1) {
                continue;
            }
            const Honeybee::Color shown = Honeybee::FromLab({
                middle[0] + reach * dy,
                middle[1] + reach * dx * across_a,
                middle[2] + reach * dx * across_b,
            });
            // A soft edge, one pixel wide
            const float cover = std::clamp((1 - distance) * radius, 0.0f, 1.0f);
            unsigned char* const out = &rgba[(static_cast<std::size_t>(y) * pixels + x) * 4];
            for (int i = 0; i < 3; ++i) {
                out[i] = static_cast<unsigned char>(std::lround(shown[i] * cover));
            }
            out[3] = static_cast<unsigned char>(std::lround(255 * cover));
        }
    }
    CGColorSpaceRef const space = CGColorSpaceCreateDeviceRGB();
    CGContextRef const context = CGBitmapContextCreate(rgba.data(), pixels, pixels, 8, pixels * 4,
                                                       space, kCGImageAlphaPremultipliedLast);
    CGImageRef const picture = context ? CGBitmapContextCreateImage(context) : nullptr;
    UIImage* const image = picture ? [UIImage imageWithCGImage:picture
                                                         scale:scale
                                                   orientation:UIImageOrientationUp]
                                   : nil;
    if (picture) {
        CGImageRelease(picture);
    }
    if (context) {
        CGContextRelease(context);
    }
    CGColorSpaceRelease(space);
    if (image) {
        [made setObject:image forKey:key];
    }
    return image;
}
