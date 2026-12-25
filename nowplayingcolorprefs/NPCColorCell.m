#import "NPCColorCell.h"
#import <Preferences/PSSpecifier.h>

static NSString *const NPCPrefsDomain = @"com.satoshiinu.nowplayingcolor";
static NSString *const NPCPrefsChangedNotification = @"com.satoshiinu.nowplayingcolor/prefschanged";

static UIColor *NPCColorFromHex(NSString *hex) {
    if (![hex isKindOfClass:[NSString class]]) {
        return [UIColor whiteColor];
    }
    NSString *value = [hex stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([value hasPrefix:@"#"]) {
        value = [value substringFromIndex:1];
    }
    if (value.length != 6 && value.length != 8) {
        return [UIColor whiteColor];
    }
    unsigned int rgba = 0;
    if (![[NSScanner scannerWithString:value] scanHexInt:&rgba]) {
        return [UIColor whiteColor];
    }
    if (value.length == 6) {
        rgba = (rgba << 8) | 0xFF;
    }
    return [UIColor colorWithRed:((rgba >> 24) & 0xFF) / 255.0
                           green:((rgba >> 16) & 0xFF) / 255.0
                            blue:((rgba >> 8) & 0xFF) / 255.0
                           alpha:(rgba & 0xFF) / 255.0];
}

static NSString *NPCHexFromColor(UIColor *color) {
    CGFloat r = 1.0, g = 1.0, b = 1.0, a = 1.0;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat white = 1.0;
        if ([color getWhite:&white alpha:&a]) {
            r = g = b = white;
        }
    }
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X",
            (unsigned int)lround(MIN(MAX(r, 0.0), 1.0) * 255.0),
            (unsigned int)lround(MIN(MAX(g, 0.0), 1.0) * 255.0),
            (unsigned int)lround(MIN(MAX(b, 0.0), 1.0) * 255.0),
            (unsigned int)lround(MIN(MAX(a, 0.0), 1.0) * 255.0)];
}

@interface NPCColorCell ()
@property (nonatomic, strong) UIColorWell *colorWell;
@end

@implementation NPCColorCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _colorWell = [[UIColorWell alloc] initWithFrame:CGRectZero];
        _colorWell.supportsAlpha = YES;
        _colorWell.title = specifier.name;
        [_colorWell addTarget:self action:@selector(colorWellChanged:) forControlEvents:UIControlEventValueChanged];
        [self.contentView addSubview:_colorWell];
        [self refreshColorWell];
    }
    return self;
}

- (NSString *)preferenceKey {
    return [self.specifier propertyForKey:@"key"];
}

- (void)refreshColorWell {
    NSString *key = [self preferenceKey];
    if (key.length == 0) {
        return;
    }
    CFStringRef domain = (__bridge CFStringRef)NPCPrefsDomain;
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key, domain);
    NSString *hex = CFBridgingRelease(value);
    self.colorWell.selectedColor = NPCColorFromHex(hex);
}

- (void)colorWellChanged:(UIColorWell *)well {
    NSString *key = [self preferenceKey];
    if (key.length == 0 || well.selectedColor == nil) {
        return;
    }
    CFStringRef domain = (__bridge CFStringRef)NPCPrefsDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)NPCHexFromColor(well.selectedColor),
                             domain);
    CFPreferencesAppSynchronize(domain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)NPCPrefsChangedNotification,
                                         NULL, NULL, YES);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize wellSize = [self.colorWell sizeThatFits:CGSizeMake(60.0, 34.0)];
    CGFloat width = MAX(wellSize.width, 44.0);
    CGFloat height = MAX(wellSize.height, 32.0);
    CGRect bounds = self.contentView.bounds;
    self.colorWell.frame = CGRectMake(bounds.size.width - width - 16.0,
                                      (bounds.size.height - height) / 2.0,
                                      width, height);
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self refreshColorWell];
}

@end
