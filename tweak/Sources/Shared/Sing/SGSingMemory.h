// What Sing separated of the song that plays, kept in memory so a seek back into it needs no model. It knows no
// positions: the sound itself is looked up. Each stretch separated is kept as its stems and a small picture of the song at
// a quarter of its rate, and the first fifth of a second after a seek is matched to those pictures to the very frame.
// From there every piece is compared before its stems are used, so a chorus that repeats note for note may lend its
// stems, and one that only sounds alike may not.
//
// Threading: none of its own. The engine calls it under one lock (SGSingEngine.m).
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    kSGSingMemoryStems = 3,
    kSGSingMemoryLook = 8192,   // frames a look takes, 0.19 s
};

typedef struct SGSingMemory SGSingMemory;
typedef struct { uint32_t stretch; uint64_t frame; } SGSingPlace;   // a frame of a stretch kept

// `bytes` is the most it holds: past it, what was used longest ago goes.
SGSingMemory *SGSingMemoryCreate(size_t bytes);
void SGSingMemoryFree(SGSingMemory *memory);
void SGSingMemoryClear(SGSingMemory *memory);
bool SGSingMemoryEmpty(const SGSingMemory *memory);
size_t SGSingMemoryBytes(const SGSingMemory *memory);
// The stems of what is kept.
int SGSingMemoryStems(const SGSingMemory *memory);
// Lets go of all but the last `frames` of the stretch being kept: the songs before the one that plays.
void SGSingMemoryKeepLast(SGSingMemory *memory, uint64_t frames);

// The next SGSingMemoryAdd starts a stretch, or, after Resume, carries on the one that ends at `place`, if one does.
void SGSingMemoryBreak(SGSingMemory *memory);
void SGSingMemoryResume(SGSingMemory *memory, SGSingPlace place);
// `frames` more of the song and of its `stems` stems. Another number of stems than before clears what is kept.
void SGSingMemoryAdd(SGSingMemory *memory, const float *song[2], const float *stems[][2], int count, uint64_t frames);

// Where the kSGSingMemoryLook frames of `song` were kept. False when they were not, or are too quiet to tell.
bool SGSingMemoryFind(SGSingMemory *memory, const float *song[2], SGSingPlace *place);
// Frames kept without a gap from `place` on.
uint64_t SGSingMemoryLeft(SGSingMemory *memory, SGSingPlace place);
// The stems of `frames` frames of `song` at `place` into `stems` (silence for those not kept), and `place` moved past
// them. False, with nothing written, where the song is not the one kept or not all of it is.
bool SGSingMemoryRead(SGSingMemory *memory, SGSingPlace *place, const float *song[2], float *stems[][2], uint64_t frames, bool sure);
