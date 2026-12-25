// The stem mode (Sing.h): one song goes over into the next of the queue on the beat, part by part, and the two can be mixed by hand
// while both are there. With the Instruments model the parts are four, else two, the vocals and the rest.
//
//     1. Alone. What the engine separates is kept as it comes in, the last kKept seconds of it, and the song's beat, its bars and
//        its key are heard (SGSingBeatModel.h, or SGSingBeat.h without the model), again as more of it is there.
//     2. Crossing. Spotify is asked for the next song. As the request goes out (SGSingMashupLeave) the last bars of this one
//        become a loop, which the engine plays on from the very frame it was at, while the new song loads unheard, is separated
//        and has its beat heard. Loops of the same bars at tempos on the way to the new one's follow, and the last is in
//        its key; the new song comes in as a bar of the loop begins.
//     3. Mixed. The parts go over in steps, on the bar: the drums, the bass and the melody, the vocals last. A part changed by
//        hand ends that, and the mix stays as it is left; it is kept for the next time these two meet. With every part the new
//        song's, it is alone, and all starts over.
//
// Everything of the sound is in memory and gone with the mode. What is kept is each song's tempo and key, and the mixes made.
//
// Threading: the public functions on main, but for SGSingMashupLeave's, any; the rest on a serial queue of its own, on a timer
// while it is on.
#import "Core/SGCore.h"
#import <stdatomic.h>
#import "SGSingBeat.h"
#import "SGSingBeatModel.h"
#import "SGSingEngine.h"
#import "SGSingMashup.h"

static const double kEvery = 0.1;
static const double kKept = 24;                             // seconds of the song's parts kept, eight bars down to 80 beats a minute
static const double kHeardIn = 5.4, kHeardMost = 29;        // seconds a beat is first heard in, and the most it is heard in
static const double kHeardAgain[] = {12, 25};               // and with this many in, it is asked for afresh
static const double kSettles = 3;                           // seconds between looks at whether the loop is still on the beat
static const double kSettledOver = 8;
static const int kMostBars = 8;
static const double kStep = 0.03, kMostSlide = 0.2;         // of the tempo: a step of the way to the next song's, and the most that is slid over
static const double kGivesUp = 40;                          // seconds with nothing separated
enum { kSongsKept = 3000, kPairsKept = 300 };

NSNotificationName const SGSingMashupDidChangeNotification = @"SGSingMashupDidChange";

// A loop the engine may be reading, let go of a second after it says it does not. A copy of one that only sits elsewhere on the
// beat shares the sound of the first.
@interface SGSingLoop : NSObject
@property (nonatomic) SGSingLoop *owner;
@property (nonatomic) CFAbsoluteTime unusedSince;
@end

@implementation SGSingLoop {
@public
    SGSingBase base;
}
- (void)dealloc {
    for (int p = 0; p < kSGSingMashParts && !_owner; p++) free(base.loop[p][0]), free(base.loop[p][1]);
}
@end

#pragma mark - what main knows

static SGSingMashupState sg_state;
static SGSingStemPhase sg_phase;
static double sg_progress;
static BOOL sg_failed, sg_fourParts, sg_byHand;
static unsigned sg_parts;            // from the loop, a bit each
static SGSingEngine *sg_mixes;
static NSUInteger sg_run;            // counts the starts and stops: what an earlier one still says is dropped
static NSString *sg_playing, *sg_base;   // the songs: the one that plays, and the one the loop is of
static atomic_bool sg_canCross;

#pragma mark - what the queue knows

static dispatch_queue_t sg_queue;
static dispatch_source_t sg_timer;
static NSUInteger sg_running;        // the start it runs for
static SGSingEngine *sg_engine;
static double sg_rate;
static BOOL sg_apart;
// The song that plays: its parts, both channels of each, a ring of `sg_room` frames, from `keptFrom` to `keptTo`.
static int16_t *sg_kept[kSGSingMashParts][2];
static uint64_t sg_room;
// And in mono, `heard` frames from `from` on: the whole of it, and it without the vocals.
static float *sg_whole, *sg_rest;
static struct {
    unsigned generation;
    BOOL begun, known;
    uint64_t start, keptFrom, keptTo, from, heard, total, settled;
    int looks;
    double beat, period;             // the position of a bar's first beat, and the frames from beat to beat
    float notes[12];
} sg_song;
static CFAbsoluteTime sg_moved;
static SGSingLoop *sg_loop;          // the one that plays, or is to
static NSMutableArray<SGSingLoop *> *sg_loops;
static SGSingStemPhase sg_now;       // sg_phase, here
static unsigned sg_leaves;           // the generation the tail was of
static double sg_loudOf;             // of the tail's instruments
static float sg_tailNotes[12];
static double sg_entered;            // where the bar of the new song it came in with begins
static BOOL sg_hand;                 // sg_byHand, here
static unsigned sg_mask;             // the parts asked for, here
static int sg_kept_mix = -1;         // the mix kept for these two, -1 for none
static BOOL sg_hurry;                // the rest of the way at once
static NSString *sg_uri, *sg_leftUri;   // the song that plays and the one the loop is of, here

static NSInteger setting(NSString *key) { return SGInt(key, 0); }

static double loudness(const float *values, uint64_t count) {
    double sum = 0;
    for (uint64_t i = 0; i < count; i++) sum += values[i] * values[i];
    return count ? sqrt(sum / count) : 0;
}

static void tell(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:SGSingMashupDidChangeNotification object:nil];
}

static void onMain(void (^does)(void)) {
    NSUInteger run = sg_running;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (run == sg_run && sg_state != SGSingMashupOff) does();
    });
}

static void say(double progress, BOOL failed) {
    static double said = -1;
    static BOOL saidFailed;
    SGSingStemPhase phase = sg_now;
    static SGSingStemPhase saidPhase = -1;
    static NSUInteger saidRun;
    unsigned mask = sg_mask;
    static unsigned saidMask;
    if (saidRun == sg_running && fabs(progress - said) < 0.02 && (progress < 1 || said >= 1) && failed == saidFailed && phase == saidPhase && mask == saidMask) return;
    said = progress, saidFailed = failed, saidPhase = phase, saidRun = sg_running, saidMask = mask;
    onMain(^{
        sg_state = progress >= 1 || phase != SGSingStemAlone ? SGSingMashupOn : SGSingMashupGathering;
        sg_phase = phase;
        sg_progress = progress;
        sg_failed = failed;
        sg_parts = mask;
        if (phase == SGSingStemAlone) sg_base = nil;
        tell();
    });
}

#pragma mark - what is kept of the songs

static NSMutableDictionary<NSString *, NSDictionary *> *sg_facts;   // under itself

static NSURL *factsFile(void) {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:@"Vitrine/Sing/songs.plist"];
}

static NSMutableDictionary<NSString *, NSDictionary *> *facts(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *read = [NSDictionary dictionaryWithContentsOfURL:factsFile()];
        sg_facts = [read isKindOfClass:NSDictionary.class] ? [read mutableCopy] : [NSMutableDictionary dictionary];
    });
    return sg_facts;
}

SGSingSongFacts SGSingFactsOf(NSString *uri) {
    if (!uri) return (SGSingSongFacts){0, -1};
    NSDictionary *known;
    @synchronized (facts()) {
        known = facts()[uri];
    }
    NSNumber *bpm = known[@"bpm"], *key = known[@"key"];
    if (![bpm isKindOfClass:NSNumber.class] || ![key isKindOfClass:NSNumber.class]) return (SGSingSongFacts){0, -1};
    return (SGSingSongFacts){bpm.doubleValue, key.intValue};
}

static void keepFacts(void) {
    if (!sg_uri) return;
    double bpm = round(600 * sg_rate / sg_song.period) / 10;
    NSDictionary *now = @{@"bpm": @(bpm), @"key": @(SGSingKeyOf(sg_song.notes))};
    NSDictionary *all;
    @synchronized (facts()) {
        if ([facts()[sg_uri] isEqualToDictionary:now]) return;
        if (facts().count >= kSongsKept) [facts() removeObjectForKey:facts().allKeys.firstObject];
        facts()[sg_uri] = now;
        all = [facts() copy];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [NSFileManager.defaultManager createDirectoryAtURL:factsFile().URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [all writeToURL:factsFile() error:nil];
    });
    onMain(^{ tell(); });
}

NSString *SGSingKeyText(int key) {
    return key < 0 ? nil : [NSString stringWithFormat:@"%d%@", SGSingCamelot(key), key < 12 ? @"B" : @"A"];
}

BOOL SGSingFactsAgree(SGSingSongFacts one, SGSingSongFacts other) {
    if (one.bpm <= 0 || other.bpm <= 0) return NO;
    double folded = SGSingFoldPeriod(other.bpm, one.bpm);
    return fabs(folded / one.bpm - 1) < 0.08 && SGSingKeysAgree(one.key, other.key);
}

static NSString *const kPairs = @"spotifyglass.sing.stem.pairs";

static NSString *pairOf(NSString *one, NSString *other) {
    return one && other ? [NSString stringWithFormat:@"%@|%@", one, other] : nil;
}

static int keptMix(NSString *pair) {
    NSNumber *mix = pair ? [NSUserDefaults.standardUserDefaults dictionaryForKey:kPairs][pair] : nil;
    return [mix isKindOfClass:NSNumber.class] ? mix.intValue & 0xF : -1;
}

static void keepMix(NSString *pair, unsigned mix) {
    if (!pair || keptMix(pair) == (int)mix) return;
    NSMutableDictionary *pairs = [[NSUserDefaults.standardUserDefaults dictionaryForKey:kPairs] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (pairs.count >= kPairsKept) [pairs removeObjectForKey:pairs.allKeys.firstObject];
    pairs[pair] = @(mix);
    [NSUserDefaults.standardUserDefaults setObject:pairs forKey:kPairs];
}

#pragma mark - the loops

static BOOL has(int part) {
    return sg_apart || part == kSGSingMashVocals || part == kSGSingMashRest;
}

static SGSingLoop *newLoop(uint64_t frames) {
    SGSingLoop *loop = [SGSingLoop new];
    for (int p = 0; p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2 && has(p); c++) {
            if (!(loop->base.loop[p][c] = malloc((size_t)frames * sizeof(int16_t)))) return nil;
        }
    }
    loop->base.frames = frames;
    loop->base.gain = 1;
    if (!sg_loops) sg_loops = [NSMutableArray array];
    [sg_loops addObject:loop];
    return loop;
}

static void sweep(void) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    for (SGSingLoop *loop in sg_loops.copy) {
        if (loop == sg_loop || SGSingEngineUsesBase(sg_engine, &loop->base)) loop.unusedSince = 0;
        else if (!loop.unusedSince) loop.unusedSince = now;
        else if (now - loop.unusedSince > 1) [sg_loops removeObject:loop];
    }
}

static int16_t packed(float value) {
    return (int16_t)(fmaxf(-1.99f, fminf(value, 1.99f)) * kSGSingLoopScale);
}

#pragma mark - the song

static void begin(unsigned generation, uint64_t from) {
    memset(&sg_song, 0, sizeof sg_song);
    sg_song.generation = generation;
    sg_song.begun = YES;
    sg_song.start = sg_song.from = sg_song.keptFrom = sg_song.keptTo = sg_song.settled = from;
}

// What the engine has separated since, into the ring and the two monos.
static void take(SGSingEnginePlace at) {
    static float room[8][8192];
    int stems = sg_apart ? 3 : 1;
    uint64_t most = (uint64_t)(kHeardMost * sg_rate);
    while (at.ready > sg_song.keptTo) {
        uint64_t count = MIN(at.ready - sg_song.keptTo, 8192);
        float *song[2] = {room[0], room[1]}, *parts[3][2] = {{room[2], room[3]}, {room[4], room[5]}, {room[6], room[7]}};
        if (!SGSingEngineCopy(sg_engine, sg_song.generation, sg_song.keptTo, count, song, parts, stems)) {
            // Behind the rings: it goes on from what plays.
            SGSingEnginePlace now = SGSingEngineWhere(sg_engine);
            if (now.generation != sg_song.generation) return;
            uint64_t start = sg_song.start;
            BOOL known = sg_song.known;
            double beat = sg_song.beat, period = sg_song.period;
            begin(now.generation, MAX(now.base, now.played));
            sg_song.start = start;
            sg_song.known = known, sg_song.beat = beat, sg_song.period = period;
            return;
        }
        if (sg_song.heard + count > most) {
            // The oldest goes, a second at a time.
            uint64_t gone = MIN(sg_song.heard, (uint64_t)sg_rate);
            memmove(sg_whole, sg_whole + gone, (sg_song.heard - gone) * sizeof(float));
            memmove(sg_rest, sg_rest + gone, (sg_song.heard - gone) * sizeof(float));
            sg_song.from += gone;
            sg_song.heard -= gone;
        }
        for (uint64_t i = 0; i < count; i++) {
            uint64_t slot = (sg_song.keptTo + i) % sg_room;
            sg_whole[sg_song.heard + i] = (song[0][i] + song[1][i]) / 2;
            sg_rest[sg_song.heard + i] = (song[0][i] - parts[0][0][i] + song[1][i] - parts[0][1][i]) / 2;
            for (int c = 0; c < 2; c++) {
                float rest = song[c][i];
                for (int p = 0; p < stems; p++) {
                    rest -= parts[p][c][i];
                    sg_kept[p][c][slot] = packed(parts[p][c][i]);
                }
                sg_kept[kSGSingMashRest][c][slot] = packed(rest);
            }
        }
        sg_song.heard += count;
        sg_song.total += count;
        sg_song.keptTo += count;
        if (sg_song.keptTo - sg_song.keptFrom > sg_room) sg_song.keptFrom = sg_song.keptTo - sg_room;
        sg_moved = CFAbsoluteTimeGetCurrent();
    }
}

// The beat in all that is heard. NO where there is none to hear.
static BOOL hear(void) {
    SGSingPulse pulse;
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    BOOL model = SGSingBeatModelHear(sg_whole, sg_song.heard, sg_rate, &pulse);
    if (model) SGSingSharpenPulse(sg_rest, sg_song.heard, sg_rate, &pulse);
    else if (!SGSingHearPulse(sg_rest, sg_song.heard, sg_rate, sg_song.known ? sg_song.period : 0, &pulse)) return NO;
    // A song whose tempo was known stays at it when only the count is another, half or double.
    double period = pulse.period, beat = (double)sg_song.from + pulse.beat;
    BOOL news = !sg_song.known || fabs(log2(period / sg_song.period)) > 0.01;
    SGSingHearNotes(sg_rest, sg_song.heard, sg_rate, sg_song.notes);
    sg_song.known = YES;
    sg_song.beat = beat;
    sg_song.period = period;
    sg_song.settled = sg_song.keptTo;
    if (news) SGLog(@"stems: %.1f beats a minute, %@, told %@ from %.1f s in %.0f ms", 60 * sg_rate / period, SGSingKeyText(SGSingKeyOf(sg_song.notes)),
                    model ? @"by the model" : @"without the model", sg_song.heard / sg_rate, (CFAbsoluteTimeGetCurrent() - began) * 1000);
    keepFacts();
    return YES;
}

// The beat known, put on the last seconds' attacks: a song played by hand drifts. The loop under it slides along.
static void settle(void) {
    uint64_t over = MIN(sg_song.heard, (uint64_t)(kSettledOver * sg_rate)), skip = sg_song.heard - over;
    double from = (double)(sg_song.from + skip), bar = 4 * sg_song.period;
    SGSingPulse pulse = {.period = sg_song.period, .beat = sg_song.beat - from};
    pulse.beat -= floor(pulse.beat / bar) * bar;
    SGSingSharpenPulse(sg_rest + skip, over, sg_rate, &pulse);
    double beat = from + pulse.beat, off = beat - sg_song.beat;
    off -= round(off / sg_song.period) * sg_song.period;
    // Half of the way, so one bar with a fill in it does not pull it off.
    double bars = floor((from - sg_song.beat) / bar);
    sg_song.beat += bars * bar + off / 2;
    sg_song.period += (pulse.period - sg_song.period) / 4;
    sg_song.settled = sg_song.keptTo;
}

static void slideLoop(void) {
    if (sg_now != SGSingStemMixed || !sg_loop) return;
    SGSingLoop *next = [SGSingLoop new];
    next.owner = sg_loop.owner ?: sg_loop;
    next->base = sg_loop->base;
    // The same beat of the loop as before, counted from the place just heard.
    double away = round((sg_song.beat - next->base.beat) / next->base.period);
    next->base.beat = sg_song.beat - fmod(away, next->base.beats) * sg_song.period;
    next->base.period = sg_song.period;
    [sg_loops addObject:next];
    sg_loop = next;
    SGSingEngineSetBase(sg_engine, &next->base);
}

#pragma mark - going over

// The parts taken from the loop, in steps, by the bars since the new song came in.
typedef struct { int bars; unsigned fromLoop; } Step;
static const unsigned kV = 1 << kSGSingMashVocals, kD = 1 << kSGSingMashDrums, kB = 1 << kSGSingMashBass, kR = 1 << kSGSingMashRest;

static Step stepAt(int i) {
    static const int kBars[3][3] = {{0, 4, 8}, {0, 2, 4}, {0, 8, 16}};   // medium, short, long
    NSInteger how = setting(SGKeyStemCross);
    const int *bars = kBars[how >= 0 && how < 3 ? how : 0];
    // Told apart: the new drums, then the bass and the melody, the voice last. Else the new voice over the old song, then all of it.
    if (sg_apart) return (Step){bars[i], i == 0 ? kV | kB | kR : i == 1 ? kV : 0};
    return (Step){i == 2 ? bars[1] * 2 : bars[i], i == 2 ? 0 : kD | kB | kR};
}

static void setMask(unsigned mask, unsigned snap) {
    sg_mask = mask;
    SGSingEngineSetMashSnap(sg_engine, snap);
    SGSingEngineSetMashParts(sg_engine, mask);
}

static void alone(void) {
    sg_now = SGSingStemAlone;
    sg_hand = sg_hurry = NO;
    sg_kept_mix = -1;
    setMask(0, 0);
    sg_loop = nil;
    SGSingEngineSetBase(sg_engine, NULL);
}

// The last bars that end in what is separated, as a loop from the first of them. As they are heard: in a mix, the parts of the
// other song's loop with them.
static SGSingLoop *lastBars(SGSingEnginePlace at) {
    if (!sg_song.known || at.generation != sg_song.generation) return nil;
    double bar = 4 * sg_song.period;
    uint64_t to = sg_song.keptTo;
    double end = sg_song.beat + floor(((double)to - sg_song.beat) / bar) * bar;
    int bars = kMostBars;
    while (bars && end - bars * bar < (double)sg_song.keptFrom) bars /= 2;
    uint64_t frames = (uint64_t)llround(bars * bar), from = (uint64_t)fmax(0, llround(end - bars * bar));
    if (!bars || from + frames > to || at.played < from || at.played >= from + frames) return nil;
    SGSingLoop *loop = newLoop(frames);
    if (!loop) return nil;
    uint64_t seam = MIN(from - sg_song.keptFrom, (uint64_t)(sg_rate * 0.01));
    const SGSingBase *under = sg_now == SGSingStemMixed && sg_loop ? &sg_loop->base : NULL;
    unsigned mask = under ? SGSingEngineMashNow(sg_engine) : 0;
    for (int p = 0; p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2 && has(p); c++) {
            int16_t *out = loop->base.loop[p][c];
            if (mask >> p & 1 && under->loop[p][c]) {
                double pace = (double)under->frames / under->beats / under->period;
                for (uint64_t i = 0; i < frames; i++) {
                    double place = fmod(((double)(from + i) - under->beat) * pace, (double)under->frames);
                    if (place < 0) place += (double)under->frames;
                    out[i] = (int16_t)(under->loop[p][c][MIN((uint64_t)place, under->frames - 1)] * under->gain);
                }
                continue;
            }
            const int16_t *kept = sg_kept[p][c];
            for (uint64_t i = 0; i < frames; i++) out[i] = kept[(from + i) % sg_room];
            // The end goes over into what came before the beginning, so it goes round without a click.
            for (uint64_t i = 0; i < seam; i++) {
                float in = (float)i / seam;
                int16_t *last = &out[frames - seam + i];
                *last = (int16_t)(*last * (1 - in) + kept[(from - seam + i) % sg_room] * in);
            }
        }
    }
    loop->base.beats = bars * 4;
    loop->base.period = sg_song.period;
    loop->base.beat = (double)from;
    loop->base.generation = at.generation;
    return loop;
}

static float *monoOf(const SGSingBase *base) {
    float *mono = calloc((size_t)base->frames, sizeof(float));
    for (int p = kSGSingMashDrums; mono && p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2 && base->loop[p][c]; c++) {
            for (uint64_t i = 0; i < base->frames; i++) mono[i] += base->loop[p][c][i] * (0.5f / kSGSingLoopScale);
        }
    }
    return mono;
}

// The tail's bars at the new song's tempo and key, and on the way there.
static void meet(void) {
    SGSingLoop *tail = sg_loop;
    double own = SGSingFoldPeriod(tail->base.period, sg_song.period), beats = round((double)tail->base.frames / own), off = sg_song.period / own - 1;
    // Half as many beats for a song felt at half the tempo: whole bars all the same.
    if (fmod(beats, 4) != 0) own = tail->base.period, beats = tail->base.beats, off = sg_song.period / own - 1;
    int between = fabs(off) > kMostSlide ? 0 : MIN(kSGSingMostSteps - 1, (int)ceil(fabs(off) / kStep) - 1);
    between = MAX(0, between);
    int shift = 0;
    NSInteger keys = setting(SGKeyStemKey);
    if (keys == 0) shift = SGSingKeyShift(sg_tailNotes, sg_song.notes);
    else if (keys == 1) shift = SGSingKeyShiftTo(SGSingKeyOf(sg_tailNotes), SGSingKeyOf(sg_song.notes));
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    float *guide = monoOf(&tail->base);
    const SGSingBase *steps[kSGSingMostSteps];
    SGSingLoop *last = nil;
    int made = 0;
    double loud = loudness(sg_rest, sg_song.heard);
    float gain = sg_loudOf > 0 && loud > 0 ? (float)fmax(0.6, fmin(pow(loud / sg_loudOf, 0.7), 1.4)) : 1;
    for (int i = 1; guide && i <= between + 1; i++) {
        BOOL ends = i == between + 1;
        double period = own + (sg_song.period - own) * i / (between + 1);
        uint64_t frames = (uint64_t)llround(beats * period);
        SGSingLoop *loop = newLoop(frames);
        if (!loop) break;
        const int16_t *from[2 * kSGSingMashParts];
        int16_t *to[2 * kSGSingMashParts];
        int channels = 0;
        for (int p = 0; p < kSGSingMashParts; p++) {
            for (int c = 0; c < 2 && has(p); c++) from[channels] = tail->base.loop[p][c], to[channels++] = loop->base.loop[p][c];
        }
        if (!SGSingStretchLoop(guide, from, channels, tail->base.frames, to, frames, ends ? shift : 0, sg_rate)) break;
        loop->base.beats = beats;
        loop->base.period = period;
        loop->base.gain = 1 + (gain - 1) * i / (between + 1);
        if (ends) {
            loop->base.beat = sg_song.beat;
            loop->base.from = sg_song.start;
            loop->base.generation = sg_song.generation;
        }
        steps[made++] = &loop->base;
        last = loop;
    }
    free(guide);
    if (made <= between) {
        SGLog(@"stems: no memory for the way to the next song");
        return;
    }
    sg_kept_mix = keptMix(pairOf(sg_leftUri, sg_uri));
    setMask(stepAt(0).fromLoop, 4);
    sg_loop = last;
    SGSingEngineSetSteps(sg_engine, steps, (unsigned)made);
    SGLog(@"stems: from %.1f beats a minute to %.1f in %d steps, %+d semitones, made in %.0f ms", 60 * sg_rate / own, 60 * sg_rate / sg_song.period, made, shift,
          (CFAbsoluteTimeGetCurrent() - began) * 1000);
}

static void cross(SGSingEnginePlace at) {
    static BOOL met;
    SGSingTailState tail = SGSingEngineTail(sg_engine);
    if (at.generation == sg_leaves) {
        met = NO;
        return;   // the flush is on its way
    }
    if (tail == kSGSingTailJoined && sg_song.begun && sg_song.known) {
        double bar = 4 * sg_song.period;
        sg_now = SGSingStemMixed;
        // From its first whole bar on: what comes before that is a pickup.
        sg_entered = sg_song.beat + ceil(((double)at.base - sg_song.beat) / bar - 0.1) * bar;
        if (sg_kept_mix >= 0) {
            sg_hand = YES;
            SGSingEngineLoopSings(sg_engine);
            setMask((unsigned)sg_kept_mix, 4);
            onMain(^{ sg_byHand = YES; });
        }
        SGLog(@"stems: the next song is in");
        return;
    }
    if (tail == kSGSingTailNone) {
        SGLog(@"stems: the way to the next song ended before it was in");
        alone();
        begin(at.generation, at.base);
        return;
    }
    // Until Spotify has landed, what comes in is still the old song.
    if (SGSingEngineLandedIn(sg_engine) != at.generation) return;
    if (!sg_song.begun || sg_song.generation != at.generation) {
        begin(at.generation, at.base);
        met = NO;
    }
    take(at);
    // As much as it takes, or as there is to be had: a song Spotify hands over slowly.
    BOOL dry = sg_song.heard >= 3.5 * sg_rate && CFAbsoluteTimeGetCurrent() - sg_moved > 2;
    if (met || (sg_song.heard < kHeardIn * sg_rate && !dry)) return;
    met = YES;
    if (!hear()) {
        // No beat yet (it starts with a voice alone, or a pad): it comes in at the old one's tempo, with the first sound of it.
        uint64_t first = 0;
        while (first < sg_song.heard && fabsf(sg_whole[first]) < 0.01f) first++;
        sg_song.known = YES;
        sg_song.beat = (double)(sg_song.from + (first < sg_song.heard ? first : 0));
        sg_song.period = sg_loop->base.period;
        memcpy(sg_song.notes, sg_tailNotes, sizeof sg_tailNotes);
        SGLog(@"stems: no beat to hear in the next song's beginning, so it keeps the last one's");
    }
    meet();
}

static void mix(SGSingEnginePlace at) {
    double bars = ((double)at.played - sg_entered) / (4 * sg_song.period);
    if (!sg_hand) {
        for (int i = 2; i > 0; i--) {
            Step step = stepAt(i);
            // Asked for in the bar before, it is heard as its own begins.
            if (bars < step.bars - 0.9 && !(sg_hurry && i == 2)) continue;
            if (sg_mask != step.fromLoop) setMask(step.fromLoop, 4);
            break;
        }
    }
    if (!sg_mask && !SGSingEngineMashNow(sg_engine)) {
        SGLog(@"stems: the next song is alone");
        alone();
    }
}

static void tick(void) {
    if (!sg_engine) return;
    sweep();
    SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
    if (SGSingEngineRate(sg_engine) != sg_rate) {
        // Another output at another rate: all that was kept is the old one's.
        say(0, YES);
        return;
    }
    if (sg_now == SGSingStemCrossing) {
        cross(at);
        say(sg_song.begun && sg_song.generation == at.generation ? fmin(0.99, sg_song.heard / (kHeardIn * sg_rate)) : 0, NO);
        return;
    }
    if (!sg_song.begun || at.generation != sg_song.generation) {
        // A seek, or a song with nothing to go over from.
        if (sg_now != SGSingStemAlone) alone();
        begin(at.generation, MAX(at.base, MIN(at.played, at.ready)));
        sg_moved = CFAbsoluteTimeGetCurrent();
    }
    take(at);
    BOOL first = !sg_song.known && sg_song.heard >= kHeardIn * sg_rate;
    if (first && sg_song.looks == 0) {
        // Heard again a little later, where there was nothing to hear yet.
        if (!hear()) sg_song.heard = 0, sg_song.from = sg_song.keptTo;
    } else if (sg_song.known && sg_song.looks < 2 && sg_song.total >= kHeardAgain[sg_song.looks] * sg_rate) {
        sg_song.looks++;
        // In a mix the loop goes by the tempo it was made for: another one is only taken up alone.
        if (sg_now == SGSingStemAlone) hear();
        else settle(), slideLoop();
    } else if (sg_song.known && sg_song.keptTo - sg_song.settled >= kSettles * sg_rate) {
        settle();
        slideLoop();
    }
    if (sg_now == SGSingStemMixed) mix(at);
    // Ready to go over: a beat, a bar behind it and one ahead.
    BOOL can = sg_song.known && sg_song.keptTo - sg_song.keptFrom > 8 * sg_song.period && at.ready > at.played + (uint64_t)(4 * sg_song.period);
    if (can || !atomic_load(&sg_canCross) || !sg_song.known) atomic_store(&sg_canCross, can);
    BOOL stuck = CFAbsoluteTimeGetCurrent() - sg_moved > kGivesUp && at.written > at.played && sg_now == SGSingStemAlone && !sg_song.known;
    say(sg_song.known ? 1 : fmin(0.99, sg_song.heard / (kHeardIn * sg_rate)), stuck);
}

#pragma mark - on and off

static void letGo(void) {
    if (sg_timer) dispatch_source_cancel(sg_timer);
    sg_timer = nil;
    if (sg_engine) {
        alone();
        SGSingEngineSetMash(sg_engine, false);
    }
    atomic_store(&sg_canCross, false);
    for (int p = 0; p < kSGSingMashParts; p++) for (int c = 0; c < 2; c++) free(sg_kept[p][c]), sg_kept[p][c] = NULL;
    free(sg_whole);
    free(sg_rest);
    sg_whole = sg_rest = NULL;
    memset(&sg_song, 0, sizeof sg_song);
    SGSingBeatModelRelease();
}

void SGSingMashupStart(SGSingEngine *engine, NSString *track) {
    if (sg_state != SGSingMashupOff || !engine) return;
    if (!sg_queue) sg_queue = dispatch_queue_create("spotifyglass.stems", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    sg_state = SGSingMashupGathering;
    sg_phase = SGSingStemAlone;
    sg_progress = 0;
    sg_failed = sg_byHand = NO;
    BOOL apart = SGStagePartsApart();
    sg_fourParts = apart;
    sg_mixes = engine;
    sg_parts = 0;
    sg_playing = track;
    sg_base = nil;
    SGSingEngineSetMashSolo(engine, -1);
    NSUInteger run = ++sg_run;
    dispatch_async(sg_queue, ^{
        letGo();
        sg_running = run;
        sg_engine = engine;
        sg_rate = SGSingEngineRate(engine);
        sg_uri = track;
        sg_apart = apart;
        sg_moved = CFAbsoluteTimeGetCurrent();
        sg_room = (uint64_t)(kKept * sg_rate);
        sg_whole = malloc((size_t)((kHeardMost + 1) * sg_rate) * sizeof(float));
        sg_rest = malloc((size_t)((kHeardMost + 1) * sg_rate) * sizeof(float));
        BOOL made = sg_whole && sg_rest;
        for (int p = 0; p < kSGSingMashParts; p++) {
            for (int c = 0; c < 2 && has(p); c++) made = (sg_kept[p][c] = malloc((size_t)sg_room * sizeof(int16_t))) != NULL && made;
        }
        if (!made) {
            say(0, YES);
            return;
        }
        SGSingEngineSetMash(engine, true);
        SGSingEngineMashFrom(engine, 0);   // as sung from here on, whatever the mix was
        sg_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, sg_queue);
        dispatch_source_set_timer(sg_timer, DISPATCH_TIME_NOW, (uint64_t)(kEvery * NSEC_PER_SEC), (uint64_t)(kEvery / 5 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(sg_timer, ^{ tick(); });
        dispatch_resume(sg_timer);
    });
    tell();
}

void SGSingMashupStop(void) {
    if (sg_state == SGSingMashupOff) return;
    sg_state = SGSingMashupOff;
    sg_phase = SGSingStemAlone;
    sg_parts = 0;
    sg_base = nil;
    sg_run++;
    dispatch_async(sg_queue, ^{
        letGo();
        // The last loop goes once the render has faded it out; while Spotify is paused, with the next start.
        for (int s = 1; s <= 3; s++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * s * NSEC_PER_SEC), sg_queue, ^{ if (sg_engine && !sg_timer) sweep(); });
    });
    tell();
}

BOOL SGSingMashupLeave(void) {
    if (!atomic_load(&sg_canCross)) return NO;
    __block BOOL left = NO;
    dispatch_sync(sg_queue, ^{
        // With no wait for the new song's sound there is nothing to cover.
        if (!sg_engine || !sg_timer || sg_now == SGSingStemCrossing || !SGSingEngineHolds(sg_engine)) return;
        SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
        if (at.generation != sg_song.generation) return;
        take(at);
        SGSingLoop *tail = lastBars(at);
        if (!tail) {
            SGLog(@"stems: no whole bars to go over from, so the next song starts as ever");
            return;
        }
        sg_loudOf = loudness(sg_rest, sg_song.heard);
        memcpy(sg_tailNotes, sg_song.notes, sizeof sg_tailNotes);
        sg_leaves = at.generation;
        sg_leftUri = sg_uri;
        sg_loop = tail;
        sg_now = SGSingStemCrossing;
        sg_hand = sg_hurry = NO;
        sg_song.begun = NO;
        atomic_store(&sg_canCross, false);
        SGSingEngineSetBase(sg_engine, &tail->base);
        SGSingEngineArmTail(sg_engine);
        left = YES;
        SGLog(@"stems: leaves this song, its last %.0f bars go round", tail->base.beats / 4);
        onMain(^{
            sg_phase = SGSingStemCrossing;
            sg_byHand = NO;
            sg_base = sg_playing;
            tell();
        });
    });
    return left;
}

void SGSingMashupSongBegan(uint64_t position, NSString *track) {
    if (sg_state == SGSingMashupOff) return;
    sg_playing = track;
    dispatch_async(sg_queue, ^{
        sg_uri = track;
        if (!sg_engine || !sg_timer || sg_now == SGSingStemCrossing) return;
        SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
        // A skip's or a seek's new sound is begun already; this is a song that follows on from the last without a break.
        if (!sg_song.begun || at.generation != sg_song.generation || position < sg_song.start + (uint64_t)(3 * sg_rate)) return;
        if (sg_now != SGSingStemAlone) alone();
        begin(at.generation, MAX(position, at.base));
    });
    tell();
}

SGSingMashupState SGSingMashupNow(void) { return sg_state; }
SGSingStemPhase SGSingMashupPhase(void) { return sg_phase; }
double SGSingMashupProgress(void) { return fmin(1, sg_progress); }
BOOL SGSingMashupFailed(void) { return sg_failed; }
BOOL SGSingMashupCanCross(void) { return sg_state != SGSingMashupOff && atomic_load(&sg_canCross); }
NSString *SGSingMashupBaseTrack(void) { return sg_base; }

#pragma mark - the parts

BOOL SGSingMashupHasPart(SGSingMixPart part) { return sg_fourParts || part == SGSingMixVocals || part == SGSingMixMelody; }
BOOL SGSingMashupFromBase(SGSingMixPart part) { return sg_parts >> part & 1; }

BOOL SGSingMashupSettled(SGSingMixPart part) {
    return !sg_mixes || sg_phase != SGSingStemMixed || (SGSingEngineMashNow(sg_mixes) >> part & 1) == (sg_parts >> part & 1);
}

static void setParts(unsigned parts) {
    if (!parts) {
        SGSingMashupFinish();
        return;
    }
    sg_parts = parts;
    sg_byHand = YES;
    NSInteger how = setting(SGKeyStemSwap);
    unsigned snap = how == 1 ? 1 : how == 2 ? 0 : 4;
    SGSingEngineLoopSings(sg_mixes);
    keepMix(pairOf(sg_base, sg_playing), parts);
    dispatch_async(sg_queue, ^{
        if (sg_now != SGSingStemMixed) return;
        sg_hand = YES;
        setMask(parts, snap);
    });
    tell();
}

void SGSingMashupSetFromBase(SGSingMixPart part, BOOL fromBase) {
    if (!sg_mixes || sg_phase != SGSingStemMixed || !SGSingMashupHasPart(part)) return;
    unsigned parts = fromBase ? sg_parts | 1u << part : sg_parts & ~(1u << part);
    // The drums and the bass a model does not tell apart are in the melody, and go where it goes.
    if (!sg_fourParts && part == SGSingMixMelody) parts = fromBase ? parts | kD | kB : parts & ~(kD | kB);
    setParts(parts);
}

void SGSingMashupShuffle(void) {
    if (!sg_mixes || sg_phase != SGSingStemMixed) return;
    unsigned parts = sg_parts;
    // Something of each song, and not what plays.
    while (parts == sg_parts || !parts || parts == 0xF) {
        parts = arc4random_uniform(16);
        if (!sg_fourParts) parts = parts & kV ? kV : kD | kB | kR;
        if (!sg_fourParts && parts == sg_parts) parts = parts == kV ? (kD | kB | kR) : kV;
    }
    setParts(parts);
}

void SGSingMashupFinish(void) {
    if (sg_phase != SGSingStemMixed) return;
    sg_byHand = NO;
    dispatch_async(sg_queue, ^{
        sg_hand = NO;
        sg_hurry = YES;
    });
}

BOOL SGSingMashupByHand(void) { return sg_byHand; }

void SGSingMashupSolo(NSInteger part) {
    if (!sg_mixes) return;
    SGSingEngineSetMashSolo(sg_mixes, (int)part);
}
