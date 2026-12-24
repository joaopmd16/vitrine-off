// The photos a lyrics card, or the story behind it, can take (ShareCard.m): the song's cover, its artists' photos, a
// frame of its Canvas.
#import <UIKit/UIKit.h>

@class SPTPlayerTrack;

@interface SGRShareBackground : NSObject
@property (nonatomic, copy, readonly) NSString *name;     // for VoiceOver, already through SGL
@property (nonatomic, strong, readonly) UIImage *image;   // at most 1440 px on its long side
@property (nonatomic, readonly) BOOL ofCanvas;            // the still frame of the song's Canvas
+ (instancetype)named:(NSString *)name image:(UIImage *)image;
@end

// The photos of `track`, handed over one at a time as each arrives, never the same twice; `cover` is what the player already
// has and comes first. A photo that cannot be had is left out. `found` runs on the main queue, and never after
// `wanted` has answered NO, which is asked before each one. Main queue.
void SGRShareBackgroundsFor(SPTPlayerTrack *track, UIImage *cover, BOOL (^wanted)(void), void (^found)(SGRShareBackground *background));
