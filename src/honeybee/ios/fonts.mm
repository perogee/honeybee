// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <CoreText/CoreText.h>
#import "honeybee/ios/fonts.h"

namespace {

UIFont* PhonesOwn(CGFloat size) {
    return [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
}

/// Fonts of honeycombs that were read already, by their name and the size of the file
NSMutableDictionary<NSString*, id>* KnownFonts() {
    static NSMutableDictionary<NSString*, id>* const known = [NSMutableDictionary dictionary];
    return known;
}

/// Nothing if it isn't a font. Owned by the caller.
CTFontDescriptorRef MakeDescriptor(NSData* data) {
    if (!data || data.length == 0) {
        return nullptr;
    }
    return CTFontManagerCreateFontDescriptorFromData((__bridge CFDataRef)data);
}

} // Anonymous namespace

UIFont* FontOf(const Honeybee::Honeycomb& honeycomb, const std::string& font, CGFloat size) {
    if (font.empty()) {
        return PhonesOwn(size);
    }
    NSString* const name = @(font.c_str());
    if (!name) {
        return PhonesOwn(size);
    }
    if (const auto file = honeycomb.fonts.find(font); file != honeycomb.fonts.end()) {
        NSString* const key = [NSString stringWithFormat:@"%@|%zu", name, file->second.size()];
        id descriptor = KnownFonts()[key];
        if (!descriptor) {
            NSData* const data =
                [[NSData alloc] initWithBase64EncodedString:@(file->second.c_str()) ?: @""
                                                    options:0];
            descriptor = (__bridge_transfer id)MakeDescriptor(data);
            KnownFonts()[key] = descriptor ?: NSNull.null;
        }
        if (!descriptor || descriptor == NSNull.null) {
            return PhonesOwn(size);
        }
        UIFont* const made = (__bridge_transfer UIFont*)CTFontCreateWithFontDescriptor(
            (__bridge CTFontDescriptorRef)descriptor, size, nullptr);
        return made ?: PhonesOwn(size);
    }
    if (![UIFont.familyNames containsObject:name]) {
        return PhonesOwn(size);
    }
    UIFontDescriptor* const descriptor = [UIFontDescriptor fontDescriptorWithFontAttributes:@{
        UIFontDescriptorFamilyAttribute : name,
        UIFontDescriptorTraitsAttribute : @{UIFontWeightTrait : @(UIFontWeightSemibold)},
    }];
    return [UIFont fontWithDescriptor:descriptor size:size] ?: PhonesOwn(size);
}

std::optional<FontFile> ReadFontFile(NSData* data) {
    // The same check as when a honeycomb is read, so it can always be read with this font
    if (!data ||
        !Honeybee::ProblemWithFont({static_cast<const char*>(data.bytes), data.length}).empty()) {
        return std::nullopt;
    }
    const CTFontDescriptorRef descriptor = MakeDescriptor(data);
    if (!descriptor) {
        return std::nullopt;
    }
    NSString* const name = (__bridge_transfer NSString*)CTFontDescriptorCopyAttribute(
        descriptor, kCTFontNameAttribute);
    CFRelease(descriptor);
    if (name.length == 0) {
        return std::nullopt;
    }
    return FontFile{name.UTF8String ?: "", [data base64EncodedStringWithOptions:0].UTF8String};
}

NSString* NameOfFont(const std::string& font) {
    return font.empty() ? @"Default" : @(font.c_str()) ?: @"Default";
}
