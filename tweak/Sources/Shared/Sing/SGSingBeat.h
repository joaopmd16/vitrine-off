// What the mashup needs to know of a song, and what it does to one: its beat and its notes, heard in a few seconds of
// sound, and a loop put at another tempo and key. Plain C, any thread, nothing kept between calls.
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    double period;      // frames from beat to beat
    double beat;        // the frame of a beat, the first of a bar as far as the bass tells; within the first bar
    float sure;         // 0 to 1: how far the beats stand out from what is between them
    float notes[12];    // how much of each note there is, C first, of length 1
} SGSingPulse;

// Of `frames` frames of `mono` at `rate` frames a second. With `near`, a period, the tempo looked for is around it (the
// song's, heard before). False with less than three seconds or nothing to hear.
bool SGSingHearPulse(const float *mono, uint64_t frames, double rate, double near, SGSingPulse *pulse);
// The notes alone.
void SGSingHearNotes(const float *mono, uint64_t frames, double rate, float notes[12]);
// `pulse` moved by less than a beat onto the beats of `to`, of the same tempo, where the sound's attacks are twice as strong as on
// its own; whether it was.
bool SGSingMovePulse(const float *mono, uint64_t frames, double rate, const SGSingPulse *to, SGSingPulse *pulse);
// A pulse known to within a fiftieth of a second put on the attacks of the sound.
void SGSingSharpenPulse(const float *mono, uint64_t frames, double rate, SGSingPulse *pulse);
// The key of those notes: 0 to 11 for C major up, 12 to 23 for C minor up, -1 for none to tell. Its hour on the Camelot clock, 1 to
// 12, where a major key and its relative minor share one; whether two mix well (the same hour, or the next one of the same
// kind); and the semitones that bring `key` to the hour of `song`.
int SGSingKeyOf(const float notes[12]);
int SGSingCamelot(int key);
bool SGSingKeysAgree(int one, int other);
int SGSingKeyShiftTo(int key, int song);
// The semitones, -3 to 3, that bring the notes of `base` nearest those of `song`.
int SGSingKeyShift(const float base[12], const float song[12]);
// `period` or it halved or doubled, whichever is nearest `to`: a song felt at 75 goes with one at 150.
double SGSingFoldPeriod(double period, double to);
// The loops `from` of `frames` frames, which go round, as ones of `outFrames`, `semitones` higher. `guide` is all of them
// together in mono: where each piece is taken is told by it, for every channel alike. False without the memory.
bool SGSingStretchLoop(const float *guide, const int16_t *const *from, int channels, uint64_t frames, int16_t *const *to, uint64_t outFrames, double semitones, double rate);
