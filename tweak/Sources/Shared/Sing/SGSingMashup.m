// The mashup (Sing.h), a beta: eight bars of the song that plays are kept without their vocals, and every song after it is
// heard as its vocals alone over them, at its own tempo and near its own key.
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
static BOOL sg_failed;
static NSUInteger sg_run;            // counts the starts and stops: what an earlier one still says is dropped

// The queue's.
static dispatch_queue_t sg_queue;
static dispatch_source_t sg_timer;
static NSUInteger sg_running;        // the start it runs for
static SGSingEngine *sg_engine;
static double sg_rate;
// The first song: its instruments, both channels and mono, `gathered` frames up to the position `taken`.
static float *sg_kept[3];
static uint64_t sg_gathered, sg_taken, sg_needed;
static unsigned sg_generation;
static CFAbsoluteTime sg_moved;
static BOOL sg_on;
// The base as it was played, and what it is at another song's tempo.
static float *sg_loop[2];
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
    for (int c = 0; c < 2 && loop; c++) free(base->loop[c]);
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
    [sg_old addObject:@{@"base": [NSValue valueWithPointer:old], @"at": @(CFAbsoluteTimeGetCurrent()), @"loop": @(!base || base->loop[0] != old->loop[0])}];
}

#pragma mark - the first song

static BOOL gather(SGSingEnginePlace at) {
    if (at.generation != sg_generation || at.played > sg_taken + (uint64_t)sg_rate) {
        // A seek, a skip or a gap: eight bars in a row are asked for, so it starts over.
        sg_generation = at.generation;
        sg_gathered = 0;
        sg_needed = 0;
        sg_taken = MAX(at.base, MIN(at.played, at.ready));
    }
    uint64_t most = (uint64_t)(kMostGathered * sg_rate);
    static float room[4][8192];
    while (at.ready > sg_taken && sg_gathered < most) {
        uint64_t count = MIN(MIN(at.ready - sg_taken, 8192), most - sg_gathered);
        float *song[2] = {room[0], room[1]}, *vocals[2] = {room[2], room[3]};
        if (!SGSingEngineCopy(sg_engine, sg_generation, sg_taken, count, song, vocals)) {
            sg_generation = UINT_MAX;
            return NO;
        }
        for (uint64_t i = 0; i < count; i++) {
            float left = song[0][i] - vocals[0][i], right = song[1][i] - vocals[1][i];
            sg_kept[0][sg_gathered + i] = left;
            sg_kept[1][sg_gathered + i] = right;
            sg_kept[2][sg_gathered + i] = (left + right) / 2;
        }
        sg_gathered += count;
        sg_taken += count;
        sg_moved = CFAbsoluteTimeGetCurrent();
    }
    if (!sg_needed && sg_gathered >= kFirstHeard * sg_rate) {
        SGSingPulse pulse;
        BOOL heard = SGSingHearPulse(sg_kept[2], sg_gathered, sg_rate, 0, &pulse);
        sg_needed = heard ? MIN(most, (uint64_t)(pulse.period * (kBeats + 5))) : most;
    }
    say(SGSingMashupGathering, sg_gathered / (double)(sg_needed ?: (uint64_t)(20 * sg_rate)), NO);
    return sg_needed && sg_gathered >= sg_needed;
}

static BOOL makeLoop(void) {
    SGSingPulse pulse;
    if (!SGSingHearPulse(sg_kept[2], sg_gathered, sg_rate, 0, &pulse)) return NO;
    int beats = kBeats;
    while (beats > 4 && pulse.beat + beats * pulse.period > sg_gathered) beats /= 2;
    uint64_t from = (uint64_t)llround(pulse.beat), frames = (uint64_t)llround(beats * pulse.period);
    if (from + frames > sg_gathered) return NO;
    // The end goes over into what came before the beginning, where there is some, so it goes round without a click.
    uint64_t seam = MIN(from, (uint64_t)(sg_rate * 0.01));
    for (int c = 0; c < 2; c++) {
        if (!(sg_loop[c] = malloc(frames * sizeof(float)))) return NO;
        memcpy(sg_loop[c], sg_kept[c] + from, frames * sizeof(float));
        for (uint64_t i = 0; i < seam; i++) {
            float in = (float)i / seam;
            float *to = &sg_loop[c][frames - seam + i];
            *to = *to * (1 - in) + sg_kept[c][from - seam + i] * in;
        }
    }
    sg_loopFrames = frames;
    sg_loopPulse = pulse;
    sg_loopLoud = loudness(sg_kept[2] + from, frames);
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
    for (int c = 0; base && c < 2; c++) base->loop[c] = malloc(frames * sizeof(float));
    if (!base || !base->loop[0] || !base->loop[1]) {
        if (base) freeBase(base, YES);
        return;
    }
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    SGSingStretchLoop((const float *const[]){sg_loop[0], sg_loop[1]}, sg_loopFrames, base->loop, frames, shift, sg_rate);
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
        float *song[2] = {room[0], room[1]}, *vocals[2] = {room[2], room[3]};
        if (!SGSingEngineCopy(sg_engine, at.generation, next, count, song, vocals)) {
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
    for (int i = 0; i < 3; i++) free(sg_kept[i]), sg_kept[i] = NULL;
    for (int c = 0; c < 2; c++) free(sg_loop[c]), sg_loop[c] = NULL;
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
    NSUInteger run = ++sg_run;
    dispatch_async(sg_queue, ^{
        letGo();
        sg_running = run;
        sg_engine = engine;
        sg_rate = SGSingEngineRate(engine);
        sg_generation = UINT_MAX;
        sg_moved = CFAbsoluteTimeGetCurrent();
        BOOL made = (sg_mono = malloc((size_t)((kHeardOver + 1) * sg_rate) * sizeof(float))) != NULL;
        for (int i = 0; i < 3; i++) made = (sg_kept[i] = malloc((size_t)((kMostGathered + 1) * sg_rate) * sizeof(float))) != NULL && made;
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
