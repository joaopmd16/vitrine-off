// See SGSingMemory.h. The pictures are the song in mono, averaged over kFine frames, and again over kRough. A look goes over
// every place of the rough ones, some ten million products for a minute of song, then settles the likeliest to the frame on
// the fine ones.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#if __APPLE__
#include <os/proc.h>
#endif
#include "SGSingMemory.h"

enum {
    kBlock = 32768, kFine = 4, kRough = 32,      // a block of a stretch, 0.74 s
    kFines = kBlock / kFine, kRoughs = kBlock / kRough,
    kLookFines = kSGSingMemoryLook / kFine, kLookRoughs = kSGSingMemoryLook / kRough,
    kStretches = 64, kLikely = 128,
    kFirstLook = 256,                            // fine samples that rule most places out
};
static const float kScale = 16384;               // stems and pictures as 16 bits, up to twice full scale
static const float kAlike = 0.6f;                // how alike a rough place must be to be settled
static const float kSame = 0.01f;                // of the song's own power: at most this much differs at the place found
static const float kStillSame = 0.01f;           // and in each piece after it
static const float kQuiet = 1e-6f;               // the power of a stretch too quiet to tell
static const size_t kLeaves = 250u << 20;        // room the app is left with, whatever the most is

typedef struct {
    uint32_t stretch;
    uint64_t index, used;
    int16_t *stems;                              // each stem's left, then its right
    int16_t fine[kFines], rough[kRoughs];
} Block;

typedef struct {
    uint32_t id;                                 // 0 for none
    uint64_t frames;
    float fineSum, roughSum;                     // of the frames past the last whole sample of each picture
} Stretch;

struct SGSingMemory {
    Block **blocks;
    size_t count, most, bytes;
    int stems;
    Stretch stretches[kStretches];
    uint32_t next, current;                      // the last id given, and the stretch being kept, 0 for a new one
    uint64_t clock;
};

static int16_t packed(float value) {
    value *= kScale;
    return (int16_t)(value > 32767 ? 32767 : value < -32767 ? -32767 : value);
}

static size_t blockBytes(int stems) {
    return sizeof(Block) + (size_t)stems * 2 * kBlock * sizeof(int16_t);
}

SGSingMemory *SGSingMemoryCreate(size_t bytes) {
    SGSingMemory *memory = calloc(1, sizeof *memory);
    if (!memory) return NULL;
    memory->bytes = bytes;
    memory->most = bytes / blockBytes(1);
    memory->blocks = calloc(memory->most + 1, sizeof(Block *));
    if (memory->blocks) return memory;
    free(memory);
    return NULL;
}

static void drop(SGSingMemory *memory, size_t i) {
    free(memory->blocks[i]->stems);
    free(memory->blocks[i]);
    memory->blocks[i] = memory->blocks[--memory->count];
}

void SGSingMemoryClear(SGSingMemory *memory) {
    while (memory->count) drop(memory, memory->count - 1);
    memset(memory->stretches, 0, sizeof memory->stretches);
    memory->current = 0;
}

void SGSingMemoryFree(SGSingMemory *memory) {
    if (!memory) return;
    SGSingMemoryClear(memory);
    free(memory->blocks);
    free(memory);
}

bool SGSingMemoryEmpty(const SGSingMemory *memory) {
    return memory->count == 0;
}

int SGSingMemoryStems(const SGSingMemory *memory) {
    return memory->stems;
}

size_t SGSingMemoryBytes(const SGSingMemory *memory) {
    return memory->count * blockBytes(memory->stems);
}

static Block *blockAt(SGSingMemory *memory, uint32_t stretch, uint64_t index) {
    for (size_t i = 0; i < memory->count; i++) {
        if (memory->blocks[i]->index == index && memory->blocks[i]->stretch == stretch) return memory->blocks[i];
    }
    return NULL;
}

static Stretch *stretchOf(SGSingMemory *memory, uint32_t id) {
    for (int i = 0; id && i < kStretches; i++) if (memory->stretches[i].id == id) return &memory->stretches[i];
    return NULL;
}

void SGSingMemoryKeepLast(SGSingMemory *memory, uint64_t frames) {
    Stretch *current = stretchOf(memory, memory->current);
    uint64_t from = current && current->frames > frames ? current->frames - frames : 0;
    for (size_t i = memory->count; i-- > 0;) {
        Block *block = memory->blocks[i];
        if (!current || block->stretch != current->id || (block->index + 1) * kBlock <= from) drop(memory, i);
    }
    for (int i = 0; i < kStretches; i++) if (&memory->stretches[i] != current) memory->stretches[i].id = 0;
}

void SGSingMemoryBreak(SGSingMemory *memory) {
    memory->current = 0;
}

void SGSingMemoryResume(SGSingMemory *memory, SGSingPlace place) {
    Stretch *stretch = stretchOf(memory, place.stretch);
    memory->current = stretch && stretch->frames == place.frame ? stretch->id : 0;
}

static bool hasRoom(void) {
#if __APPLE__
    return os_proc_available_memory() > kLeaves;
#else
    return true;
#endif
}

// A block for the stretch being kept, over what was used longest ago where there is no room for one more.
static Block *newBlock(SGSingMemory *memory, uint32_t stretch, uint64_t index) {
    size_t each = blockBytes(memory->stems);
    while (memory->count && ((memory->count + 1) * each > memory->bytes || memory->count >= memory->most || !hasRoom())) {
        size_t oldest = 0;
        for (size_t i = 1; i < memory->count; i++) if (memory->blocks[i]->used < memory->blocks[oldest]->used) oldest = i;
        bool full = (memory->count + 1) * each > memory->bytes || memory->count >= memory->most;
        drop(memory, oldest);
        if (!full) break;   // the app is short of room: one goes for one that comes
    }
    if (!memory->count && !hasRoom()) return NULL;
    Block *block = calloc(1, sizeof *block);
    int16_t *stems = block ? malloc((size_t)memory->stems * 2 * kBlock * sizeof(int16_t)) : NULL;
    if (!stems) {
        free(block);
        return NULL;
    }
    block->stems = stems;
    block->stretch = stretch;
    block->index = index;
    memory->blocks[memory->count++] = block;
    return block;
}

static Stretch *newStretch(SGSingMemory *memory) {
    int chosen = 0;
    for (int i = 0; i < kStretches; i++) {
        if (!memory->stretches[i].id) {
            chosen = i;
            break;
        }
        if (memory->stretches[i].id < memory->stretches[chosen].id) chosen = i;
    }
    uint32_t old = memory->stretches[chosen].id;
    for (size_t i = memory->count; old && i-- > 0;) if (memory->blocks[i]->stretch == old) drop(memory, i);
    memory->stretches[chosen] = (Stretch){.id = ++memory->next};
    memory->current = memory->next;
    return &memory->stretches[chosen];
}

void SGSingMemoryAdd(SGSingMemory *memory, const float *song[2], const float *stems[][2], int count, uint64_t frames) {
    if (count < 1 || count > kSGSingMemoryStems) return;
    if (count != memory->stems) SGSingMemoryClear(memory);
    memory->stems = count;
    Stretch *stretch = stretchOf(memory, memory->current);
    if (!stretch) stretch = newStretch(memory);
    memory->clock++;
    for (uint64_t done = 0; done < frames;) {
        uint64_t index = stretch->frames / kBlock, at = stretch->frames % kBlock;
        uint64_t run = frames - done < kBlock - at ? frames - done : kBlock - at;
        Block *block = blockAt(memory, stretch->id, index);
        if (!block && at) {
            // The block this stretch was in went meanwhile: what comes is another stretch.
            stretch = newStretch(memory);
            continue;
        }
        if (!block) block = newBlock(memory, stretch->id, index);
        if (!block) {
            memory->current = 0;
            return;
        }
        block->used = memory->clock;
        for (int s = 0; s < count; s++) {
            for (int c = 0; c < 2; c++) {
                int16_t *to = block->stems + (size_t)(2 * s + c) * kBlock + at;
                const float *from = stems[s][c] + done;
                for (uint64_t i = 0; i < run; i++) to[i] = packed(from[i]);
            }
        }
        for (uint64_t i = 0; i < run; i++) {
            float mono = (song[0][done + i] + song[1][done + i]) / 2;
            uint64_t frame = at + i;
            stretch->fineSum += mono;
            stretch->roughSum += mono;
            if (frame % kFine == kFine - 1) block->fine[frame / kFine] = packed(stretch->fineSum / kFine), stretch->fineSum = 0;
            if (frame % kRough == kRough - 1) block->rough[frame / kRough] = packed(stretch->roughSum / kRough), stretch->roughSum = 0;
        }
        stretch->frames += run;
        done += run;
    }
}

static float product(const float *a, const float *b, int count) {
    float sums[8] = {0};
    for (int i = 0; i < count; i += 8) for (int k = 0; k < 8; k++) sums[k] += a[i + k] * b[i + k];
    float sum = 0;
    for (int k = 0; k < 8; k++) sum += sums[k];
    return sum;
}

typedef struct { float alike; uint32_t stretch; uint64_t frame; } Likely;

// How much `count` fine samples kept from `frame` differ from the look's, over the look's power; the look's averages are
// taken at the frames the kept ones were, whatever `frame` is. INFINITY where they are not all kept.
static float differs(SGSingMemory *memory, uint32_t stretch, uint64_t frame, float *const looks[kFine], int count) {
    uint64_t first = (frame + kFine - 1) / kFine;
    const float *look = looks[first * kFine - frame];
    float power = 0, off = 0;
    Block *block = NULL;
    for (int i = 0; i < count; i++) {
        uint64_t at = first + (uint64_t)i;
        if (!block || at % kFines == 0) block = blockAt(memory, stretch, at / kFines);
        if (!block) return INFINITY;
        float kept = block->fine[at % kFines] / kScale, d = look[i] - kept;
        power += look[i] * look[i];
        off += d * d;
    }
    return power > 0 ? off / power : INFINITY;
}

bool SGSingMemoryFind(SGSingMemory *memory, const float *song[2], SGSingPlace *place) {
    if (!memory->count) return false;
    enum { kCount = kLookFines - 1 };   // one less, so each of the four has all of its samples
    float *room = malloc((kFine * kLookFines + kLookRoughs + 3 * (kRoughs + kLookRoughs) + 1) * sizeof(float));
    if (!room) return false;
    float *looks[kFine], *rough = room + kFine * kLookFines, *kept = rough + kLookRoughs, *alike = kept + kRoughs + kLookRoughs;
    double power = 0;
    for (int shift = 0; shift < kFine; shift++) {
        looks[shift] = room + shift * kLookFines;
        for (int i = 0; i < kCount; i++) {
            float sum = 0;
            for (int k = 0; k < kFine; k++) sum += song[0][shift + i * kFine + k] + song[1][shift + i * kFine + k];
            looks[shift][i] = sum / (2 * kFine);
        }
    }
    for (int i = 0; i < kLookRoughs; i++) {
        float sum = 0;
        for (int k = 0; k < kRough; k++) sum += song[0][i * kRough + k] + song[1][i * kRough + k];
        rough[i] = sum / (2 * kRough);
        power += rough[i] * rough[i];
    }
    bool found = false;
    if (power / kLookRoughs < kQuiet) goto done;

    Likely likely[kLikely];
    int count = 0, least = 0;
    for (size_t b = 0; b < memory->count; b++) {
        Block *block = memory->blocks[b], *after = blockAt(memory, block->stretch, block->index + 1);
        Stretch *stretch = stretchOf(memory, block->stretch);
        if (!stretch) continue;
        uint64_t from = block->index * kRoughs, whole = stretch->frames / kRough;
        int have = 0;
        for (; have < kRoughs + kLookRoughs && from + (uint64_t)have < whole; have++) {
            Block *in = have < kRoughs ? block : after;
            if (!in) break;
            kept[have] = in->rough[have % kRoughs] / kScale;
        }
        int places = have - kLookRoughs;
        if (places > kRoughs) places = kRoughs;
        double running = 0;
        for (int i = 0; i < kLookRoughs && places > 0; i++) running += kept[i] * kept[i];
        for (int i = 0; i < places; i++) {
            alike[i] = running > 1e-9 ? product(rough, kept + i, kLookRoughs) / (float)sqrt(running * power) : 0;
            running += (double)kept[i + kLookRoughs] * kept[i + kLookRoughs] - (double)kept[i] * kept[i];
        }
        for (int i = 0; i < places; i++) {
            if (alike[i] < kAlike || (i && alike[i - 1] > alike[i]) || (i + 1 < places && alike[i + 1] > alike[i])) continue;
            Likely one = {alike[i], block->stretch, (from + (uint64_t)i) * kRough};
            if (count < kLikely) {
                likely[count++] = one;
                if (count < kLikely) continue;
            } else if (one.alike > likely[least].alike) {
                likely[least] = one;
            } else {
                continue;
            }
            least = 0;
            for (int k = 1; k < kLikely; k++) if (likely[k].alike < likely[least].alike) least = k;
        }
    }

    float best = kSame;
    for (int i = 0; i < count; i++) {
        for (int off = -kRough; off <= kRough; off++) {
            if (off < 0 && likely[i].frame < (uint64_t)-off) continue;
            uint64_t frame = likely[i].frame + (uint64_t)(int64_t)off;
            if (differs(memory, likely[i].stretch, frame, looks, kFirstLook) > 4 * kSame) continue;
            float d = differs(memory, likely[i].stretch, frame, looks, kCount);
            if (d >= best) continue;
            best = d;
            *place = (SGSingPlace){likely[i].stretch, frame};
            found = true;
        }
    }
done:
    free(room);
    return found;
}

uint64_t SGSingMemoryLeft(SGSingMemory *memory, SGSingPlace place) {
    Stretch *stretch = stretchOf(memory, place.stretch);
    if (!stretch || place.frame >= stretch->frames) return 0;
    uint64_t end = place.frame;
    while (end < stretch->frames && blockAt(memory, stretch->id, end / kBlock)) end = (end / kBlock + 1) * kBlock;
    return (end < stretch->frames ? end : stretch->frames) - place.frame;
}

bool SGSingMemoryRead(SGSingMemory *memory, SGSingPlace *place, const float *song[2], float *stems[][2], uint64_t frames, bool sure) {
    if (SGSingMemoryLeft(memory, *place) < frames) return false;
    Block *block = NULL;
    if (!sure) {
        // Whole fine samples alone, and those whose sum is in.
        float power = 0, off = 0;
        int count = 0;
        uint64_t whole = stretchOf(memory, place->stretch)->frames / kFine;
        for (uint64_t i = (kFine - place->frame % kFine) % kFine; i + kFine <= frames; i += kFine) {
            uint64_t at = (place->frame + i) / kFine;
            if (at >= whole) break;
            if (!block || at % kFines == 0) block = blockAt(memory, place->stretch, at / kFines);
            float now = 0;
            for (int k = 0; k < kFine; k++) now += song[0][i + (uint64_t)k] + song[1][i + (uint64_t)k];
            now /= 2 * kFine;
            float d = now - block->fine[at % kFines] / kScale;
            power += now * now;
            off += d * d;
            count++;
        }
        if (count && off > kStillSame * power && off / (float)count > kQuiet) return false;
    }
    memory->clock++;
    for (uint64_t done = 0; done < frames;) {
        uint64_t at = (place->frame + done) % kBlock, run = frames - done < kBlock - at ? frames - done : kBlock - at;
        block = blockAt(memory, place->stretch, (place->frame + done) / kBlock);
        block->used = memory->clock;
        for (int s = 0; s < kSGSingMemoryStems; s++) {
            for (int c = 0; c < 2; c++) {
                float *to = stems[s][c] + done;
                if (s >= memory->stems) {
                    memset(to, 0, run * sizeof(float));
                    continue;
                }
                const int16_t *from = block->stems + (size_t)(2 * s + c) * kBlock + at;
                for (uint64_t i = 0; i < run; i++) to[i] = from[i] / kScale;
            }
        }
        done += run;
    }
    place->frame += frames;
    return true;
}
