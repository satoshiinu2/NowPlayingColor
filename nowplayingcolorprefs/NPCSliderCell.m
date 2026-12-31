#import "NPCSliderCell.h"
#import <Preferences/PSSpecifier.h>

@interface NPCSliderCell ()
@property (nonatomic, strong) UILabel *npcTitleLabel;
@property (nonatomic, strong) UILabel *npcValueLabel;
@end

@implementation NPCSliderCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        _npcTitleLabel = [[UILabel alloc] init];
        _npcTitleLabel.font = [UIFont systemFontOfSize:16.0];
        _npcTitleLabel.textColor = [UIColor labelColor];
        [self.contentView addSubview:_npcTitleLabel];

        _npcValueLabel = [[UILabel alloc] init];
        _npcValueLabel.font = [UIFont systemFontOfSize:16.0];
        _npcValueLabel.textColor = [UIColor secondaryLabelColor];
        _npcValueLabel.textAlignment = NSTextAlignmentRight;
        [self.contentView addSubview:_npcValueLabel];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    self.npcTitleLabel.text = specifier.name;
    [self updateValueLabel];
}

- (void)controlChanged:(UIControl *)control {
    [super controlChanged:control];
    [self updateValueLabel];
}

- (void)updateValueLabel {
    UISlider *slider = (UISlider *)self.control;
    self.npcValueLabel.text = slider ? [NSString stringWithFormat:@"%.0f%%", slider.value * 100.0] : nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat margin = 16.0;
    CGFloat valueWidth = 56.0;
    self.npcTitleLabel.frame = CGRectMake(margin, 5.0, width - 2.0 * margin - valueWidth, 20.0);
    self.npcValueLabel.frame = CGRectMake(width - margin - valueWidth, 5.0, valueWidth, 20.0);
    self.control.frame = CGRectMake(margin, 32.0, width - 2.0 * margin, 30.0);
    // The stock title label is unused by this layout; keep it out of
    // the way in case a future iOS starts drawing it again.
    self.titleLabel.frame = CGRectZero;
}

@end
