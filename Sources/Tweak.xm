#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>

@interface CAFilter : NSObject
+ (instancetype)filterWithName:(NSString *)name;
@end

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

// Settings are per surface: the Lock Screen player and the
// Control Center player each have their own enabled switch,
// colors, background, and artwork toggle.
typedef struct {
    BOOL enabled;
    BOOL artwork;
    // Per-element switches: e.g. recolor text/icons but leave the
    // background stock, or the reverse.
    BOOL textEnabled;
    BOOL iconEnabled;
    BOOL backgroundEnabled;
    UIColor *textColor;
    UIColor *iconColor;
    UIColor *backgroundColor;
    CGFloat subtitleOpacity;
    BOOL waveformEnabled;
} NPCSurfaceSettings;

static NPCSurfaceSettings NPCLockSettings;
static NPCSurfaceSettings NPCControlCenterSettings;
static NPCSurfaceSettings NPCIslandSettings;
static UIColor *NPCArtworkColor = nil;
static UIImage *NPCArtworkPatternImage = nil;
static NSMutableDictionary<NSString *, UIColor *> *NPCShiftedPatternCache = nil;
static UIColor *NPCArtworkSolidColor = nil;
static UIImage *NPCLastArtworkSource = nil;

// The waveform looks good because its artwork is enlarged,
// blurred, saturated, and lifted by a lighten layer before the
// bars mask it. Filling text/icons with the raw artwork instead
// shows the jacket's own text and artwork shapes. So bake the
// same treatment into the pattern image: enlarge, strong blur,
// saturation up, gamma lift. Processed once per track.
static UIColor *NPCProcessedArtworkColor(UIImage *image) {
    if (image == nil) {
        return nil;
    }
    if (image == NPCLastArtworkSource && NPCArtworkColor != nil) {
        return NPCArtworkColor;
    }
    CIImage *input = [CIImage imageWithCGImage:image.CGImage];
    if (input == nil) {
        return nil;
    }
    // Enlarge first so the blur eats detail, not just edges.
    CIFilter *scale = [CIFilter filterWithName:@"CILanczosScaleTransform"];
    [scale setValue:input forKey:kCIInputImageKey];
    [scale setValue:@3.0 forKey:kCIInputScaleKey];
    CIImage *enlarged = scale.outputImage ?: input;

    // Clamp edges first: unclamped blur spreads transparent
    // black inward and the whole pattern goes dark.
    CIFilter *clamp = [CIFilter filterWithName:@"CIAffineClamp"];
    [clamp setValue:enlarged forKey:kCIInputImageKey];
    CIImage *clamped = clamp.outputImage ?: enlarged;

    CIFilter *blur = [CIFilter filterWithName:@"CIGaussianBlur"];
    [blur setValue:clamped forKey:kCIInputImageKey];
    [blur setValue:@20.0 forKey:kCIInputRadiusKey];
    CIImage *blurred = blur.outputImage ?: enlarged;

    CIFilter *controls = [CIFilter filterWithName:@"CIColorControls"];
    [controls setValue:blurred forKey:kCIInputImageKey];
    [controls setValue:@2.0 forKey:kCIInputSaturationKey];
    [controls setValue:@0.05 forKey:kCIInputBrightnessKey];
    CIImage *saturated = controls.outputImage ?: blurred;

    // Lighten-layer equivalent: lift dark jackets so text stays
    // readable on the black card.
    CIFilter *gamma = [CIFilter filterWithName:@"CIGammaAdjust"];
    [gamma setValue:saturated forKey:kCIInputImageKey];
    [gamma setValue:@0.8 forKey:@"inputPower"];
    CIImage *lifted = gamma.outputImage ?: saturated;

    // Crop the center at player size so the pattern reads as one
    // gradient across the card instead of tiling small.
    CGRect extent = enlarged.extent;
    CGFloat width = MIN(extent.size.width, 750.0);
    CGFloat height = MIN(extent.size.height, 420.0);
    CGRect crop = CGRectMake(extent.origin.x + (extent.size.width - width) / 2.0,
                             extent.origin.y + (extent.size.height - height) / 2.0,
                             width, height);
    static CIContext *context = nil;
    if (context == nil) {
        context = [CIContext contextWithOptions:nil];
    }
    CGImageRef rendered = [context createCGImage:lifted fromRect:crop];
    if (rendered == NULL) {
        return nil;
    }
    UIImage *processed = [UIImage imageWithCGImage:rendered];
    CGImageRelease(rendered);
    // Pattern colors tile at image size, from each view's own
    // origin. Size one tile to the screen width so it never
    // repeats inside a view; per-view shifting (below) aligns
    // the gradient across the whole card.
    CGFloat tileWidth = UIScreen.mainScreen.bounds.size.width;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(tileWidth, 167.0), YES, 1.0);
    [processed drawInRect:CGRectMake(0, 0, tileWidth, 167.0)];
    UIImage *tile = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (tile != nil) {
        processed = tile;
    }
    NPCArtworkPatternImage = processed;
    NPCShiftedPatternCache = [NSMutableDictionary dictionary];

    CIFilter *average = [CIFilter filterWithName:@"CIAreaAverage"];
    [average setValue:lifted forKey:kCIInputImageKey];
    [average setValue:[CIVector vectorWithCGRect:crop] forKey:kCIInputExtentKey];
    CIImage *averageImage = average.outputImage;
    if (averageImage != nil) {
        uint8_t pixel[4] = {0, 0, 0, 255};
        CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
        [context render:averageImage toBitmap:pixel rowBytes:4
                 bounds:CGRectMake(0, 0, 1, 1)
                 format:kCIFormatRGBA8
             colorSpace:colorSpace];
        CGColorSpaceRelease(colorSpace);
        NPCArtworkSolidColor = [UIColor colorWithRed:pixel[0] / 255.0
                                                green:pixel[1] / 255.0
                                                 blue:pixel[2] / 255.0
                                                alpha:1.0];
    }
    NPCLastArtworkSource = image;
    return [UIColor colorWithPatternImage:processed];
}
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
    NSArray<NSString *> *keys = @[@"enabled", @"lockScreenOnly", @"lockEnabled", @"textColor", @"iconColor", @"backgroundColor", @"artworkColor", @"ccEnabled", @"ccTextColor", @"ccIconColor", @"ccBackgroundColor", @"ccArtworkColor", @"textEnabled", @"iconEnabled", @"backgroundEnabled", @"ccTextEnabled", @"ccIconEnabled", @"ccBackgroundEnabled", @"diEnabled", @"diArtworkColor", @"diTextColor", @"diIconColor", @"diBackgroundColor", @"diTextEnabled", @"diIconEnabled", @"diBackgroundEnabled", @"subtitleOpacity", @"ccSubtitleOpacity", @"diSubtitleOpacity", @"waveformEnabled", @"ccWaveformEnabled", @"diWaveformEnabled"];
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
    UIColor *defaultAccent = NPCColorFromHex(@"#E22400FF", [UIColor whiteColor]);
    UIColor *defaultBackground = NPCColorFromHex(@"#000000FF", [UIColor blackColor]);

    // Migration: the old global Enabled becomes the Lock Screen
    // switch, and Lock Screen Only on means Control Center starts
    // disabled.
    NSNumber *lockEnabled = prefs[@"lockEnabled"] ?: prefs[@"enabled"];
    NPCLockSettings.enabled = lockEnabled ? lockEnabled.boolValue : YES;
    NPCLockSettings.artwork = [prefs[@"artworkColor"] boolValue];
    NPCLockSettings.textColor = NPCColorFromHex(prefs[@"textColor"], defaultAccent);
    NPCLockSettings.iconColor = NPCColorFromHex(prefs[@"iconColor"], defaultAccent);
    NPCLockSettings.backgroundColor = NPCColorFromHex(prefs[@"backgroundColor"], defaultBackground);
    NPCLockSettings.textEnabled = prefs[@"textEnabled"] ? [prefs[@"textEnabled"] boolValue] : YES;
    NPCLockSettings.iconEnabled = prefs[@"iconEnabled"] ? [prefs[@"iconEnabled"] boolValue] : YES;
    NPCLockSettings.backgroundEnabled = prefs[@"backgroundEnabled"] ? [prefs[@"backgroundEnabled"] boolValue] : YES;

    NSNumber *ccEnabled = prefs[@"ccEnabled"];
    if (ccEnabled != nil) {
        NPCControlCenterSettings.enabled = ccEnabled.boolValue;
    } else {
        NSNumber *lockScreenOnly = prefs[@"lockScreenOnly"];
        NPCControlCenterSettings.enabled = lockScreenOnly ? !lockScreenOnly.boolValue : NO;
    }
    NPCControlCenterSettings.artwork = [prefs[@"ccArtworkColor"] boolValue];
    NPCControlCenterSettings.textColor = NPCColorFromHex(prefs[@"ccTextColor"], defaultAccent);
    NPCControlCenterSettings.iconColor = NPCColorFromHex(prefs[@"ccIconColor"], defaultAccent);
    NPCControlCenterSettings.backgroundColor = NPCColorFromHex(prefs[@"ccBackgroundColor"], defaultBackground);
    NPCControlCenterSettings.textEnabled = prefs[@"ccTextEnabled"] ? [prefs[@"ccTextEnabled"] boolValue] : YES;
    NPCControlCenterSettings.iconEnabled = prefs[@"ccIconEnabled"] ? [prefs[@"ccIconEnabled"] boolValue] : YES;
    NPCControlCenterSettings.backgroundEnabled = prefs[@"ccBackgroundEnabled"] ? [prefs[@"ccBackgroundEnabled"] boolValue] : YES;

    NPCIslandSettings.enabled = [prefs[@"diEnabled"] boolValue];
    NPCIslandSettings.artwork = [prefs[@"diArtworkColor"] boolValue];
    NPCIslandSettings.textColor = NPCColorFromHex(prefs[@"diTextColor"], defaultAccent);
    NPCIslandSettings.iconColor = NPCColorFromHex(prefs[@"diIconColor"], defaultAccent);
    NPCIslandSettings.backgroundColor = NPCColorFromHex(prefs[@"diBackgroundColor"], defaultBackground);
    NPCIslandSettings.textEnabled = prefs[@"diTextEnabled"] ? [prefs[@"diTextEnabled"] boolValue] : YES;
    NPCIslandSettings.iconEnabled = prefs[@"diIconEnabled"] ? [prefs[@"diIconEnabled"] boolValue] : YES;
    NPCIslandSettings.backgroundEnabled = prefs[@"diBackgroundEnabled"] ? [prefs[@"diBackgroundEnabled"] boolValue] : YES;

    if (!((NPCLockSettings.enabled && NPCLockSettings.artwork) ||
          (NPCControlCenterSettings.enabled && NPCControlCenterSettings.artwork) ||
          (NPCIslandSettings.enabled && NPCIslandSettings.artwork))) {
        NPCArtworkColor = nil;
        NPCArtworkPatternImage = nil;
        NPCShiftedPatternCache = nil;
        NPCArtworkSolidColor = nil;
        NPCLastArtworkSource = nil;
    }
    // Per-surface subtitle opacity; the old shared key seeds all.
    NSNumber *sharedOpacity = prefs[@"subtitleOpacity"];
    CGFloat shared = sharedOpacity ? MIN(MAX(sharedOpacity.doubleValue, 0.0), 1.0) : 0.6;
    NSNumber *ccOpacity = prefs[@"ccSubtitleOpacity"];
    NSNumber *diOpacity = prefs[@"diSubtitleOpacity"];
    NPCLockSettings.subtitleOpacity = shared;
    NPCControlCenterSettings.subtitleOpacity = ccOpacity ? MIN(MAX(ccOpacity.doubleValue, 0.0), 1.0) : shared;
    NPCIslandSettings.subtitleOpacity = diOpacity ? MIN(MAX(diOpacity.doubleValue, 0.0), 1.0) : shared;
    NPCLockSettings.waveformEnabled = prefs[@"waveformEnabled"] ? [prefs[@"waveformEnabled"] boolValue] : YES;
    NPCControlCenterSettings.waveformEnabled = prefs[@"ccWaveformEnabled"] ? [prefs[@"ccWaveformEnabled"] boolValue] : YES;
    NPCIslandSettings.waveformEnabled = prefs[@"diWaveformEnabled"] ? [prefs[@"diWaveformEnabled"] boolValue] : YES;
}

// With Color From Artwork on, text and icons are filled with the
// album artwork itself (pattern color, like the waveform masks
// the artwork into its dots) instead of the picked colors.
typedef NS_ENUM(NSInteger, NPCSurface) {
    NPCSurfaceNone = 0,
    NPCSurfaceLockScreen,
    NPCSurfaceControlCenter,
    NPCSurfaceIsland,
};

static NPCSurface NPCSurfaceForView(UIView *view);
static NPCSurfaceSettings *NPCSettingsForSurface(NPCSurface surface) {
    switch (surface) {
        case NPCSurfaceControlCenter: return &NPCControlCenterSettings;
        case NPCSurfaceIsland: return &NPCIslandSettings;
        default: return &NPCLockSettings;
    }
}

static UIColor *NPCEffectivePatternColor(UIView *view);

// Pattern origin is each view's own origin, so shift the tile
// by the view's position inside the player card: the gradient
// then runs edge to edge across the card, connected between
// title, subtitle, and seek bar.
static UIColor *NPCPatternColorForView(UIView *view) {
    if (NPCArtworkPatternImage == nil || view == nil) {
        return NPCArtworkColor;
    }
    UIView *card = nil;
    for (UIView *current = view; current != nil; current = current.superview) {
        NSString *name = NSStringFromClass([current class]);
        if ([name isEqualToString:@"MRUNowPlayingView"] ||
            [name isEqualToString:@"MRUActivityNowPlayingView"]) {
            card = current;
            break;
        }
    }
    if (card == nil) {
        return NPCArtworkColor;
    }
    CGPoint offset = [view convertPoint:CGPointZero toView:card];
    NSString *key = [NSString stringWithFormat:@"%.0f,%.0f", offset.x, offset.y];
    UIColor *cached = NPCShiftedPatternCache[key];
    if (cached != nil) {
        return cached;
    }
    CGSize size = NPCArtworkPatternImage.size;
    UIGraphicsBeginImageContextWithOptions(size, YES, 1.0);
    [NPCArtworkPatternImage drawAtPoint:CGPointMake(-offset.x, -offset.y)];
    // Wrap the parts that fell off so the tile stays full.
    [NPCArtworkPatternImage drawAtPoint:CGPointMake(size.width - offset.x, -offset.y)];
    [NPCArtworkPatternImage drawAtPoint:CGPointMake(-offset.x, size.height - offset.y)];
    [NPCArtworkPatternImage drawAtPoint:CGPointMake(size.width - offset.x, size.height - offset.y)];
    UIImage *shifted = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (shifted == nil) {
        return NPCArtworkColor;
    }
    UIColor *color = [UIColor colorWithPatternImage:shifted];
    NPCShiftedPatternCache[key] = color;
    return color;
}

static UIColor *NPCEffectiveTextColor(UIView *view) {
    NPCSurfaceSettings *settings = NPCSettingsForSurface(NPCSurfaceForView(view));
    return (settings->artwork && NPCArtworkColor != nil) ? NPCPatternColorForView(view) : settings->textColor;
}

static UIColor *NPCEffectiveIconColor(UIView *view) {
    NPCSurfaceSettings *settings = NPCSettingsForSurface(NPCSurfaceForView(view));
    // Glyphs (CAPackage) ignore pattern colors and stay white,
    // so icons take the processed artwork's average color.
    return (settings->artwork && NPCArtworkSolidColor != nil) ? NPCArtworkSolidColor : settings->iconColor;
}

static UIColor *NPCEffectivePatternColor(UIView *view) {
    NPCSurfaceSettings *settings = NPCSettingsForSurface(NPCSurfaceForView(view));
    return (settings->artwork && NPCArtworkColor != nil) ? NPCPatternColorForView(view) : settings->iconColor;
}

static void NPCReapplyEverywhere(void);

static NSUInteger NPCReapplyGeneration = 0;

static void NPCScheduleReapply(void) {
    // Keep only the latest schedule: a track skip supersedes
    // pending passes instead of stacking full window walks,
    // and is never dropped by a coalescing guard.
    NSUInteger generation = ++NPCReapplyGeneration;
    for (NSNumber *delay in @[@0.0, @0.15, @0.5, @1.2]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (generation == NPCReapplyGeneration) {
                NPCReapplyEverywhere();
            }
        });
    }
}

// Artwork changed (track skip, including the 3D flip animation
// in MRUArtworkView): process now and reapply right away.
static BOOL NPCAnyArtworkEnabled(void) {
    return (NPCLockSettings.enabled && NPCLockSettings.artwork) ||
           (NPCControlCenterSettings.enabled && NPCControlCenterSettings.artwork) ||
           (NPCIslandSettings.enabled && NPCIslandSettings.artwork);
}

static void NPCArtworkImageChanged(UIImage *image) {
    if (image == nil || !NPCAnyArtworkEnabled()) {
        return;
    }
    UIColor *pattern = NPCProcessedArtworkColor(image);
    if (pattern != nil) {
        NPCArtworkColor = pattern;
    }
    NPCScheduleReapply();
}


// Which player a view belongs to. The Lock Screen player lives
// under a cover sheet ancestor; the Control Center player is the
// media-controls subtree in SpringBoard. The Dynamic Island
// player lives under MRUActivityNowPlayingView.
static NPCSurface NPCSurfaceForView(UIView *view) {
    if (view == nil) {
        return NPCSurfaceNone;
    }
    BOOL inMediaControls = NO;
    for (UIView *current = view; current != nil; current = current.superview) {
        NSString *className = NSStringFromClass([current class]);
        if ([className isEqualToString:@"MRUActivityNowPlayingView"]) {
            return NPCSurfaceIsland;
        }
        if ([className containsString:@"CoverSheet"]) {
            return NPCSurfaceLockScreen;
        }
        if ([className containsString:@"NowPlaying"] || [className containsString:@"MediaControls"]) {
            inMediaControls = YES;
        }
    }
    return inMediaControls ? NPCSurfaceControlCenter : NPCSurfaceNone;
}

static BOOL NPCViewInScope(UIView *view) {
    NPCSurface surface = NPCSurfaceForView(view);
    return surface != NPCSurfaceNone && NPCSettingsForSurface(surface)->enabled;
}

static BOOL NPCAnySurfaceEnabled(void) {
    return NPCLockSettings.enabled || NPCControlCenterSettings.enabled || NPCIslandSettings.enabled;
}

static BOOL NPCTextEnabledForView(UIView *view) {
    NPCSurface surface = NPCSurfaceForView(view);
    NPCSurfaceSettings *settings = NPCSettingsForSurface(surface);
    return surface != NPCSurfaceNone && settings->enabled && settings->textEnabled;
}

static BOOL NPCIconEnabledForView(UIView *view) {
    NPCSurface surface = NPCSurfaceForView(view);
    NPCSurfaceSettings *settings = NPCSettingsForSurface(surface);
    return surface != NPCSurfaceNone && settings->enabled && settings->iconEnabled;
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
    CGFloat factor = NPCIsSubtitleLabel(label) ? NPCSettingsForSurface(NPCSurfaceForView(label))->subtitleOpacity : 1.0;
    UIColor *color = NPCEffectiveTextColor(label);
    CGFloat cr, cg, cb, ca;
    if (![color getRed:&cr green:&cg blue:&cb alpha:&ca]) {
        // Pattern color (artwork fill): fade the pattern itself.
        return [color colorWithAlphaComponent:factor];
    }
    return [UIColor colorWithRed:cr green:cg blue:cb alpha:ca * factor];
}

static UIColor *NPCTrackColor(UIView *view) {
    UIColor *color = NPCEffectiveIconColor(view);
    CGFloat alpha = 1.0;
    if (![color getRed:NULL green:NULL blue:NULL alpha:&alpha]) {
        return [color colorWithAlphaComponent:0.3];
    }
    return [color colorWithAlphaComponent:0.3 * alpha];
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
        subview.backgroundColor = NPCTrackColor(slider);
        for (UIView *fill in subview.subviews) {
            if ([fill class] == [UIView class]) {
                fill.backgroundColor = NPCEffectivePatternColor(slider);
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

// The card background itself is not a view inside the player: the
// glass/material sits behind the MediaRemoteUI window (verified by
// hierarchy dump -- no background view in MRUNowPlayingView). So a
// background color is painted by our own view inserted behind the
// player's content. Default is opaque black (the user's chosen
// look with the red foreground); clear leaves the stock glass
// untouched, a translucent color tints it.
static const NSInteger NPCBackgroundViewTag = 0x4E504342; // 'NPCB'

static void NPCApplyBackground(UIView *playerView) {
    UIView *background = [playerView viewWithTag:NPCBackgroundViewTag];
    NPCSurfaceSettings *settings = NPCSettingsForSurface(NPCSurfaceForView(playerView));
    UIColor *backgroundColor = settings->backgroundColor;
    CGFloat alpha = 0.0;
    [backgroundColor getRed:NULL green:NULL blue:NULL alpha:&alpha];
    if (!settings->backgroundEnabled || alpha <= 0.001) {
        [background removeFromSuperview];
        return;
    }
    if (background == nil) {
        background = [[UIView alloc] initWithFrame:playerView.bounds];
        background.tag = NPCBackgroundViewTag;
        background.userInteractionEnabled = NO;
        background.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        background.layer.cornerRadius = 24.0;
        background.layer.masksToBounds = YES;
        [playerView insertSubview:background atIndex:0];
    }
    if (!CGRectEqualToRect(background.frame, playerView.bounds)) {
        background.frame = playerView.bounds;
    }
    background.backgroundColor = backgroundColor;
}

static void NPCReapplyEverywhere(void);


static void NPCApplyToSubtree(UIView *view) {
    if (!NPCAnySurfaceEnabled() || view == nil) {
        return;
    }
    // Strip the vibrant filter only for elements being recolored;
    // a stock element keeps its stock rendering.
    NSString *className = NSStringFromClass([view class]);
    if (![className containsString:@"Waveform"] &&
        ([view isKindOfClass:[UILabel class]] ? NPCTextEnabledForView(view) : NPCIconEnabledForView(view))) {
        NPCStripVibrantFilter(view);
    }
    if ([className containsString:@"Waveform"] &&
        [view respondsToSelector:@selector(artworkImage)]) {
        // Read-only: the waveform's own artwork image, applied
        // to everything else as a pattern color.
        // State updates belong to setArtworkImage:; reading here
        // is only for the first paint before any change fires.
        // Two waveforms holding different images would otherwise
        // flip-flop and reprocess forever.
        if (NPCArtworkColor == nil && NPCAnyArtworkEnabled()) {
            UIImage *image = [view performSelector:@selector(artworkImage)];
            UIColor *pattern = NPCProcessedArtworkColor(image);
            if (pattern != nil) {
                NPCArtworkColor = pattern;
            }
        }
        if (NPCIconEnabledForView(view) &&
            NPCSettingsForSurface(NPCSurfaceForView(view))->waveformEnabled) {
            if ([view respondsToSelector:@selector(setFillColor:)]) {
                [view performSelector:@selector(setFillColor:)
                           withObject:NPCEffectiveIconColor(view)];
            }
            // Bars may have a nil backgroundColor when the
            // waveform has no artwork image; paint leaf plain
            // UIViews regardless, or they stay invisible.
            NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithArray:view.subviews];
            while (stack.count > 0) {
                UIView *sub = stack.lastObject;
                [stack removeLastObject];
                if ([sub class] == [UIView class] && sub.subviews.count == 0) {
                    NPCStripVibrantFilter(sub);
                    sub.backgroundColor = NPCEffectiveIconColor(view);
                }
                [stack addObjectsFromArray:sub.subviews];
            }
        }
        return;
    }
    if (([className isEqualToString:@"MRUNowPlayingView"] || [className isEqualToString:@"MRUActivityNowPlayingView"]) && NPCViewInScope(view)) {
        NPCApplyBackground(view);
    }
    if ([className containsString:@"CAPackage"] && NPCIconEnabledForView(view)) {
        // The visible transport glyphs are MRUCAPackageViews, not
        // the buttons' (hidden) image views; the system tints the
        // package view with the stock foreground color directly.
        view.tintColor = NPCEffectiveIconColor(view);
    } else if ([view isKindOfClass:[UILabel class]] && NPCTextEnabledForView(view)) {
        UILabel *label = (UILabel *)view;
        label.textColor = NPCAdjustedTextColorForLabel(label, label.textColor);
    } else if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        if (NPCIconEnabledForView(button)) {
            button.tintColor = NPCEffectiveIconColor(button);
        }
        if (NPCTextEnabledForView(button)) {
            [button setTitleColor:NPCEffectiveTextColor(button) forState:UIControlStateNormal];
        }
    } else if ([view isKindOfClass:[UIImageView class]] && NPCIconEnabledForView(view)) {
        // Template (symbol) images take the tint; album artwork is
        // not a template image and is unaffected.
        view.tintColor = NPCEffectiveIconColor(view);
    } else if ([view isKindOfClass:[UISlider class]] && NPCIconEnabledForView(view)) {
        UISlider *slider = (UISlider *)view;
        slider.tintColor = NPCEffectivePatternColor(slider);
        slider.minimumTrackTintColor = NPCEffectivePatternColor(slider);
        slider.maximumTrackTintColor = NPCTrackColor(slider);
        slider.thumbTintColor = NPCEffectiveIconColor(slider);
    } else if (NPCIsMRUSlider(view) && NPCIconEnabledForView(view)) {
        NPCApplyToMRUSlider(view);
    } else if ([view isKindOfClass:[UIProgressView class]] && NPCIconEnabledForView(view)) {
        ((UIProgressView *)view).progressTintColor = NPCEffectiveIconColor(view);
    }
    for (UIView *subview in view.subviews) {
        NPCApplyToSubtree(subview);
    }
}

static BOOL NPCApplying = NO;

static void NPCReapplyEverywhere(void) {
    if (!NPCAnySurfaceEnabled() || NPCApplying) {
        return;
    }
    NPCApplying = YES;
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
    NPCApplying = NO;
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

%group NowPlayingColor

%hook UILabel

- (void)setTextColor:(UIColor *)color {
    if (NPCTextEnabledForView(self)) {
        color = NPCAdjustedTextColorForLabel(self, color);
    }
    %orig(color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCTextEnabledForView(self)) {
        NPCStripVibrantFilter(self);
        self.textColor = NPCAdjustedTextColorForLabel(self, self.textColor);
    }
}

%end

%hook UIButton

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCIconEnabledForView(self)) {
        NPCStripVibrantFilter(self);
        self.tintColor = NPCEffectiveIconColor(self);
    }
}

%end

%hook UIImageView

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCIconEnabledForView(self)) {
        NPCStripVibrantFilter(self);
        self.tintColor = NPCEffectiveIconColor(self);
    }
}

%end

%hook UISlider

- (void)setMaximumTrackTintColor:(UIColor *)color {
    %orig(NPCIconEnabledForView(self) ? NPCTrackColor(self) : color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCIconEnabledForView(self)) {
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
    if (NPCAnySurfaceEnabled() && [self class] == [UIView class]) {
        NSString *parentName = NSStringFromClass([self.superview class]);
        NSString *grandparentName = NSStringFromClass([self.superview.superview class]);
        if ([parentName containsString:@"Slider"]) {
            if (NPCIconEnabledForView(self)) {
                color = NPCTrackColor(self);
            }
        } else if ([grandparentName containsString:@"Slider"]) {
            // Slider elapsed fill.
            if (NPCIconEnabledForView(self)) {
                color = NPCEffectivePatternColor(self);
            }
        }
    }
    %orig(color);
}

// Catch a vibrant filter that was applied before the view entered
// the Now Playing subtree. Views without filters (almost all of
// them) cost one nil check.
- (void)didMoveToWindow {
    %orig;
    if (NPCAnySurfaceEnabled() && self.window != nil && self.layer.filters.count > 0 &&
        ([self isKindOfClass:[UILabel class]] ? NPCTextEnabledForView(self) : NPCIconEnabledForView(self))) {
        NPCStripVibrantFilter(self);
    }
}

%end

// Block the vibrant filter at the point the system (re-)applies
// visual styling, which happens on playback/material updates --
// a one-shot strip only lasted a moment on device.
%hook CALayer

- (void)setFilters:(NSArray *)filters {
    if (NPCAnySurfaceEnabled() && filters.count > 0) {
        id delegate = self.delegate;
        if ([delegate isKindOfClass:[UIView class]] &&
            ([delegate isKindOfClass:[UILabel class]] ? NPCTextEnabledForView((UIView *)delegate)
                                                      : NPCIconEnabledForView((UIView *)delegate))) {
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
    if (NPCIconEnabledForView(self)) {
        color = NPCEffectiveIconColor(self);
    }
    %orig(color);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window != nil && NPCIconEnabledForView(self)) {
        self.tintColor = NPCEffectiveIconColor(self);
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
    if (self.window != nil && NPCIconEnabledForView(self)) {
        NPCApplyToSubtree(self);
    }
}

- (void)layoutSubviews {
    %orig;
    if (NPCIconEnabledForView(self)) {
        NPCApplyToMRUSlider(self);
    }
}

%end

// The waveform's dots are colored through the waveform view's
// fillColor, not only their own backgroundColor.
@interface MRUWaveformView : UIView
@end

%hook MRUWaveformView

- (void)setArtworkImage:(UIImage *)image {
    %orig;
    NPCArtworkImageChanged(image);
}


%end

@interface MRUArtworkView : UIView
@end

%hook MRUArtworkView

- (void)setArtworkImage:(UIImage *)image {
    %orig;
    NPCArtworkImageChanged(image);
}

%end

@interface MRUNowPlayingView : UIView
@end

%hook MRUNowPlayingView

- (void)layoutSubviews {
    %orig;
    if (NPCAnySurfaceEnabled() && NPCViewInScope(self)) {
        NPCReloadPrefsIfFileChanged();
        NPCApplyBackground(self);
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

@interface MRUMarqueeLabel : UIView
@end

%hook MRUMarqueeLabel

// Interaction reapplies visual styling through here, bypassing
// setTextColor:, which is why colors reverted on tap.
- (void)mru_applyVisualStylingWithColor:(UIColor *)color alpha:(CGFloat)alpha blendMode:(NSInteger)blendMode {
    if (NPCViewInScope(self) && NPCTextEnabledForView(self)) {
        CGFloat factor = self.frame.origin.y > 1.0 ? NPCSettingsForSurface(NPCSurfaceForView(self))->subtitleOpacity : 1.0;
        UIColor *effective = NPCEffectiveTextColor(self);
        CGFloat cr, cg, cb, ca;
        if ([effective getRed:&cr green:&cg blue:&cb alpha:&ca]) {
            %orig(effective, ca * factor, 0);
        } else {
            %orig([effective colorWithAlphaComponent:factor], 1.0, 0);
        }
        return;
    }
    %orig;
}

%end

%hook MRUCAPackageView

- (void)mru_applyVisualStylingWithColor:(UIColor *)color alpha:(CGFloat)alpha blendMode:(NSInteger)blendMode {
    if (NPCViewInScope(self) && NPCIconEnabledForView(self)) {
        %orig(NPCEffectiveIconColor(self), 1.0, 0);
        return;
    }
    %orig;
}

%end

@interface MRUActivityNowPlayingView : UIView
@end

%hook MRUActivityNowPlayingView

- (void)layoutSubviews {
    %orig;
    if (NPCAnySurfaceEnabled() && NPCViewInScope(self)) {
        NPCReloadPrefsIfFileChanged();
        NPCApplyBackground(self);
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
    if (NPCAnySurfaceEnabled()) {
        NPCReloadPrefsIfFileChanged();
        // Appearance does not always move the view to a window;
        // layout is the reliable signal. Throttled reapply.
        static NSDate *lastApply = nil;
        NSDate *now = [NSDate date];
        if (lastApply == nil || [now timeIntervalSinceDate:lastApply] > 0.5) {
            lastApply = now;
            NPCApplyToSubtree(self);
        }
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
    // Delayed hook installation: SpringBoard has to check in with
    // backboardd shortly after launch, and broad hooks (UIView
    // layout, CALayer filters, control color setters) firing
    // throughout the launch layout storm can push it past that
    // watchdog deadline on a 2 GB device. The player colors do
    // not matter during the first seconds, so install after
    // launch has settled, then reapply once so an already-visible
    // player is colored without waiting for the next layout. The
    // block runs on the main queue, so it also cannot fire while
    // the main thread is still inside
    // applicationDidFinishLaunching:.
    // Install 3 seconds after launch finishes, with a 20 second
    // fallback in case the notification never arrives. A plain
    // fixed delay from load time is not enough: a heavy launch
    // (tweak install, userspace reboot) can still be inside the
    // checkin window when it fires.
    void (^installHooks)(void) = ^{
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            %init(NowPlayingColor);
            NPCReapplyEverywhere();
        });
    };
    [center addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), installHooks);
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), installHooks);
}
