// The mashup (Sing.h), a beta: eight bars of the song that plays are kept in parts, and every song after it is heard with
// some of its own parts and the others out of them, at its own tempo and near their key: to begin with, its vocals alone over
// all the rest. With the Instruments model the parts are four, else two, the vocals and the rest.
//
//     1. Gathering. What the engine separates is taken as it comes in, and its beat is heard (SGSingBeat.h). Eight bars
//        from the first beat of one are the base; then Spotify is asked for the next song.
//     2. On. Each song's beat is heard in its first four seconds without the vocals, which tell the beat worst, separated
//        ahead while what plays waits. The base is stretched to it and shifted by up to three semitones, and goes round under
//        the vocals. The beat is heard again every few seconds and the base slid to it; once, ten seconds in, the tempo is
//        asked afresh, and the base made anew if it was wrong.
//
// Everything is in memory and gone with the mashup; nothing is saved.
//
// Threading: the public functions and `changed` on main; the rest on a serial queue of its own, on a timer while it is on.
#import "Core/SGCore.h"
#import "SGSingBeat.h"
#import "SGSingEngine.h"
#import "SGSingMashup.h"

static const double kEvery = 0.1;
static const double kMostGathered = 31, kFirstHeard = 10;   // seconds of the first song kept, and before its beat is first heard
static const int kBeats = 32;                               // eight bars
static const double kHeardIn = 4.2, kHeardAgain = 3, kHeardOver = 12, kHeardAfresh = 10;   // seconds of a song: for its first beat, between looks, over, and for the second
static const double kGivesUp = 40;                          // seconds with nothing separated

NSNotificationName const SGSingMashupDidChangeNotification = @"SGSingMashupDidChange";

// Main thread's.
static SGSingMashupState sg_state;
static double sg_progress;
static void (^sg_ready)(void);
static BOOL sg_failed, sg_fourParts;
static unsigned sg_parts;            // from the base, a bit each
static SGSingEngine *sg_mixes;
static NSUInteger sg_run;            // counts the starts and stops: what an earlier one still says is dropped

// The queue's.
static dispatch_queue_t sg_queue;
static dispatch_source_t sg_timer;
static NSUInteger sg_running;        // the start it runs for
static SGSingEngine *sg_engine;
static double sg_rate;
// The first song: its parts, both channels of each, and the instruments together in mono, `gathered` frames up to the position `taken`.
static BOOL sg_apart;
static int16_t *sg_kept[kSGSingMashParts][2];
static float *sg_keptMono;
static uint64_t sg_gathered, sg_taken, sg_needed;
static unsigned sg_generation;
static CFAbsoluteTime sg_moved;
static BOOL sg_on;
// The base as it was played, and what it is at another song's tempo.
static int16_t *sg_loop[kSGSingMashParts][2];
static float *sg_loopMono;
static uint64_t sg_loopFrames;
static SGSingPulse sg_loopPulse;
static double sg_loopLoud;
static SGSingBase *sg_base;
static NSMutableArray<NSDictionary *> *sg_old;   // bases let go of: freed once the engine has
// The song being sung, from the position `start` on: its instruments in mono from `from`, `heard` frames of it; `based` once it has its base.
static struct { unsigned generation; BOOL begun, based, afresh; uint64_t start, from, heard, looked; int misses; } sg_song;
static float *sg_mono;

static double loudness(const float *values, uint64_t count) {
    double sum = 0;
    for (uint64_t i = 0; i < count; i++) sum += values[i] * values[i];
    return count ? sqrt(sum / count) : 0;
}

static void say(SGSingMashupState state, double progress, BOOL failed) {
    NSUInteger run = sg_running;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (run != sg_run || sg_state == SGSingMashupOff) return;
        BOOL began = state == SGSingMashupOn && sg_state != SGSingMashupOn;
        sg_state = state;
        sg_progress = progress;
        sg_failed = failed;
        [NSNotificationCenter.defaultCenter postNotificationName:SGSingMashupDidChangeNotification object:nil];
        if (began && sg_ready) sg_ready();
    });
}

#pragma mark - the bases

static void freeBase(SGSingBase *base, BOOL loop) {
    for (int p = 0; p < kSGSingMashParts && loop; p++) free(base->loop[p][0]), free(base->loop[p][1]);
    free(base);
}

// Those the render has let go of for a second. All of them share a loop with the one after, unless `loop` says it goes too.
static void sweep(BOOL all) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    for (NSDictionary *old in sg_old.copy) {
        SGSingBase *base = [old[@"base"] pointerValue];
        if ((!all && now - [old[@"at"] doubleValue] < 1) || SGSingEngineUsesBase(sg_engine, base)) continue;
        freeBase(base, [old[@"loop"] boolValue]);
        [sg_old removeObject:old];
    }
}

static void playBase(SGSingBase *base) {
    SGSingBase *old = sg_base;
    sg_base = base;
    SGSingEngineSetBase(sg_engine, base);
    if (!old) return;
    if (!sg_old) sg_old = [NSMutableArray array];
    [sg_old addObject:@{@"base": [NSValue valueWithPointer:old], @"at": @(CFAbsoluteTimeGetCurrent()), @"loop": @(!base || base->loop[kSGSingMashRest][0] != old->loop[kSGSingMashRest][0])}];
}

#pragma mark - the first song

// Whether the model tells this part apart.
static BOOL has(int part) {
    return sg_apart || part == kSGSingMashVocals || part == kSGSingMashRest;
}

static BOOL makeParts(int16_t *parts[kSGSingMashParts][2], uint64_t frames) {
    BOOL made = YES;
    for (int p = 0; p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2; c++) parts[p][c] = has(p) ? malloc((size_t)frames * sizeof(int16_t)) : NULL, made = made && (!has(p) || parts[p][c]);
    }
    return made;
}

static void freeParts(int16_t *parts[kSGSingMashParts][2]) {
    for (int p = 0; p < kSGSingMashParts; p++) for (int c = 0; c < 2; c++) free(parts[p][c]), parts[p][c] = NULL;
}

static int16_t packed(float value) {
    return (int16_t)(fmaxf(-1.99f, fminf(value, 1.99f)) * kSGSingLoopScale);
}

static BOOL gather(SGSingEnginePlace at) {
    if (at.generation != sg_generation || at.played > sg_taken + (uint64_t)sg_rate) {
        // A seek, a skip or a gap: eight bars in a row are asked for, so it starts over.
        sg_generation = at.generation;
        sg_gathered = 0;
        sg_needed = 0;
        sg_taken = MAX(at.base, MIN(at.played, at.ready));
    }
    uint64_t most = (uint64_t)(kMostGathered * sg_rate);
    static float room[8][8192];
    int stems = sg_apart ? 3 : 1;
    while (at.ready > sg_taken && sg_gathered < most) {
        uint64_t count = MIN(MIN(at.ready - sg_taken, 8192), most - sg_gathered);
        float *song[2] = {room[0], room[1]}, *parts[3][2] = {{room[2], room[3]}, {room[4], room[5]}, {room[6], room[7]}};
        if (!SGSingEngineCopy(sg_engine, sg_generation, sg_taken, count, song, parts, stems)) {
            sg_generation = UINT_MAX;
            return NO;
        }
        for (uint64_t i = 0; i < count; i++) {
            float mono = 0;
            for (int c = 0; c < 2; c++) {
                float rest = song[c][i];
                mono += (rest - parts[0][c][i]) / 2;
                for (int p = 0; p < stems; p++) {
                    rest -= parts[p][c][i];
                    sg_kept[p][c][sg_gathered + i] = packed(parts[p][c][i]);
                }
                sg_kept[kSGSingMashRest][c][sg_gathered + i] = packed(rest);
            }
            sg_keptMono[sg_gathered + i] = mono;
        }
        sg_gathered += count;
        sg_taken += count;
        sg_moved = CFAbsoluteTimeGetCurrent();
    }
    if (!sg_needed && sg_gathered >= kFirstHeard * sg_rate) {
        SGSingPulse pulse;
        BOOL heard = SGSingHearPulse(sg_keptMono, sg_gathered, sg_rate, 0, &pulse);
        sg_needed = heard ? MIN(most, (uint64_t)(pulse.period * (kBeats + 5))) : most;
    }
    say(SGSingMashupGathering, sg_gathered / (double)(sg_needed ?: (uint64_t)(20 * sg_rate)), NO);
    return sg_needed && sg_gathered >= sg_needed;
}

static BOOL makeLoop(void) {
    SGSingPulse pulse;
    if (!SGSingHearPulse(sg_keptMono, sg_gathered, sg_rate, 0, &pulse)) return NO;
    int beats = kBeats;
    while (beats > 4 && pulse.beat + beats * pulse.period > sg_gathered) beats /= 2;
    uint64_t from = (uint64_t)llround(pulse.beat), frames = (uint64_t)llround(beats * pulse.period);
    if (from + frames > sg_gathered) return NO;
    // The end goes over into what came before the beginning, where there is some, so it goes round without a click.
    uint64_t seam = MIN(from, (uint64_t)(sg_rate * 0.01));
    if (!makeParts(sg_loop, frames) || !(sg_loopMono = malloc(frames * sizeof(float)))) return NO;
    memcpy(sg_loopMono, sg_keptMono + from, frames * sizeof(float));
    for (int p = 0; p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2 && has(p); c++) {
            memcpy(sg_loop[p][c], sg_kept[p][c] + from, frames * sizeof(int16_t));
            for (uint64_t i = 0; i < seam; i++) {
                float in = (float)i / seam;
                int16_t *to = &sg_loop[p][c][frames - seam + i];
                *to = (int16_t)(*to * (1 - in) + sg_kept[p][c][from - seam + i] * in);
            }
        }
    }
    sg_loopFrames = frames;
    sg_loopPulse = pulse;
    sg_loopLoud = loudness(sg_keptMono + from, frames);
    freeParts(sg_kept);   // the loop has what is used of it
    SGLog(@"mashup: the base is %d beats at %.1f a minute (%.0f%% sure), %.1f s", beats, 60 * sg_rate / pulse.period, pulse.sure * 100, frames / sg_rate);
    return YES;
}

#pragma mark - the songs after it

static void begin(unsigned generation, uint64_t from) {
    memset(&sg_song, 0, sizeof sg_song);
    sg_song.generation = generation;
    sg_song.begun = YES;
    sg_song.start = sg_song.from = from;
}

static void firstBase(SGSingPulse pulse) {
    double own = SGSingFoldPeriod(sg_loopPulse.period, pulse.period), beats = round(sg_loopFrames / own);
    uint64_t frames = (uint64_t)llround(beats * pulse.period);
    int shift = SGSingKeyShift(sg_loopPulse.notes, pulse.notes);
    SGSingBase *base = calloc(1, sizeof *base);
    if (!base || !makeParts(base->loop, frames)) {
        if (base) freeBase(base, YES);
        return;
    }
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    const int16_t *from[2 * kSGSingMashParts];
    int16_t *to[2 * kSGSingMashParts];
    int channels = 0;
    for (int p = 0; p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2 && has(p); c++) from[channels] = sg_loop[p][c], to[channels++] = base->loop[p][c];
    }
    if (!SGSingStretchLoop(sg_loopMono, from, channels, sg_loopFrames, to, frames, shift, sg_rate)) {
        freeBase(base, YES);
        return;
    }
    base->frames = frames;
    base->beats = beats;
    base->period = pulse.period;
    base->beat = (double)sg_song.from + pulse.beat;
    base->from = sg_song.start;
    base->generation = sg_song.generation;
    double loud = loudness(sg_mono, sg_song.heard);
    base->gain = (float)fmax(0.5, fmin(sg_loopLoud > 0 ? loud / sg_loopLoud : 1, 1.6)) * 0.9f;
    playBase(base);
    sg_song.based = YES;
    SGLog(@"mashup: this song has %.1f beats a minute (%.0f%% sure); the base goes to it from %.1f, %+d semitones, in %.0f ms",
          60 * sg_rate / pulse.period, pulse.sure * 100, 60 * sg_rate / own, shift, (CFAbsoluteTimeGetCurrent() - began) * 1000);
}

// The beat heard again: the base goes half the way to it each time, and one far off is taken for a mistake until it comes
// three times in a row.
static void settle(SGSingPulse pulse, uint64_t from) {
    double beat = (double)from + pulse.beat, away = (beat - sg_base->beat) / sg_base->period, off = away - round(away);
    if (fabs(off) > 0.2) {
        if (++sg_song.misses < 3) return;
        SGLog(@"mashup: the beat is %.2f of one off, taken up", off);
    }
    sg_song.misses = 0;
    SGSingBase *base = malloc(sizeof *base);
    if (!base) return;
    *base = *sg_base;
    base->period = (sg_base->period + pulse.period) / 2;
    // The same beat of the loop as before, counted from the place just heard, so what little the tempo was off by is not
    // multiplied by the whole song.
    double here = sg_base->beat + round(away) * sg_base->period + off * sg_base->period * (fabs(off) > 0.2 ? 1 : 0.5);
    base->beat = here - fmod(round(away), base->beats) * base->period;
    playBase(base);
}

static void follow(SGSingEnginePlace at) {
    if (at.generation != sg_song.generation) {
        begin(at.generation, at.base);
        playBase(NULL);
    }
    if (!sg_song.begun) return;
    uint64_t most = (uint64_t)(kHeardOver * sg_rate);
    static float room[4][8192];
    while (at.ready > sg_song.from + sg_song.heard) {
        uint64_t next = sg_song.from + sg_song.heard, count = MIN(at.ready - next, 8192);
        float *song[2] = {room[0], room[1]}, *vocals[1][2] = {{room[2], room[3]}};
        if (!SGSingEngineCopy(sg_engine, at.generation, next, count, song, vocals, 1)) {
            // Behind the rings: it hears on from what plays.
            if (SGSingEngineWhere(sg_engine).generation == at.generation) sg_song.from = at.played, sg_song.heard = 0, sg_song.looked = 0;
            return;
        }
        if (sg_song.heard + count > most) {
            // The oldest goes, by a second at a time.
            uint64_t gone = MIN(sg_song.heard, (uint64_t)sg_rate);
            memmove(sg_mono, sg_mono + gone, (sg_song.heard - gone) * sizeof(float));
            sg_song.from += gone;
            sg_song.heard -= gone;
        }
        for (uint64_t i = 0; i < count; i++) sg_mono[sg_song.heard + i] = (room[0][i] - room[2][i] + room[1][i] - room[3][i]) / 2;
        sg_song.heard += count;
        sg_song.looked += count;
    }
    BOOL first = !sg_song.based || !sg_base;
    if (sg_song.heard < kHeardIn * sg_rate || (!first && sg_song.looked < kHeardAgain * sg_rate)) return;
    SGSingPulse pulse;
    sg_song.looked = 0;
    if (!first && !sg_song.afresh && sg_song.heard >= kHeardAfresh * sg_rate) {
        sg_song.afresh = YES;
        if (!SGSingHearPulse(sg_mono, sg_song.heard, sg_rate, 0, &pulse)) return;
        if (fabs(log2(SGSingFoldPeriod(pulse.period, sg_base->period) / sg_base->period)) > 0.02) firstBase(pulse);
        else sg_song.looked = (uint64_t)(kHeardAgain * sg_rate);   // right: slid to at the next tick
        return;
    }
    if (!SGSingHearPulse(sg_mono, sg_song.heard, sg_rate, first ? 0 : sg_base->period, &pulse)) return;
    if (first) firstBase(pulse);
    else settle(pulse, sg_song.from);
}

#pragma mark - on and off

static void tick(void) {
    if (!sg_engine) return;
    sweep(NO);
    SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
    if (SGSingEngineRate(sg_engine) != sg_rate) {
        // Another output at another rate: all that was kept is the old one's.
        say(sg_on ? SGSingMashupOn : SGSingMashupGathering, 0, YES);
        return;
    }
    if (sg_on) {
        follow(at);
        return;
    }
    if (gather(at)) {
        if (makeLoop()) {
            sg_on = YES;
            sg_generation = at.generation;
            sg_song.generation = at.generation;
            SGSingEngineSetMash(sg_engine, true);
            say(SGSingMashupOn, 1, NO);
        } else {
            freeParts(sg_loop);
            free(sg_loopMono);
            sg_loopMono = NULL;
            sg_generation = UINT_MAX;   // nothing to hear a beat in: it tries further on
        }
    } else if (CFAbsoluteTimeGetCurrent() - sg_moved > kGivesUp) {
        say(SGSingMashupGathering, 0, YES);
    }
}

static void letGo(void) {
    if (sg_timer) dispatch_source_cancel(sg_timer);
    sg_timer = nil;
    if (sg_engine) {
        SGSingEngineSetMash(sg_engine, false);
        playBase(NULL);
    }
    freeParts(sg_kept);
    freeParts(sg_loop);
    free(sg_keptMono);
    free(sg_loopMono);
    sg_keptMono = sg_loopMono = NULL;
    free(sg_mono);
    sg_mono = NULL;
    sg_on = NO;
    sg_gathered = sg_needed = 0;
    memset(&sg_song, 0, sizeof sg_song);
}

void SGSingMashupStart(SGSingEngine *engine, void (^ready)(void)) {
    if (sg_state != SGSingMashupOff || !engine) return;
    if (!sg_queue) sg_queue = dispatch_queue_create("spotifyglass.mashup", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    sg_state = SGSingMashupGathering;
    sg_progress = 0;
    sg_failed = NO;
    sg_ready = [ready copy];
    BOOL apart = SGStagePartsApart();
    sg_fourParts = apart;
    sg_mixes = engine;
    sg_parts = 1 << kSGSingMashDrums | 1 << kSGSingMashBass | 1 << kSGSingMashRest;
    SGSingEngineSetMashParts(engine, sg_parts);
    SGSingEngineSetMashSolo(engine, -1);
    NSUInteger run = ++sg_run;
    dispatch_async(sg_queue, ^{
        letGo();
        sg_running = run;
        sg_engine = engine;
        sg_rate = SGSingEngineRate(engine);
        sg_generation = UINT_MAX;
        sg_moved = CFAbsoluteTimeGetCurrent();
        BOOL made = (sg_mono = malloc((size_t)((kHeardOver + 1) * sg_rate) * sizeof(float))) != NULL;
        sg_apart = apart;
        made = (sg_keptMono = malloc((size_t)((kMostGathered + 1) * sg_rate) * sizeof(float))) != NULL && made;
        made = makeParts(sg_kept, (uint64_t)((kMostGathered + 1) * sg_rate)) && made;
        if (!made) {
            say(SGSingMashupGathering, 0, YES);
            return;
        }
        sg_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, sg_queue);
        dispatch_source_set_timer(sg_timer, DISPATCH_TIME_NOW, (uint64_t)(kEvery * NSEC_PER_SEC), (uint64_t)(kEvery / 5 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(sg_timer, ^{ tick(); });
        dispatch_resume(sg_timer);
    });
    [NSNotificationCenter.defaultCenter postNotificationName:SGSingMashupDidChangeNotification object:nil];
}

void SGSingMashupStop(void) {
    if (sg_state == SGSingMashupOff) return;
    sg_state = SGSingMashupOff;
    sg_ready = nil;
    sg_run++;
    dispatch_async(sg_queue, ^{
        letGo();
        // The last base goes once the render has faded it out; while Spotify is paused, with the next start.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), sg_queue, ^{ if (sg_engine) sweep(NO); });
    });
    [NSNotificationCenter.defaultCenter postNotificationName:SGSingMashupDidChangeNotification object:nil];
}

void SGSingMashupSongBegan(uint64_t position) {
    if (sg_state != SGSingMashupOn) return;
    dispatch_async(sg_queue, ^{
        if (!sg_on || !sg_engine) return;
        SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
        // A skip's or a seek's new sound is begun already; this is a song that follows on from the last without a break.
        if (at.generation != sg_generation && at.generation != sg_song.generation) return;
        if (sg_song.begun && position < sg_song.start + (uint64_t)(3 * sg_rate)) return;
        begin(at.generation, MAX(position, at.base));
        if (at.generation == sg_generation) SGSingEngineMashFrom(sg_engine, sg_song.start);
        SGLog(@"mashup: the next song begins %.1f s ahead of what plays", ((double)sg_song.start - (double)at.played) / sg_rate);
    });
}

SGSingMashupState SGSingMashupNow(void) { return sg_state; }
double SGSingMashupProgress(void) { return fmin(1, sg_progress); }
BOOL SGSingMashupFailed(void) { return sg_failed; }

#pragma mark - the parts

BOOL SGSingMashupHasPart(SGSingMixPart part) { return sg_fourParts || part == SGSingMixVocals || part == SGSingMixMelody; }
BOOL SGSingMashupFromBase(SGSingMixPart part) { return sg_parts >> part & 1; }

BOOL SGSingMashupSettled(SGSingMixPart part) {
    return !sg_mixes || sg_state != SGSingMashupOn || (SGSingEngineMashNow(sg_mixes) >> part & 1) == (sg_parts >> part & 1);
}

void SGSingMashupSetFromBase(SGSingMixPart part, BOOL fromBase) {
    if (!sg_mixes || !SGSingMashupHasPart(part)) return;
    sg_parts = fromBase ? sg_parts | 1u << part : sg_parts & ~(1u << part);
    // The drums and the bass a model does not tell apart are in the melody, and go where it goes.
    if (!sg_fourParts && part == SGSingMixMelody) {
        unsigned rest = 1 << kSGSingMashDrums | 1 << kSGSingMashBass;
        sg_parts = fromBase ? sg_parts | rest : sg_parts & ~rest;
    }
    SGSingEngineSetMashParts(sg_mixes, sg_parts);
}

void SGSingMashupSolo(NSInteger part) {
    if (sg_mixes) SGSingEngineSetMashSolo(sg_mixes, (int)part);
}
