// The song's Canvas as the moving background behind a lyrics card (ShareCard.m): found, played in the preview, and
// written with the card over it to a video any app takes.
#import <UIKit/UIKit.h>

@class SPTPlayerTrack;

// The Canvas video of `track` as a local file, or nil when it has none. Only Spotify's own Canvas, never Apple Music's
// cover. `done` runs once on the main queue. Main queue.
void SGRShareCanvasFor(SPTPlayerTrack *track, void (^done)(NSURL *file));

// A view that plays `file` muted and looped, filling itself, without touching the audio session or what is playing.
// Stops when it leaves its window, plays again when it is back.
@interface SGRShareCanvasView : UIView
- (instancetype)initWithFile:(NSURL *)file;
@end

extern const NSTimeInterval SGRShareCanvasSeconds;   // 8
// Writes `file` with `card` over it, still, to a new 1080 x 1920 H.264 mp4 with no sound, looped to about
// SGRShareCanvasSeconds or more, whole passes only. The card is as wide as `width` of the frame (0 to 1), in the middle, and shrunk to fit when
// too tall; a nil card leaves the Canvas bare, as Instagram takes it with the card beside it as a sticker. `done` gets
// the file, or nil, on the main queue. Calls may overlap. Main queue.
//
// `backdrop`, a whole story, shows in place of the Canvas, nil for the Canvas filling the frame. With a `corner` of 0 or
// more (a share of the card's width) the Canvas plays inside the card too, in corners of that size, and `card` is what
// lies over it there, clear where the video shows; negative, it does not.
void SGRShareCanvasWrite(NSURL *file, UIImage *backdrop, UIImage *card, CGFloat width, CGFloat corner, void (^done)(NSURL *video));
