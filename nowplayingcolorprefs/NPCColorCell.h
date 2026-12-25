#import <Preferences/PSTableCell.h>

// A preference cell with a stock UIColorWell (the system color
// picker) on the right. The specifier's "key" names the preference
// the picked color is stored under, as a "#RRGGBBAA" hex string in
// the com.satoshiinu.nowplayingcolor domain. No Alderis dependency.
@interface NPCColorCell : PSTableCell
@end
