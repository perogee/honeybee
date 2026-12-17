// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <map>
#import "honeybee/ios/mirror_mask.h"

using Honeybee::MirrorMaskSize;

std::shared_ptr<const std::vector<u8>> MirrorMaskOf(const std::string& base64) {
    static std::map<std::size_t, std::shared_ptr<const std::vector<u8>>> made;
    const std::size_t key = std::hash<std::string>{}(base64) ^ base64.size();
    if (const auto found = made.find(key); found != made.end()) {
        return found->second;
    }
    NSData* const data =
        [[NSData alloc] initWithBase64EncodedString:@(base64.c_str()) ?: @""
                                            options:NSDataBase64DecodingIgnoreUnknownCharacters];
    UIImage* const image = data ? [UIImage imageWithData:data] : nil;
    if (!image) {
        return nullptr;
    }
    constexpr std::size_t Size = MirrorMaskSize;
    std::vector<u8> rgba(Size * Size * 4);
    CGColorSpaceRef const space = CGColorSpaceCreateDeviceRGB();
    CGContextRef const context =
        CGBitmapContextCreate(rgba.data(), Size, Size, 8, Size * 4, space,
                              kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) {
        return nullptr;
    }
    // UIKit draws from the top left, and keeps the way a photo was taken.
    CGContextTranslateCTM(context, 0, Size);
    CGContextScaleCTM(context, 1, -1);
    UIGraphicsPushContext(context);
    [image drawInRect:CGRectMake(0, 0, Size, Size)];
    UIGraphicsPopContext();
    CGContextRelease(context);

    bool see_through = false;
    for (std::size_t i = 3; i < rgba.size(); i += 4) {
        if (rgba[i] < 250) {
            see_through = true;
            break;
        }
    }
    auto mask = std::make_shared<std::vector<u8>>(Size * Size);
    for (std::size_t i = 0; i < Size * Size; ++i) {
        const u8* const pixel = &rgba[i * 4];
        (*mask)[i] = see_through ? pixel[3]
                                 : static_cast<u8>(std::lround(0.299 * pixel[0] + 0.587 * pixel[1] +
                                                               0.114 * pixel[2]));
    }
    if (made.size() > 32) {
        made.clear();
    }
    made[key] = mask;
    return mask;
}

CGImageRef MakeCutOut(CGSize size, const std::vector<MirrorHole>& holes) {
    // Soft edges don't need every pixel.
    const std::size_t width = std::max<std::size_t>(1, std::lround(std::min(size.width, 512.0)));
    const std::size_t height = std::max<std::size_t>(1, std::lround(std::min(size.height, 512.0)));
    const CGFloat scale_x = size.width / width;
    const CGFloat scale_y = size.height / height;
    std::vector<u8> alpha(width * height, 255);
    for (const MirrorHole& hole : holes) {
        const bool masked = hole.mask && hole.mask->size() == static_cast<std::size_t>(
                                                                  MirrorMaskSize * MirrorMaskSize);
        for (std::size_t y = 0; y < height; ++y) {
            const CGFloat py = (y + 0.5) * scale_y - hole.rect.origin.y;
            if (py < 0 || py >= hole.rect.size.height) {
                continue;
            }
            for (std::size_t x = 0; x < width; ++x) {
                const CGFloat px = (x + 0.5) * scale_x - hole.rect.origin.x;
                if (px < 0 || px >= hole.rect.size.width) {
                    continue;
                }
                float seen = Honeybee::MirrorEdge(static_cast<float>(px), static_cast<float>(py),
                                                  static_cast<float>(hole.rect.size.width),
                                                  static_cast<float>(hole.rect.size.height),
                                                  static_cast<float>(hole.radius),
                                                  static_cast<float>(hole.fade), hole.round);
                if (masked) {
                    const auto mx = std::min<long>(
                        MirrorMaskSize - 1,
                        std::lround(px / hole.rect.size.width * MirrorMaskSize - 0.5));
                    const auto my = std::min<long>(
                        MirrorMaskSize - 1,
                        std::lround(py / hole.rect.size.height * MirrorMaskSize - 0.5));
                    seen *= (*hole.mask)[std::max<long>(my, 0) * MirrorMaskSize +
                                         std::max<long>(mx, 0)] /
                            255.0f;
                }
                u8& left = alpha[y * width + x];
                left = static_cast<u8>(std::lround(left * (1 - seen)));
            }
        }
    }
    CGContextRef const context =
        CGBitmapContextCreate(alpha.data(), width, height, 8, width, nullptr, kCGImageAlphaOnly);
    if (!context) {
        return nullptr;
    }
    CGImageRef const image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return image;
}
