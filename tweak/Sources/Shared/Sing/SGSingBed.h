// The way over to the next song, made in advance out of its clip and laid under the voice of the song that plays (SGSingMashup.m): the
// next song's cymbals and melody from the mark on, opening up over a bar; its drums and bass whole on a bar of their own; then, as the
// voice leaves, the tempo gliding to the next song's own, in its own key; and some bars of it at that, for the song itself to come in over.
// Each part of it comes in at once on its beat, never as a fader does. After Passable's transitions (github.com/nikolaus018/passable,
// MIT License, Copyright (c) 2026 Nikolaus Marek), whose stretcher it goes through (SGSingStretch.h).
#import <Foundation/Foundation.h>
#import "SGSingClip.h"

typedef struct {
    double rate, period;      // the engine's, and the frames of it from beat to beat of the song that plays
    double own, first;        // of the clip, at kSGSingRate: from beat to beat, as fast or half or twice; and a bar's first beat in it
    int bar, bars;            // the bars of it `loop` was made of, from `bar` on
    int drop, glide, join;    // beats from its beginning to its drums and bass, to where the tempo begins to go, and to where the next song comes in
    float gain;               // the loop's, to be as loud as the song that plays
} SGSingBedPlan;

// Beats the tempo takes for the way from one to the other, as far as `most` go: four, eight or twelve.
int SGSingBedGlide(double period, double to, double rate, int most);
// The frames from the beginning of it to where the next song comes in, at the plan's rate.
double SGSingBedJoin(const SGSingBedPlan *plan);
// Into `bed`, whose loops are malloc'd and the caller's: all but the vocals, those `loop` has. `loop` is the clip's bars at the song's
// tempo and in a key that goes with it. False without the memory. Any thread; it takes a phone some tenths of a second.
bool SGSingBedMake(SGSingClip *clip, const SGSingBase *loop, const SGSingBedPlan *plan, SGSingBase *bed);
