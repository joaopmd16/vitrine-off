#import <AVFoundation/AVFoundation.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import "SGSingEngine.h"
#import "SGSingMemory.h"
#import "SGSingSeparator.h"
#import "SGSingStage.h"

// Frames below are counted at 44.1 kHz; at 48 kHz, the other rate Spotify's output runs at (from 9.2.4 it takes the
// audio session's), each lasts 8% less, which none of them needs to be exact for. Seconds go through the engine's rate,
// and the worker's window and hop are 2 s and 1.75 s at either.
enum {
    kRing = kSGSingRate * 36,        // what the rings hold: the longest lead (SGSingEngineSetMashLead) and a window, and a bar behind
    kMostWindow = kSGSingWindowFrames / (kSGSingRate / 300) * (kSGSingEngineRate48 / 300),   // a window at 48 kHz
    kLongestLead = kSGSingRate * 6,
    kTailLead = kSGSingRate * 19 / 2,   // between two songs: enough of the new one is separated ahead to hear its beat in
    kShortestLead = kSGSingRate * 5 / 2,
};
// The lead asked for over a window: this many times the model's average time, and this much more. Just before each
// window lands, the vocals separated ahead of what plays are down to half the model's time and the spare, which must
// stay above the reserve with room for a window that comes in late, as those of a busy CPU do.
static const double kLeadPerModelTime = 2.5, kLeadSpare = 0.75;
// The vocals come in and go out over this long, so the switch and the lead filling do not click.
static const float kFadeSeconds = 0.1f;
// Changes in what Spotify's clock runs ahead of what plays, kept for SGSingEngineLeadAt: a fill or two's worth, as
// it is read soon after each report; and the moments last asked about, kept for as long as their report stands.
enum { kHistory = 1 << 14, kAsked = 8 };
// Hysteresis, so a model about as fast as the song fades the vocals out once rather than at every window: the mix
// goes back to the song as it is when the vocals separated ahead of what plays fall under the reserve (more than
// the fade), and comes back to them only with a full hop separated ahead, which the lead (a window, 1.5 times the
// model's time and the spare) reaches just as each window lands. At a start (a song, a seek, work resuming) they come
// in sooner, once the next window will land in time (startsAt). Time spent so after the vocals were first in comes
// out of a budget, renewed by that long with the vocals in throughout; spent, the engine gives up (SGSingEngineGaveUp).
// While a faster copy is on its way (SGSingEngineHoldBudget) none is spent, and the budget starts full once it is in.
static const uint64_t kReserve = kSGSingRate * 12 / 100;
static const uint64_t kReturn = kSGSingEngineHop;
static const uint64_t kBudget = kSGSingRate * 8;
// While what plays waits for separated sound (SGSingEngineSetHold): the most silence before the song plays as it is, how
// much faster than it plays the mixer is read, the most of a new song's start kept from before it was reported, and how
// long the sound takes to go and to come back, so neither clicks.
static const uint64_t kMostWait = kSGSingRate * 6, kMostKept = kSGSingRate, kMostTail = kSGSingRate * 40;
enum { kWaitPace = 8, kHushFrames = 256 };
static const float kSwellSeconds = 0.02f;
// A part goes from the one song to the other this many seconds ahead of the beat, the length of its shortest fade: a kick struck in the
// middle of one has lost its attack.
static const double kSooner = 0.022;
enum { kAllButVocals = 1u << kSGSingMashDrums | 1u << kSGSingMashBass | 1u << kSGSingMashRest };
// Spotify's mixer has its sound in blocks: 1.6 s of it, then nothing until about a second on, however fast it is read (recorded on an
// iPhone, 2026-12-25), and the nothing is zeros, not always marked silent. So it is read as fast as it goes, and what is zeros for
// this many frames is taken out wherever it stands. Zeros for kSurelySeconds and more are the song's own silence.
enum { kDryFrames = 8 };
static const double kSurelySeconds = 1.6;
// While what plays waits, the first window need not be whole: it lands with this much more than the model takes, in seconds,
// for the next one to land in time, silence before it making up the two seconds. Never less than a second of sound.
static const double kFirstSpare = 0.61, kFirstLeast = 1;
// What was separated of the song that plays is kept, up to this much memory (about six minutes of the vocals alone, two of the
// vocals, the drums and the bass), so a seek back into it plays at once (SGSingMemory.h). A look that finds nothing is tried again this much further in, a
// few times over; and the song is followed in pieces of at least kPiece.
static const size_t kMemoryBytes = 64u << 20;
enum { kLookAgain = 4096, kLooks = 4, kPiece = 1024, kRecallPoll = 4000, kRecallPatience = 3000000 / kRecallPoll };
// The loudness the Sing page draws: per tenth of a second of the song, kept for the last kLevelSlots of them.
enum { kLevelBlock = kSGSingRate / 10, kLevelSlots = 400 };
// How often the worker looks for a new window; and after this many looks at a `written` that has not moved (0.5 s,
// longer than any IO buffer: Spotify paused, or its decoder stalled) it sleeps until a render moves it.
// The worker's span at 48 kHz fits the window buffers.
_Static_assert((long long)kMostWindow * kSGSingRate >= (long long)kSGSingWindowFrames * kSGSingEngineRate48, "kMostWindow");
static const useconds_t kPoll = 10000;
static const unsigned kStillPolls = 500000 / kPoll;
// What the song less its vocals is split into, where the model gives the drums and the bass: they and the rest.
enum { kDrums, kBass, kOther, kInstruments };

struct SGSingEngine {
    float *left, *right;                    // rings, a frame at position p at p % kRing
    float *stemRings[kSGSingMostStems][2];  // the vocals', the drums' and the bass's, silent where the model gives none

    // Positions in frames of Spotify's sound since the engine was made: what was pulled, what was played,
    // and up to where the vocals are in.
    _Atomic uint64_t written, played, ready;
    _Atomic uint64_t base;        // where the worker starts over, at the latest flush
    atomic_uint generation;       // counts the flushes
    atomic_bool flushAsked, on, paused, hasSeparator;
    atomic_bool mixing, gaveUp;   // the render's, for the stats and Sing.x
    atomic_bool freshBudget;      // switched on again: the render starts the budget over
    atomic_bool budgetHeld;       // a faster copy is on its way: falling behind spends no budget
    _Atomic uint64_t spent;       // the render's `recovering`, for the stats
    _Atomic uint64_t dropped;     // frames of held sound never played: flushes
    _Atomic uint64_t stalled;     // frames of silence played with the song held where it was, and frames gone back
    atomic_bool hold;             // SGSingEngineSetHold
    atomic_bool partsNeeded;      // SGSingEngineSetPartsNeeded
    atomic_bool tellsParts;       // SGSingEngineTellsParts
    atomic_bool landed;           // SGSingEngineLanded, with the frames of the new sound handed over by then
    atomic_uint landedFrames;
    _Atomic uint64_t aheadStops;  // renders whose reading ahead stopped where Spotify's mixer had no sound yet
    // What Spotify's clock had counted past what plays, at each render that changed it (written less played,
    // plus dropped: a flush leaves it as it was), with when; `historyCount` counts the entries made.
    // Less what was stalled, so it can be negative.
    struct { _Atomic double at; _Atomic int64_t ahead; } history[kHistory];
    _Atomic uint64_t historyCount;
    struct { double when; int64_t ahead; } asked[kAsked];
    unsigned askedNext;
    atomic_uint levelBits, targetLead;
    atomic_uint instrumentBits[kInstruments];   // SGSingEngineSetInstruments' gains
    SGSingStage *stage;           // where the parts are placed, and the venue
    atomic_uint leadCap;          // frames the lead may hold at most, separating or not (SGSingEngineSetLeadCap)
    atomic_uint rate;             // frames a second of Spotify's sound (SGSingEngineSetRate)

    atomic_bool mash;             // SGSingEngineSetMash, and from where: of its generation, `mashFrom` on; all of any after it
    atomic_uint mashGeneration;
    _Atomic uint64_t mashFrom;
    const SGSingBase *_Atomic baseWanted;     // the loop to play, and the one the render has
    const SGSingBase *_Atomic basePlays;

    atomic_uint mashWanted, mashNow;     // the parts out of the loop, as asked and as heard
    atomic_uint mashFades[kSGSingMashParts], mashShares[kSGSingMashParts];   // seconds a part takes to go over, and how much of it is the loop's; floats
    atomic_bool tailArmed, tailKeeps;    // SGSingEngineArmTail, SGSingEngineKeepTail
    atomic_uint tailSays;                // an SGSingTailState
    atomic_uint tailJoins;               // a share of the tail, a float: the new song comes in no sooner
    atomic_uint loopPlace;               // how far the loop is, a float from 0 to 1
    atomic_bool loopOver;                // it has played to its end
    atomic_uint paceBits, glideFrom, glideSeconds;   // SGSingEngineSetGlide; floats
    atomic_bool glides;
    atomic_uint asideAhead;              // SGSingEngineSetAsideAhead; a float
    atomic_uint mashLead;                // SGSingEngineSetMashLead, in frames
    atomic_uint mashOff;                 // the parts heard from neither, a bit each
    atomic_bool loopMute;                // the loop's vocals went round once, and are silent
    const SGSingBase *_Atomic steps[kSGSingMostSteps];   // SGSingEngineSetSteps, `stepCount` of them, counted last
    atomic_uint stepCount;
    atomic_uint landedIn;                // the generation the last landing began
    atomic_int mashSolo;                 // the parts heard alone, a bit each, or one of the two songs; -1 for none
    atomic_uint mashSnap;                // the beats a change of parts waits for, 0 for none; a float
    _Atomic double gridBeat, gridPeriod; // SGSingEngineSetGrid
    atomic_uint gridGeneration, heldSnap;
    atomic_bool backAtOnce;

    // The render thread's own.
    double loopAt;                // where in the loop
    float room;                   // what giveRoom turns down by now
    double loopShift;             // frames of the loop its beat is off the song's by: whole bars, as the song came in at one
    bool tailing, tailSang;       // the loop plays by itself, between two songs; and it has been round once
    unsigned step, stepBeats;     // which of `steps` plays, 0 for none yet, and the beats it has
    const SGSingBase *goes;       // the loop before, on its way out: `goesAt` in it, at `goesAmount`
    double goesAt;
    float goesAmount;
    float goesLevel;              // under a song: how loud it was, and the seconds it goes over in
    float goesSeconds;
    _Atomic(const SGSingBase *) goesPlays;   // it, while it is read there
    int soloNow;                  // mashSolo and mashOff as heard
    unsigned offNow;
    float baseAmount, partAmount[kSGSingMashParts], shares[kSGSingMashParts];
    float joinParts[kSGSingMashParts], joinLoop[kSGSingMashParts];
    bool apart;                   // the drums and the bass are told apart in what plays
    float renderRate;             // `rate` when the rings last started over, which a new rate always makes them do
    bool running;                 // the rings are in use: Sing is on, or the lead is not given back yet
    float amount, vocalsGain, otherGain;
    float instrumentGain[kInstruments];
    bool established;             // the vocals have been in since the rings last started over or the work resumed
    bool wasWorking;              // the last render's: working resumed (after a heat hold, a new model) starts over
    uint64_t recovering, steady;  // frames short of vocals since they were in, and frames in with them since
    float faded[kSGStageFrames];  // `amount` at each frame of a stretch the stage runs
    int64_t ahead;                // the last entry made in `history`
    bool waiting;                 // silence plays until the sound separated is in (SGSingEngineSetHold)
    uint64_t waited;              // frames of it, while Spotify had sound to give
    unsigned ranOut;              // times the separated sound ran out since a song or a seek last began, or since it last kept up a while
    uint64_t soundFrom;           // where the mixer's sound last began: after a part it marked silent, or the rings' start
    float last[2];                // the last frame played, which the silence comes down from over `hush` frames more
    unsigned hush;
    uint64_t dryFor;              // frames rendered since the mixer ran dry, 0 while it has sound
    float pace;                   // what is played is to be stretched to this many times its tempo, as told to `paceBits`
    double owed;                  // of a frame, of the time the stretch added, not in `stalled` yet
    float swell;                  // the gain what plays comes back with, 1 but for kSwellSeconds after a wait

    // The worker's.
    pthread_t worker;
    atomic_bool alive;
    dispatch_semaphore_t wake;    // slept on while off, held or without a model; the setters and Destroy signal it
    atomic_bool sleeping;         // asleep on `wake` until `written` moves: the one render that moves it signals
    os_unfair_lock lock;          // the separator, the error, `asked` and `rest`
    struct { uint64_t from, to; unsigned generation; } rest;   // SGSingEngineSetBreak's, for the rings of that generation
    void *separator;              // retained
    void *aside;                  // SGSingEngineSetAside, retained; under `lock`
    NSString *error;
    float *window[2], *stems[kSGSingMostStems][2];  // at the song's rate, kMostWindow each: the vocals, the drums, the bass
    bool gaveInstruments;          // a model has given the drums and the bass: their rings are written from then on
    // At 48 kHz: the window converted to the model's rate and its stems back, one at a time.
    AVAudioConverter *toModel, *fromModel;
    AVAudioPCMBuffer *song, *model, *modelStem, *songStems[kSGSingMostStems];

    // What was separated before, and who separates the sound of `ownedGeneration`, all under `memoryLock`: held by the worker
    // while it writes the rings, by the recall thread while it looks and writes, never by the render.
    pthread_t recall;
    dispatch_semaphore_t recallWake;   // slept on with nothing to look for; a flush, a render after a pause and Destroy signal it
    atomic_bool recallSleeping;
    pthread_mutex_t memoryLock;
    SGSingMemory *memory;
    enum { kNobody, kWorker, kRecall, kHandedOver } owner;
    unsigned ownedGeneration;
    uint64_t handedStart, handedEnd;   // where the worker takes over: its window's start, and where the stems recalled end
    SGSingPlace handedPlace;
    uint64_t kept;                     // up to where the sound of this generation is in the memory
    _Atomic uint64_t sure;             // frames past `ready` the memory has too
    _Atomic uint64_t recalled;         // frames played from it, for the stats

    _Atomic uint64_t windows, rested, failures, dryFrames, averageMicroseconds;

    // The worker's loudness of the vocals and the instruments per block, the block's number written last; and the next
    // block it measures.
    struct { _Atomic uint64_t block; atomic_uint vocals, instruments[kInstruments]; atomic_bool apart; } levels[kLevelSlots];
    uint64_t nextLevel;
};

static float loadFloat(atomic_uint *slot) {
    uint32_t bits = atomic_load_explicit(slot, memory_order_relaxed);
    float value;
    memcpy(&value, &bits, sizeof value);
    return value;
}

static void storeFloat(atomic_uint *slot, float value) {
    uint32_t bits;
    memcpy(&bits, &value, sizeof bits);
    atomic_store(slot, bits);
}

#pragma mark - the render thread

// Starts the rings over where the mixer is now, or `kept` frames back.
static void startOver(SGSingEngine *engine, uint64_t kept) {
    unsigned rate = atomic_load_explicit(&engine->rate, memory_order_relaxed);
    uint64_t written = atomic_load_explicit(&engine->written, memory_order_relaxed);
    if (engine->renderRate != rate) engine->soundFrom = written, kept = 0;
    engine->renderRate = rate;
    SGSingStageReset(engine->stage);
    engine->dryFor = 0;
    atomic_fetch_add(&engine->dropped, written - atomic_load_explicit(&engine->played, memory_order_relaxed));
    atomic_fetch_add(&engine->stalled, kept);
    atomic_store(&engine->played, written - kept);
    atomic_store(&engine->base, written - kept);
    atomic_store(&engine->sure, 0);
    atomic_store(&engine->ready, written - kept);
    atomic_fetch_add(&engine->generation, 1);
    dispatch_semaphore_signal(engine->recallWake);
    engine->amount = 0;
    engine->established = false;
    atomic_store(&engine->mixing, false);
}

// `count` frames from the mixer into the rings at `at`, in up to two runs where the ring wraps. With `kept`, it stops
// at the first part the mixer marks silent and sets the frames before it.
static OSStatus pullInto(SGSingEngine *engine, uint64_t at, uint64_t count, SGSingPull pull, void *context, uint64_t *kept) {
    if (kept) *kept = 0;
    while (count) {
        uint64_t index = at % kRing, run = MIN(count, kRing - index);
        UInt32 sounding = (UInt32)run;
        OSStatus status = pull(context, (UInt32)run, engine->left + index, engine->right + index, kept ? &sounding : NULL);
        if (status != noErr) return status;
        if (kept) *kept += sounding;
        if (sounding < run) return noErr;
        at += run;
        count -= run;
    }
    return noErr;
}

static bool silentAt(SGSingEngine *engine, uint64_t at) {
    return engine->left[at % kRing] == 0 && engine->right[at % kRing] == 0;
}

// Of the `got` frames read ahead into the rings at `at`, those that go into the lead, moved up against each other: all but the zeros of a
// mixer that ran dry, at the end, at the start or in between. How many. `frames` is what the render plays.
static uint64_t takeAhead(SGSingEngine *engine, uint64_t at, uint64_t got, UInt32 frames) {
    if (!got) return 0;
    if (engine->dryFor >= (uint64_t)(kSurelySeconds * engine->renderRate)) {
        for (uint64_t i = got; i > 0; i--) {
            if (!silentAt(engine, at + i - 1)) {
                engine->dryFor = 0;
                break;
            }
        }
        return got;
    }
    uint64_t kept = 0;
    bool dry = engine->dryFor > 0;
    for (uint64_t i = 0; i < got;) {
        uint64_t end = i;
        while (end < got && silentAt(engine, at + end)) end++;
        if (end > i && (end - i >= kDryFrames || (dry && !i))) {
            i = end;
            dry = true;
            continue;
        }
        end = MAX(end, i + 1);
        for (; i < end; i++, kept++) {
            engine->left[(at + kept) % kRing] = engine->left[(at + i) % kRing];
            engine->right[(at + kept) % kRing] = engine->right[(at + i) % kRing];
        }
        dry = false;
    }
    engine->dryFor = !dry ? 0 : kept ? 1 : engine->dryFor + frames;
    return kept;
}

// The most to read ahead over the `frames` a render plays; a quarter of them while the song's own silence comes in.
static int64_t mostSurplus(SGSingEngine *engine, UInt32 frames, int64_t most) {
    return engine->dryFor >= (uint64_t)(kSurelySeconds * engine->renderRate) ? MAX(1, (int64_t)frames / 4) : (int64_t)frames * most;
}

static void gainsFor(float level, float *vocals, float *other) {
    level = fmaxf(0, fminf(level, 2));
    *vocals = fminf(level, 1);
    *other = level <= 1 ? 1 : 2 - level;
}

// The frames of vocals ahead a start needs: what plays until the next window lands, and twice the reserve, as at one
// reserve they go back and a window can land late; never more than kReturn. The window lands once the sound it takes
// is in, at the pace the mixer has given it since the rings started over (up to twice what plays, less where Spotify
// decodes slowly), and the model has run.
// With sound ahead that the memory has (`sure`), that window comes after it, and what is separated already need only be kept up.
static int64_t startsAt(SGSingEngine *engine, uint64_t written, uint64_t played, uint64_t ready, UInt32 frames) {
    uint64_t base = atomic_load_explicit(&engine->base, memory_order_relaxed), sure = atomic_load_explicit(&engine->sure, memory_order_relaxed);
    // A model slow for the song (the CPU's) has its windows come in as late as they please: it starts with more in hand, and so
    // does one that ran out before. One pause a little longer, rather than several.
    double busy = atomic_load_explicit(&engine->averageMicroseconds, memory_order_relaxed) / 1e6 * kSGSingRate / kSGSingEngineHop;
    int64_t least = (int64_t)kReserve * 2 + frames + (int64_t)((fmax(0, fmin(busy, 1) - 0.2) * 1.5 + 0.6 * MIN(engine->ranOut, 3u)) * engine->renderRate);
    if (!atomic_load_explicit(&engine->windows, memory_order_relaxed) || written <= base) return kReturn;
    double pace = (double)(written - base) / (double)MAX(played - base, 1), window = (double)kSGSingWindowFrames / kSGSingRate * engine->renderRate;
    if (sure) pace = fmin(pace, 2);
    double missing = fmax(0, (double)(ready + sure) + window - (double)written) / fmax(pace, 1);
    double model = atomic_load_explicit(&engine->averageMicroseconds, memory_order_relaxed) / 1e6 * engine->renderRate;
    return MAX(MIN(least, (int64_t)kReturn * 3 / 2), MIN((int64_t)kReturn, (int64_t)(missing + model) + least - (int64_t)sure));
}

// `written` moved on, and the worker woken if it sleeps on it.
static void setWritten(SGSingEngine *engine, uint64_t written, bool moved) {
    // Sequentially consistent, with the worker's store of `sleeping` and its re-read of `written`: one of the two
    // threads sees the other's write, so a worker going to sleep as this moves `written` is never left asleep.
    atomic_store(&engine->written, written);
    if (moved && atomic_load(&engine->sleeping) && atomic_exchange(&engine->sleeping, false)) dispatch_semaphore_signal(engine->wake);
    if (moved && atomic_load(&engine->recallSleeping) && atomic_exchange(&engine->recallSleeping, false)) dispatch_semaphore_signal(engine->recallWake);
}

// An entry in `history` where what Spotify's clock had counted past what plays changed.
static void keepHistory(SGSingEngine *engine, uint64_t written, uint64_t played) {
    int64_t counted = (int64_t)(written - played + atomic_load_explicit(&engine->dropped, memory_order_relaxed)
                                - atomic_load_explicit(&engine->stalled, memory_order_relaxed));
    // To a hundredth of a second: while the lead fills it changes with every render, and the list is to reach minutes back.
    if (llabs(counted - engine->ahead) < (int64_t)(engine->renderRate / 100)) return;
    engine->ahead = counted;
    uint64_t n = atomic_load_explicit(&engine->historyCount, memory_order_relaxed);
    atomic_store_explicit(&engine->history[n % kHistory].at, CFAbsoluteTimeGetCurrent(), memory_order_relaxed);
    atomic_store_explicit(&engine->history[n % kHistory].ahead, counted, memory_order_relaxed);
    atomic_store_explicit(&engine->historyCount, n + 1, memory_order_release);
}

// Silence, down from the last frame played.
static void playTail(SGSingEngine *engine, UInt32 frames, float *left, float *right);

static void hush(SGSingEngine *engine, UInt32 frames, float *left, float *right) {
    if (engine->tailing) {
        playTail(engine, frames, left, right);
        return;
    }
    engine->baseAmount = 0;
    for (UInt32 i = 0; i < frames; i++) {
        float gain = engine->hush ? (float)--engine->hush / kHushFrames : 0;
        left[i] = engine->last[0] * gain;
        right[i] = engine->last[1] * gain;
    }
    engine->swell = 0;
}

// A render while what plays waits. With a seek or a skip on its way (`cap` 0) Spotify's sound is taken at the pace it
// plays and goes by unheard, kept in the rings for SGSingEngineLanded; else the lead fills, as fast as Spotify has it,
// with the song held where it is.
static OSStatus holdStill(SGSingEngine *engine, UInt32 frames, float *left, float *right, int64_t cap, int64_t target, SGSingPull pull, void *context) {
    uint64_t written = atomic_load_explicit(&engine->written, memory_order_relaxed);
    uint64_t played = atomic_load_explicit(&engine->played, memory_order_relaxed);
    uint64_t held = written - played, got = 0, count = frames;
    if (cap) {
        int64_t want = target - (int64_t)held;
        want = MIN(want, (int64_t)(kRing - kMostWindow) - (int64_t)held);
        int64_t most = (int64_t)frames + mostSurplus(engine, frames, kWaitPace - 1);
        count = (uint64_t)MAX(0, MIN(want, most));
    }
    OSStatus status = count ? pullInto(engine, written, count, pull, context, &got) : noErr;
    hush(engine, frames, left, right);
    if (status != noErr) return status;
    // With a seek or a skip on its way the mixer is read as fast as it plays, and left as it is.
    if (cap) got = takeAhead(engine, written, got, frames);
    if (cap && got < count) atomic_fetch_add_explicit(&engine->aheadStops, 1, memory_order_relaxed);
    written += got;
    if (got < count) engine->soundFrom = written;
    if (!cap) played += got;
    atomic_fetch_add(&engine->stalled, cap ? frames : frames - got);
    atomic_store_explicit(&engine->played, played, memory_order_release);
    setWritten(engine, written, got);
    // Time Spotify has nothing to give is Spotify's own, as it buffers.
    if (got || !count) engine->waited += frames;
    if (!engine->tailing && engine->established && !atomic_load_explicit(&engine->budgetHeld, memory_order_relaxed)) {
        engine->recovering += frames;
        if (engine->recovering >= kBudget) atomic_store_explicit(&engine->gaveUp, true, memory_order_relaxed);
    }
    atomic_store_explicit(&engine->spent, engine->recovering, memory_order_relaxed);
    keepHistory(engine, written, played);
    return noErr;
}

// Whether the song at `position` is one the mashup is for.
static bool mashedAt(SGSingEngine *engine, uint64_t position) {
    if (!atomic_load_explicit(&engine->mash, memory_order_acquire)) return false;
    return atomic_load_explicit(&engine->mashGeneration, memory_order_relaxed) != atomic_load_explicit(&engine->generation, memory_order_relaxed)
           || position >= atomic_load_explicit(&engine->mashFrom, memory_order_relaxed);
}

static bool baseIsFor(SGSingEngine *engine, const SGSingBase *base, uint64_t position) {
    return base && base->generation == atomic_load_explicit(&engine->generation, memory_order_relaxed) && position >= base->from;
}

// Between frames a curve through the four around, not a line between two, which takes the top off cymbals and voices.
static inline float curve(float a, float b, float c, float d, float t) {
    return b + 0.5f * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)));
}

// Two songs together go past full scale: rounded off above 0.8 rather than cut, which is heard as a crackle.
static inline float rounded(float x) {
    float size = fabsf(x);
    return size <= 0.8f ? x : copysignf(0.8f + 0.2f * tanhf((size - 0.8f) * 5), x);
}

// Two songs together are turned down a little, within a second, and up again as one is left; what is still too loud is rounded.
static void giveRoom(SGSingEngine *engine, float to, UInt32 frames, float *left, float *right) {
    if (engine->room <= 0 && to <= 0) return;
    // As the next song drops in over the way made for it, it is there whole at once.
    const SGSingBase *plays = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
    float by = (to < engine->room && plays && plays->baked ? 6 : 0.2f) / engine->renderRate;
    for (UInt32 i = 0; i < frames; i++) {
        engine->room += fmaxf(-by, fminf(to - engine->room, by));
        left[i] = rounded(left[i] * (1 - engine->room));
        right[i] = rounded(right[i] * (1 - engine->room));
    }
}

static float loopFrame(const int16_t *loop, uint64_t frames, double place) {
    uint64_t i = (uint64_t)place, after = i + 1 < frames ? i + 1 : 0;
    float part = (float)(place - (double)i);
    if (part == 0) return loop[i] * (1.0f / kSGSingLoopScale);
    uint64_t before = i ? i - 1 : frames - 1, last = after + 1 < frames ? after + 1 : 0;
    return curve(loop[before], loop[i], loop[after], loop[last], part) * (1.0f / kSGSingLoopScale);
}

static void setPace(SGSingEngine *engine, float pace) {
    engine->pace = pace;
    storeFloat(&engine->paceBits, pace);
}

// Between two songs: the end of the one before goes round by itself, whole at first and without its vocals once it has been
// round, and steps through SGSingEngineSetSteps' loops, two beats each, to the next song's tempo. Each step is taken on a
// beat, at the same beat of the next loop, the two crossfaded.
static void playTail(SGSingEngine *engine, UInt32 frames, float *left, float *right) {
    const SGSingBase *base = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    if (!base) {
        engine->tailing = false;
        return;
    }
    float rate = engine->renderRate, partBy = 1 / (0.05f * rate), goesBy = 1 / (0.012f * rate);
    double length = (double)base->frames, beat = length / base->beats;
    for (UInt32 i = 0; i < frames; i++) {
        float l = 0, r = 0;
        for (int p = 0; p < kSGSingMashParts; p++) {
            float to = p == kSGSingMashVocals && engine->tailSang ? 0 : 1;
            engine->partAmount[p] += fmaxf(-partBy, fminf(to - engine->partAmount[p], partBy));
            if (engine->partAmount[p] <= 0) continue;
            // A part the last one had not is there at once: what it is the rest of was heard until now.
            float goes = engine->goesAmount > 0 && engine->goes->loop[p][0] ? engine->goesAmount : 0;
            float in = engine->partAmount[p] * (1 - goes) * base->gain, out = engine->partAmount[p] * goes;
            if (base->loop[p][0]) {
                l += in * loopFrame(base->loop[p][0], base->frames, engine->loopAt);
                r += in * loopFrame(base->loop[p][1], base->frames, engine->loopAt);
            }
            if (goes > 0) {
                l += out * engine->goes->gain * loopFrame(engine->goes->loop[p][0], engine->goes->frames, engine->goesAt);
                r += out * engine->goes->gain * loopFrame(engine->goes->loop[p][1], engine->goes->frames, engine->goesAt);
            }
        }
        left[i] = l;
        right[i] = r;
        if (engine->goesAmount > 0) {
            engine->goesAmount = fmaxf(0, engine->goesAmount - goesBy);
            if (++engine->goesAt >= engine->goes->frames) engine->goesAt = 0;
        }
        double was = floor(engine->loopAt / beat);
        engine->loopAt += 1;
        bool beats = floor(engine->loopAt / beat) != was;
        // The next song not there by the end of it: its last eight bars again.
        if (engine->loopAt >= length) engine->loopAt -= base->again > 0 ? base->again : fmin(length, beat * 32), engine->tailSang = beats = true;
        if (!beats) continue;
        engine->stepBeats++;
        unsigned count = atomic_load_explicit(&engine->stepCount, memory_order_acquire);
        if (engine->loopAt / length < loadFloat(&engine->tailJoins) - (2.0 * count + 1) / base->beats) continue;
        if (engine->step >= count || engine->goesAmount > 0 || (engine->step && engine->stepBeats < 2)) continue;
        const SGSingBase *next = atomic_load_explicit(&engine->steps[engine->step], memory_order_relaxed);
        engine->goes = base;
        engine->goesAt = engine->loopAt;
        engine->goesAmount = 1;
        // As many beats in, whichever of them the two count: a loop felt at twice the beats is as long in bars.
        engine->loopAt = fmod(engine->loopAt / length * next->frames, next->frames);
        if (!engine->step++) setPace(engine, loadFloat(&engine->glideFrom));
        engine->stepBeats = 0;
        base = next;
        atomic_store_explicit(&engine->basePlays, base, memory_order_release);
        length = (double)base->frames, beat = length / base->beats;
    }
    storeFloat(&engine->loopPlace, (float)(engine->loopAt / length));
    giveRoom(engine, base->headroom, frames, left, right);
    engine->last[0] = left[frames - 1];
    engine->last[1] = right[frames - 1];
    engine->hush = kHushFrames;
}

// The frames until the song waiting at `position` comes in with a bar of the loop, once it has come to that song's own;
// a negative number while it has not.
static double tailLeft(SGSingEngine *engine, uint64_t position) {
    const SGSingBase *base = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
    unsigned count = atomic_load_explicit(&engine->stepCount, memory_order_acquire);
    if (!count || engine->step < count || engine->goesAmount > 0 || !baseIsFor(engine, base, position)) return -1;
    double bar = base->period * 4, left = fmod((double)position - base->beat - (engine->loopAt - base->entry), bar);
    if (left < 0) left += bar;
    // Not before it is to come in, half a beat of doubt given.
    return (engine->loopAt + left + base->period / 2) / (double)base->frames < loadFloat(&engine->tailJoins) ? -1 : left;
}

static void endTail(SGSingEngine *engine) {
    engine->tailing = false;
    engine->goesAmount = 0;
    engine->goes = NULL;
    atomic_store(&engine->tailSays, kSGSingTailNone);
}

// How much of each part comes from the song and from the loop. What was asked for is taken up as a bar begins.
static bool onGrid(SGSingEngine *engine, uint64_t position, UInt32 frames) {
    double beats = loadFloat(&engine->heldSnap), period = atomic_load_explicit(&engine->gridPeriod, memory_order_relaxed), step = beats * period;
    if (step < 1 || atomic_load_explicit(&engine->gridGeneration, memory_order_relaxed) != atomic_load_explicit(&engine->generation, memory_order_relaxed)) return true;
    double into = fmod((double)position + 0.01 * engine->renderRate - atomic_load_explicit(&engine->gridBeat, memory_order_relaxed), step);
    if (into < 0) into += step;
    return into < 1 || into + frames > step;
}

static void mashGains(SGSingEngine *engine, UInt32 frames, uint64_t position, float song[kSGSingMashParts], float loop[kSGSingMashParts]) {
    unsigned wanted = atomic_load_explicit(&engine->mashWanted, memory_order_relaxed), now = atomic_load_explicit(&engine->mashNow, memory_order_relaxed);
    const SGSingBase *parting = atomic_load_explicit(&engine->baseWanted, memory_order_acquire);
    if (parting && parting->baked && parting->generation == atomic_load_explicit(&engine->generation, memory_order_relaxed)) {
        // Made in advance, each part of it has a bar of its own to come in on, and is the song's until then.
        const double by = (double)position + kSooner * engine->renderRate + frames;
        for (int p = 0; p < kSGSingMashParts; p++) if (~now >> p & 1 && by < parting->beat + parting->turns[p] * parting->period) wanted &= ~(1u << p);
    }
    if (wanted != now) {
        const SGSingBase *base = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
        const SGSingBase *coming = atomic_load_explicit(&engine->baseWanted, memory_order_acquire);
        // Another song's music comes in on a bar too, though nothing of it is heard yet.
        bool begins = true, plays = engine->baseAmount > 0;
        if (!plays && coming && (coming->repeats || coming->baked)) base = coming, plays = true;
        // A little ahead of the beat, so the fade is over as it is struck and takes nothing off it.
        double sooner = (double)position + kSooner * engine->renderRate;
        if (plays && base && base->baked && base->generation == atomic_load_explicit(&engine->generation, memory_order_relaxed) && sooner + frames < base->beat) {
            begins = false;
        } else if (plays && baseIsFor(engine, base, position)) {
            double bar = base->period * loadFloat(&engine->mashSnap), into = bar > 0 ? fmod(sooner - base->beat, bar) : 0;
            if (into < 0) into += bar;
            begins = bar <= 0 || into < 1 || into + frames > bar;
        }
        if (begins) atomic_store_explicit(&engine->mashNow, now = wanted, memory_order_relaxed);
    }
    // Once the loop is over, all is the song's.
    bool over = atomic_load_explicit(&engine->loopOver, memory_order_relaxed);
    if (over) now = 0;
    unsigned heard = now;
    const SGSingBase *plays = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
    bool gone = over || !plays, whole = false, baked = !gone && plays->baked;
    int solo = atomic_load_explicit(&engine->mashSolo, memory_order_relaxed);
    unsigned off = atomic_load_explicit(&engine->mashOff, memory_order_relaxed);
    if (solo != engine->soloNow || off != engine->offNow) {
        bool back = atomic_load_explicit(&engine->backAtOnce, memory_order_relaxed), grid = frames == 0 || onGrid(engine, position, frames);
        if (grid || (back && solo < 0)) engine->soloNow = solo;
        if (grid || (back && !off)) engine->offNow = off;
    }
    solo = engine->soloNow;
    off = engine->offNow | now >> kSGSingMashRests;
    if (solo >= kSGSingMashOldSong) {
        // One of the two songs whole.
        now = solo == kSGSingMashOldSong && !over ? (1u << kSGSingMashParts) - 1 : 0;
        solo = -1;
        off = 0;
        whole = true;
    }
    for (int p = 0; p < kSGSingMashParts; p++) {
        float on = solo < 0 ? !(off >> p & 1) : solo >> p & 1;
        // From the one to the other over its time, as loud all the way; at once where the loop is gone.
        float to = heard >> p & 1, by = frames / (fmaxf(gone ? 0.03f : loadFloat(&engine->mashFades[p]), 0.01f) * engine->renderRate);
        engine->shares[p] += fmaxf(-by, fminf(to - engine->shares[p], by));
        storeFloat(&engine->mashShares[p], engine->shares[p]);
        float share = whole ? now >> p & 1 : engine->shares[p];
        loop[p] = share <= 0 ? 0 : share >= 1 ? on : on * sinf(share * (float)M_PI_2);
        song[p] = share <= 0 ? on : share >= 1 ? 0 : on * cosf(share * (float)M_PI_2);
        if (!baked || whole) continue;
        if (heard >> p & 1) loop[p] = on;
        else song[p] = on;
    }
}

// The loop's parts under the song's. It runs at its own pace, a hundredth faster or slower where it is off the song's beat, so
// a better guess of the beat is slid to rather than jumped to; another loop, or one far off, fades out first. What giveRoom is to turn down by.
static float addBase(SGSingEngine *engine, bool sounds, const float parts[kSGSingMashParts], UInt32 frames, uint64_t position, float *left, float *right) {
    const SGSingBase *wanted = atomic_load_explicit(&engine->baseWanted, memory_order_acquire);
    const SGSingBase *base = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
    if (!wanted && !base) return 0;
    unsigned generation = atomic_load_explicit(&engine->generation, memory_order_relaxed);
    // One that takes over from this one on a bar still to come: this one plays up to there.
    if (wanted && base && wanted != base && (wanted->carries || wanted->over > 0) && engine->baseAmount > 0 && wanted->generation == generation && base->generation == generation && position < wanted->from) wanted = base;
    bool same = wanted && base && wanted->loop[kSGSingMashRest][0] == base->loop[kSGSingMashRest][0];
    bool carried = wanted && base && wanted != base && !same && wanted->carries && baseIsFor(engine, wanted, position);
    bool crosses = wanted && base && wanted != base && !same && !carried && wanted->over > 0 && engine->baseAmount > 0 && baseIsFor(engine, wanted, position);
    if (crosses) {
        engine->goes = base;
        engine->goesAt = engine->loopAt;
        engine->goesAmount = 1;
        engine->goesLevel = engine->baseAmount;
        engine->goesSeconds = wanted->over;
        atomic_store(&engine->goesPlays, base);
    }
    if (wanted != base && (same || carried || crosses || engine->baseAmount <= 0)) {
        atomic_store_explicit(&engine->basePlays, wanted, memory_order_release);
        base = wanted;
        if (carried || crosses) engine->loopShift = 0, engine->baseAmount = engine->baseAmount > 0 ? base->gain : 0;
        if (base && (base->repeats || (base->baked && !engine->tailing)) && !same) engine->loopShift = 0;
    }
    if (!base) return 0;
    float rate = engine->renderRate, to = sounds && base == wanted && baseIsFor(engine, base, position) ? base->gain : 0;
    double length = (double)base->frames, perBeat = length / base->beats, pace = perBeat / base->period, wants = 0, off = 0;
    if (to > 0) {
        wants = fmod(((double)position - base->beat) * pace + base->entry + engine->loopShift, length);
        if (wants < 0) wants += length;
        off = remainder(wants - engine->loopAt, length);
        if (engine->baseAmount <= 0) {
            engine->loopAt = wants, off = 0;
            memcpy(engine->partAmount, parts, sizeof engine->partAmount);
        } else if (carried || crosses) {
            engine->loopAt = wants, off = 0;
        } else if (fabs(off) > perBeat / 8) {
            to = 0;
        }
    }
    if ((to <= 0 && engine->baseAmount <= 0) || atomic_load_explicit(&engine->loopOver, memory_order_relaxed)) {
        if (atomic_load_explicit(&engine->goesPlays, memory_order_relaxed)) engine->goesAmount = 0, atomic_store(&engine->goesPlays, NULL);
        return 0;
    }
    double step = pace + fmax(-0.01, fmin(off / (rate / 2), 0.01));
    float by = 1 / (0.04f * rate), partBy = 1 / (0.01f * rate);
    bool muted = atomic_load_explicit(&engine->loopMute, memory_order_relaxed);
    float heard = 0;
    // The one before, on its way out on the same beat.
    const SGSingBase *goes = !engine->tailing && engine->goesAmount > 0 && atomic_load_explicit(&engine->goesPlays, memory_order_relaxed) ? engine->goes : NULL;
    const double goesStep = goes ? (double)goes->frames / goes->beats / goes->period : 0;
    const float goesBy = goes ? 1 / (fmaxf(engine->goesSeconds, 0.02f) * rate) : 0;
    for (UInt32 i = 0; i < frames; i++) {
        engine->baseAmount += fmaxf(-by, fminf(to - engine->baseAmount, by));
        if (engine->loopAt >= length && base->repeats) engine->loopAt -= length;
        if (engine->loopAt >= length) {
            // It was the old song itself, and does not come again.
            engine->loopAt = 0;
            engine->baseAmount = 0;
            atomic_store_explicit(&engine->loopOver, true, memory_order_relaxed);
            break;
        }
        if (engine->loopAt < 0) engine->loopAt = 0;
        float l = 0, r = 0;
        for (int p = 0; p < kSGSingMashParts; p++) {
            float part = p == kSGSingMashVocals && muted ? 0 : parts[p];
            engine->partAmount[p] += fmaxf(-partBy, fminf(part - engine->partAmount[p], partBy));
            if (engine->partAmount[p] <= 0 || !base->loop[p][0]) continue;
            l += engine->partAmount[p] * loopFrame(base->loop[p][0], base->frames, engine->loopAt);
            r += engine->partAmount[p] * loopFrame(base->loop[p][1], base->frames, engine->loopAt);
        }
        if (goes && engine->goesAmount > 0) {
            // As loud together all the way.
            float in = cosf(engine->goesAmount * (float)M_PI_2), out = sinf(engine->goesAmount * (float)M_PI_2) * engine->goesLevel / fmaxf(engine->baseAmount, 0.01f);
            l *= in, r *= in;
            for (int p = 0; p < kSGSingMashParts; p++) {
                if (engine->partAmount[p] <= 0 || !goes->loop[p][0]) continue;
                l += out * engine->partAmount[p] * loopFrame(goes->loop[p][0], goes->frames, engine->goesAt);
                r += out * engine->partAmount[p] * loopFrame(goes->loop[p][1], goes->frames, engine->goesAt);
            }
            engine->goesAt += goesStep;
            if (engine->goesAt >= (double)goes->frames) engine->goesAt -= (double)goes->frames;
            engine->goesAmount = fmaxf(0, engine->goesAmount - goesBy);
        }
        left[i] += engine->baseAmount * l;
        right[i] += engine->baseAmount * r;
        heard = fmaxf(heard, engine->baseAmount * fmaxf(engine->partAmount[kSGSingMashRest], engine->partAmount[kSGSingMashDrums]));
        engine->loopAt += step;
    }
    storeFloat(&engine->loopPlace, atomic_load_explicit(&engine->loopOver, memory_order_relaxed) ? 1 : (float)(engine->loopAt / length));
    if (goes && engine->goesAmount <= 0) atomic_store(&engine->goesPlays, NULL);
    if (heard <= 0.05f) return 0;
    if (!base->baked) return base->headroom;
    // Made in advance it comes up by itself, over the beats its melody takes; and with none of it asked for the next song is in.
    if (!(atomic_load_explicit(&engine->mashWanted, memory_order_relaxed) & kAllButVocals)) return 0;
    return base->headroom * (float)fmax(0, fmin(((double)position - base->beat) / (8 * base->period), 1));
}

OSStatus SGSingEngineRender(SGSingEngine *engine, UInt32 frames, float *left, float *right, SGSingPull pull, void *context) {
    // Larger than any slice an output asks for, and more than the rings leave room for: passed as it is.
    if (frames > kSGSingRate / 4) return pull(context, frames, left, right, NULL);
    bool on = atomic_load_explicit(&engine->on, memory_order_relaxed);
    if (!engine->running) {
        if (!on) return pull(context, frames, left, right, NULL);
        engine->running = true;
        atomic_store_explicit(&engine->flushAsked, false, memory_order_relaxed);
        atomic_store_explicit(&engine->landed, false, memory_order_relaxed);
        engine->soundFrom = atomic_load_explicit(&engine->written, memory_order_relaxed);
        engine->waiting = false;
        engine->swell = 1;
        startOver(engine, 0);
    }
    // Before `landed`: Sing.x lifts the cap after it says a seek or a skip landed.
    int64_t cap = atomic_load(&engine->leadCap);
    // Acquire: a flush SGSingEngineSetRate asked for brings its rate with it to startOver.
    if (atomic_exchange_explicit(&engine->flushAsked, false, memory_order_acquire)) {
        uint64_t at = atomic_load_explicit(&engine->played, memory_order_relaxed);
        const SGSingBase *tail = atomic_load_explicit(&engine->baseWanted, memory_order_acquire);
        if (atomic_exchange(&engine->tailArmed, false) && baseIsFor(engine, tail, at)) {
            // From the very frame the song was at: the loop is its own last bars.
            const SGSingBase *last = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
            double place = fmod((double)at - tail->beat + tail->entry, (double)tail->frames);
            engine->goesAmount = 0;
            atomic_store(&engine->goesPlays, NULL);
            // Its music is what plays under the song already, and may be a hair off the song by now: over from the one place to the other.
            if (last && last->loop[kSGSingMashRest][0] == tail->loop[kSGSingMashRest][0] && engine->baseAmount > 0) engine->goes = last, engine->goesAt = engine->loopAt, engine->goesAmount = 1;
            engine->loopAt = place;
            atomic_store_explicit(&engine->basePlays, tail, memory_order_release);
            engine->tailing = true;
            engine->tailSang = false;
            engine->step = engine->stepBeats = 0;
            for (int p = 0; p < kSGSingMashParts; p++) engine->partAmount[p] = 1;
            atomic_store(&engine->loopOver, false);
            atomic_store(&engine->loopMute, false);
            atomic_store(&engine->tailSays, kSGSingTailPlays);
        } else if (!engine->tailing) {
            engine->loopShift = 0;
            setPace(engine, 1);
        } else if (atomic_load(&engine->tailKeeps)) {
            // The song that is coming is sought in: this goes on over that, and is told anew what of it comes in.
            engine->step = engine->stepBeats = 0;
            atomic_store(&engine->stepCount, 0);
        } else {
            setPace(engine, 1);
            endTail(engine);   // another song, or a seek, over the one that was coming
        }
        engine->ranOut = 0;
        startOver(engine, 0);
        engine->waiting = true;   // for as long as there is something to wait for, below
        engine->waited = 0;
    }
    if (atomic_exchange(&engine->landed, false) && engine->waiting) {
        // The new sound's start, handed over before Spotify said it was there.
        uint64_t since = atomic_load_explicit(&engine->written, memory_order_relaxed) - engine->soundFrom;
        startOver(engine, MIN(MIN(atomic_load(&engine->landedFrames), kMostKept), since));
        atomic_store(&engine->landedIn, atomic_load(&engine->generation));
        engine->waited = 0;
    }
    if (atomic_exchange_explicit(&engine->freshBudget, false, memory_order_relaxed)) engine->recovering = engine->steady = 0;

    if (engine->pace != 1) {
        // Spotify's clock runs on by itself while the song is played slower or faster than that.
        engine->owed += frames * (1 / (double)engine->pace - 1);
        int64_t whole = (int64_t)engine->owed;
        engine->owed -= (double)whole;
        if (!engine->waiting) atomic_fetch_add(&engine->stalled, (uint64_t)whole);
        if (!engine->tailing) {
            float by = fabsf(1 - loadFloat(&engine->glideFrom)) * frames / (fmaxf(loadFloat(&engine->glideSeconds), 0.5f) * engine->renderRate);
            setPace(engine, engine->pace + fmaxf(-fmaxf(by, 1e-5f), fminf(1 - engine->pace, fmaxf(by, 1e-5f))));
        }
    }
    uint64_t written = atomic_load_explicit(&engine->written, memory_order_relaxed);
    uint64_t played = atomic_load_explicit(&engine->played, memory_order_relaxed);
    uint64_t held = written - played;
    bool working = on && !atomic_load_explicit(&engine->paused, memory_order_relaxed)
                   && atomic_load_explicit(&engine->hasSeparator, memory_order_relaxed)
                   && !atomic_load_explicit(&engine->gaveUp, memory_order_relaxed);
    int64_t target = atomic_load_explicit(&engine->targetLead, memory_order_relaxed);
    // The beat of a song is heard in what is held ahead of it.
    bool mashed = mashedAt(engine, played);
    if (atomic_load_explicit(&engine->mash, memory_order_relaxed)) target = engine->tailing ? kTailLead : MAX((int64_t)kLongestLead, (int64_t)atomic_load_explicit(&engine->mashLead, memory_order_relaxed));
    bool capped = cap < target, holds = working && atomic_load_explicit(&engine->hold, memory_order_relaxed);
    if (engine->waiting && engine->tailing && holds && engine->waited < kMostTail) {
        int64_t in = (int64_t)atomic_load_explicit(&engine->ready, memory_order_acquire) - (int64_t)played;
        double after = cap && in >= (int64_t)kReturn ? tailLeft(engine, played) : -1;
        engine->wasWorking = true;
        if (after < 0 || after >= frames) return holdStill(engine, frames, left, right, cap, target, pull, context);
        // It comes in within this render: the loop alone up to there, then the song over it.
        UInt32 first = (UInt32)after;
        if (first) {
            OSStatus status = holdStill(engine, first, left, right, cap, target, pull, context);
            if (status != noErr) return status;
        }
        const SGSingBase *base = atomic_load_explicit(&engine->basePlays, memory_order_relaxed);
        engine->loopShift = engine->loopAt - fmod((double)played - base->beat + base->entry, (double)base->frames);
        engine->baseAmount = base->gain;
        if (engine->tailSang) atomic_store(&engine->loopMute, true);
        endTail(engine);
        atomic_store(&engine->tailSays, kSGSingTailJoined);
        // The new song's own music takes over on its first bar; what is sung before that is heard.
        atomic_store_explicit(&engine->mashNow, base->baked ? kAllButVocals : atomic_load_explicit(&engine->mashWanted, memory_order_relaxed), memory_order_relaxed);
        engine->waiting = false;
        engine->established = true;
        engine->steady = 0;
        engine->amount = engine->swell = 1;
        atomic_store_explicit(&engine->mixing, true, memory_order_relaxed);
        // All of it is the old song's still: what is the new one's from here on comes in over its time.
        for (int p = 0; p < kSGSingMashParts; p++) engine->shares[p] = 1;
        mashGains(engine, 0, played, engine->joinParts, engine->joinLoop);
        engine->vocalsGain = engine->joinParts[kSGSingMashVocals];
        engine->otherGain = 1;
        for (int k = 0; k < kInstruments; k++) engine->instrumentGain[k] = engine->joinParts[kSGSingMashDrums + k];
        return SGSingEngineRender(engine, frames - first, left + first, right + first, pull, context);
    }
    if (engine->waiting && engine->tailing) endTail(engine);
    if (engine->waiting) {
        int64_t in = (int64_t)atomic_load_explicit(&engine->ready, memory_order_acquire) - (int64_t)played;
        if (!holds || (capped && cap) || engine->waited >= kMostWait) {
            // Nothing to wait for, or not in time: the song as it is, and the vocals out once they are in.
            engine->waiting = engine->established = false;
            engine->amount = 0;
        } else if (cap && (!mashed || !atomic_load_explicit(&engine->mashWanted, memory_order_relaxed) || baseIsFor(engine, atomic_load_explicit(&engine->baseWanted, memory_order_acquire), played)) && in >= (engine->established ? (int64_t)kReturn + (int64_t)(0.3f * engine->renderRate) * MIN(engine->ranOut, 3u) : startsAt(engine, written, played, (uint64_t)((int64_t)played + in), frames))) {
            engine->waiting = false;
            engine->established = true;
            engine->steady = 0;
            engine->amount = 1;
            atomic_store_explicit(&engine->mixing, true, memory_order_relaxed);
        } else {
            engine->wasWorking = true;
            return holdStill(engine, frames, left, right, cap, target, pull, context);
        }
    }
    // Separating: up to twice what plays while the lead fills, half while a shorter target is reached. Not separating
    // (off, held, given up, no model), what plays: the lead held plays on as it is, nothing skipped, until a flush
    // (Spotify seeks, skips, stops, or Sing.x seeks it back to what is heard at a pause), and none is built. Either way
    // never more than the cap, which it drains down to at half speed, every frame still played.
    int64_t want = MIN(working ? target : (int64_t)held, cap) - (int64_t)held;
    // Up to twice what plays, and as fast as it goes for the long lead of the stem mode.
    // That one is held back near a song's end, where the next one is not to be read yet: hardly anything is pulled until it is short.
    int64_t faster = target > kLongestLead ? kWaitPace - 1 : 1, slower = atomic_load_explicit(&engine->mash, memory_order_relaxed) ? (int64_t)frames * 7 / 8 : (int64_t)frames / 2;
    int64_t count = (int64_t)frames + MAX(-slower, MIN(want, mostSurplus(engine, frames, faster)));
    count = MAX(count, (int64_t)frames - (int64_t)held);
    count = MIN(count, (int64_t)(kRing - kMostWindow) - (int64_t)held);
    if (count > 0) {
        // What this render plays and the lead does not hold is pulled whatever it is. The rest reads ahead, and a part of
        // it the mixer marks silent is sound Spotify has not decoded yet: it is not taken into the lead, and reading ahead
        // stops there until the next render.
        uint64_t need = (uint64_t)MIN(count, MAX(0, (int64_t)frames - (int64_t)held)), ahead = 0;
        OSStatus status = pullInto(engine, written, need, pull, context, NULL);
        if (status == noErr && (uint64_t)count > need) {
            // An error for the lead alone does not cost the sound that plays now.
            pullInto(engine, written + need, (uint64_t)count - need, pull, context, &ahead);
            if (working) ahead = takeAhead(engine, written + need, ahead, frames);
            if (ahead < (uint64_t)count - need) engine->soundFrom = written + need + ahead;
            if (ahead < (uint64_t)count - need) atomic_fetch_add_explicit(&engine->aheadStops, 1, memory_order_relaxed);
        }
        if (status != noErr) {
            memset(left, 0, frames * sizeof(float));
            memset(right, 0, frames * sizeof(float));
            return status;
        }
        written += need + ahead;
        setWritten(engine, written, need + ahead);
    }

    uint64_t ready = atomic_load_explicit(&engine->ready, memory_order_acquire);
    int64_t ahead = (int64_t)ready - (int64_t)played;
    // Work that resumes (cooled down, a model loaded again) has no vocals ahead yet: that is a start, not falling behind.
    if (working && !engine->wasWorking) {
        engine->established = false;
        engine->recovering = engine->steady = 0;
    }
    engine->wasWorking = working;
    bool mixing = atomic_load_explicit(&engine->mixing, memory_order_relaxed);
    if (mixing && (!working || ahead < (int64_t)(kReserve + frames))) {
        mixing = false;
        engine->steady = 0;
        if (holds && !capped) {
            // Out of separated sound (Spotify handed over the next song late, or the model did): the song waits for it.
            engine->waiting = true;
            engine->waited = 0;
            engine->ranOut++;
            atomic_store_explicit(&engine->mixing, false, memory_order_relaxed);
            atomic_fetch_add(&engine->stalled, frames);
            hush(engine, frames, left, right);
            keepHistory(engine, written, played);
            return noErr;
        }
    } else if (!mixing && working && ahead >= (engine->established ? (int64_t)kReturn : startsAt(engine, written, played, ready, frames))) {
        mixing = engine->established = true;
    }
    if (mixing) {
        engine->steady += frames;
        if (engine->steady >= kBudget) engine->recovering = 0, engine->ranOut = 0;
    } else if (capped || atomic_load_explicit(&engine->budgetHeld, memory_order_relaxed)
               || (atomic_load_explicit(&engine->mash, memory_order_relaxed) && !atomic_load_explicit(&engine->hold, memory_order_relaxed))) {
        // Short of vocals for the cap, not the model, or with one song whole, which needs none: none of the budget is spent.
        engine->recovering = 0;
    } else if (working && engine->established) {
        engine->recovering += frames;
        if (engine->recovering >= kBudget) atomic_store_explicit(&engine->gaveUp, true, memory_order_relaxed);
    }
    atomic_store_explicit(&engine->mixing, mixing, memory_order_relaxed);
    atomic_store_explicit(&engine->spent, engine->recovering, memory_order_relaxed);
    float vocalsTo, otherTo;
    gainsFor(loadFloat(&engine->levelBits), &vocalsTo, &otherTo);
    float songParts[kSGSingMashParts], loopParts[kSGSingMashParts] = {0};
    if (mashed) {
        mashGains(engine, frames, played, songParts, loopParts);
        vocalsTo = songParts[kSGSingMashVocals];
        otherTo = 1;
    }
    __typeof__(engine->levels[0]) *measured = &engine->levels[played / kLevelBlock % kLevelSlots];
    if (atomic_load_explicit(&measured->block, memory_order_acquire) == played / kLevelBlock + 1) engine->apart = atomic_load_explicit(&measured->apart, memory_order_relaxed);
    float vocalsStep = (vocalsTo - engine->vocalsGain) / frames, otherStep = (otherTo - engine->otherGain) / frames;
    // The drums, the bass and the rest at levels of their own: none of it is worked out with all three as the song has them.
    float instrumentTo[kInstruments], instrumentStep[kInstruments];
    bool balanced = false;
    for (int k = 0; k < kInstruments; k++) instrumentTo[k] = mashed ? songParts[kSGSingMashDrums + k] : loadFloat(&engine->instrumentBits[k]);
    // Not told apart, they are one: heard as the loudest of them is asked for, rather than gone with the rest.
    if (!engine->apart) instrumentTo[0] = instrumentTo[1] = instrumentTo[2] = fmaxf(instrumentTo[0], fmaxf(instrumentTo[1], instrumentTo[2]));
    for (int k = 0; k < kInstruments; k++) {
        instrumentStep[k] = (instrumentTo[k] - engine->instrumentGain[k]) / frames;
        balanced |= instrumentTo[k] != 1 || engine->instrumentGain[k] != 1;
    }
    float rate = engine->renderRate, fade = 1.0f / (kFadeSeconds * rate), amountTo = on && mixing ? 1 : 0;

    // Everything home and no venue, the stage is left out.
    bool staged = SGSingStageActs(engine->stage);
    float *in[SGStageParts][2];
    for (int p = 0; p < SGStageParts; p++) in[p][0] = SGSingStageInput(engine->stage, p, 0), in[p][1] = SGSingStageInput(engine->stage, p, 1);
    uint64_t dry = 0;
    for (UInt32 i = 0; i < frames; i++) {
        uint64_t position = played + i, index = position % kRing;
        float x = engine->left[index], y = engine->right[index];
        engine->vocalsGain += vocalsStep;
        engine->otherGain += otherStep;
        for (int k = 0; balanced && k < kInstruments; k++) engine->instrumentGain[k] += instrumentStep[k];
        bool separated = position < ready;
        engine->amount = separated ? engine->amount + fmaxf(-fade, fminf(amountTo - engine->amount, fade)) : 0;
        dry += working && !separated;
        // Past `ready` the stems are the worker's.
        float a = engine->amount, v = separated ? engine->stemRings[0][0][index] : 0, w = separated ? engine->stemRings[0][1][index] : 0;
        const float *gain = engine->instrumentGain;
        if (staged) {
            // Each part at its level, for the stage to place; the song as it came goes with them.
            int at = i % kSGStageFrames;
            float restLeft = x - v, restRight = y - w;
            for (int k = 0; k < kOther; k++) {
                float l = separated ? engine->stemRings[1 + k][0][index] : 0, r = separated ? engine->stemRings[1 + k][1][index] : 0;
                restLeft -= l, restRight -= r;
                in[SGStageDrums + k][0][at] = l * gain[k] * engine->otherGain;
                in[SGStageDrums + k][1][at] = r * gain[k] * engine->otherGain;
            }
            in[SGStageOther][0][at] = restLeft * gain[kOther] * engine->otherGain;
            in[SGStageOther][1][at] = restRight * gain[kOther] * engine->otherGain;
            in[SGStageVoice][0][at] = v * engine->vocalsGain;
            in[SGStageVoice][1][at] = w * engine->vocalsGain;
            engine->faded[at] = a;
            left[i] = x;
            right[i] = y;
            if (at == kSGStageFrames - 1 || i == frames - 1) {
                SGSingStageRun(engine->stage, rate, left + i - at, right + i - at, engine->faded, at + 1);
            }
        } else if (separated) {
            // The song less its vocals, as it came and as it is to sound.
            float songLeft = x - v, songRight = y - w, restLeft = songLeft, restRight = songRight;
            if (balanced) {
                // Each at its gain; the rest is what the drums and the bass leave.
                restLeft *= gain[kOther], restRight *= gain[kOther];
                for (int k = 0; k < kOther; k++) {
                    restLeft += (gain[k] - gain[kOther]) * engine->stemRings[1 + k][0][index];
                    restRight += (gain[k] - gain[kOther]) * engine->stemRings[1 + k][1][index];
                }
            }
            left[i] = fmaxf(-1, fminf(x + a * (engine->vocalsGain * v - v + (engine->otherGain * restLeft - songLeft)), 1));
            right[i] = fmaxf(-1, fminf(y + a * (engine->vocalsGain * w - w + (engine->otherGain * restRight - songRight)), 1));
        } else {
            left[i] = x;
            right[i] = y;
        }
    }
    engine->vocalsGain = vocalsTo;
    engine->otherGain = otherTo;
    for (int k = 0; k < kInstruments; k++) engine->instrumentGain[k] = instrumentTo[k];
    float room = addBase(engine, mashed && mixing, loopParts, frames, played, left, right);
    giveRoom(engine, room, frames, left, right);
    played += frames;
    atomic_store_explicit(&engine->played, played, memory_order_release);
    if (dry) atomic_fetch_add_explicit(&engine->dryFrames, dry, memory_order_relaxed);
    for (UInt32 i = 0; engine->swell < 1 && i < frames; i++) {
        engine->swell = fminf(1, engine->swell + 1 / (kSwellSeconds * rate));
        left[i] *= engine->swell;
        right[i] *= engine->swell;
    }
    engine->last[0] = left[frames - 1];
    engine->last[1] = right[frames - 1];
    engine->hush = kHushFrames;
    keepHistory(engine, written, played);
    // The lead given back and the vocals faded out: a straight pull from the next render on.
    if (!on && played == written) engine->running = false;
    return noErr;
}

#pragma mark - the worker

static void setError(SGSingEngine *engine, NSString *error) {
    os_unfair_lock_lock(&engine->lock);
    engine->error = error;
    os_unfair_lock_unlock(&engine->lock);
}

static SGSingSeparator *currentSeparator(SGSingEngine *engine) {
    os_unfair_lock_lock(&engine->lock);
    SGSingSeparator *separator = (__bridge SGSingSeparator *)engine->separator;
    os_unfair_lock_unlock(&engine->lock);
    return separator;
}

static void updateTarget(SGSingEngine *engine, double modelSeconds, unsigned rate) {
    double lead = ((double)kSGSingWindowFrames / kSGSingRate + modelSeconds * kLeadPerModelTime + kLeadSpare) * rate;
    atomic_store(&engine->targetLead, (unsigned)fmax(kShortestLead, fmin(lead, kLongestLead)));
}

// The loudness (RMS of both channels) of the vocals and of each instrument, per block not measured yet from `start` to
// `ready`; read from the worker's own copy of the window and its stems, `start` at `offset` in them, as the render may have
// pulled new sound over the rings there while the model ran. Under `memoryLock`.
static void measureLevels(SGSingEngine *engine, float *const song[2], float *const from[][2], int stems, uint64_t offset, uint64_t start, uint64_t ready) {
    engine->nextLevel = MAX(engine->nextLevel, (start + kLevelBlock - 1) / kLevelBlock);
    for (; (engine->nextLevel + 1) * kLevelBlock <= ready; engine->nextLevel++) {
        double vocals = 0, instruments[kInstruments] = {0};
        for (uint64_t p = engine->nextLevel * kLevelBlock; p < (engine->nextLevel + 1) * kLevelBlock; p++) {
            uint64_t i = p - start + offset;
            float v = from[0][0][i], w = from[0][1][i], x = song[0][i] - v, y = song[1][i] - w;
            vocals += v * v + w * w;
            for (int s = 1; s < stems; s++) {
                v = from[s][0][i], w = from[s][1][i];
                instruments[s - 1] += v * v + w * w;
                x -= v, y -= w;
            }
            instruments[kOther] += x * x + y * y;
        }
        __typeof__(engine->levels[0]) *slot = &engine->levels[engine->nextLevel % kLevelSlots];
        storeFloat(&slot->vocals, (float)sqrt(vocals / (2 * kLevelBlock)));
        for (int k = 0; k < kInstruments; k++) storeFloat(&slot->instruments[k], (float)sqrt(instruments[k] / (2 * kLevelBlock)));
        atomic_store_explicit(&slot->apart, stems > 1, memory_order_relaxed);
        atomic_store_explicit(&slot->block, engine->nextLevel + 1, memory_order_release);   // + 1: 0 is never written
    }
}

// `from` through `converter` as a stream of its own, into all of `to`: what the converter has not given yet is silent.
static BOOL convertWindow(AVAudioConverter *converter, AVAudioPCMBuffer *from, AVAudioPCMBuffer *to, NSError **error) {
    [converter reset];
    to.frameLength = 0;
    __block BOOL given = NO;
    AVAudioConverterOutputStatus status = [converter convertToBuffer:to error:error withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount count, AVAudioConverterInputStatus *input) {
        *input = given ? AVAudioConverterInputStatus_EndOfStream : AVAudioConverterInputStatus_HaveData;
        AVAudioBuffer *buffer = given ? nil : from;
        given = YES;
        return buffer;
    }];
    if (status == AVAudioConverterOutputStatus_Error) return NO;
    for (int c = 0; c < 2; c++) memset(to.floatChannelData[c] + to.frameLength, 0, (to.frameCapacity - to.frameLength) * sizeof(float));
    return YES;
}

// The window's stems into the worker's buffers. At 48 kHz the model, made for 44.1, hears the window converted and its
// stems are converted back. Fed 48 kHz as it is
// it found them worse on 45 of 50 songs (0.5 dB the median, 3.2 dB at worst); converted a window at a time, exactly as
// well as at 44.1 (harness/sing/README.md, 2026-12-13).
static BOOL separate(SGSingEngine *engine, SGSingSeparator *separator, int stems, bool convert, NSError **error) {
    if (convert && !convertWindow(engine->toModel, engine->song, engine->model, error)) return NO;
    float *const *from = convert ? engine->model.floatChannelData : engine->window;
    for (int s = 0; s < stems; s++) {
        float *const *to = convert ? engine->modelStem.floatChannelData : engine->stems[s];
        if (s) [separator readStem:s left:to[0] right:to[1]];
        else if (![separator separateLeft:from[0] right:from[1] vocalsLeft:to[0] vocalsRight:to[1] error:error]) return NO;
        if (convert && !convertWindow(engine->fromModel, engine->modelStem, engine->songStems[s], error)) return NO;
    }
    return YES;
}

// Whether the `span` frames at `start` are all in a break: no vocals to take out, so the model does not run.
static bool inBreak(SGSingEngine *engine, unsigned generation, uint64_t start, uint64_t span) {
    os_unfair_lock_lock(&engine->lock);
    bool in = engine->rest.generation == generation && start >= engine->rest.from && start + span <= engine->rest.to;
    os_unfair_lock_unlock(&engine->lock);
    return in;
}

// A stem of the window at `start`, `span` frames, into its ring, crossfaded with the last window's up to `previousEnd`;
// silence for a NULL `stem`. The rings past `ready` are the worker's: the render thread reads only below it.
static void writeRing(float *ring, const float *stem, uint64_t start, uint64_t span, uint64_t previousEnd) {
    for (uint64_t i = 0; i < span; i++) {
        uint64_t position = start + i, index = position % kRing;
        float a = position < previousEnd ? (float)(position - start) / (float)(previousEnd - start) : 1;
        ring[index] = ring[index] * (1 - a) + (stem ? stem[i] : 0) * a;
    }
}

// `count` frames of the ring from `position` on.
static void readRing(const float *ring, uint64_t position, uint64_t count, float *to) {
    uint64_t index = position % kRing, run = MIN(count, kRing - index);
    memcpy(to, ring + index, run * sizeof(float));
    memcpy(to + run, ring, (count - run) * sizeof(float));
}

// The rings of `generation` are nobody's yet, by whichever thread sees it first. Under `memoryLock`.
static void takeUp(SGSingEngine *engine, unsigned generation) {
    if (engine->ownedGeneration == generation) return;
    engine->ownedGeneration = generation;
    engine->owner = kNobody;
    engine->kept = atomic_load(&engine->base);
    engine->nextLevel = (engine->kept + kLevelBlock - 1) / kLevelBlock;
    SGSingMemoryBreak(engine->memory);
}

#pragma mark - the recall thread

// What of `generation` from `at` on the memory has is written into the rings as the sound comes in, until it has no more or the
// sound is another; then the worker takes over from there.
static void followMemory(SGSingEngine *engine, unsigned generation, float *song[2], float *stems[][2]) {
    const float *const heard[2] = {song[0], song[1]};
    uint64_t overlap = (uint64_t)(kSGSingWindowFrames - kSGSingEngineHop) * atomic_load(&engine->rate) / kSGSingRate;
    uint64_t at = atomic_load(&engine->base), from = at, still = 0, last = 0;
    int looks = 0;
    bool following = false;
    SGSingPlace place = {0};
    pthread_mutex_lock(&engine->memoryLock);
    if (atomic_load(&engine->generation) == generation) takeUp(engine, generation);
    pthread_mutex_unlock(&engine->memoryLock);
    for (;; usleep(kRecallPoll)) {
        if (!atomic_load(&engine->alive) || atomic_load(&engine->generation) != generation) return;
        bool works = atomic_load(&engine->on) && !atomic_load(&engine->paused) && atomic_load(&engine->hasSeparator);
        uint64_t written = atomic_load_explicit(&engine->written, memory_order_acquire);
        still = written == last ? still + 1 : 0;
        last = written;
        bool over = !works || (!following && (looks >= kLooks || still >= kRecallPatience));
        if (following && !over && still >= kRecallPatience) {
            // Paused: nothing to do until a render moves `written`.
            atomic_store(&engine->recallSleeping, true);
            if (atomic_load(&engine->written) == written) dispatch_semaphore_wait(engine->recallWake, DISPATCH_TIME_FOREVER);
            atomic_store(&engine->recallSleeping, false);
            still = 0;
            continue;
        }
        if (!over && !following) {
            if (written < from + kSGSingMemoryLook) continue;
            for (int c = 0; c < 2; c++) readRing(c ? engine->right : engine->left, from, kSGSingMemoryLook, song[c]);
            pthread_mutex_lock(&engine->memoryLock);
            bool mine = atomic_load(&engine->generation) == generation && engine->owner != kWorker;
            bool found = mine && SGSingMemoryFind(engine->memory, (const float **)heard, &place) && place.frame >= from - at;
            if (found) {
                engine->owner = kRecall;
                place.frame -= from - at;
                following = true;
            }
            pthread_mutex_unlock(&engine->memoryLock);
            if (!mine) return;
            if (!found) {
                looks++;
                from += kLookAgain;
                continue;
            }
        }
        while (!over && written > at) {
            uint64_t count = MIN(written - at, (uint64_t)kSGSingMemoryLook);
            if (count < kPiece && atomic_load(&engine->sure)) break;
            for (int c = 0; c < 2; c++) readRing(c ? engine->right : engine->left, at, count, song[c]);
            pthread_mutex_lock(&engine->memoryLock);
            if (atomic_load(&engine->generation) != generation) {
                pthread_mutex_unlock(&engine->memoryLock);
                return;
            }
            uint64_t left = SGSingMemoryLeft(engine->memory, place);
            count = MIN(count, left);
            // Before the look that found it, the first of a sound its decoder has only just begun may differ.
            if (!count || !SGSingMemoryRead(engine->memory, &place, (const float **)heard, stems, count, at < from)) {
                over = true;
            } else {
                for (int s = 0; s < kSGSingMostStems; s++) {
                    for (int c = 0; c < 2; c++) {
                        for (uint64_t i = 0; i < count; i++) engine->stemRings[s][c][(at + i) % kRing] = stems[s][c][i];
                    }
                }
                engine->gaveInstruments = true;
                measureLevels(engine, song, stems, SGSingMemoryStems(engine->memory), 0, at, at + count);
                at += count;
                left -= count;
                // The last of it stays unplayed until the worker's first window is in, which it goes over into.
                uint64_t end = at + left, playable = end > overlap ? end - overlap : 0;
                uint64_t ready = MAX(atomic_load(&engine->ready), MIN(at, playable));
                atomic_store(&engine->sure, playable > ready ? playable - ready : 0);
                atomic_store_explicit(&engine->ready, ready, memory_order_release);
                atomic_fetch_add(&engine->recalled, count);
                over = !left;
            }
            pthread_mutex_unlock(&engine->memoryLock);
        }
        if (!over) continue;
        pthread_mutex_lock(&engine->memoryLock);
        if (atomic_load(&engine->generation) == generation && engine->owner == kRecall) {
            engine->owner = kHandedOver;
            engine->handedStart = atomic_load(&engine->ready);
            engine->handedEnd = engine->kept = at;
            engine->handedPlace = place;
            atomic_store(&engine->sure, 0);
        }
        pthread_mutex_unlock(&engine->memoryLock);
        return;
    }
}

static void *recall(void *argument) {
    SGSingEngine *engine = argument;
    pthread_setname_np("spotifyglass.sing.recall");
    float *song[2], *stems[kSGSingMostStems][2];
    float *room = malloc((2 + 2 * kSGSingMostStems) * kSGSingMemoryLook * sizeof(float));
    if (!room) return NULL;
    for (int c = 0; c < 2; c++) {
        song[c] = room + c * kSGSingMemoryLook;
        for (int s = 0; s < kSGSingMostStems; s++) stems[s][c] = room + (2 + 2 * s + c) * kSGSingMemoryLook;
    }
    unsigned generation = atomic_load(&engine->generation);
    while (atomic_load(&engine->alive)) {
        unsigned now = atomic_load(&engine->generation);
        if (now == generation) {
            dispatch_semaphore_wait(engine->recallWake, DISPATCH_TIME_FOREVER);
            continue;
        }
        generation = now;
        pthread_mutex_lock(&engine->memoryLock);
        // What was kept without the drums and the bass is of no use to who asks for them.
        bool empty = SGSingMemoryEmpty(engine->memory) || (atomic_load(&engine->partsNeeded) && SGSingMemoryStems(engine->memory) == 1);
        pthread_mutex_unlock(&engine->memoryLock);
        if (!empty) followMemory(engine, generation, song, stems);
    }
    free(room);
    return NULL;
}

#pragma mark - the worker's loop

static bool takeAside(SGSingEngine *engine, SGSingSeparator *separator) {
    os_unfair_lock_lock(&engine->lock);
    void *held = engine->aside;
    engine->aside = NULL;
    os_unfair_lock_unlock(&engine->lock);
    if (!held) return false;
    void (^aside)(SGSingSeparator *) = CFBridgingRelease(held);
    @autoreleasepool {
        aside(separator);
    }
    return true;
}

static void *work(void *argument) {
    SGSingEngine *engine = argument;
    pthread_setname_np("spotifyglass.sing");
    unsigned generation = UINT_MAX, still = 0;
    uint64_t start = 0, previousEnd = 0, lastWritten = 0;
    unsigned rate = kSGSingRate;
    uint64_t span = kSGSingWindowFrames, hop = kSGSingEngineHop;   // a window and the hop, in frames at `rate`
    uint64_t lead = 0;   // of the window that is next, the frames of silence before `start`, for a first one that is not whole
    bool begun = false;
    while (atomic_load(&engine->alive)) {
        unsigned now = atomic_load(&engine->generation);
        if (now != generation) {
            generation = now;
            // A new rate always starts the rings over.
            rate = atomic_load(&engine->rate);
            span = (uint64_t)kSGSingWindowFrames * rate / kSGSingRate;
            hop = (uint64_t)kSGSingEngineHop * rate / kSGSingRate;
            start = previousEnd = atomic_load(&engine->base);
            begun = false;
            pthread_mutex_lock(&engine->memoryLock);
            if (atomic_load(&engine->generation) == generation) takeUp(engine, generation);
            pthread_mutex_unlock(&engine->memoryLock);
        }
        SGSingSeparator *separator = currentSeparator(engine);
        uint64_t written = atomic_load_explicit(&engine->written, memory_order_acquire);
        uint64_t played = atomic_load_explicit(&engine->played, memory_order_relaxed);
        if (!separator || !atomic_load(&engine->on) || atomic_load(&engine->paused)) {
            dispatch_semaphore_wait(engine->wake, DISPATCH_TIME_FOREVER);
            continue;
        }
        double model = atomic_load(&engine->averageMicroseconds) / 1e6;
        bool recalls = false;
        if (!begun) {
            lead = 0;
            if (atomic_load(&engine->hold) && atomic_load(&engine->windows)) {
                uint64_t first = (uint64_t)(fmax(kFirstLeast, model + kFirstSpare) * rate);
                lead = first < span ? span - first : 0;
            }
            pthread_mutex_lock(&engine->memoryLock);
            if (engine->ownedGeneration == generation) {
                if (engine->owner == kHandedOver) {
                    engine->owner = kWorker;
                    start = engine->handedStart;
                    previousEnd = engine->handedEnd;
                    SGSingMemoryResume(engine->memory, engine->handedPlace);
                    lead = 0;
                    begun = true;
                } else if (engine->owner == kRecall) {
                    recalls = true;
                } else if (written >= start + span - lead) {
                    engine->owner = kWorker;
                    begun = true;
                }
            }
            pthread_mutex_unlock(&engine->memoryLock);
        }
        if (recalls || !begun || written < start + span - lead) {
            // Work of another's, a window of it, while there is time for one.
            uint64_t ready = atomic_load(&engine->ready);
            if (begun && ready > played + (uint64_t)(loadFloat(&engine->asideAhead) * rate) && takeAside(engine, separator)) continue;
            if (written != lastWritten) {
                lastWritten = written;
                still = 0;
            } else if (++still >= kStillPolls) {
                // Woken with `written` as it was (a setter, a stray signal), it comes straight back here and sleeps on.
                atomic_store(&engine->sleeping, true);
                if (atomic_load(&engine->written) == written) dispatch_semaphore_wait(engine->wake, DISPATCH_TIME_FOREVER);
                atomic_store(&engine->sleeping, false);
                continue;
            }
            usleep(kPoll);
            continue;
        }
        // Fallen behind what plays, past the part this window would still be in time for: it starts where the sound is, with
        // nothing to crossfade with. At a start the first window is behind by the time its two seconds are in, and in time.
        if (start < played && start + hop - lead <= played + (uint64_t)(model * rate)) {
            start = previousEnd = played;
            lead = 0;
            pthread_mutex_lock(&engine->memoryLock);
            if (engine->ownedGeneration == generation) SGSingMemoryBreak(engine->memory), engine->kept = start;
            pthread_mutex_unlock(&engine->memoryLock);
        }
        uint64_t sound = span - lead;   // the window's frames of the song
        if (written < start + sound) continue;
        for (int c = 0; c < 2; c++) {
            memset(engine->window[c], 0, lead * sizeof(float));
            readRing(c ? engine->right : engine->left, start, sound, engine->window[c] + lead);
        }
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        NSError *error;
        BOOL separated = YES;
        int stems = separator.stems;
        // The drums and the bass are told apart from here on. While one song plays whole nothing is heard of what was separated ahead
        // without them, half a minute of it at most, so it is done again with them, from where the sound is.
        if (stems > 1 && !atomic_load(&engine->tellsParts)) {
            atomic_store(&engine->tellsParts, true);
            if (atomic_load(&engine->mash) && !atomic_load(&engine->hold) && start > played + 2 * hop) {
                pthread_mutex_lock(&engine->memoryLock);
                if (engine->ownedGeneration == generation && atomic_load(&engine->generation) == generation) {
                    start = previousEnd = played + hop;
                    lead = 0;
                    atomic_store_explicit(&engine->ready, start, memory_order_release);
                    engine->nextLevel = start / kLevelBlock + 1;
                    SGSingMemoryBreak(engine->memory);
                    engine->kept = start;
                }
                pthread_mutex_unlock(&engine->memoryLock);
                continue;
            }
        }
        if (stems == 1) atomic_store(&engine->tellsParts, false);
        bool rests = inBreak(engine, generation, start, sound);
        if (rests) {
            for (int c = 0; c < 2 * stems; c++) memset(engine->stems[c / 2][c % 2], 0, span * sizeof(float));
        } else @autoreleasepool {
            separated = separate(engine, separator, stems, rate != kSGSingRate, &error);
        }
        double took = CFAbsoluteTimeGetCurrent() - began;
        if (!separated) {
            atomic_fetch_add(&engine->failures, 1);
            setError(engine, error.localizedDescription ?: @"The model failed");
            usleep(1000000);
            continue;
        }
        setError(engine, nil);
        // A value the model got wrong is silence, not a click or a channel gone quiet.
        for (int s = 0; s < stems; s++) {
            for (int c = 0; c < 2; c++) {
                float *stem = engine->stems[s][c];
                for (uint64_t i = 0; i < span; i++) {
                    if (!isfinite(stem[i])) stem[i] = 0;
                }
            }
        }
        if (rests) {
            atomic_fetch_add(&engine->rested, 1);
        } else {
            uint64_t average = atomic_load(&engine->averageMicroseconds);
            average = atomic_load(&engine->windows) ? (uint64_t)(average * 0.8 + took * 1e6 * 0.2) : (uint64_t)(took * 1e6);
            // The time before the count: the render reads the time once a window is counted.
            atomic_store(&engine->averageMicroseconds, average);
            atomic_fetch_add(&engine->windows, 1);
            updateTarget(engine, average / 1e6, rate);
        }
        pthread_mutex_lock(&engine->memoryLock);
        if (atomic_load(&engine->generation) != generation) {   // flushed meanwhile: the window is gone
            pthread_mutex_unlock(&engine->memoryLock);
            continue;
        }
        engine->gaveInstruments |= stems > 1;
        for (int s = 0; s < (engine->gaveInstruments ? kSGSingMostStems : 1); s++) {
            for (int c = 0; c < 2; c++) writeRing(engine->stemRings[s][c], s < stems ? engine->stems[s][c] + lead : NULL, start, sound, previousEnd);
        }
        uint64_t end = start + hop - lead;
        atomic_store_explicit(&engine->ready, end, memory_order_release);
        measureLevels(engine, engine->window, engine->stems, stems, lead, start, end);
        if (rests) {
            // Silence because nobody sings there by the lyrics, which another setting may not go by: not kept.
            SGSingMemoryBreak(engine->memory);
            engine->kept = start + sound;
        } else if (engine->kept < end) {
            // As the rings have it, crossfaded; `kept` can be past `start`, where the last window or the memory had it.
            uint64_t from = MAX(engine->kept, start), count = end - from;
            const float *song[2], *parts[kSGSingMostStems][2];
            for (int c = 0; c < 2; c++) {
                song[c] = engine->window[c] + lead + (from - start);
                for (int s = 0; s < stems; s++) {
                    readRing(engine->stemRings[s][c], from, count, engine->stems[s][c]);
                    parts[s][c] = engine->stems[s][c];
                }
            }
            SGSingMemoryAdd(engine->memory, song, parts, stems, count);
            engine->kept = end;
        }
        pthread_mutex_unlock(&engine->memoryLock);
        previousEnd = start + sound;
        start = end;
        lead = 0;
    }
    return NULL;
}

#pragma mark - any thread

SGSingEngine *SGSingEngineCreate(void) {
    SGSingEngine *engine = calloc(1, sizeof *engine);
    if (!engine) return NULL;
    engine->lock = OS_UNFAIR_LOCK_INIT;
    engine->wake = dispatch_semaphore_create(0);
    engine->recallWake = dispatch_semaphore_create(0);
    pthread_mutex_init(&engine->memoryLock, NULL);
    engine->memory = SGSingMemoryCreate(kMemoryBytes);
    engine->ownedGeneration = UINT_MAX;
    engine->left = calloc(kRing, sizeof(float));
    engine->right = calloc(kRing, sizeof(float));
    bool made = engine->left && engine->right && engine->memory;
    AVAudioFormat *song = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:kSGSingEngineRate48 channels:2 interleaved:NO];
    AVAudioFormat *model = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:kSGSingRate channels:2 interleaved:NO];
    engine->toModel = [[AVAudioConverter alloc] initFromFormat:song toFormat:model];
    engine->fromModel = [[AVAudioConverter alloc] initFromFormat:model toFormat:song];
    for (int i = 0; i < 2; i++) {
        AVAudioConverter *converter = i ? engine->fromModel : engine->toModel;
        converter.sampleRateConverterQuality = AVAudioQualityMax;
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Normal;
        // Measured with an impulse: Normal lines the output up with the input; Pre runs early, None late.
        converter.primeMethod = AVAudioConverterPrimeMethod_Normal;
    }
    engine->song = [[AVAudioPCMBuffer alloc] initWithPCMFormat:song frameCapacity:kMostWindow];
    engine->model = [[AVAudioPCMBuffer alloc] initWithPCMFormat:model frameCapacity:kSGSingWindowFrames];
    engine->modelStem = [[AVAudioPCMBuffer alloc] initWithPCMFormat:model frameCapacity:kSGSingWindowFrames];
    // The worker's window and its stems are these buffers' channels, at either rate; at 48 kHz a window fills them.
    engine->song.frameLength = kMostWindow;
    engine->modelStem.frameLength = kSGSingWindowFrames;
    for (int c = 0; c < 2; c++) engine->window[c] = engine->song.floatChannelData[c];
    for (int s = 0; s < kSGSingMostStems; s++) {
        engine->songStems[s] = [[AVAudioPCMBuffer alloc] initWithPCMFormat:song frameCapacity:kMostWindow];
        made &= engine->songStems[s] != nil;
        for (int c = 0; c < 2; c++) {
            engine->stems[s][c] = engine->songStems[s].floatChannelData[c];
            made &= (engine->stemRings[s][c] = calloc(kRing, sizeof(float))) != NULL;
        }
    }
    for (int k = 0; k < kInstruments; k++) engine->instrumentGain[k] = 1;
    SGSingEngineSetInstruments(engine, 1, 1, 1);
    engine->vocalsGain = engine->otherGain = engine->swell = 1;
    engine->pace = 1;
    storeFloat(&engine->paceBits, 1);
    storeFloat(&engine->glideFrom, 1);
    storeFloat(&engine->asideAhead, 12);
    storeFloat(&engine->levelBits, 1);
    atomic_store(&engine->mashSolo, -1);
    storeFloat(&engine->mashSnap, 4);
    engine->soloNow = -1;
    atomic_store(&engine->rate, kSGSingRate);
    made &= (engine->stage = SGSingStageCreate()) != NULL;
    updateTarget(engine, 1, kSGSingRate);
    atomic_store(&engine->leadCap, UINT_MAX);
    atomic_store(&engine->alive, true);
    if (!made || !engine->toModel || !engine->fromModel || !engine->song || !engine->model || !engine->modelStem
        || pthread_create(&engine->worker, NULL, work, engine) != 0) {
        atomic_store(&engine->alive, false);
        engine->worker = NULL;
        SGSingEngineDestroy(engine);
        return NULL;
    }
    // Without it a seek waits for the model, as ever.
    if (pthread_create(&engine->recall, NULL, recall, engine) != 0) engine->recall = NULL;
    return engine;
}

void SGSingEngineDestroy(SGSingEngine *engine) {
    if (!engine) return;
    atomic_store(&engine->alive, false);
    if (engine->worker) {
        dispatch_semaphore_signal(engine->wake);
        pthread_join(engine->worker, NULL);
    }
    if (engine->recall) {
        dispatch_semaphore_signal(engine->recallWake);
        pthread_join(engine->recall, NULL);
    }
    engine->wake = nil;
    engine->recallWake = nil;
    SGSingMemoryFree(engine->memory);
    pthread_mutex_destroy(&engine->memoryLock);
    if (engine->separator) CFRelease(engine->separator);
    if (engine->aside) CFRelease(engine->aside);
    engine->error = nil;
    engine->toModel = engine->fromModel = nil;
    engine->song = engine->model = engine->modelStem = nil;
    free(engine->left);
    free(engine->right);
    for (int s = 0; s < kSGSingMostStems; s++) {
        engine->songStems[s] = nil;
        for (int c = 0; c < 2; c++) free(engine->stemRings[s][c]);
    }
    SGSingStageFree(engine->stage);
    free(engine);
}

void SGSingEngineSetAsideAhead(SGSingEngine *engine, double ahead) {
    storeFloat(&engine->asideAhead, (float)ahead);
}

void SGSingEngineSetAside(SGSingEngine *engine, void (^aside)(SGSingSeparator *separator)) {
    void *held = aside ? (void *)CFBridgingRetain([aside copy]) : NULL;
    os_unfair_lock_lock(&engine->lock);
    void *old = engine->aside;
    engine->aside = held;
    os_unfair_lock_unlock(&engine->lock);
    if (old) CFRelease(old);
}

void SGSingEngineSetSeparator(SGSingEngine *engine, SGSingSeparator *separator) {
    void *retained = separator ? (void *)CFBridgingRetain(separator) : NULL;
    os_unfair_lock_lock(&engine->lock);
    void *old = engine->separator;
    engine->separator = retained;
    os_unfair_lock_unlock(&engine->lock);
    atomic_store(&engine->hasSeparator, retained != NULL);
    if ((old != NULL) != (retained != NULL)) dispatch_semaphore_signal(engine->wake);
    // Released outside the lock; the worker holds its own reference while it runs one.
    if (old) CFRelease(old);
}

size_t SGSingEngineForget(SGSingEngine *engine, bool all) {
    pthread_mutex_lock(&engine->memoryLock);
    size_t before = SGSingMemoryBytes(engine->memory);
    if (all) SGSingMemoryClear(engine->memory);
    // What is held ahead is separated already in part: the new song's start, with a second more in case it was reported late.
    else SGSingMemoryKeepLast(engine->memory, (uint64_t)((SGSingEngineLead(engine) + 1) * atomic_load(&engine->rate)));
    size_t after = SGSingMemoryBytes(engine->memory);
    pthread_mutex_unlock(&engine->memoryLock);
    return before - after;
}

void SGSingEngineSetOn(SGSingEngine *engine, bool on) {
    bool was = atomic_exchange(&engine->on, on);
    if (on && !was) {
        atomic_store(&engine->freshBudget, true);
        atomic_store(&engine->gaveUp, false);
    }
    if (was != on) dispatch_semaphore_signal(engine->wake);
}

void SGSingEngineHoldBudget(SGSingEngine *engine, bool held) {
    atomic_store(&engine->budgetHeld, held);
}

bool SGSingEngineGaveUp(SGSingEngine *engine) {
    return atomic_load(&engine->gaveUp);
}

bool SGSingEngineOn(SGSingEngine *engine) {
    return atomic_load(&engine->on);
}

bool SGSingEngineSeparating(SGSingEngine *engine) {
    return engine && atomic_load(&engine->on) && !atomic_load(&engine->paused) && atomic_load(&engine->hasSeparator) && !atomic_load(&engine->gaveUp);
}

void SGSingEngineSetLevel(SGSingEngine *engine, float level) {
    storeFloat(&engine->levelBits, level);
}

void SGSingEngineSetInstruments(SGSingEngine *engine, float drums, float bass, float other) {
    float gains[kInstruments] = {drums, bass, other};
    for (int k = 0; k < kInstruments; k++) storeFloat(&engine->instrumentBits[k], isfinite(gains[k]) ? fminf(1, fmaxf(0, gains[k])) : 1);
}

SGSingStage *SGSingEngineStage(SGSingEngine *engine) {
    return engine->stage;
}

void SGSingEngineSetPaused(SGSingEngine *engine, bool paused) {
    if (atomic_exchange(&engine->paused, paused) != paused) dispatch_semaphore_signal(engine->wake);
}

void SGSingEngineSetHold(SGSingEngine *engine, bool hold) {
    atomic_store(&engine->hold, hold);
}

bool SGSingEngineHolds(SGSingEngine *engine) {
    return SGSingEngineSeparating(engine) && atomic_load(&engine->hold);
}

void SGSingEngineLanded(SGSingEngine *engine, double seconds) {
    double most = (double)kMostKept / kSGSingRate;
    atomic_store(&engine->landedFrames, (unsigned)(fmax(0, fmin(seconds, most)) * atomic_load(&engine->rate)));
    atomic_store(&engine->landed, true);
}

void SGSingEngineSetMash(SGSingEngine *engine, bool on) {
    if (on) {
        atomic_store(&engine->mashFrom, UINT64_MAX);
        atomic_store(&engine->mashGeneration, atomic_load(&engine->generation));
    }
    atomic_store(&engine->mash, on);
}

void SGSingEngineSetMashParts(SGSingEngine *engine, unsigned fromLoop) {
    atomic_store(&engine->mashWanted, fromLoop);
}

void SGSingEngineSetMashSnap(SGSingEngine *engine, double beats) {
    storeFloat(&engine->mashSnap, (float)beats);
}

void SGSingEngineSetGrid(SGSingEngine *engine, unsigned generation, double beat, double period) {
    atomic_store(&engine->gridBeat, beat);
    atomic_store(&engine->gridPeriod, period);
    atomic_store(&engine->gridGeneration, generation);
}

void SGSingEngineSetHeldSnap(SGSingEngine *engine, double beats, bool backAtOnce) {
    storeFloat(&engine->heldSnap, (float)beats);
    atomic_store(&engine->backAtOnce, backAtOnce);
}

void SGSingEngineSetPartsNeeded(SGSingEngine *engine, bool needed) {
    atomic_store(&engine->partsNeeded, needed);
}

bool SGSingEngineTellsParts(SGSingEngine *engine) {
    return atomic_load(&engine->tellsParts);
}

void SGSingEngineSetMashLead(SGSingEngine *engine, double seconds) {
    double most = (double)(kRing - kMostWindow) / kSGSingRate - 4;
    atomic_store(&engine->mashLead, (unsigned)(fmax(0, fmin(seconds * SGSingEngineRate(engine) / kSGSingRate, most)) * kSGSingRate));
}

void SGSingEngineSetMashFade(SGSingEngine *engine, int part, double seconds) {
    storeFloat(&engine->mashFades[part], (float)seconds);
}

float SGSingEngineMashShare(SGSingEngine *engine, int part) {
    return loadFloat(&engine->mashShares[part]);
}

void SGSingEngineSetMashOff(SGSingEngine *engine, unsigned parts) {
    atomic_store(&engine->mashOff, parts);
}

void SGSingEngineSetGlide(SGSingEngine *engine, double from, double seconds) {
    storeFloat(&engine->glideFrom, atomic_load(&engine->glides) ? (float)from : 1);
    storeFloat(&engine->glideSeconds, (float)seconds);
}

void SGSingEngineSetGlides(SGSingEngine *engine, bool glides) {
    atomic_store(&engine->glides, glides);
    if (!glides) storeFloat(&engine->glideFrom, 1);
}

bool SGSingEngineGlides(SGSingEngine *engine) { return atomic_load(&engine->glides); }
float SGSingEnginePace(SGSingEngine *engine) { return atomic_load(&engine->glides) ? loadFloat(&engine->paceBits) : 1; }

double SGSingEngineLoopPlace(SGSingEngine *engine) {
    return loadFloat(&engine->loopPlace);
}

bool SGSingEngineLoopOver(SGSingEngine *engine) {
    return atomic_load(&engine->loopOver);
}

void SGSingEngineSetTailJoins(SGSingEngine *engine, double joins) {
    storeFloat(&engine->tailJoins, (float)joins);
}

void SGSingEngineKeepTail(SGSingEngine *engine, bool keeps) {
    atomic_store(&engine->tailKeeps, keeps);
}

void SGSingEngineArmTail(SGSingEngine *engine, double joins) {
    storeFloat(&engine->tailJoins, (float)joins);
    // Where it will begin, for who asks before it does.
    const SGSingBase *base = atomic_load(&engine->baseWanted);
    if (base && base->frames) storeFloat(&engine->loopPlace, (float)fmax(0, ((double)atomic_load(&engine->played) - base->beat) / base->frames));
    atomic_store(&engine->loopOver, false);
    atomic_store(&engine->stepCount, 0);
    atomic_store(&engine->tailArmed, true);
}

void SGSingEngineLoopSings(SGSingEngine *engine) {
    atomic_store(&engine->loopMute, false);
}

SGSingTailState SGSingEngineTail(SGSingEngine *engine) {
    return (SGSingTailState)atomic_load(&engine->tailSays);
}

unsigned SGSingEngineLandedIn(SGSingEngine *engine) {
    return atomic_load(&engine->landedIn);
}

void SGSingEngineSetSteps(SGSingEngine *engine, const SGSingBase *const *steps, unsigned count) {
    for (unsigned i = 0; i < count && i < kSGSingMostSteps; i++) atomic_store(&engine->steps[i], steps[i]);
    if (count) atomic_store(&engine->baseWanted, steps[count - 1]);
    atomic_store_explicit(&engine->stepCount, count, memory_order_release);
}

unsigned SGSingEngineMashNow(SGSingEngine *engine) {
    return atomic_load(&engine->mashNow) & ((1u << kSGSingMashParts) - 1);
}

void SGSingEngineSetMashSolo(SGSingEngine *engine, int parts) {
    atomic_store(&engine->mashSolo, parts);
}

void SGSingEngineMashFrom(SGSingEngine *engine, uint64_t position) {
    atomic_store(&engine->mashFrom, position);
}

void SGSingEngineSetBase(SGSingEngine *engine, const SGSingBase *base) {
    if (base && (base->repeats || base->baked)) atomic_store(&engine->loopOver, false), atomic_store(&engine->loopMute, false);
    atomic_store(&engine->baseWanted, base);
}

bool SGSingEngineUsesBase(SGSingEngine *engine, const SGSingBase *base) {
    if (atomic_load(&engine->baseWanted) == base || atomic_load(&engine->basePlays) == base || atomic_load(&engine->goesPlays) == base) return true;
    for (unsigned i = 0; i < atomic_load(&engine->stepCount); i++) {
        if (atomic_load(&engine->steps[i]) == base) return true;
    }
    return false;
}

SGSingEnginePlace SGSingEngineWhere(SGSingEngine *engine) {
    for (;;) {
        SGSingEnginePlace place = {.generation = atomic_load(&engine->generation)};
        place.base = atomic_load(&engine->base);
        place.played = atomic_load(&engine->played);
        place.ready = atomic_load_explicit(&engine->ready, memory_order_acquire);
        place.written = atomic_load_explicit(&engine->written, memory_order_acquire);
        if (atomic_load(&engine->generation) == place.generation) return place;
    }
}

bool SGSingEngineCopy(SGSingEngine *engine, unsigned generation, uint64_t from, uint64_t frames, float *const song[2], float *const stems[][2], int count) {
    SGSingEnginePlace place = SGSingEngineWhere(engine);
    if (place.generation != generation || from < place.base || from + frames > place.ready) return false;
    for (int c = 0; c < 2; c++) {
        readRing(c ? engine->right : engine->left, from, frames, song[c]);
        for (int s = 0; s < count; s++) readRing(engine->stemRings[s][c], from, frames, stems[s][c]);
    }
    // Still there after the copy: neither flushed nor written over meanwhile.
    place = SGSingEngineWhere(engine);
    return place.generation == generation && place.written + kSGSingRate / 2 < from + kRing;
}

void SGSingEngineSetLeadCap(SGSingEngine *engine, double seconds) {
    double rate = atomic_load(&engine->rate);
    atomic_store(&engine->leadCap, seconds < (double)kRing / rate ? (unsigned)fmax(0, seconds * rate) : UINT_MAX);
}

void SGSingEngineSetBreak(SGSingEngine *engine, double from, double to) {
    double rate = atomic_load(&engine->rate);
    os_unfair_lock_lock(&engine->lock);
    // The generation before the place in it: a flush between the two leaves the break the old rings', which are gone.
    engine->rest.generation = atomic_load(&engine->generation);
    uint64_t played = atomic_load(&engine->played);
    bool any = to > from && to > 0 && !atomic_load(&engine->flushAsked);
    engine->rest.from = any ? played + (uint64_t)(fmax(0, from) * rate) : 0;
    engine->rest.to = any ? played + (uint64_t)(to * rate) : 0;
    os_unfair_lock_unlock(&engine->lock);
}

bool SGSingEngineTakesRate(double rate) {
    return rate == kSGSingRate || rate == kSGSingEngineRate48;
}

void SGSingEngineSetRate(SGSingEngine *engine, double rate) {
    if (!SGSingEngineTakesRate(rate)) return;
    // The sound held is the old rate's: dropped, and the render takes the new one up as it starts over.
    unsigned old = atomic_exchange(&engine->rate, (unsigned)rate);
    if (old == (unsigned)rate) return;
    // The lead's target and cap are frames of the old rate: the same seconds in the new one.
    atomic_store(&engine->targetLead, (unsigned)((uint64_t)atomic_load(&engine->targetLead) * (unsigned)rate / old));
    unsigned cap = atomic_load(&engine->leadCap);
    if (cap != UINT_MAX) atomic_store(&engine->leadCap, (unsigned)((uint64_t)cap * (unsigned)rate / old));
    SGSingEngineForget(engine, true);
    SGSingEngineFlush(engine);
}

double SGSingEngineRate(SGSingEngine *engine) {
    return atomic_load(&engine->rate);
}

void SGSingEngineFlush(SGSingEngine *engine) {
    atomic_store(&engine->flushAsked, true);
}

// The frames a flush asked for and not yet done will drop: the render may not run before it is read (Spotify paused).
static uint64_t pendingDrop(SGSingEngine *engine) {
    if (!atomic_load_explicit(&engine->flushAsked, memory_order_acquire)) return 0;
    uint64_t played = atomic_load_explicit(&engine->played, memory_order_acquire);
    uint64_t written = atomic_load_explicit(&engine->written, memory_order_acquire);
    return written > played ? written - played : 0;
}

double SGSingEngineLead(SGSingEngine *engine) {
    if (!engine || atomic_load_explicit(&engine->flushAsked, memory_order_acquire)) return 0;
    uint64_t played = atomic_load_explicit(&engine->played, memory_order_acquire);
    uint64_t written = atomic_load_explicit(&engine->written, memory_order_acquire);
    return written > played ? (double)(written - played) / atomic_load(&engine->rate) : 0;
}

double SGSingEngineLeadAt(SGSingEngine *engine, CFAbsoluteTime when) {
    if (!engine) return 0;
    os_unfair_lock_lock(&engine->lock);
    int64_t ahead = 0;
    bool known = false;
    for (unsigned i = 0; i < kAsked && !known; i++) {
        if (engine->asked[i].when == when) ahead = engine->asked[i].ahead, known = true;
    }
    if (!known) {
        // What the clock had counted past what played at `when`: the last entry made by then, none before the first;
        // kept for the next time the same report is read.
        // ponytail: a `when` first asked about more than kHistory changes on reads the oldest kept; Sing.x reads the
        // player's state twice a second while on. The render would have to make kHistory entries while this reads
        // for one to tear.
        uint64_t n = atomic_load_explicit(&engine->historyCount, memory_order_acquire);
        for (uint64_t k = n; k > 0 && n - k < kHistory; k--) {
            __typeof__(engine->history[0]) *entry = &engine->history[(k - 1) % kHistory];
            ahead = atomic_load_explicit(&entry->ahead, memory_order_relaxed);
            if (atomic_load_explicit(&entry->at, memory_order_relaxed) <= when) break;
            if (k == 1) ahead = 0;
        }
        engine->asked[engine->askedNext++ % kAsked] = (__typeof__(engine->asked[0])){when, ahead};
    }
    os_unfair_lock_unlock(&engine->lock);
    // Less what was dropped since, which what plays skipped, a flush asked for with it; and what it was held for since.
    double dropped = (double)atomic_load_explicit(&engine->dropped, memory_order_relaxed) + (double)pendingDrop(engine);
    return ((double)ahead - dropped + (double)(int64_t)atomic_load_explicit(&engine->stalled, memory_order_relaxed)) / atomic_load(&engine->rate);
}

SGSingEngineStats SGSingEngineReadStats(SGSingEngine *engine) {
    uint64_t played = atomic_load(&engine->played), ready = atomic_load(&engine->ready);
    double rate = atomic_load(&engine->rate);
    return (SGSingEngineStats){
        .lead = SGSingEngineLead(engine),
        .targetLead = atomic_load(&engine->targetLead) / rate,
        .ready = ((double)ready - (double)played) / rate,
        .averageMS = atomic_load(&engine->averageMicroseconds) / 1000.0,
        .windows = atomic_load(&engine->windows),
        .rested = atomic_load(&engine->rested),
        .failures = atomic_load(&engine->failures),
        .dryFrames = atomic_load(&engine->dryFrames),
        .dropped = atomic_load(&engine->dropped) / rate,
        .aheadStops = atomic_load(&engine->aheadStops),
        .written = atomic_load(&engine->written),
        .played = played,
        .mixing = atomic_load(&engine->mixing),
        .budgetSpent = atomic_load(&engine->spent) / rate,
        .recalled = atomic_load(&engine->recalled) / rate,
        .budgetHeld = atomic_load(&engine->budgetHeld),
    };
}

NSString *SGSingEngineError(SGSingEngine *engine) {
    os_unfair_lock_lock(&engine->lock);
    NSString *error = engine->error;
    os_unfair_lock_unlock(&engine->lock);
    return error;
}

void SGSingEngineReadLevels(SGSingEngine *engine, float *vocals, float *rest, int count) {
    uint64_t now = atomic_load_explicit(&engine->played, memory_order_relaxed) / kLevelBlock;
    for (int k = 0; k < count; k++) {
        uint64_t block = now + k + 1 - (uint64_t)count;
        __typeof__(engine->levels[0]) *slot = &engine->levels[block % kLevelSlots];
        bool known = now + 1 >= (uint64_t)count - k && atomic_load_explicit(&slot->block, memory_order_acquire) == block + 1;
        vocals[k] = known ? loadFloat(&slot->vocals) : 0;
        float power = 0;
        for (int s = 0; known && s < kInstruments; s++) {
            float level = loadFloat(&slot->instruments[s]) * loadFloat(&engine->instrumentBits[s]);
            power += level * level;
        }
        rest[k] = sqrtf(power);
    }
}

BOOL SGSingEngineReadParts(SGSingEngine *engine, float parts[4]) {
    uint64_t block = atomic_load_explicit(&engine->played, memory_order_relaxed) / kLevelBlock;
    __typeof__(engine->levels[0]) *slot = &engine->levels[block % kLevelSlots];
    if (atomic_load_explicit(&slot->block, memory_order_acquire) != block + 1) return NO;
    parts[0] = loadFloat(&slot->vocals);
    for (int s = 0; s < kInstruments; s++) parts[1 + s] = loadFloat(&slot->instruments[s]) * loadFloat(&engine->instrumentBits[s]);
    return YES;
}
