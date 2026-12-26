// Which notes a sound has, how far off concert pitch it is tuned, and by how much another song's music is to be shifted to go with it.
// Told from the peaks of its spectrum, each to a few cents, so a drum, which has none, says next to nothing, and a song sped up or
// slowed down by a quarter tone is heard as what it is. Plain C, any thread; one SGSingTones is one thread's at a time.
#include <stdbool.h>
#include <stdint.h>

enum { kSGSingFine = 120, kSGSingTonesPiece = 4096 };   // ten cents each; and frames at an eighth of the rate, some 0.7 s

typedef struct {
    double fine[kSGSingFine];             // how much was heard at each tenth of a semitone, whatever the octave, from C on
    double heard;                         // seconds
    float held[kSGSingTonesPiece];        // on its way to a piece
    int count, kept;
    float sum;
} SGSingTones;

void SGSingTonesAdd(SGSingTones *tones, const float *mono, uint64_t frames, double rate);
// Semitones from concert pitch, -0.5 to 0.5; and how much of each note there is by that tuning, C first, of length 1 with their mean
// taken off, as SGSingKeyOf takes them. All 0 with nothing heard.
double SGSingTonesTuning(const SGSingTones *tones);
void SGSingTonesNotes(const SGSingTones *tones, float notes[12]);

// The semitones another song's music (`base`) is shifted by to go under `voice`, the voice of the song whose own music is `music`, which
// stays as it is: to the nearest key next to that song's on the Camelot clock, or its own (`own`), the voice's own notes weighing in,
// and what the two are out of tune by with it. `keys` NULL or what was decided, for the log.
double SGSingTonesShift(const SGSingTones *base, const SGSingTones *music, const SGSingTones *voice, bool own, int *keys);
