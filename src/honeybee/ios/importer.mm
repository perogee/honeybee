// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <vector>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#include "honeybee/game_files.h"
#import "honeybee/ios/banner_view.h"
#import "honeybee/ios/importer.h"
#include "honeybee/own_mii.h"

NSString* GamesFolder() {
    NSString* documents =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString* folder = [documents stringByAppendingPathComponent:@"Games"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    return folder;
}

bool IsGame(NSString* name) {
    return [@[ @"3ds", @"cci", @"cxi", @"3dsx", @"app" ]
        containsObject:name.pathExtension.lowercaseString];
}

@implementation ImportResult

- (NSString*)describe {
    NSMutableArray<NSString*>* const parts = [NSMutableArray array];
    const auto count = [&](NSUInteger number, NSString* one, NSString* many) {
        if (number > 0) {
            [parts addObject:[NSString stringWithFormat:@"%lu %@",
                                                        static_cast<unsigned long>(number),
                                                        number == 1 ? one : many]];
        }
    };
    count(self.games, @"game", @"games");
    count(self.packages, @"update or DLC", @"updates and DLC");
    if (self.miiData) {
        [parts addObject:@"Mii data"];
    }
    return parts.count ? [parts componentsJoinedByString:@", "] : nil;
}

@end

namespace {

u64 SizeOf(NSString* path) {
    return [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileSize;
}

/// Why it couldn't be copied, or nil
NSString* CopyGame(const Honeybee::FoundFile& file, bool own_copy, bool& added) {
    NSString* const path = @(file.path.c_str());
    NSString* const target = [GamesFolder() stringByAppendingPathComponent:path.lastPathComponent];
    NSFileManager* const files = [[NSFileManager alloc] init];
    if ([files fileExistsAtPath:target]) {
        // The same game again is fine, for example when a folder is chosen a second time.
        return SizeOf(target) == file.size ? nil : @"Another game with this name is already there.";
    }
    const auto info = Honeybee::ReadGameInfo(file.path);
    if (!info) {
        return @"This isn't a 3DS game Honeybee can read.";
    }
    if (info->encrypted) {
        return @"It's encrypted. Honeybee needs decrypted games.";
    }
    NSError* error = nil;
    if (!(own_copy && [files moveItemAtPath:path toPath:target error:nil]) &&
        ![files copyItemAtPath:path toPath:target error:&error]) {
        [files removeItemAtPath:target error:nil]; // Might be half a game.
        return error.localizedDescription ?: @"It couldn't be copied.";
    }
    added = true;
    return nil;
}

/// The share sheet hands over a copy inside the app. Anything else stays where it is.
bool IsOwnCopy(NSString* path) {
    NSString* const home = NSHomeDirectory().stringByResolvingSymlinksInPath;
    NSString* const file = path.stringByResolvingSymlinksInPath;
    return [file hasPrefix:[home stringByAppendingString:@"/tmp/"]] ||
           [file hasPrefix:[home stringByAppendingString:@"/Documents/Inbox/"]];
}

} // Anonymous namespace

void ImportFiles(NSArray<NSURL*>* urls, void (^progress)(NSString* name, float part),
                 void (^done)(ImportResult* result)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSMutableArray<NSString*>* const problems = [NSMutableArray array];
      ImportResult* const result = [[ImportResult alloc] init];
      NSMutableArray<NSURL*>* const opened = [NSMutableArray array];
      std::vector<Honeybee::FoundFile> found;
      for (NSURL* url in urls) {
          if ([url startAccessingSecurityScopedResource]) {
              [opened addObject:url];
          }
          const std::string path = url.fileSystemRepresentation;
          BOOL folder = NO;
          [NSFileManager.defaultManager fileExistsAtPath:url.path isDirectory:&folder];
          if (folder) {
              const auto inside = Honeybee::FindFiles(path);
              found.insert(found.end(), inside.begin(), inside.end());
          } else if (const auto file = Honeybee::LookAtFile(path)) {
              found.push_back(*file);
          } else {
              [problems addObject:[url.lastPathComponent
                                      stringByAppendingString:@": Honeybee has no use for it."]];
          }
      }

      u64 total = 0, before = 0;
      for (const auto& file : found) {
          total += file.size;
      }
      total = std::max<u64>(total, 1);
      const auto tell = ^(NSString* name, u64 bytes) {
        const float part = static_cast<float>(static_cast<double>(bytes) / total);
        dispatch_async(dispatch_get_main_queue(), ^{
          progress(name, std::min(part, 1.0f));
        });
      };
      for (const auto& file : found) {
          NSString* const name = @(file.path.c_str()).lastPathComponent;
          const u64 start = before;
          tell(name, start);
          NSString* problem = nil;
          switch (file.kind) {
          case Honeybee::FileKind::Game: {
              // Copying doesn't say how far it is, but the copy grows.
              NSString* const target = [GamesFolder() stringByAppendingPathComponent:name];
              const dispatch_source_t timer =
                  dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                         dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
              dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 5,
                                        NSEC_PER_SEC / 20);
              const u64 size = file.size;
              dispatch_source_set_event_handler(timer, ^{
                tell(name, start + std::min(SizeOf(target), size));
              });
              dispatch_resume(timer);
              bool added = false;
              problem = CopyGame(file, IsOwnCopy(@(file.path.c_str())), added);
              dispatch_source_cancel(timer);
              result.games += added ? 1 : 0;
              if (added) {
                  PrepareBanner(name); // While the next ones are on their way
              }
              result.known += !added && !problem ? 1 : 0;
              break;
          }
          case Honeybee::FileKind::Package: {
              const std::string error = Honeybee::InstallPackage(
                  file.path, GamesFolder().fileSystemRepresentation,
                  [&](std::size_t bytes, std::size_t) { tell(name, start + bytes); });
              if (error.empty()) {
                  result.packages += 1;
              } else {
                  problem = @(error.c_str());
              }
              break;
          }
          case Honeybee::FileKind::MiiData: {
              const std::string error = Honeybee::ImportMiiData(file.path);
              if (error.empty()) {
                  result.miiData = true;
              } else if (!result.miiData) {
                  problem = @(error.c_str());
              }
              break;
          }
          }
          if (problem) {
              [problems addObject:[NSString stringWithFormat:@"%@: %@", name, problem]];
          }
          before += file.size;
      }
      for (NSURL* url in opened) {
          [url stopAccessingSecurityScopedResource];
      }
      result.problems = problems;
      dispatch_async(dispatch_get_main_queue(), ^{
        done(result);
      });
    });
}

/// Answers the file picker. It's kept alive by the picker it answers.
@interface FileChooser : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, copy) void (^then)(NSArray<NSURL*>* urls);
@end

@implementation FileChooser
- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    if (urls.count) {
        self.then(urls);
    }
}
@end

void ChooseFiles(UIViewController* from, bool only_folders, void (^then)(NSArray<NSURL*>* urls)) {
    NSArray<UTType*>* const types =
        only_folders ? @[ UTTypeFolder ] : @[ UTTypeData, UTTypeFolder ];
    UIDocumentPickerViewController* const picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types];
    picker.allowsMultipleSelection = YES;
    FileChooser* const chooser = [[FileChooser alloc] init];
    chooser.then = then;
    picker.delegate = chooser;
    static char key;
    objc_setAssociatedObject(picker, &key, chooser, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [from presentViewController:picker animated:YES completion:nil];
}
