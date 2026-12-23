// The second step of sharing lyrics (ShareLyrics.m): the card with the picked lines, how its text and color
// look, and where it goes.
#import <UIKit/UIKit.h>

@interface SGRShareCard : NSObject
@property (nonatomic, copy) NSString *title, *artist;
@property (nonatomic, strong) UIImage *artwork;   // nil for none
@property (nonatomic, strong) UIColor *color;     // the cover's, nil when it is not known
@property (nonatomic, copy) NSArray<NSString *> *lines;
@end

@interface SGRShareCardPage : UIViewController
- (instancetype)initWithCard:(SGRShareCard *)card;
@end
