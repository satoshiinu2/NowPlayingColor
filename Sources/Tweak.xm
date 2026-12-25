#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// NowPlayingColor
//
// Recolors the text and icons of the Lock Screen Now Playing player
// with colors picked in Settings. The stock player derives its
// foreground color from the wallpaper / glass luminance, which does
// not always match a glass tweak's rendering (e.g. Liquidass), so
// this forces user-chosen colors instead.
//
// The Lock Screen player does not live in SpringBoard: on iOS 16 it
// is hosted by the MediaRemoteUI process (MRUNowPlayingView under
// MRUCoverSheetView in a MediaRemoteUI.SecureWindow, verified on
// device with Frida), while the Control Center player is in
// SpringBoard. So this injects into both processes.
//
// Rather than hooking private MediaRemoteUI classes by name, this
// hooks the color setters of the stock controls (UILabel, UIButton,
// UIImageView, UISlider) and only substitutes the color when the
// view lives inside a Now Playing / media-controls subtree. That
// survives private class renames and also catches the system
// resetting colors on track changes. Views that were colored
// before entering the hierarchy are caught in didMoveToWindow.
// The seek/volume sliders are MRUSlider (a UIControl, not a
// UISlider) whose track and fill are plain UIViews colored via
// backgroundColor, so those are handled separately below.

static NSString *const NPCPrefsDomain = @"com.satoshiinu.nowplayingcolor";
static NSString *const NPCPrefsChangedNotification = @"com.satoshiinu.nowplayingcolor/prefschanged";

static BOOL NPCEnabled = YES;
static BOOL NPCLockScreenOnly = YES;
static UIColor *NPCTextColor = nil;
static UIColor *NPCIconColor = nil;
static CGFloat NPCSubtitleOpacity = 0.6;
static NSDate *NPCLastPrefsFileDate = nil;

static UIColor *NPCColorFromHex(NSString *hex, UIColor *fallback) {
    if (![hex isKindOfClass:[NSString class]]) {
        return fallback;
    }
    NSString *value = [hex stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([value hasPrefix:@"#"]) {
        value = [value substringFromIndex:1];
    }
    if (value.length != 6 && value.length != 8) {
        return fallback;
    }
    unsigned int rgba = 0;
    if (![[NSScanner scannerWithString:value] scanHexInt:&rgba]) {
        return fallback;
    }
    if (value.length == 6) {
        rgba = (rgba << 8) | 0xFF;
    }
    return [UIColor colorWithRed:((rgba >> 24) & 0xFF) / 255.0
                           green:((rgba >> 16) & 0xFF) / 255.0
                            blue:((rgba >> 8) & 0xFF) / 255.0
                           alpha:(rgba & 0xFF) / 255.0];
}

static NSDictionary *NPCLoadPrefsDictionary(void) {
    NSString *fileName = [NPCPrefsDomain stringByAppendingPathExtension:@"plist"];
    NSArray<NSString *> *paths = @[
        [@"/var/jb/var/mobile/Library/Preferences" stringByAppendingPathComponent:fileName],
        [@"/var/mobile/Library/Preferences" stringByAppendingPathComponent:fileName],
    ];
    // Only our own keys, and the plist file wins: in the sandboxed
    // MediaRemoteUI process initWithSuiteName: returns the global
    // domain instead of our domain (verified on device), while the
    // Preferences directory is readable there, so the file the
    // Settings bundle writes is the reliable source.
    NSArray<NSString *> *keys = @[@"enabled", @"textColor", @"iconColor", @"lockScreenOnly", @"subtitleOpacity"];
    NSMutableDictionary *merged = [NSMutableDictionary dictionary];
    NSDictionary *fromSuite = [[[NSUserDefaults alloc] initWithSuiteName:NPCPrefsDomain] dictionaryRepresentation];
    for (NSString *key in keys) {
        if (fromSuite[key] != nil) {
            merged[key] = fromSuite[key];
        }
    }
    for (NSString *path in paths) {
        NSDictionary *fromFile = [NSDictionary dictionaryWithContentsOfFile:path];
        if (fromFile.count > 0) {
            NPCLastPrefsFileDate = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil] fileModificationDate];
            for (NSString *key in keys) {
                if (fromFile[key] != nil) {
                    merged[key] = fromFile[key];
                }
            }
            break;
        }
    }
    return merged;
}

static void NPCReloadPrefs(void) {
    NSDictionary *prefs = NPCLoadPrefsDictionary();

    NSNumber *enabled = prefs[@"enabled"];
    NPCEnabled = enabled ? enabled.boolValue : YES;

    NSNumber *lockScreenOnly = prefs[@"lockScreenOnly"];
    NPCLockScreenOnly = lockScreenOnly ? lockScreenOnly.boolValue : YES;

    NPCTextColor = NPCColorFromHex(prefs[@"textColor"], [UIColor whiteColor]);
    NPCIconColor = NPCColorFromHex(prefs[@"iconColor"], [UIColor whiteColor]);

    NSNumber *subtitleOpacity = prefs[@"subtitleOpacity"];
    NPCSubtitleOpacity = subtitleOpacity ? MIN(MAX(subtitleOpacity.doubleValue, 0.0), 1.0) : 0.6;
}

// A view is in scope when it sits inside a Now Playing / media
// controls subtree. With Lock Screen Only on (the default), the
// subtree must also live on the cover sheet, so Control Center's
// player keeps its stock colors.
static BOOL NPCViewInScope(UIView *view) {
    if (!NPCEnabled || view == nil) {
        return NO;
    }
    BOOL inMediaControls = NO;
    BOOL inCoverSheet = NO;
    for (UIView *current = view; current != nil; current = current.superview) {
        NSString *className = NSStringFromClass([current class]);
        if ([className containsString:@"NowPlaying"] || [className containsString:@"MediaControls"]) {
            inMediaControls = YES;
        }
        if ([className containsString:@"CoverSheet"]) {
            inCoverSheet = YES;
        }
        if (inMediaControls && (inCoverSheet || !NPCLockScreenOnly)) {
            return YES;
        }
    }
    return inMediaControls && !NPCLockScreenOnly;
}

// Title gets the chosen color exactly; the subtitle gets it at the
// chosen subtitle opacity.
// The subtitle (artist) line sits in the marquee label below the
// title. Stock, it is dimmed by the vibrant filter; since that
// filter is stripped, dim it explicitly by the chosen opacity.
static BOOL NPCIsSubtitleLabel(UIView *view) {
    for (UIView *ancestor = view.superview; ancestor != nil; ancestor = ancestor.superview) {
        NSString *className = NSStringFromClass([ancestor class]);
        if ([className containsString:@"MarqueeLabel"]) {
            return ancestor.frame.origin.y > 1.0;
        }
        if ([className containsString:@"NowPlaying"]) {
            return NO;
        }
    }
    return NO;
}

static UIColor *NPCAdjustedTextColorForLabel(UIView *label, UIColor *original) {
    (void)original;
    CGFloat factor = NPCIsSubtitleLabel(label) ? NPCSubtitleOpacity : 1.0;
    CGFloat cr, cg, cb, ca;
    [NPCTextColor getRed:&cr green:&cg blue:&cb alpha:&ca];
    return [UIColor colorWithRed:cr green:cg blue:cb alpha:ca * factor];
}

static UIColor *NPCTrackColor(void) {
    CGFloat alpha = 1.0;
    [NPCIconColor getRed:NULL green:NULL blue:NULL alpha:&alpha];
    return [NPCIconColor colorWithAlphaComponent:0.3 * alpha];
}

// MRUSlider (seek bar and volume) is a UIControl, not a UISlider.
// On device its structure is: a plain UIView for the remaining
// track, and a plain container UIView holding a plain UIView for
// the elapsed fill, both colored via backgroundColor.
static void NPCApplyToMRUSlider(UIView *slider) {
    for (UIView *subview in slider.subviews) {
        if ([subview class] != [UIView class]) {
            continue;
        }
        subview.backgroundColor = NPCTrackColor();
        for (UIView *fill in subview.subviews) {
            if ([fill class] == [UIView class]) {
                fill.backgroundColor = NPCIconColor;
            }
        }
    }
}

// The stock player applies a vibrantColorMatrix CAFilter to many
// foreground elements (artist/time labels, waveform dots, volume
// icons, slider track). That filter re-derives the rendered color
// from the backdrop, so a white textColor still renders black on a
// bright glass card (verified on device: stripping the filter made
// those elements white, until the system re-applied it). A freely
// chosen color has to render literally, so the filter is removed
// from in-scope views and blocked in CALayer setFilters: below.
// Other filters (e.g. colorMonochrome on the transport glyphs)
// are kept.
static NSArray *NPCFiltersWithoutVibrant(NSArray *filters) {
    NSMutableArray *kept = [NSMutableArray array];
    for (id filter in filters) {
        NSString *name = nil;
        if ([filter respondsToSelector:@selector(name)]) {
            name = [filter name];
        }
        if ([name isKindOfClass:[NSString class]] &&
            [name rangeOfString:@"vibrant" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            continue;
        }
        [kept addObject:filter];
    }
    return kept;
}

static void NPCStripVibrantFilter(UIView *view) {
    NSArray *filters = view.layer.filters;
    if (filters.count == 0) {
        return;
    }
    NSArray *kept = NPCFiltersWithoutVibrant(filters);
    if (kept.count != filters.count) {
        view.layer.filters = kept.count > 0 ? kept : nil;
    }
}

static BOOL NPCIsMRUSlider(UIView *view) {
    return ![view isKindOfClass:[UISlider class]] &&
           [NSStringFromClass([view class]) containsString:@"Slider"];
}

static void NPCApplyToSubtree(UIView *view) {
    if (!NPCEnabled || view == nil) {
        return;
    }
    NPCStripVibrantFilter(view);
    NSString *className = NSStringFromClass([view class]);
    if ([className containsString:@"Waveform"] &&
        [view respondsToSelector:@selector(setFillColor:)]) {
        [view performSelector:@selector(setFillColor:) withObject:NPCIconColor];
    }
    if ([className containsString:@"CAPackage"]) {
        // The visible transport glyphs are MRUCAPackageViews, not
        // the buttons' (hidden) image views; the system tints the
        // package view with the stock foreground color directly.
        view.tintColor = NPCIconColor;
    } else if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        label.textColor = NPCAdjustedTextColorForLabel(label, label.textColor);
    } else if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        button.tintColor = NPCIconColor;
        [button setTitleColor:NPCTextColor forState:UIControlStateNormal];
    } else if ([view isKindOfClass:[UIImageView class]]) {
        // Template (symbol) images take the tint; album artwork is
        // not a template image and is unaffected.
        view.tintColor = NPCIconColor;
    } else if ([view isKindOfClass:[UISlider class]]) {
        UISlider *slider = (UISlider *)view;
        slider.tintColor = NPCIconColor;
        slider.minimumTrackTintColor = NPCIconColor;
        slider.maximumTrackTintColor = NPCTrackColor();
        slider.thumbTintColor = NPCIconColor;
    } else if (NPCIsMRUSlider(view)) {
        NPCApplyToMRUSlider(view);
    } else if ([view isKindOfClass:[UIProgressView class]]) {
        ((UIProgressView *)view).progressTintColor = NPCIconColor;
    } else if ([view class] == [UIView class] && view.backgroundColor != nil) {
        // Waveform dots are plain UIViews colored via
        // backgroundColor (white + vibrant filter stock).
        for (UIView *ancestor = view.superview; ancestor != nil; ancestor = ancestor.superview) {
            if ([NSStringFromClass([ancestor class]) containsString:@"Waveform"]) {
                view.backgroundColor = NPCIconColor;
                break;
            }
            if ([NSStringFromClass([ancestor class]) containsString:@"NowPlaying"]) {
                break;
            }
        }
    }
    for (UIView *subview in view.subviews) {
        NPCApplyToSubtree(subview);
    }
}

static void NPCReapplyEverywhere(void) {
    if (!NPCEnabled) {
        return;
    }
    NSMutableSet<UIWindow *> *windowSet = [NSMutableSet set];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            [windowSet addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    }
    // The MediaRemoteUI secure window may not be in a window scene;
    // UIApplication.windows is deprecated, so reach it via KVC.
    NSArray *allWindows = [[UIApplication sharedApplication] valueForKey:@"windows"];
    if ([allWindows isKindOfClass:[NSArray class]]) {
        [windowSet addObjectsFromArray:allWindows];
    }
    NSArray<UIWindow *> *windows = windowSet.allObjects;
    for (UIWindow *window in windows) {
        // Only walk subtrees that are actually media controls.
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
        while (stack.count > 0) {
            UIView *view = stack.lastObject;
            [stack removeLastObject];
            NSString *className = NSStringFromClass([view class]);
            if ([className containsString:@"NowPlaying"] || [className containsString:@"MediaControls"]) {
                if (NPCViewInScope(view)) {
                    NPCApplyToSubtree(view);
                }
                continue;
            }
            [stack addObjectsFromArray:view.subviews];
        }
    }
}

static void NPCPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    NPCReloadPrefs();
    dispatch_async(dispatch_get_main_queue(), ^{
        NPCReapplyEverywhere();
    });
    // The prefs file can lag the Darwin notification; reload and
    // re-apply once more shortly after so a color change is not
    // applied with the previous values.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NPCReloadPrefs();
        NPCReapplyEverywhere();
    });
}

// While Settings is in front, MediaRemoteUI can be suspended and
// the Darwin notification only lands when the player reappears --
// after it has already rendered with the previous colors, which
// looks like a one-beat lag. Checking the prefs file's mtime in
// the player view's layoutSubviews catches the change before the
// frame is presented.
static NSDate *NPCLastPrefsCheckDate = nil;

static void NPCReloadPrefsIfFileChanged(void) {
    NSDate *now = [NSDate date];
    if (NPCLastPrefsCheckDate != nil && [now timeIntervalSinceDate:NPCLastPrefsCheckDate] < 0.3) {
        return;
    }
    NPCLastPrefsCheckDate = now;
    NSString *fileName = [NPCPrefsDomain stringByAppendingPathExtension:@"plist"];
    NSArray<NSString *> *paths = @[
        [@"/var/jb/var/mobile/Library/Preferences" stringByAppendingPathComponent:fileName],
        [@"/var/mobile/Library/Preferences" stringByAppendingPathComponent:fileName],
    ];
    for (NSString *path in paths) {
        NSDate *date = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil] fileModificationDate];
        if (date != nil) {
            if (NPCLastPrefsFileDate == nil || [date compare:NPCLastPrefsFileDate] == NSOrderedDescending) {
                NPCReloadPrefs();
                NPCReapplyEverywhere();
            }
            return;
        }
    }
}

%hook UILabel

- (void)setTextColor:(UIColor *)color {
    if (NPCViewInScope(self)) {
        color = NPCAdjustedTextColorForLabel(self, color);
    }
    %orig(color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        NPCStripVibrantFilter(self);
        self.textColor = NPCAdjustedTextColorForLabel(self, self.textColor);
    }
}

%end

%hook UIButton

- (void)setTintColor:(UIColor *)color {
    %orig(NPCViewInScope(self) ? NPCIconColor : color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        NPCStripVibrantFilter(self);
        self.tintColor = NPCIconColor;
    }
}

%end

%hook UIImageView

- (void)setTintColor:(UIColor *)color {
    %orig(NPCViewInScope(self) ? NPCIconColor : color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        NPCStripVibrantFilter(self);
        self.tintColor = NPCIconColor;
    }
}

%end

%hook UISlider

- (void)setMinimumTrackTintColor:(UIColor *)color {
    %orig(NPCViewInScope(self) ? NPCIconColor : color);
}

- (void)setMaximumTrackTintColor:(UIColor *)color {
    %orig(NPCViewInScope(self) ? NPCTrackColor() : color);
}

- (void)setThumbTintColor:(UIColor *)color {
    %orig(NPCViewInScope(self) ? NPCIconColor : color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        NPCApplyToSubtree(self);
    }
}

%end

// MRUSlider's track/fill are plain UIViews: the remaining track is
// a direct subview of the slider, the elapsed fill is nested one
// level deeper. Only those two positions are substituted, and only
// inside an in-scope Now Playing subtree, so other sliders (Control
// Center brightness/volume etc.) are untouched.
%hook UIView

- (void)setBackgroundColor:(UIColor *)color {
    if (color != nil && NPCEnabled && [self class] == [UIView class]) {
        NSString *parentName = NSStringFromClass([self.superview class]);
        NSString *grandparentName = NSStringFromClass([self.superview.superview class]);
        if ([parentName containsString:@"Slider"]) {
            if (NPCViewInScope(self)) {
                color = NPCTrackColor();
            }
        } else if ([grandparentName containsString:@"Slider"] ||
                   [grandparentName containsString:@"Waveform"]) {
            // Slider elapsed fill, or a waveform dot.
            if (NPCViewInScope(self)) {
                color = NPCIconColor;
            }
        }
    }
    %orig(color);
}

// Fallback for package views if their own setTintColor: override
// (hooked separately below) ever goes away.
- (void)setTintColor:(UIColor *)color {
    if (NPCEnabled &&
        [NSStringFromClass([self class]) containsString:@"CAPackage"] &&
        NPCViewInScope(self)) {
        color = NPCIconColor;
    }
    %orig(color);
}

// Catch a vibrant filter that was applied before the view entered
// the Now Playing subtree. Views without filters (almost all of
// them) cost one nil check.
- (void)didMoveToWindow {
    %orig;
    if (NPCEnabled && self.window != nil && self.layer.filters.count > 0 &&
        NPCViewInScope(self)) {
        NPCStripVibrantFilter(self);
    }
}

%end

// Block the vibrant filter at the point the system (re-)applies
// visual styling, which happens on playback/material updates --
// a one-shot strip only lasted a moment on device.
%hook CALayer

- (void)setFilters:(NSArray *)filters {
    if (NPCEnabled && filters.count > 0) {
        id delegate = self.delegate;
        if ([delegate isKindOfClass:[UIView class]] && NPCViewInScope((UIView *)delegate)) {
            NSArray *kept = NPCFiltersWithoutVibrant(filters);
            filters = kept.count > 0 ? kept : nil;
        }
    }
    %orig(filters);
}

%end

// The transport glyphs. This class overrides setTintColor: (verified
// on device), so the UIView-level hook alone would miss it. It
// exists in both injection targets, like MRUSlider.
@interface MRUCAPackageView : UIView
@end

%hook MRUCAPackageView

- (void)setTintColor:(UIColor *)color {
    %orig(NPCViewInScope(self) ? NPCIconColor : color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        self.tintColor = NPCIconColor;
        NPCStripVibrantFilter(self);
    }
}

%end

// The slider's plain-UIView track/fill have no didMoveToWindow hook
// of their own, so catch them from the slider itself. MRUGroupSlider
// (volume) is a subclass and inherits these. The class exists in
// both injection targets (SpringBoard's Control Center player and
// MediaRemoteUI's Lock Screen player, verified on device).
@interface MRUSlider : UIControl
@end

%hook MRUSlider

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        NPCApplyToSubtree(self);
    }
}

- (void)layoutSubviews {
    %orig;
    if (NPCViewInScope(self)) {
        NPCApplyToMRUSlider(self);
    }
}

%end

// The waveform's dots are colored through the waveform view's
// fillColor, not only their own backgroundColor.
@interface MRUWaveformView : UIView
@end

%hook MRUWaveformView

- (void)setFillColor:(UIColor *)color {
    %orig(NPCViewInScope(self) ? NPCIconColor : color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        NPCApplyToSubtree(self);
    }
}

%end

@interface MRUNowPlayingView : UIView
@end

%hook MRUNowPlayingView

- (void)layoutSubviews {
    %orig;
    if (NPCEnabled && NPCViewInScope(self)) {
        NPCReloadPrefsIfFileChanged();
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCViewInScope(self)) {
        NPCReloadPrefsIfFileChanged();
        NPCApplyToSubtree(self);
    }
}

%end

@interface MRUCoverSheetView : UIView
@end

%hook MRUCoverSheetView

- (void)layoutSubviews {
    %orig;
    if (NPCEnabled) {
        NPCReloadPrefsIfFileChanged();
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil) {
        NPCReloadPrefsIfFileChanged();
        NPCReapplyEverywhere();
    }
}

%end

%ctor {
    NPCReloadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, NPCPrefsChanged, (CFStringRef)NPCPrefsChangedNotification, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    // The player reappearing is the moment a color changed in
    // Settings has to be visible; re-check there too, in case the
    // Darwin notification landed while this process was suspended
    // or before the player subtree existed.
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    for (NSString *name in @[UIApplicationDidBecomeActiveNotification, UIApplicationWillEnterForegroundNotification]) {
        [center addObserverForName:name object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            NPCReloadPrefsIfFileChanged();
            NPCReapplyEverywhere();
        }];
    }
}
