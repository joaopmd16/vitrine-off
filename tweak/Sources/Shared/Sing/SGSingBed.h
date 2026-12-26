// The way over to the next song, made in advance out of its clip and laid under the voice of the song that plays (SGSingMashup.m). Its
// parts are woven in one after another: its melody, up over some bars out of the highs as this song's goes; its bass, on a bar; its
// cymbals, and with them, on a bar again, its drums. From there on all but the voice is the next song's. The last bar before that song
// itself is without a low end, thinner with each beat, and nothing at all is struck in the last half beat: so its beat drops as it comes in,
// on the end of the way. This song's voice is over all of it to near the end, where the tempo glides to the next song's own; and some bars
// of that song follow at its own tempo and in its own key, for as long as it is late. After Passable's transitions
// (github.com/nikolaus018/passable, MIT License, Copyright (c) 2026 Nikolaus Marek), whose stretcher it goes through (SGSingStretch.h).
#import <Foundation/Foundation.h>
#import "SGSingClip.h"

typedef struct {
    double rate, period;      // the engine's, and the frames of it from beat to beat of the song that plays
    double own, first;        // of the clip, at kSGSingRate: from beat to beat, as fast or half or twice; and a bar's first beat in it
    double shift;             // semitones `loop` is from the clip
    int bar, bars;            // the bars of it `loop` was made of, from `bar` on
    int turns[kSGSingMashParts], fade;   // beats from its beginning to where each part of it comes in, and those its melody takes
    int hats, breaks;         // beats to where its cymbals begin to come in, and those before the end that are without its low end
    // Its music is there already, under the voice (a mashup by hand): the beat of `loop` it begins at.
    bool on;
    int phase;
    // Beats to where the tempo begins to go, to where it is in its own key again (the voice is over by then), and to where the next song comes in.
    int glide, key, join;
    float gain;               // the loop's, to be as loud as the song that plays
} SGSingBedPlan;

// Where each part has its turn in a way of that many bars. `apart`, whether its drums and bass are told apart.
void SGSingBedTurns(SGSingBedPlan *plan, int bars, bool apart);
// The frames from the beginning of it to a beat, at the plan's rate; and the same beats of the song that plays to those frames.
double SGSingBedPlace(const SGSingBedPlan *plan, double beat);
double SGSingBedBeat(const SGSingBedPlan *plan, double frames);
// Into `bed`, whose loops are malloc'd and the caller's: all but the vocals, those `loop` has. `loop` is the clip's bars at the song's
// tempo and in a key that goes with it. False without the memory. Any thread; it takes a phone some tenths of a second.
bool SGSingBedMake(SGSingClip *clip, const SGSingBase *loop, const SGSingBedPlan *plan, SGSingBase *bed);
