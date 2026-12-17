// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#import "honeybee/ios/honeycomb_store.h"

@implementation HoneycombEntry
@end

namespace {

NSString* const Extension = @"honeycomb";
NSString* const DefaultPrefix = @"app:"; // File names can't have a colon.
NSString* const RememberedKey = @"honeycombs";

NSString* Folder() {
    NSString* documents =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString* folder = [documents stringByAppendingPathComponent:@"Honeycombs"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    return folder;
}

NSString* PathOf(NSString* identifier) {
    if ([identifier hasPrefix:DefaultPrefix]) {
        return [NSBundle.mainBundle
            pathForResource:[identifier substringFromIndex:DefaultPrefix.length]
                     ofType:Extension];
    }
    return [Folder() stringByAppendingPathComponent:identifier];
}

void Add(NSMutableArray<HoneycombEntry*>* list, NSString* identifier, u64 game) {
    std::string error;
    const auto honeycomb = LoadHoneycomb(identifier, error);
    if (!honeycomb || (honeycomb->game != 0 && honeycomb->game != game)) {
        return;
    }
    HoneycombEntry* entry = [[HoneycombEntry alloc] init];
    entry.identifier = identifier;
    entry.name = @(honeycomb->name.c_str()) ?: identifier;
    [list addObject:entry];
}

/// The first number that no file of the game has yet. 0 if there's none left.
int FreeNumber(NSString* game_file) {
    NSString* game = game_file.stringByDeletingPathExtension;
    for (int number = 1; number < 1000; ++number) {
        NSString* file = [NSString stringWithFormat:@"%@ %d.%@", game, number, Extension];
        if (![NSFileManager.defaultManager
                fileExistsAtPath:[Folder() stringByAppendingPathComponent:file]]) {
            return number;
        }
    }
    return 0;
}

} // Anonymous namespace

NSString* DefaultHoneycomb(Honeybee::Arrangement arrangement) {
    NSString* name = @"default";
    switch (arrangement) {
    case Honeybee::Arrangement::Portrait:
        break;
    case Honeybee::Arrangement::OneScreen:
        name = @"default-landscape-one";
        break;
    case Honeybee::Arrangement::SideBySide:
        name = @"default-landscape";
        break;
    case Honeybee::Arrangement::Stacked:
        name = @"default-landscape-stacked";
        break;
    }
    return [DefaultPrefix stringByAppendingString:name];
}

NSArray<HoneycombEntry*>* HoneycombsFor(u64 game) {
    NSMutableArray<HoneycombEntry*>* list = [NSMutableArray array];
    NSArray<NSString*>* files = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:Folder()
                                                                                   error:nil]
        sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    for (NSString* file in files) {
        if ([file.pathExtension.lowercaseString isEqualToString:Extension]) {
            Add(list, file, game);
        }
    }
    return list;
}

std::optional<Honeybee::Honeycomb> LoadHoneycomb(NSString* identifier, std::string& error) {
    NSString* path = PathOf(identifier);
    NSData* data = path ? [NSData dataWithContentsOfFile:path] : nil;
    if (!data) {
        error = "The file isn't there anymore.";
        return std::nullopt;
    }
    return Honeybee::ReadHoneycomb({static_cast<const char*>(data.bytes), data.length}, error);
}

NSString* NewHoneycombName(NSString* game_file) {
    return [NSString stringWithFormat:@"Honeycomb %d", std::max(FreeNumber(game_file), 1)];
}

NSString* SaveNewHoneycomb(const Honeybee::Honeycomb& honeycomb, NSString* game_file) {
    const int number = FreeNumber(game_file);
    if (number == 0) {
        return nil;
    }
    NSString* file = [NSString
        stringWithFormat:@"%@ %d.%@", game_file.stringByDeletingPathExtension, number, Extension];
    return SaveHoneycomb(honeycomb, file) ? file : nil;
}

bool IsDefaultHoneycomb(NSString* identifier) {
    return [identifier hasPrefix:DefaultPrefix];
}

bool SaveHoneycomb(const Honeybee::Honeycomb& honeycomb, NSString* identifier) {
    const std::string text = Honeybee::WriteHoneycomb(honeycomb);
    NSData* data = [NSData dataWithBytes:text.data() length:text.size()];
    return [data writeToFile:PathOf(identifier) atomically:YES];
}

NSString* UniqueHoneycombName(NSString* name, u64 game, NSString* except) {
    NSString* const wanted =
        [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString* const base = wanted.length > 0 ? wanted : @"Honeycomb";
    NSMutableSet<NSString*>* taken = [NSMutableSet set];
    for (HoneycombEntry* entry in HoneycombsFor(game)) {
        if (![entry.identifier isEqualToString:except]) {
            [taken addObject:entry.name];
        }
    }
    NSString* result = base;
    for (int number = 2; [taken containsObject:result]; ++number) {
        result = [NSString stringWithFormat:@"%@ %d", base, number];
    }
    return result;
}

NSString* ImportHoneycomb(Honeybee::Honeycomb honeycomb, NSString* game_file) {
    honeycomb.name =
        UniqueHoneycombName(@(honeycomb.name.c_str()) ?: @"", honeycomb.game, nil).UTF8String;
    return SaveNewHoneycomb(honeycomb, game_file);
}

NSURL* ExportHoneycomb(const Honeybee::Honeycomb& honeycomb) {
    // Characters that file names can't have
    NSCharacterSet* const bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:?*\"<>|"];
    NSString* name = [[(@(honeycomb.name.c_str()) ?: @"") componentsSeparatedByCharactersInSet:bad]
        componentsJoinedByString:@"-"];
    if ([name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length == 0) {
        name = @"Honeycomb";
    }
    NSString* const folder = [NSTemporaryDirectory() stringByAppendingPathComponent:@"Export"];
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    NSString* const path =
        [folder stringByAppendingPathComponent:[name stringByAppendingPathExtension:Extension]];
    const std::string text = Honeybee::WriteHoneycomb(honeycomb);
    NSData* const data = [NSData dataWithBytes:text.data() length:text.size()];
    return [data writeToFile:path atomically:YES] ? [NSURL fileURLWithPath:path] : nil;
}

NSString* RenameHoneycomb(NSString* identifier, NSString* name) {
    std::string error;
    auto honeycomb =
        IsDefaultHoneycomb(identifier) ? std::nullopt : LoadHoneycomb(identifier, error);
    if (!honeycomb) {
        return nil;
    }
    NSString* const unique = UniqueHoneycombName(name, honeycomb->game, identifier);
    honeycomb->name = unique.UTF8String;
    return SaveHoneycomb(*honeycomb, identifier) ? unique : nil;
}

bool DeleteHoneycomb(NSString* identifier) {
    if (IsDefaultHoneycomb(identifier) || identifier.length == 0) {
        return false;
    }
    return [NSFileManager.defaultManager removeItemAtPath:PathOf(identifier) error:nil];
}

NSString* RememberedHoneycomb(NSString* game_file) {
    NSString* identifier =
        [NSUserDefaults.standardUserDefaults dictionaryForKey:RememberedKey][game_file];
    return [identifier isKindOfClass:NSString.class]
               ? identifier
               : DefaultHoneycomb(Honeybee::Arrangement::Portrait);
}

void RememberHoneycomb(NSString* identifier, NSString* game_file) {
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary* all = [NSMutableDictionary
        dictionaryWithDictionary:[defaults dictionaryForKey:RememberedKey] ?: @{}];
    all[game_file] = identifier;
    [defaults setObject:all forKey:RememberedKey];
}
