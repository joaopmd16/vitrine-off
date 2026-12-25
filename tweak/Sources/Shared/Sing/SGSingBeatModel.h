// The beat and the bars of up to thirty seconds of a song, heard by Beat This! (scripts/beat-model.py: MIT, 21 MB, inside the app's
// bundle), a network that tells a downbeat far more often than SGSingBeat.h's own ear does. No audio leaves the iPhone.
//
// Threading: any one thread at a time; it takes a few tenths of a second. The model loads on the first call and is let go by
// SGSingBeatModelRelease.
#import <Foundation/Foundation.h>
#import "SGSingBeat.h"

// `song` is the whole sound in mono, `frames` at `rate`; the notes are not filled in. NO without the model, or where it hears
// no steady beat: SGSingHearPulse is what is left then.
BOOL SGSingBeatModelHear(const float *song, uint64_t frames, double rate, SGSingPulse *pulse);
void SGSingBeatModelRelease(void);
