// The stem mode's engine side (SGSingMashup.m); Sing.x turns Karaoke on for it and asks Spotify for the next song. Main thread, but
// for SGSingMashupLeave.
#import <Foundation/Foundation.h>
#import "Sing.h"
#import "SGSingMix.h"
#import "SGSingEngine.h"

// `track` is the song that plays.
void SGSingMashupStart(SGSingEngine *engine, NSString *track);
void SGSingMashupStop(void);
// Spotify reports another song, which begins at this position of the engine's.
void SGSingMashupSongBegan(uint64_t position, NSString *track);
// A skip is about to go out: this song plays on until its end while the next one comes in. From any thread, before the sound held is
// dropped. NO, and nothing done, where there is nothing to go over with.
BOOL SGSingMashupLeave(SGSingLeave how);
// Where the song that plays is, as heard, in seconds, and how long it is. Now and then while it plays, and no seek or skip is on its way.
void SGSingMashupClock(double heard, double duration);
// Whether what is heard cannot do without separated sound, so it is waited for: two songs, or a part turned off. One song whole is
// played as it came, whether the model keeps up or not. And Sing.x says whether the model may be waited for at all.
BOOL SGSingMashupHolds(void);
// Low on memory: the clips of all songs but the next one, or the one under this, go. Whether there were any.
BOOL SGSingMashupShed(void);
void SGSingMashupMayHold(BOOL may);
// Sing.x's: the song to come with that URI told by its name to the lyrics' sources.
void SGSingNameTrack(NSString *uri);
// Sing.x's: Spotify asked to go to this second of the song.
void SGKaraokeSeekTo(double seconds);
