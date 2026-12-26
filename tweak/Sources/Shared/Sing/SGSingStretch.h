// A stem at another tempo and key, sample-exact: what is at frame `source(y)` of it is heard at frame `y`, to the frame, so parts
// stretched one by one stay together and on the beat.
//
// Ported from Passable's TimeStretcher.swift (github.com/nikolaus018/passable, MIT License, Copyright (c) 2026 Nikolaus Marek;
// its text is under Mod Settings > About > Licenses). A melody, a bass line or a voice goes through a phase vocoder whose peaks
// stay locked to the bins around them (Laroche and Dolson) and whose phases begin afresh at each attack; another key is that and
// a windowed-sinc resampling after it. Drums are never stretched: each hit is copied as it is onto its new place, and the vocoder
// fills only what a slower tempo opens between two.
//
// Plain C but for the blocks, any thread, nothing kept between calls.
#include <stdbool.h>
#include <stdint.h>

// Frames of the result to frames of the source, going up; and back, which only drums need.
typedef double (^SGSingMap)(double frame);

// `frames` of the stereo `from` as `count` frames in `to`. False without the memory.
bool SGSingStretchMelody(const float *const from[2], uint64_t frames, SGSingMap source, double semitones, float *const to[2], uint64_t count, double rate);
bool SGSingStretchDrums(const float *const from[2], uint64_t frames, SGSingMap source, SGSingMap output, float *const to[2], uint64_t count, double rate);
// `from` at `step` frames of it for each of `to`: another sample rate, with nothing above the lower one's half let through.
bool SGSingResample(const float *from, uint64_t frames, double step, float *to, uint64_t count);
