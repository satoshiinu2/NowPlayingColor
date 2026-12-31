#import "NPCPrefsRootListController.h"

@interface NPCSubtitleListController : PSListController
@end

@implementation NPCSubtitleListController
- (NSArray *)specifiers {
    if (!_specifiers) {
        NSString *plist = [self.specifier propertyForKey:@"plist"];
        _specifiers = [self loadSpecifiersFromPlistName:plist target:self];
    }
    return _specifiers;
}
@end
#import <Preferences/PSSpecifier.h>
#include <spawn.h>

// The settings page is split by surface with a segmented control:
// [Lock Screen | Control Center | Island]. Each surface has its own
// Enabled switch, artwork toggle, and colors; shared items
// (subtitle opacity, respring) always show. Options that do not
// apply right now -- everything under a disabled surface, and the
// picked text/icon colors while Color From Artwork is on -- are
// dimmed and non-interactive instead of hidden, so the layout
// does not jump around.

static NSString *const NPCPrefsDomain = @"com.satoshiinu.nowplayingcolor";

@interface NPCPrefsRootListController ()
@property (nonatomic, strong) NSArray *allSpecifiers;
@property (nonatomic, strong) UISegmentedControl *surfaceControl;
@end

@implementation NPCPrefsRootListController

- (NSString *)selectedSurface {
    switch (self.surfaceControl.selectedSegmentIndex) {
        case 1: return @"cc";
        case 2: return @"di";
        default: return @"lock";
    }
}

- (NSString *)keyForSurface:(NSString *)surface suffix:(NSString *)suffix {
    if ([surface isEqualToString:@"lock"]) {
        return suffix;
    }
    return [surface stringByAppendingString:
        [[[suffix substringToIndex:1] uppercaseString]
            stringByAppendingString:[suffix substringFromIndex:1]]];
}

- (BOOL)boolPreference:(NSString *)key defaultValue:(BOOL)defaultValue {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                          (__bridge CFStringRef)NPCPrefsDomain);
    if (value == NULL) {
        return defaultValue;
    }
    BOOL result = CFBooleanGetValue((CFBooleanRef)value);
    CFRelease(value);
    return result;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        if (!self.allSpecifiers) {
            self.allSpecifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        }
        NSString *surface = [self selectedSurface];
        BOOL surfaceEnabled = [self boolPreference:[surface isEqualToString:@"lock"] ? @"lockEnabled"
                                                                                       : [self keyForSurface:surface suffix:@"enabled"]
                                      defaultValue:[surface isEqualToString:@"lock"]];
        BOOL artwork = [self boolPreference:[self keyForSurface:surface suffix:@"artworkColor"]
                               defaultValue:NO];
        NSMutableArray *visible = [NSMutableArray array];
        for (PSSpecifier *specifier in self.allSpecifiers) {
            NSString *itemSurface = [specifier propertyForKey:@"surface"];
            if (![itemSurface isEqualToString:surface] && ![itemSurface isEqualToString:@"common"]) {
                continue;
            }
            NSString *key = [specifier propertyForKey:@"key"];
            BOOL isEnabledSwitch = [key hasSuffix:@"Enabled"];
            BOOL isPickedColor = [key hasSuffix:@"TextColor"] || [key hasSuffix:@"IconColor"] ||
                [key isEqualToString:@"textColor"] || [key isEqualToString:@"iconColor"];
            BOOL itemEnabled = YES;
            if ([itemSurface isEqualToString:surface] && !isEnabledSwitch && !surfaceEnabled) {
                itemEnabled = NO;
            }
            [specifier setProperty:@(itemEnabled) forKey:@"enabled"];
            // Picked colors are unusable while artwork color is
            // on, but the per-element toggle still applies.
            [specifier setProperty:@(!(artwork && isPickedColor)) forKey:@"colorEnabled"];
            [visible addObject:specifier];
        }
        _specifiers = visible;
    }
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.allSpecifiers) {
        [self reloadSpecifiers];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.surfaceControl = [[UISegmentedControl alloc] initWithItems:@[@"Lock Screen", @"Control Center", @"Island"]];
    self.surfaceControl.selectedSegmentIndex = 0;
    [self.surfaceControl addTarget:self
                            action:@selector(surfaceChanged:)
                  forControlEvents:UIControlEventValueChanged];
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.table.bounds.size.width, 52.0)];
    header.backgroundColor = [UIColor clearColor];
    self.surfaceControl.frame = CGRectMake(16.0, 10.0, header.bounds.size.width - 32.0, 32.0);
    self.surfaceControl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:self.surfaceControl];
    self.table.tableHeaderView = header;
}

- (NSString *)subtitleOpacityText:(PSSpecifier *)specifier {
    NSString *surface = [specifier propertyForKey:@"surface"];
    NSString *key = [surface isEqualToString:@"lock"] ? @"subtitleOpacity"
        : [surface stringByAppendingString:@"SubtitleOpacity"];
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                          (__bridge CFStringRef)NPCPrefsDomain);
    double opacity = value ? [(__bridge NSNumber *)value doubleValue] : 0.6;
    if (value) CFRelease(value);
    return [NSString stringWithFormat:@"%.0f%%", opacity * 100.0];
}

- (void)surfaceChanged:(UISegmentedControl *)control {
    [self reloadSpecifiers];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key hasSuffix:@"Enabled"] || [key hasSuffix:@"ArtworkColor"] ||
        [key isEqualToString:@"artworkColor"]) {
        [self reloadSpecifiers];
    }
}

- (void)respring {
    const char *candidates[] = {
        "/var/jb/usr/bin/sbreload",
        "/usr/bin/sbreload",
        NULL
    };
    for (int i = 0; candidates[i] != NULL; i++) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:@(candidates[i])]) {
            continue;
        }
        pid_t pid;
        char *argv[] = { (char *)candidates[i], NULL };
        extern char **environ;
        if (posix_spawn(&pid, candidates[i], NULL, NULL, argv, environ) == 0) {
            return;
        }
    }
}


- (void)respringKillall {
    // killall SpringBoard only: apps (and music) keep running,
    // unlike sbreload which also restarts backboardd.
    const char *candidates[] = {
        "/var/jb/usr/bin/killall",
        "/usr/bin/killall",
        NULL
    };
    for (int i = 0; candidates[i] != NULL; i++) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:@(candidates[i])]) {
            continue;
        }
        pid_t pid;
        char *argv[] = { (char *)candidates[i], "SpringBoard", NULL };
        extern char **environ;
        if (posix_spawn(&pid, candidates[i], NULL, NULL, argv, environ) == 0) {
            return;
        }
    }
}


- (void)openGitHub {
    [[UIApplication sharedApplication]
        openURL:[NSURL URLWithString:@"https://github.com/satoshiinu2/NowPlayingColor"]
        options:@{} completionHandler:nil];
}

@end
