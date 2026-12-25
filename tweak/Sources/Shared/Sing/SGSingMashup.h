// The mashup's engine side (SGSingMashup.m); Sing.x turns Karaoke on for it and asks Spotify for the next song. Main thread.
#import <Foundation/Foundation.h>
#import "Sing.h"
#import "SGSingMix.h"
#import "SGSingEngine.h"

// `ready` runs once the base is in: time for another song.
void SGSingMashupStart(SGSingEngine *engine, void (^ready)(void));
void SGSingMashupStop(void);
// Spotify reports another song, which begins at this position of the engine's.
void SGSingMashupSongBegan(uint64_t position);
