// The second step of sharing lyrics (ShareLyrics.m): the card with the picked lines, how its text looks, what is
// behind its text and behind the card itself in a story, and where it goes.
#import <UIKit/UIKit.h>

@class SGKaraokeLine, SPTPlayerTrack;

@interface SGRShareCard : NSObject
@property (nonatomic, copy) NSString *title, *artist;
@property (nonatomic, strong) UIImage *artwork;   // nil for none
@property (nonatomic, strong) UIImage *cover;     // the same, larger, to fill a background; nil for none
@property (nonatomic, strong) UIColor *color;     // the cover's, nil when it is not known
@property (nonatomic, copy) NSArray<SGKaraokeLine *> *lines;   // the picked ones, of `song`
@property (nonatomic, copy) NSArray<SGKaraokeLine *> *song;    // every line, copies a translation can be put on
@property (nonatomic, strong) SPTPlayerTrack *track;           // whose photos and Canvas are offered
@property (nonatomic, copy) NSString *trackID;                 // as SGKaraokePlayingTrack names it
@end

@interface SGRShareCardPage : UIViewController
- (instancetype)initWithCard:(SGRShareCard *)card;
@end
