// Thirty seconds of a song that is not playing: the clip Spotify has of most songs for others to hear, or Deezer's of the same recording.
// Fetched while the song before plays, told apart into its parts between the engine's own windows, and its beat heard, so the stem mode
// has the next song's music in hand before Spotify loads it (SGSingMashup.m).
#import <Foundation/Foundation.h>
#import "SGSingBeat.h"
#import "SGSingEngine.h"
#import "SGSingSeparator.h"
#import "SGSingTones.h"

@interface SGSingClip : NSObject {
@public
    int16_t *parts[kSGSingMashParts][2];   // at kSGSingRate, full scale at kSGSingLoopScale
    uint64_t frames;
    SGSingPulse pulse;                     // in frames at kSGSingRate, once `heard`
    SGSingTones tones;                     // of its music, the drums left out; once `heard`
    SGSingPulse better;                    // the same by the beat model, which knows a bar's first beat; once `refined`
}
@property (nonatomic, copy) NSString *uri;
@property (atomic) BOOL apart;             // drums and bass on their own
@property (atomic) BOOL heard, failed, refined;
@property (atomic) double loud;            // of the whole of it as it came
@property (atomic) double progress;        // of the work on it, 0 to 1
// Stereo at kSGSingRate, copied; at most 18 s are kept.
- (instancetype)initWithLeft:(const float *)left right:(const float *)right frames:(uint64_t)count;
// Tells it apart on the engine's worker while that has nothing of its own to do; `done` there.
- (void)separateOn:(SGSingEngine *)engine done:(void (^)(void))done;
// Its beat, off the main thread.
- (void)hear;
@end

// The song's clip as it is, not told apart yet: nil where there is none. `done` off the main thread. Main thread.
void SGSingFetchClip(NSString *trackURI, void (^done)(SGSingClip *clip));
