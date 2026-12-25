// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import "honeybee/ios/import_view.h"
#import "honeybee/ios/look.h"

@implementation ImportView {
    UIView* _track;
    UIView* _bar;
    UILabel* _name;
    float _part;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    _track = [[UIView alloc] init];
    _track.backgroundColor = BrownColor();
    _track.clipsToBounds = YES;
    _bar = [[UIView alloc] init];
    _bar.backgroundColor = AmberColor();
    [_track addSubview:_bar];
    _name = MakeLabel(@"Looking...", 14, LookRegular, AmberColor());
    _name.translatesAutoresizingMaskIntoConstraints = YES;
    _name.numberOfLines = 1;
    _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self addSubview:_track];
    [self addSubview:_name];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGSize size = self.bounds.size;
    constexpr CGFloat Height = 14;
    _track.frame = CGRectMake(0, 0, size.width, Height);
    _track.layer.cornerRadius = Height / 2;
    _bar.layer.cornerRadius = Height / 2;
    _bar.frame = CGRectMake(0, 0, size.width * _part, Height);
    _name.frame = CGRectMake(0, Height + 10, size.width, 24);
}

- (void)showName:(NSString*)name part:(float)part {
    _name.text = name;
    _part = part;
    [UIView animateWithDuration:0.2
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionCurveLinear
                     animations:^{
                       [self setNeedsLayout];
                       [self layoutIfNeeded];
                     }
                     completion:nil];
}

@end

void ImportShownIn(ImportView* view, NSArray<NSURL*>* urls, void (^done)(ImportResult* result)) {
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    ImportFiles(
        urls,
        ^(NSString* name, float part) {
          [view showName:name part:part];
        },
        ^(ImportResult* result) {
          UIApplication.sharedApplication.idleTimerDisabled = NO;
          done(result);
        });
}

void TellProblems(UIViewController* from, ImportResult* result) {
    if (result.problems.count == 0) {
        return;
    }
    constexpr NSUInteger Most = 8; // More wouldn't fit on the screen.
    NSArray<NSString*>* shown = result.problems;
    if (shown.count > Most) {
        const NSUInteger rest = shown.count - Most;
        shown = [[shown subarrayWithRange:NSMakeRange(0, Most)]
            arrayByAddingObject:[NSString stringWithFormat:@"And %lu more",
                                                           static_cast<unsigned long>(rest)]];
    }
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:@"Not everything was imported"
                                            message:[shown componentsJoinedByString:@"\n\n"]
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [from presentViewController:alert animated:YES completion:nil];
}
