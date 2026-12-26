// The stem mode (Sing.h): one song goes over into the next of the queue on the beat, part by part, and the two can be mixed by hand
// while both are there. With the Instruments model the parts are four, else two, the vocals and the rest.
//
//     1. Alone. A song has a stretch of its own (SGKeyStemCross: some seconds of it, or nearly all): a mark in it where the next one
//        comes in, and an end where that one takes over. Meanwhile the engine separates as far ahead as its rings go
//        (SGSingEngineSetMashLead), and the song's beat, its bars and its key are heard (SGSingBeatModel.h, or SGSingBeat.h without
//        the model), again as more of it is there. Mark and end are put on its bars.
//     2. Crossing. A few seconds before the mark, or as the user asks, Spotify is asked for the next song. As the request goes out
//        (SGSingMashupLeave) what is separated ahead is taken out, up to the end, and the engine plays it on from the very frame
//        it was at, so the song goes on as if nothing had been, while the new one loads unheard and has its beat heard.
//     3. Mixed. The new song comes in at the mark, on the bar, the old one at its tempo by then. By itself it brings its drums,
//        then its bass and melody, and its voice at the end; asked for by the user, all but its voice at once. The parts can be
//        changed by hand, which is kept for the next time these two meet. At the end the old song is over, and the new one is alone.
//
// Everything of the sound is in memory and gone with the mode. What is kept is each song's tempo and key, and the mixes made.
//
// Threading: the public functions on main, but for SGSingMashupLeave's, any; the rest on a serial queue of its own, on a timer
// while it is on.
#import "Core/SGCore.h"
#import <os/lock.h>
#import <stdatomic.h>
#import "SGSingBeat.h"
#import "SGSingBeatModel.h"
#import "SGSingBed.h"
#import "SGSingClip.h"
#import "SGSingEngine.h"
#import "SGSingMashup.h"
#import "SGSingStart.h"
#import "SGSingStretch.h"
#import "SGSingTones.h"

static const double kEvery = 0.1;
static const double kHeardIn = 4.4, kHeardMost = 29;        // seconds a beat is first heard in, and the most it is heard in
static const double kHeardAgain = 20;                       // and with this many in, it is asked for afresh, once: the model costs seconds of the CPU
static const double kSettles = 3;                           // seconds between looks at whether the loop is still on the beat
static const double kSettledOver = 8;
// The stretches, in seconds: how long, and how much of that the two songs share. Balanced, short, nearly all of it, and never.
static const struct { double length, shared; } kStretch[] = {{58, 18}, {34, 12}, {0, 18}, {0, 0}};
static const double kLeavesEnd = 6;                         // of a song's last seconds, not used
static const double kGetsReady = 8.5;                         // before the mark the next song is asked for
static const double kGetsSought = 1.8;                       // and this much sooner where it is to be sought in
static const double kLeastMash = 8;                         // seconds of a mashup by hand before it goes over to the song under it
static const double kNamedAfter = 2;                       // seconds into this song's wait for the next one's lyrics
static const double kSeekWithin = 3;                        // seconds that seek has to be carried out in
static const double kMostRide = 0.2;                        // of the tempo: the most a voice is taken along with, faster or slower
static const double kEarly = 0.022;                         // a part goes over this much before its beat, as in the engine
static const double kLeastAhead = 6.5;                      // of the song separated ahead before it may be left; the wait for the next one is longer, and its last bars go round over the rest of that
static const double kLeastUnder = 2.5;                      // and before the next song's music may come in under its voice, which is then all of it that is heard
static const double kRushed = 12;                           // seconds the two share where that is asked for now
static const double kFullAhead = 7;                         // and what a stretch leaves time for
static const double kFills = 0.42;                          // how fast that fills at the least, a second of it in a second (Spotify decodes no faster)
static const double kMixLead = 15;                          // held ahead while two songs play: the beat is told near what plays
static const double kLeastShared = 3.5;                     // left of the old song as it is left, in whole bars
static const double kComes = 10;                            // and past its end the next song's music is waited for, where it is on its way
static const double kStep = 0.04, kMostSlide = 0.1;         // of the tempo: a step of the way to the next song's, and the most that is slid over
static const double kHeardKnown = 3;                         // enough of a song whose clip was heard already
enum { kSongsKept = 3000, kPairsKept = 300, kMisses = 3 };

NSNotificationName const SGSingMashupDidChangeNotification = @"SGSingMashupDidChange";

// A loop the engine may be reading, let go of a second after it says it does not. A copy of one that only sits elsewhere on the
// beat shares the sound of the first.
@interface SGSingLoop : NSObject
@property (nonatomic) SGSingLoop *owner;
@property (nonatomic) CFAbsoluteTime unusedSince;
@property (nonatomic) NSMutableData *voice;   // the vocals of a way over, the only sound of its own beside its owner's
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
static NSString *sg_going;           // the song the way over is to, nil with none under way
static unsigned sg_next;             // the parts that are the next song's by now, as heard, a bit each
static unsigned sg_off;              // the parts of one song alone turned off
static unsigned sg_parts;            // from the loop, a bit each
static SGSingEngine *sg_mixes;
static NSUInteger sg_run;            // counts the starts and stops: what an earlier one still says is dropped
static NSString *sg_playing, *sg_base;   // the songs: the one that plays, and the one the loop is of
static atomic_bool sg_canCross;
static _Atomic float sg_near;        // how much of what a way over takes is there, 0 to 1

#pragma mark - what the queue knows

static dispatch_queue_t sg_queue;
static dispatch_source_t sg_timer;
static NSUInteger sg_running;        // the start it runs for
static SGSingEngine *sg_engine;
static double sg_rate;
static BOOL sg_apart;
// The song that plays in mono, `heard` frames from `from` on: the whole of it, and it without the vocals.
static float *sg_whole, *sg_rest;
static struct {
    unsigned generation;
    BOOL begun, known;
    uint64_t start, keptTo, from, heard, total, settled;
    int looks, misses;               // the times a beat was looked for, and not found
    double beat, period;             // the position of a bar's first beat, and the frames from beat to beat
    float notes[12];
} sg_song;
static CFAbsoluteTime sg_moved;
// What notes its music and its voice have, over all of it that was heard, whatever was sought in it.
static SGSingTones sg_music, sg_voice;
static NSString *sg_tonesOf;
static double sg_shifted;            // what the loop under it was shifted by, and when that was looked at again
static CFAbsoluteTime sg_shiftedAt;
static BOOL sg_rekeys;               // the key asked for is another one now
static NSInteger sg_keySet;          // the settings as they were last taken up
static unsigned sg_partsSet;
static SGSingLoop *sg_loop;          // the one that plays, or is to
static NSMutableArray<SGSingLoop *> *sg_loops;
static SGSingStemPhase sg_now;       // sg_phase, here
static unsigned sg_leaves;           // the generation the tail was of
static double sg_loudOf;             // of the tail's instruments
static float sg_tailNotes[12];
static BOOL sg_hand;                 // sg_byHand, here
static SGSingLeave sg_how;           // what asked for the way to the next song
static BOOL sg_sought;                // since the last look at the time
static BOOL sg_asked;                // the next song was asked for already, for this one's mark
// Spotify's clock against the engine's: seconds into the song at a position are position / rate + offset, in this generation.
static struct { BOOL known; unsigned generation; double offset, duration; } sg_clock;
static struct { BOOL known; unsigned generation; double beat, period, rate; } sg_pulse;   // sg_song's, for main; under sg_barLock
static double sg_begins;             // where the song's stretch begins, in seconds of the song
static double sg_joined;             // how far the tail was as the new song came in
// The tail's place in its song, for the bar: seconds into its stretch it begins at and lasts, the mark and the end.
static struct { double from, lasts, mark, to; } sg_tail;
static os_unfair_lock sg_barLock = OS_UNFAIR_LOCK_INIT;
static SGSingStemBar sg_bar;
// How its `at` goes on between two ticks, which a beat being heard holds up for seconds: by how far the loop is, or by what has played.
static struct { BOOL loop, late, goes; unsigned generation; double from, lasts, rate, mark, to; } sg_barRuns;   // and the mark and the end really gone by
// What the bar shows of a stretch, from its beginning on: where the mark and the end are moves by a bar or two as the beat is heard
// better, and nobody is to see that. The place in it is stretched to fit (onBar), so it is at the mark as the next song comes in.
static struct { BOOL known; NSInteger how; double begins, duration, mark, to, more; } sg_shown;   // `more`: what the stretch is longer by, for enough to be ahead at its mark
static atomic_bool sg_two, sg_may;   // two songs, or the way to the second; and SGSingMashupMayHold
// The music of another song under this one's voice.
// By URI, NSNull for a song without one; under itself.
static NSMutableDictionary<NSString *, id> *clips(void) {
    static NSMutableDictionary *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ all = [NSMutableDictionary dictionary]; });
    return all;
}
static NSArray<NSString *> *sg_likely;                  // main's
static BOOL sg_fetches;                                 // main's
static BOOL sg_frugal;                                  // main's: memory ran low, so only the next song's is kept, until the stem mode ends
static NSString *sg_under;                              // asked for, here; nil for none
static NSString *sg_likeliest;                          // here
static SGSingLoop *sg_underLoop;                        // made for the tempo of the song that plays, of sg_underOf
static NSString *sg_underOf;
static double sg_underPeriod;
// The way over by itself (or by a finger that holds next) with the next song's music in hand, its clip's: from the mark on that comes in
// under this song's voice a part at a time, at this song's tempo and in its key, and the next song itself where this one ends.
static atomic_bool sg_rush;                             // asked for now, rather than at the mark
static BOOL sg_auto;                                    // under way, with this song still Spotify's
static BOOL sg_blend;                                   // the tail is of the two already
static double sg_fromRest, sg_autoEnd;                  // positions: where its melody comes in, and the end
// The whole of it made in advance (SGSingBed.h) out of sg_underLoop, so many bars long, and by what plan.
static SGSingLoop *sg_bed;
static SGSingBedPlan sg_bedPlan;
static int sg_bedBars;
static BOOL sg_bedMaking, sg_underMaking;
static double sg_bedEntry;                              // the bed's first beat, in its frames
static unsigned sg_turned;                              // the parts of it that had their turn, a bit each
// This song's voice from where the tempo goes on, taken along with it: from 0.05 s before there, both channels, `sg_rideFrames` each.
static NSMutableData *sg_ride;
static uint64_t sg_rideFrames;
static SGSingLoop *sg_rideOf;                           // the bed it goes with
static BOOL sg_rides;                                   // and it is in the tail
static NSString *sg_goesTo;                             // the song the way over is to
static double sg_overAt;                                // where the mashup by hand began, a position
static double sg_aim;                                   // the bar the way over out of it is to begin at, 0 before one is picked
static BOOL sg_late;                                    // past the mark with the way over still to begin: the bar waits there
// Where songs are best come into, in seconds, by URI (SGSingStart.h); and the one that is coming: sought there once Spotify has it.
static NSMutableDictionary<NSString *, NSNumber *> *sg_starts;
static double sg_startAt;
static CFAbsoluteTime sg_soughtAt;
static unsigned sg_soughtFrom;
static BOOL sg_cut;                                     // the way over is a cut, with no beat shared
static unsigned sg_solo;             // the parts heard alone, 0 for all
static const double kByHand = 0.35;    // seconds a part given by hand takes
static unsigned sg_mask;             // the parts asked for, here
static int sg_kept_mix = -1;         // the mix kept for these two, -1 for none
// How the parts go over by themselves: from how far of the way on each does, and over how much of it. Bars are told apart from those by
// being 1 and more: that many before the end, and that many long.
typedef struct { double from[kSGSingMashParts], over[kSGSingMashParts]; } Way;
static const Way kWays[] = {
    // In SGSingMixPart's order: the vocals, the drums, the bass, the rest. The old song's bass is gone as the new one comes in, and a
    // third of the way on the new one's drops, its drums with it, on one beat (sg_rests).
    {{2, 0.36, 0, 0.36}, {2, 0.004, 0.004, 0.1}},      // the melody goes with the drop: for keys that do not go together
    {{2, 0.36, 0, 0.05}, {2, 0.004, 0.004, 0.6}},      // the melody all along
    {{2, 0.36, 0, 0}, {2, 0.004, 0.004, 0.36}},        // the melody first
};
static const float kHeadroom = 0.22f;
static const double kDrops = 0.36;
static unsigned sg_rests;            // parts of neither song for now, a bit each: taken up with sg_mask
static Way sg_way;
static double sg_joins;              // where in the tail the new song was to come in
static BOOL sg_hurry;                // the rest of the way at the next bar
static NSString *sg_uri, *sg_leftUri;   // the song that plays and the one the loop is of, here

static NSInteger setting(NSString *key) { return SGInt(key, 0); }

// The beats a change by hand waits for.
static double gridBeats(void) {
    static const double kGrid[] = {4, 1, 0, 0.5, 0.25};
    NSInteger how = SGInt(SGKeyStemSwap, 1);
    return SGEnabled(SGKeyStemSnap) ? kGrid[how < 0 || how > 4 ? 1 : how] : 0;
}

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

// The parts of what is heard that are the next song's, or under it, the other song's.
static unsigned nextParts(void) {
    const unsigned all = (1u << kSGSingMashParts) - 1;
    if (sg_now == SGSingStemOver) return sg_auto ? sg_turned & sg_mask : sg_mask;
    if (sg_now == SGSingStemCrossing) return sg_blend ? sg_turned : 0;
    return sg_now == SGSingStemMixed ? all & ~sg_mask : 0;
}

static void say(double progress, BOOL failed) {
    static double said = -1;
    static BOOL saidFailed;
    SGSingStemPhase phase = sg_now;
    static SGSingStemPhase saidPhase = -1;
    static NSUInteger saidRun;
    unsigned mask = sg_mask, next = nextParts();
    NSString *going = sg_goesTo;
    static unsigned saidMask, saidNext;
    if (saidRun == sg_running && fabs(progress - said) < 0.02 && (progress < 1 || said >= 1) && failed == saidFailed && phase == saidPhase && mask == saidMask && next == saidNext) return;
    said = progress, saidFailed = failed, saidPhase = phase, saidRun = sg_running, saidMask = mask, saidNext = next;
    onMain(^{
        sg_state = progress >= 1 || phase != SGSingStemAlone ? SGSingMashupOn : SGSingMashupGathering;
        sg_phase = phase;
        sg_progress = progress;
        sg_failed = failed;
        sg_parts = mask;
        sg_next = next;
        sg_going = going;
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

static SGSingClip *clipOf(NSString *uri);

static BOOL has(int part) {
    return sg_apart || part == kSGSingMashVocals || part == kSGSingMashRest;
}

// Any thread; `apart` as has() has it.
static SGSingLoop *roomFor(uint64_t frames, BOOL apart) {
    SGSingLoop *loop = [SGSingLoop new];
    for (int p = 0; p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2 && (apart || p == kSGSingMashVocals || p == kSGSingMashRest); c++) {
            if (!(loop->base.loop[p][c] = malloc((size_t)frames * sizeof(int16_t)))) return nil;
        }
    }
    loop->base.frames = frames;
    loop->base.gain = 1;
    return loop;
}

// Kept until the engine has let go of it (sweep).
static void keep(SGSingLoop *loop) {
    if (!loop) return;
    if (!sg_loops) sg_loops = [NSMutableArray array];
    loop.unusedSince = 0;
    if (![sg_loops containsObject:loop]) [sg_loops addObject:loop];
}

static SGSingLoop *newLoop(uint64_t frames) {
    SGSingLoop *loop = roomFor(frames, sg_apart);
    keep(loop);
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
    sg_song.start = sg_song.from = sg_song.keptTo = sg_song.settled = from;
}

// What the engine has separated since, into the two monos.
static void take(SGSingEnginePlace at) {
    static float room[8][8192];
    uint64_t most = (uint64_t)(kHeardMost * sg_rate);
    if (sg_tonesOf != sg_uri && ![sg_tonesOf isEqualToString:sg_uri]) {
        sg_tonesOf = sg_uri;
        memset(&sg_music, 0, sizeof sg_music);
        memset(&sg_voice, 0, sizeof sg_voice);
    }
    while (at.ready > sg_song.keptTo) {
        uint64_t count = MIN(at.ready - sg_song.keptTo, 8192);
        float *song[2] = {room[0], room[1]}, *parts[3][2] = {{room[2], room[3]}, {room[4], room[5]}, {room[6], room[7]}};
        if (!SGSingEngineCopy(sg_engine, sg_song.generation, sg_song.keptTo, count, song, parts, sg_apart ? 3 : 1)) {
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
            sg_whole[sg_song.heard + i] = (song[0][i] + song[1][i]) / 2;
            sg_rest[sg_song.heard + i] = (song[0][i] - parts[0][0][i] + song[1][i] - parts[0][1][i]) / 2;
        }
        // Its notes, those of the music without the drums, which have none.
        float *voice = room[2], *music = room[4];
        for (uint64_t i = 0; i < count; i++) {
            voice[i] = (parts[0][0][i] + parts[0][1][i]) / 2;
            music[i] = sg_rest[sg_song.heard + i] - (sg_apart ? (room[4][i] + room[5][i]) / 2 : 0);
        }
        SGSingTonesAdd(&sg_voice, voice, count, sg_rate);
        SGSingTonesAdd(&sg_music, music, count, sg_rate);
        sg_song.heard += count;
        sg_song.total += count;
        sg_song.keptTo += count;
        sg_moved = CFAbsoluteTimeGetCurrent();
    }
}

static void takeUpPulse(SGSingPulse pulse, uint64_t from, BOOL model, double heard, CFAbsoluteTime began) {
    // A song whose tempo was known stays at it when only the count is another, half or double.
    BOOL news = !sg_song.known || fabs(log2(pulse.period / sg_song.period)) > 0.01;
    sg_song.known = YES;
    sg_song.beat = (double)from + pulse.beat;
    sg_song.period = pulse.period;
    sg_song.settled = sg_song.keptTo;
    SGSingTonesNotes(sg_music.heard < 3 ? &sg_voice : &sg_music, sg_song.notes);
    if (news) SGLog(@"stems: %.1f beats a minute, %@, told %@ from %.1f s in %.0f ms", 60 * sg_rate / pulse.period, SGSingKeyText(SGSingKeyOf(sg_song.notes)),
                    model ? @"by the model" : @"without the model", heard / sg_rate, (CFAbsoluteTimeGetCurrent() - began) * 1000);
    keepFacts();
}

// The beat in all that is heard, at once and without the model, about `near` frames apart where that is known (0). NO where there is none to hear.
static BOOL hearQuick(double near) {
    SGSingPulse pulse;
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    if (!SGSingHearPulse(sg_rest, sg_song.heard, sg_rate, near, &pulse)) return NO;
    SGSingSharpenPulse(sg_rest, sg_song.heard, sg_rate, &pulse);
    takeUpPulse(pulse, sg_song.from, NO, sg_song.heard, began);
    return YES;
}

// A song with none to hear, a voice and a piano: what comes in under it has one of its own, the next song's where that is known.
static void keepNoBeat(void) {
    SGSingClip *clip = clipOf(sg_likeliest);
    sg_song.known = YES;
    sg_song.beat = (double)sg_song.from;
    sg_song.period = clip.heard ? clip->pulse.period * sg_rate / kSGSingRate : sg_rate / 2;
    sg_song.settled = sg_song.keptTo;
    SGSingTonesNotes(sg_music.heard < 3 ? &sg_voice : &sg_music, sg_song.notes);
    SGLog(@"stems: no beat to hear in this song, so it is counted at %.1f a minute", 60 * sg_rate / sg_song.period);
}

// By the model, which takes an iPhone seconds: away from this queue, whose ticks nothing may hold up, and taken up if the song is
// still alone by then.
static void hearByModel(void) {
    static atomic_bool busy;
    if (atomic_exchange(&busy, true)) return;
    uint64_t frames = sg_song.heard, from = sg_song.from, start = sg_song.start;
    double rate = sg_rate;
    unsigned generation = sg_song.generation;
    float *whole = malloc((size_t)frames * sizeof(float)), *rest = malloc((size_t)frames * sizeof(float));
    if (!whole || !rest) {
        free(whole);
        free(rest);
        atomic_store(&busy, false);
        return;
    }
    memcpy(whole, sg_whole, (size_t)frames * sizeof(float));
    memcpy(rest, sg_rest, (size_t)frames * sizeof(float));
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        SGSingPulse pulse;
        BOOL told = SGSingBeatModelHear(whole, frames, rate, &pulse);
        if (told) SGSingSharpenPulse(rest, frames, rate, &pulse);
        free(whole);
        free(rest);
        atomic_store(&busy, false);
        if (!told) return;
        dispatch_async(sg_queue, ^{
            if (sg_engine && sg_now == SGSingStemAlone && sg_song.begun && sg_song.generation == generation && sg_song.start == start) takeUpPulse(pulse, from, YES, frames, began);
        });
    });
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
    if ((sg_now != SGSingStemMixed && sg_now != SGSingStemOver) || !sg_loop || sg_cut) return;
    SGSingLoop *next = [SGSingLoop new];
    next.owner = sg_loop.owner ?: sg_loop;
    next->base = sg_loop->base;
    // The same beat of the loop as before, counted from the place just heard.
    double away = round((sg_song.beat - next->base.beat) / next->base.period);
    next->base.beat = sg_song.beat - (next->base.baked ? away : fmod(away, next->base.beats)) * sg_song.period;
    next->base.period = sg_song.period;
    [sg_loops addObject:next];
    sg_loop = next;
    SGSingEngineSetBase(sg_engine, &next->base);
}

#pragma mark - going over

static const unsigned kV = 1 << kSGSingMashVocals, kD = 1 << kSGSingMashDrums, kB = 1 << kSGSingMashBass, kR = 1 << kSGSingMashRest;

static void setMask(unsigned mask, double snap) {
    sg_mask = mask;
    SGSingEngineSetMashSnap(sg_engine, snap);
    SGSingEngineSetMashParts(sg_engine, mask | sg_rests << kSGSingMashRests);
}

// Bars from where the new song comes in to the old one's end.
static double barsShared(void) {
    return sg_loop ? fmax(1, (1 - sg_joins) * sg_loop->base.beats / 4) : 1;
}

static double startOf(int part) {
    double from = sg_way.from[part];
    return from >= 1 ? 1 - (from + 0.4) / fmax(from + 0.4, barsShared()) : from;
}

static void fadeAll(double seconds) {
    for (int p = 0; p < kSGSingMashParts; p++) SGSingEngineSetMashFade(sg_engine, p, seconds);
}

// The seconds each part takes, and the parts that are the old song's as the new one comes in.
static unsigned openWay(void) {
    double bars = barsShared(), bar = 4 * sg_loop->base.period / sg_rate;
    unsigned mask = 0;
    for (int p = 0; p < kSGSingMashParts; p++) {
        double over = sg_way.over[p];
        SGSingEngineSetMashFade(sg_engine, p, fmax(0.02, (over >= 1 ? fmin(over, bars / 2) - 0.1 : over * bars) * bar));
        if (startOf(p) > 0.001) mask |= 1u << p;
    }
    return mask;
}

BOOL SGSingMashupHolds(void) { return atomic_load(&sg_two) || sg_off || sg_solo; }
void SGSingMashupMayHold(BOOL may) { atomic_store(&sg_may, may); }

static void tellHold(SGSingEngine *engine) {
    if (engine) SGSingEngineSetHold(engine, SGSingMashupHolds() && atomic_load(&sg_may));
}

static void fadeAll(double seconds);

static void alone(void) {
    // With the old song over, what is still down for it would be silence: the new one is whole at once.
    if (sg_engine && sg_now == SGSingStemMixed && SGSingEngineLoopOver(sg_engine)) fadeAll(0.03);
    sg_now = SGSingStemAlone;
    atomic_store(&sg_two, false);
    tellHold(sg_engine);
    sg_under = nil;
    sg_cut = sg_auto = sg_blend = sg_rides = NO;
    sg_bed = nil;
    sg_ride = nil;
    sg_rideOf = nil;
    sg_turned = 0;
    sg_startAt = 0;
    sg_goesTo = nil;
    sg_aim = 0;
    sg_late = NO;
    SGSingEngineKeepTail(sg_engine, false);
    sg_hand = sg_hurry = NO;
    sg_kept_mix = -1;
    sg_rests = 0;
    setMask(0, 0);
    SGSingEngineSetMashOff(sg_engine, 0);
    SGSingEngineSetMashSolo(sg_engine, -1);
    sg_asked = NO;
    sg_loop = nil;
    SGSingEngineSetBase(sg_engine, NULL);
}

// Seconds into the song that plays at a position of the engine's, and back.
static double secondsAt(double position) { return position / sg_rate + sg_clock.offset; }
static double positionAt(double seconds) { return (seconds - sg_clock.offset) * sg_rate; }

typedef struct { BOOL marks; double mark, end, last; } Plan;   // positions; `last`, the last of the song that may be used

enum { kNoMix = 3 };
static NSInteger kindOfMix(void) {
    // While the model is on its way (a minute after each install) there are no parts to go over with, and no mark to go by unused.
    if (!atomic_load(&sg_may) && sg_now == SGSingStemAlone && !sg_auto) return kNoMix;
    NSInteger how = setting(SGKeyStemCross);
    return how < 0 || how > 3 ? 0 : how;
}

// A place in a stretch with its mark and its end at `mark` and `to`, in one that has them at `shownMark` and `shownTo`; -1 for no mark.
static double onBar(double at, double mark, double to, double shownMark, double shownTo) {
    if (mark > 0 && shownMark > 0) {
        if (at <= mark) return at * shownMark / mark;
        return shownMark + (at - mark) * (shownTo - shownMark) / fmax(to - mark, 0.1);
    }
    return to > 0 ? at * shownTo / to : at;
}

// Where the song that plays lets the next one in and is over, on its bars once they are known.
static Plan planNow(void) {
    NSInteger how = kindOfMix();
    double last = positionAt(fmax(sg_clock.duration - kLeavesEnd, 0)), from = positionAt(sg_begins);
    double end = kStretch[how].length > 0 ? fmin(from + (kStretch[how].length + sg_shown.more) * sg_rate, last) : last, shared = kStretch[how].shared * sg_rate;
    Plan plan = {how != kNoMix, end - shared, end, last};
    if (!sg_song.known) return plan;
    double bar = 4 * sg_song.period, bars = fmax(4, round(shared / bar));
    plan.end = sg_song.beat + floor((end - sg_song.beat) / bar + 0.3) * bar;
    plan.mark = plan.end - bars * bar;
    if (sg_auto) plan.marks = YES, plan.mark = sg_fromRest, plan.end = sg_autoEnd;
    return plan;
}

// Where the next song is come into, in seconds of it: 0 but in a mix of songs' best parts, and where that is known.
static double startNext(void) {
    NSInteger how = kindOfMix();
    NSString *next = sg_goesTo ?: sg_under ?: sg_likeliest;
    return next && how != kNoMix && kStretch[how].length > 0 && setting(SGKeyStemStart) == 0 ? sg_starts[next].doubleValue : 0;
}

// The seconds before the end of this song's stretch the next one is asked for.
static double readyIn(void) { return kGetsReady + (startNext() > 0 ? kGetsSought : 0); }

// Whether a mashup by hand is heard, whose song is the one to go over to.
static BOOL mashed(void) {
    return sg_now == SGSingStemOver && !sg_auto && sg_under && sg_underLoop && [sg_underOf isEqualToString:sg_under] && sg_loop && (sg_loop.owner ?: sg_loop) == sg_underLoop;
}

// Whether the next song's own music is there to go over with.
static BOOL blends(void) {
    if (sg_now == SGSingStemOver) return mashed();
    return sg_underLoop && sg_likeliest && [sg_underOf isEqualToString:sg_likeliest];
}

// Where the voice leaves: at the quietest fifth of a second from `from` to `latest`, the nearer the better, in frames of `voice`.
static uint64_t breathIn(const int16_t *voice, uint64_t from, uint64_t latest) {
    const uint64_t piece = (uint64_t)(0.02 * sg_rate), wide = 10;
    if (latest < from + (wide + 2) * piece) return latest;
    uint64_t count = (latest - from) / piece, best = latest;
    double least = INFINITY, sum = 0;
    double *loud = calloc((size_t)count, sizeof(double));
    for (uint64_t k = 0; loud && k < count; k++) {
        for (uint64_t i = from + k * piece; i < from + (k + 1) * piece; i++) loud[k] += voice[i] * (double)voice[i];
        sum += loud[k] - (k >= wide ? loud[k - wide] : 0);
        double far = (double)(count - 1 - k) / (double)count, cost = sqrt(fmax(sum, 0)) * (1 + 0.5 * far) + 2000 * far;
        if (k + 1 >= wide && cost < least) least = cost, best = from + (k + 1 - wide / 2) * piece;
    }
    free(loud);
    return best;
}

// The voice from `lo` to `hi` leaves at a breath from `heard` on, and its last beat goes into an echo on the half beats that dies away.
static void leaveOff(int16_t *const voice[2], uint64_t frames, uint64_t lo, uint64_t heard, uint64_t hi, double period) {
    const uint64_t bar = (uint64_t)(4 * period), fade = (uint64_t)(0.09 * sg_rate), leaves = breathIn(voice[0], MAX(heard, hi > bar ? hi - bar : 0), hi);
    if (leaves <= lo + fade || leaves > hi) return;
    const uint64_t thrown = MIN((uint64_t)period, leaves - lo), every = (uint64_t)(period / 2);
    float *sent = calloc((size_t)thrown + 1, sizeof(float));
    for (int c = 0; c < 2 && sent; c++) {
        float low = 0, lower = 0, by = (float)(1 - exp(-2 * M_PI * 3200 / sg_rate)), under = (float)(1 - exp(-2 * M_PI * 250 / sg_rate)), loud = 0.5f;
        for (uint64_t i = 0; i < thrown; i++) {
            float x = voice[c][leaves - thrown + i] * fminf(1, 3.0f * (float)i / (float)thrown);
            low += (x - low) * by;
            lower += (low - lower) * under;
            sent[i] = low - lower;
        }
        for (uint64_t i = leaves - fade; i < hi; i++) voice[c][i] = i < leaves ? (int16_t)(voice[c][i] * (float)(leaves - i) / (float)fade) : 0;
        for (int k = 1; k <= 7; k++, loud *= 0.58f) {
            for (uint64_t i = 0; i < thrown; i++) {
                uint64_t to = leaves - thrown + i + (uint64_t)k * every;
                if (to < leaves || to >= frames) continue;
                float end = fminf(1, (float)(thrown - i) / 400.0f);
                voice[c][to] = (int16_t)fmaxf(-32000, fminf(voice[c][to] + sent[i] * loud * end, 32000));
            }
        }
    }
    free(sent);
}

// The rest of the two together: the bed that is heard already, and under its voices' place all that is left of this song, as far as that
// is separated: its bass and its melody to where they have their turn, and its voice to where that is over, through the glide where
// there was the time to take it along.
static SGSingLoop *restOfBoth(SGSingEnginePlace at, double *joins) {
    if (!sg_song.known || at.generation != sg_song.generation || !sg_clock.known || sg_clock.generation != at.generation) return nil;
    if (!sg_loop || !sg_loop->base.baked) return nil;
    const SGSingBase *bed = &sg_loop->base;
    const SGSingBedPlan plan = sg_bedPlan;
    const uint64_t frames = bed->frames;
    const double pace = (double)bed->frames / bed->beats / bed->period, now = (double)at.played;
    SGSingLoop *tail = [SGSingLoop new];
    tail.owner = sg_loop.owner ?: sg_loop;
    tail->base = *bed;
    tail.voice = [NSMutableData dataWithLength:2 * (size_t)frames * sizeof(int16_t)];
    if (!tail.voice) return nil;
    int16_t *const voice[2] = {tail.voice.mutableBytes, (int16_t *)tail.voice.mutableBytes + frames};
    // From here on frame for frame, as the voice goes: from the place the engine has it at now.
    tail->base.entry = bed->entry + (now - bed->beat) * (pace - 1);
    tail->base.beats = (double)frames / bed->period;
    const double zero = bed->beat - tail->base.entry;   // the position of its first frame
    uint64_t first = MAX(at.base, at.played - MIN(at.played, (uint64_t)(0.2 * sg_rate)));
    if ((double)first < zero) first = (uint64_t)ceil(zero);
    const uint64_t spare = (uint64_t)(0.05 * sg_rate), ready = at.ready > spare ? at.ready - spare : 0, glides = (uint64_t)llround(bed->entry + SGSingBedPlace(&plan, plan.glide));
    const uint64_t goes = (uint64_t)fmax(0, zero + (double)glides), over = (uint64_t)(0.02 * sg_rate);
    sg_rides = sg_ride && sg_rideOf == tail.owner && ready >= goes && first + spare < goes;
    static float room[8][8192];
    float *song[2] = {room[0], room[1]}, *parts[3][2] = {{room[2], room[3]}, {room[4], room[5]}, {room[6], room[7]}};
    uint64_t last = MIN(goes, ready);
    if (last > first + (uint64_t)(0.3 * sg_rate)) {
        for (uint64_t from = first; from < last;) {
            uint64_t count = MIN(last - from, 8192), to = (uint64_t)llround((double)from - zero);
            if (to + count > frames || !SGSingEngineCopy(sg_engine, at.generation, from, count, song, parts, 1)) return nil;
            for (int c = 0; c < 2; c++) for (uint64_t i = 0; i < count; i++) voice[c][to + i] = packed(parts[0][c][i]);
            from += count;
        }
        uint64_t ends = MIN((uint64_t)llround((double)last - zero), frames);
        if (sg_rides) {
            // What was made begins 0.05 s before the tempo goes, over which the one goes over into the other.
            const uint64_t lead = (uint64_t)(0.05 * sg_rate), begins = glides - lead;
            const float *ride = sg_ride.bytes;
            for (int c = 0; c < 2; c++) {
                for (uint64_t i = lead - over; i < sg_rideFrames && begins + i < frames; i++) {
                    float in = fminf(1, (float)(i - (lead - over)) / (float)over), was = i < lead ? voice[c][begins + i] * (1.0f / kSGSingLoopScale) : 0;
                    voice[c][begins + i] = packed(was * (1 - in) + ride[(uint64_t)c * sg_rideFrames + i] * in);
                }
            }
            ends = MIN(begins + sg_rideFrames, frames);
        }
        leaveOff(voice, frames, (uint64_t)llround((double)first - zero), (uint64_t)llround(now - zero) + (uint64_t)(0.3 * sg_rate), ends, sg_rides ? plan.own * plan.rate / kSGSingRate : bed->period);
    }
    // Its bass and its melody, down as the engine takes them down (mashGains).
    const double early = kEarly * sg_rate, bass = zero + bed->entry + plan.turns[kSGSingMashBass] * bed->period - early, melody = zero + bed->entry + plan.turns[kSGSingMashRest] * bed->period - early, fade = plan.fade * bed->period;
    const uint64_t gone = (uint64_t)fmax(0, ceil(melody + fade)), until = MIN(gone, ready);
    const double cut = until < gone ? 0.4 * sg_rate : 0;
    for (uint64_t from = first; from < until;) {
        uint64_t count = MIN(until - from, 8192), to = (uint64_t)llround((double)from - zero);
        if (to + count > frames || !SGSingEngineCopy(sg_engine, at.generation, from, count, song, parts, sg_apart ? 3 : 1)) break;
        for (uint64_t i = 0; i < count; i++) {
            const double place = (double)(from + i);
            float high = place <= melody ? 1 : cosf((float)(fmin(1, (place - melody) / fade) * M_PI_2)), low = place <= bass ? 1 : cosf((float)(fmin(1, (place - bass) / (0.018 * sg_rate)) * M_PI_2));
            if (cut > 0) high *= (float)fmin(1, ((double)until - place) / cut), low *= (float)fmin(1, ((double)until - place) / cut);
            for (int c = 0; c < 2; c++) {
                float rest = song[c][i] - parts[0][c][i] - (sg_apart ? parts[1][c][i] + parts[2][c][i] : 0);
                float all = voice[c][to + i] * (1.0f / kSGSingLoopScale) + high * rest + (sg_apart ? low * parts[2][c][i] : 0);
                voice[c][to + i] = packed(all);
            }
        }
        from += count;
    }
    for (int c = 0; c < 2; c++) tail->base.loop[kSGSingMashVocals][c] = voice[c];
    tail->base.generation = at.generation;
    tail->base.from = first;
    tail->base.carries = true;
    keep(tail);
    const double enters = bed->entry + SGSingBedPlace(&plan, plan.join);
    *joins = sg_joins = enters / (double)frames;
    sg_tail.from = secondsAt(zero) - sg_begins;
    sg_tail.lasts = (double)frames / sg_rate;
    sg_tail.mark = secondsAt(sg_fromRest) - sg_begins;
    sg_tail.to = secondsAt(zero + enters) - sg_begins;
    return tail;
}

// The song that plays from the bar it is in on, taken out of what is separated ahead, as a loop that is played once: up to the end
// planned, or as far as there is, in whole bars. `joins`, where in it the next song is to come in.
static SGSingLoop *restOfSong(SGSingEnginePlace at, SGSingLeave how, double *joins) {
    if (!sg_song.known || at.generation != sg_song.generation || !sg_clock.known || sg_clock.generation != at.generation) return nil;
    double bar = 4 * sg_song.period;
    Plan plan = planNow();
    double begins = sg_song.beat + floor(((double)at.played - sg_song.beat) / bar) * bar;
    double farthest = sg_song.beat + floor((fmin((double)at.ready, plan.last) - sg_song.beat) / bar) * bar, end = fmin(plan.end, farthest);
    // Asked for with the end near, or by a skip, it has a stretch of its own.
    if (how != SGSingLeaveSkip && end < at.played + (kGetsReady + 5) * sg_rate) end = farthest;
    if (how == SGSingLeaveSkip) end = fmin(farthest, begins + ceil(((double)at.played + kGetsReady * sg_rate - begins) / bar) * bar + 7 * bar);
    if (end < at.played + kLeastShared * sg_rate) return nil;
    uint64_t frames = (uint64_t)llround(end - begins);
    SGSingLoop *loop = newLoop(frames);
    if (!loop) return nil;
    for (int p = 0; p < kSGSingMashParts; p++) for (int c = 0; c < 2 && has(p); c++) memset(loop->base.loop[p][c], 0, (size_t)frames * sizeof(int16_t));
    // What of the bar the rings no longer have was played already, and is not played again.
    int64_t first = llround(begins), have = MAX(first, (int64_t)at.base);
    have = MAX(have, (int64_t)at.played - (int64_t)(0.2 * sg_rate));
    static float room[8][8192];
    int stems = sg_apart ? 3 : 1;
    for (int64_t from = have; from < first + (int64_t)frames;) {
        uint64_t count = MIN((uint64_t)(first + (int64_t)frames - from), 8192), to = (uint64_t)(from - first);
        float *song[2] = {room[0], room[1]}, *parts[3][2] = {{room[2], room[3]}, {room[4], room[5]}, {room[6], room[7]}};
        if (!SGSingEngineCopy(sg_engine, at.generation, (uint64_t)from, count, song, parts, stems)) return nil;
        for (int c = 0; c < 2; c++) {
            for (uint64_t i = 0; i < count; i++) {
                float rest = song[c][i];
                for (int p = 0; p < stems; p++) {
                    rest -= parts[p][c][i];
                    loop->base.loop[p][c][to + i] = packed(parts[p][c][i]);
                }
                loop->base.loop[kSGSingMashRest][c][to + i] = packed(rest);
            }
        }
        from += (int64_t)count;
    }
    loop->base.beats = round((end - begins) / sg_song.period);
    loop->base.period = sg_song.period;
    loop->base.beat = begins;
    loop->base.generation = at.generation;
    // Round again it goes from the first bar that is there from its beginning on, eight at the most.
    double whole = (double)frames - bar * ceil(fmax(0, (double)have - begins) / bar - 0.001);
    loop->base.again = whole >= bar ? fmin(whole, 8 * bar) : 0;
    double mark = how == SGSingLeaveAuto ? fmin(plan.mark, end - 4 * bar) : 0;
    *joins = sg_joins = fmax(0, (mark - begins) / (double)frames);
    sg_tail.from = secondsAt(begins) - sg_begins;
    sg_tail.lasts = (double)frames / sg_rate;
    // Asked for, the next song comes in as soon as it can, which is about this far off.
    sg_tail.mark = secondsAt(how == SGSingLeaveAuto ? fmax(mark, (double)at.played) : (double)at.played + kGetsReady * sg_rate) - sg_begins;
    sg_tail.to = secondsAt(end) - sg_begins;
    if (sg_tail.mark > sg_tail.to - 1) sg_tail.mark = -1;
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
    if (sg_blend) {
        // By its end it is at the new song's tempo and in its key: that song comes in there, a bar of its own on a bar of it, and takes
        // each part over on the first beat of that bar.
        const double enters = sg_joins * (double)tail->base.frames, bar = 4 * sg_song.period, ahead = fmax(0, fmod(sg_song.beat - (double)sg_song.start, bar));
        SGSingLoop *last = [SGSingLoop new];
        last.owner = tail.owner ?: tail;
        last.voice = tail.voice;
        last->base = tail->base;
        last->base.entry = enters;
        last->base.beat = sg_song.beat;
        last->base.period = sg_song.period;
        last->base.beats = (double)tail->base.frames / sg_song.period;
        last->base.from = sg_song.start;
        last->base.generation = sg_song.generation;
        memset(last->base.turns, 0, sizeof last->base.turns);
        keep(last);
        sg_loop = last;
        sg_cut = NO;
        sg_kept_mix = -1;
        sg_rests = 0;
        SGSingEngineSetGlide(sg_engine, 1, 1);
        // What it has before its first beat is heard over the bar before.
        SGSingEngineSetTailJoins(sg_engine, fmax(0, enters - ahead) / (double)tail->base.frames);
        // What is left of the old voice is its echo.
        SGSingEngineSetMashFade(sg_engine, kSGSingMashVocals, bar / sg_rate);
        SGSingEngineSetMashFade(sg_engine, kSGSingMashRest, bar / sg_rate);
        SGSingEngineSetMashFade(sg_engine, kSGSingMashDrums, 0.018);
        SGSingEngineSetMashFade(sg_engine, kSGSingMashBass, 0.018);
        setMask(0, 4);
        const SGSingBase *only = &last->base;
        SGSingEngineSetSteps(sg_engine, &only, 1);
        SGLog(@"stems: the next song comes in at its own %.1f beats a minute, %.2f s of it before its first bar", 60 * sg_rate / sg_song.period, ahead / sg_rate);
        return;
    }
    double own = SGSingFoldPeriod(tail->base.period, sg_song.period), beats = round((double)tail->base.frames / own), off = sg_song.period / own - 1;
    // Half as many beats for a song felt at half the tempo: whole bars all the same.
    if (fabs(remainder(beats, 4)) > 0.01) own = tail->base.period, beats = tail->base.beats, off = sg_song.period / own - 1;
    int between = fabs(off) > kMostSlide ? 0 : MIN(kSGSingMostSteps - 1, (int)ceil(fabs(off) / kStep) - 1);
    between = MAX(0, between);
    // With the output stretched the old song goes at the new one's tempo from the first step on, and both are heard at the old one's; from
    // there the two go over to the new one's together, for most of the time they share.
    BOOL glides = SGSingEngineGlides(sg_engine) && fabs(off) <= kMostSlide;
    if (glides) between = 0;
    SGSingEngineSetGlide(sg_engine, glides ? sg_song.period / own : 1, fmax(4, fmin(0.8 * (1 - sg_joins) * beats * sg_song.period / sg_rate, 18)));
    // Two tempos too far apart to share one, and nothing of the new song in hand but itself: nothing is stretched. The old one goes on
    // to its last bar, the new one begins there, and that one is gone within it. At other tempos the old song keeps its key to the end: a voice that jumps to another is heard as a fault.
    sg_cut = fabs(off) > kMostSlide;
    if (sg_cut) {
        SGSingLoop *cut = [SGSingLoop new];
        cut.owner = tail.owner ?: tail;
        cut->base = tail->base;
        cut->base.beat = cut->base.from = sg_song.start;
        cut->base.generation = sg_song.generation;
        [sg_loops addObject:cut];
        sg_loop = cut;
        SGSingEngineSetGlide(sg_engine, 1, 1);
        SGSingEngineSetTailJoins(sg_engine, fmax(sg_joins, 1 - 4 / tail->base.beats));
        fadeAll(3 * tail->base.period / sg_rate);
        SGSingEngineSetMashFade(sg_engine, kSGSingMashBass, 0.05);
        SGSingEngineSetMashFade(sg_engine, kSGSingMashDrums, 0.05);
        setMask(0, 0);
        const SGSingBase *only = &cut->base;
        SGSingEngineSetSteps(sg_engine, &only, 1);
        SGLog(@"stems: %.1f and %.1f beats a minute are too far apart, so it cuts on the bar", 60 * sg_rate / own, 60 * sg_rate / sg_song.period);
        return;
    }
    int shift = 0;
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    float *guide = monoOf(&tail->base);
    const SGSingBase *steps[kSGSingMostSteps];
    SGSingLoop *last = nil;
    int made = 0;
    double loud = loudness(sg_rest, sg_song.heard);
    float gain = sg_loudOf > 0 && loud > 0 ? (float)fmax(0.6, fmin(pow(loud / sg_loudOf, 0.7), 1.4)) : 1;
    for (int i = 1; guide && i <= between + 1; i++) {
        BOOL ends = i == between + 1;
        double period = glides ? sg_song.period : own + (sg_song.period - own) * i / (between + 1);
        uint64_t frames = (uint64_t)llround(beats * period);
        SGSingLoop *loop = newLoop(frames);
        if (!loop) break;
        const int16_t *from[2 * kSGSingMashParts];
        int16_t *to[2 * kSGSingMashParts];
        int channels = 0;
        for (int p = 0; p < kSGSingMashParts; p++) {
            for (int c = 0; c < 2 && has(p); c++) from[channels] = tail->base.loop[p][c], to[channels++] = loop->base.loop[p][c];
        }
        if (!SGSingStretchLoop(guide, from, channels, tail->base.frames, to, frames, (double)shift * i / (between + 1), sg_rate)) break;
        loop->base.beats = beats;
        loop->base.period = period;
        loop->base.headroom = tail->base.headroom;
        loop->base.again = tail->base.again * (double)frames / (double)tail->base.frames;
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
    sg_kept_mix = sg_how == SGSingLeaveMash ? keptMix(pairOf(sg_leftUri, sg_uri)) : -1;
    sg_loop = last;
    if (sg_how == SGSingLeaveMash) {
        // Asked for: all but the voice within a bar.
        sg_way = (Way){{2, 0, 0, 0}, {2, 0, 0, 0}};
        setMask(openWay(), 4);
        for (int p = kSGSingMashDrums; p < kSGSingMashParts; p++) SGSingEngineSetMashFade(sg_engine, p, p == kSGSingMashBass ? 0.05 : 3 * sg_song.period / sg_rate);
    } else {
        // Two melodies are only left to run into each other where they are in keys that go together.
        BOOL agree = SGSingFactsAgree(SGSingFactsOf(sg_leftUri), SGSingFactsOf(sg_uri)) || SGSingKeysAgree(SGSingKeyOf(sg_tailNotes), SGSingKeyOf(sg_song.notes));
        int way = agree ? (int)arc4random_uniform(3) : 0;
        sg_way = kWays[way];
        // The instruments are one where the model does not tell them apart.
        if (!sg_apart) for (int p = kSGSingMashDrums; p < kSGSingMashParts; p++) sg_way.from[p] = 0, sg_way.over[p] = 0.6;
        sg_rests = sg_apart ? kB : 0;
        setMask(openWay(), 4);
        SGLog(@"stems: goes over with the melody %@", way == 0 ? @"at the drop" : way == 1 ? @"all along" : @"first");
    }
    SGSingEngineSetSteps(sg_engine, steps, (unsigned)made);
    SGLog(@"stems: from %.1f beats a minute to %.1f in %d steps, %+d semitones, made in %.0f ms", 60 * sg_rate / own, 60 * sg_rate / sg_song.period, made, shift,
          (CFAbsoluteTimeGetCurrent() - began) * 1000);
}

static SGSingClip *clipOf(NSString *uri) {
    if (!uri) return nil;
    @synchronized (clips()) {
        id clip = clips()[uri];
        return [clip isKindOfClass:SGSingClip.class] ? clip : nil;
    }
}

// Where in a bar the hits are, in sixteenths: of the low end in the first half, of all above it in the second. Each half about 0 and of length 1.
static BOOL patternOf(float (^at)(uint64_t), uint64_t frames, double beat, double period, double rate, float into[32]) {
    double cell = period / 4, bar = 4 * period, first = fmod(beat, bar);
    if (first < 0) first += bar;
    int bars = (int)fmin(12, floor(((double)frames - first) / bar));
    if (bars < 2) return NO;
    double sums[2][16] = {{0}}, before[2] = {0};
    float low = 0, by = (float)(1 - exp(-2 * M_PI * 150 / rate));
    for (int k = 0; k < bars * 16; k++) {
        double loud[2] = {0};
        // The first half of the sixteenth, a little early: an attack is heard there, and what rings on is in the one before too.
        uint64_t from = (uint64_t)fmax(0, first + (k - 0.1) * cell), to = MIN(frames, (uint64_t)(first + (k + 0.9) * cell));
        for (uint64_t i = from; i < to; i++) {
            float x = at(i);
            low += (x - low) * by;
            if ((double)(i - from) > 0.5 * cell) continue;
            loud[0] += low * low, loud[1] += (x - low) * (x - low);
        }
        for (int b = 0; b < 2; b++) {
            double now = sqrt(loud[b]);
            sums[b][k % 16] += fmax(0, now - before[b]);
            before[b] = now;
        }
    }
    for (int b = 0; b < 2; b++) {
        double mean = 0, size = 0;
        for (int k = 0; k < 16; k++) mean += sums[b][k] / 16;
        for (int k = 0; k < 16; k++) size += (sums[b][k] - mean) * (sums[b][k] - mean);
        for (int k = 0; k < 16; k++) into[16 * b + k] = size > 0 ? (float)((sums[b][k] - mean) / sqrt(size)) : 0;
    }
    return YES;
}

// The beats the clip's bar is turned by, 0 to 3, for its kick and snare to fall where this song's own do: the voice was sung to those.
static int turnOf(SGSingClip *clip, double own) {
    float mine[32], theirs[32];
    const float *rest = sg_rest;
    if (!patternOf(^float(uint64_t i) { return rest[i]; }, sg_song.heard, sg_song.beat - (double)sg_song.from, sg_song.period, sg_rate, mine)) return 0;
    int16_t *const (*parts)[2] = (int16_t *const (*)[2])clip->parts;
    if (!patternOf(^float(uint64_t i) {
        return (parts[kSGSingMashDrums][0][i] + parts[kSGSingMashBass][0][i] + parts[kSGSingMashRest][0][i]) * (1.0f / kSGSingLoopScale);
    }, clip->frames, clip->pulse.beat, own, kSGSingRate, theirs)) return 0;
    int best = 0;
    float most = -INFINITY;
    for (int turn = 0; turn < 4; turn++) {
        float like = turn ? -0.25f : 0;   // the first beat as it was told, unless another is clearly better
        for (int b = 0; b < 2; b++) for (int k = 0; k < 16; k++) like += mine[16 * b + k] * theirs[16 * b + (k + 4 * turn) % 16];
        if (like > most) most = like, best = turn;
    }
    if (best) SGLog(@"stems: the other song's bar is turned by %d beats, onto this one's hits", best);
    return best;
}

// What a loop of a clip is to be made as: found here, where the song that plays is known, and made away from here (loopMade), as it
// takes a phone a second or two, in which nothing else would be told or asked for.
typedef struct {
    double rate, period, own, first, target;   // target: the song's beat at kSGSingRate
    double shift;
    int bar, bars;
    float gain, headroom;
    BOOL apart;
} Making;

// Eight bars of the clip, or four, where its beat is loudest, at the tempo of the song that plays and in a key that goes with it. No bars where it has none.
// The semitones another song's music is to be shifted by under this one's voice.
static double shiftOf(SGSingClip *clip) {
    NSInteger keys = setting(SGKeyStemKey);
    if (keys == 2) return 0;
    // Left to its speed, as a record is: higher the faster it goes.
    if (keys == 3) return 12 * log2(SGSingFoldPeriod(clip->pulse.period, sg_song.period * kSGSingRate / sg_rate) * sg_rate / kSGSingRate / sg_song.period);
    double shift = SGSingTonesShift(&clip->tones, &sg_music, &sg_voice, keys == 1, NULL);
    return fabs(shift) > 4.5 ? SGSingTonesShift(&clip->tones, &sg_music, &sg_voice, false, NULL) : shift;   // the nearest that goes well, rather than a toy's sound
}

static Making makingOf(SGSingClip *clip) {
    Making making = {.rate = sg_rate, .period = sg_song.period, .apart = sg_apart, .headroom = kHeadroom};
    making.target = sg_song.period * kSGSingRate / sg_rate;
    making.own = SGSingFoldPeriod(clip->pulse.period, making.target);
    double bar = 4 * making.own;
    making.first = fmod(clip->pulse.beat + turnOf(clip, making.own) * making.own, bar);
    int all = (int)floor(((double)clip->frames - making.first) / bar), bars = all >= 8 ? 8 : all >= 4 ? 4 : all >= 2 ? 2 : 0;
    double most = -1;
    for (int k = 0; bars && k + bars <= all; k++) {
        double loud = 0;
        for (uint64_t i = (uint64_t)(making.first + k * bar), end = (uint64_t)(making.first + (k + bars) * bar); i < end; i += 32) {
            loud += abs(clip->parts[kSGSingMashDrums][0][i]) + abs(clip->parts[kSGSingMashBass][0][i]) + abs(clip->parts[kSGSingMashRest][0][i]) / 2;
        }
        if (loud > most) most = loud, making.bar = k;
    }
    making.bars = bars;
    making.shift = shiftOf(clip);
    // As loud under this voice as under its own, song for song, and a little over: a beat is felt before it is heard. By the music
    // alone, a quiet stretch of this song made it a whisper.
    double song = loudness(sg_whole, sg_song.heard);
    making.gain = clip.loud > 0 && song > 0 ? (float)fmax(0.85, fmin(1.2 * song / clip.loud, 1.6)) : 1.2f;
    return making;
}

// Any thread. Each part by the way that suits it (SGSingStretch.h): a drum is struck as it was played, only sooner or later.
static SGSingLoop *loopMade(SGSingClip *clip, Making making) {
    const double bar = 4 * making.own, begins = making.first + making.bar * bar, pace = making.own / making.target, ratio = making.rate / kSGSingRate;
    const uint64_t made = (uint64_t)llround(4 * making.bars * making.target), out = (uint64_t)llround(4 * making.bars * making.period), clipFrames = clip->frames;
    // Made with a little of what comes before it, which its end goes over into: round it goes with no seam.
    const uint64_t lead = 4410, count = lead + made;
    SGSingLoop *loop = roomFor(out, making.apart);
    if (!loop) return nil;
    __block atomic_bool failed = false;
    int16_t *(*into)[2] = loop->base.loop;
    dispatch_apply(kSGSingMashParts, DISPATCH_APPLY_AUTO, ^(size_t p) {
        if (!into[p][0]) return;
        float *in = malloc(2 * (size_t)clipFrames * sizeof(float)), *room = malloc((size_t)(2 * count + out) * sizeof(float));
        if (!in || !room) {
            failed = true;
        } else {
            const float *const from[2] = {in, in + clipFrames};
            float *const to[2] = {room, room + count}, *other = room + 2 * count;
            for (int c = 0; c < 2; c++) for (uint64_t i = 0; i < clipFrames; i++) in[(uint64_t)c * clipFrames + i] = clip->parts[p][c][i] * (1.0f / kSGSingLoopScale);
            SGSingMap source = ^double(double frame) { return begins + (frame - (double)lead) * pace; };
            SGSingMap output = ^double(double frame) { return (frame - begins) / pace + (double)lead; };
            if (!(p == kSGSingMashDrums ? SGSingStretchDrums(from, clipFrames, source, output, to, count, kSGSingRate) : SGSingStretchMelody(from, clipFrames, source, making.shift, to, count, kSGSingRate))) failed = true;
            const uint64_t over = MIN(lead, (uint64_t)1100);   // 25 ms
            for (int c = 0; c < 2 && !failed; c++) {
                const float *sound = to[c] + lead;
                for (uint64_t i = 0; begins > (double)over * pace && i < over; i++) {
                    float goes = (float)(i + 1) / (float)over;
                    to[c][lead + made - over + i] = to[c][lead + made - over + i] * (1 - goes) + to[c][lead - over + i] * goes;
                }
                // For an output at another rate.
                if (made != out) {
                    if (!SGSingResample(sound, made, 1 / ratio, other, out)) failed = true;
                    sound = other;
                }
                for (uint64_t i = 0; i < out; i++) into[p][c][i] = packed(sound[i]);
            }
        }
        free(in);
        free(room);
    });
    if (failed) return nil;
    loop->base.beats = 4 * making.bars;
    loop->base.period = making.period;
    loop->base.gain = making.gain;
    loop->base.headroom = making.headroom;
    loop->base.repeats = true;
    return loop;
}

static SGSingBedPlan sg_underPlan;   // what a way over out of sg_underLoop goes by; its beats are for makeBed to say

static void makeUnder(NSString *uri, SGSingClip *clip) {
    if (sg_underMaking) return;
    Making making = makingOf(clip);
    if (!making.bars) {
        clip.failed = YES, clip.heard = NO;
        return;
    }
    sg_underMaking = YES;
    unsigned generation = sg_song.generation;
    NSUInteger run = sg_running;
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        SGSingLoop *made = loopMade(clip, making);
        dispatch_async(sg_queue, ^{
            sg_underMaking = NO;
            if (run != sg_running || !sg_engine) return;
            if (!made) {
                clip.failed = YES, clip.heard = NO;
                return;
            }
            if (generation != sg_song.generation || !sg_song.known) return;   // of a song that is not the one that plays now
            made->base.beat = sg_song.beat;
            sg_underLoop = made;
            sg_underOf = uri;
            sg_underPeriod = making.period;
            sg_bed = nil;
            sg_underPlan = (SGSingBedPlan){.rate = making.rate, .period = making.period, .own = making.own, .first = making.first, .shift = making.shift, .bar = making.bar, .bars = making.bars, .gain = making.gain};
            sg_shifted = making.shift;
            sg_shiftedAt = CFAbsoluteTimeGetCurrent();
            SGLog(@"stems: %d bars of another song's music, from %.1f beats a minute to %.1f, %+.2f semitones, made in %.0f ms", making.bars, 60 * kSGSingRate / making.own,
                  60 * making.rate / making.period, making.shift, (CFAbsoluteTimeGetCurrent() - began) * 1000);
        });
    });
}

// The way over that many bars long, made and kept until it begins.
// `phase`, the beat of the loop it goes on from where that is heard already; -1 where it is not.
static void makeBed(int bars, int phase) {
    if (sg_bedMaking || !sg_underLoop) return;
    SGSingLoop *from = sg_underLoop;
    SGSingClip *clip = clipOf(sg_underOf);
    if (!clip) return;
    SGSingBedPlan plan = sg_underPlan;
    plan.period = from->base.period;
    plan.on = phase >= 0;
    plan.phase = MAX(0, phase);
    SGSingBedTurns(&plan, bars, clip.apart && from->base.loop[kSGSingMashDrums][0]);
    sg_bedMaking = YES;
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        SGSingLoop *bed = [SGSingLoop new];
        BOOL made = SGSingBedMake(clip, &from->base, &plan, &bed->base);
        dispatch_async(sg_queue, ^{
            sg_bedMaking = NO;
            if (!sg_engine || from != sg_underLoop) return;
            if (!made) {
                SGLog(@"stems: no memory for the way to the next song");
                clip.failed = YES, clip.heard = NO;
                sg_underLoop = nil;
                return;
            }
            sg_bed = bed;
            sg_bedPlan = plan;
            sg_bedBars = bars;
            SGLog(@"stems: the way to the next song is made, %d bars%@, its bass after %d and its drums after %d, to its own tempo from beat %d on, in its own key from %d on, in %.0f ms", bars,
                  plan.on ? @" out of the mashup" : @"", plan.turns[kSGSingMashBass] / 4, plan.turns[kSGSingMashDrums] / 4, plan.glide, plan.key,
                  (CFAbsoluteTimeGetCurrent() - began) * 1000);
        });
    });
}

// It begins at `from`, a bar of the song that plays: what of that goes there is told to the engine now.
static void goOver(double from, const char *why) {
    SGSingLoop *bed = sg_bed;
    sg_bed = nil;
    bed->base.beat = from;
    bed->base.period = sg_song.period;
    // Out of the mashup that one plays up to the very bar, and this goes on with it.
    const BOOL out = sg_bedPlan.on;
    bed->base.from = (uint64_t)fmax(0, out ? from : from - bed->base.entry);
    bed->base.generation = sg_song.generation;
    keep(bed);
    sg_loop = bed;
    sg_auto = YES;
    sg_fromRest = from;
    sg_autoEnd = from + SGSingBedPlace(&sg_bedPlan, sg_bedPlan.join);
    sg_bedEntry = bed->base.entry;
    sg_turned = out ? sg_mask : 0;
    sg_goesTo = sg_underOf;
    sg_under = nil;
    sg_aim = 0;
    sg_ride = nil;
    sg_rideOf = nil;
    sg_rides = NO;
    NSString *to = sg_goesTo;
    onMain(^{
        sg_going = to;
        sg_byHand = NO;
        tell();
    });
    atomic_store(&sg_rush, false);
    atomic_store(&sg_two, true);
    tellHold(sg_engine);
    SGSingEngineSetGlide(sg_engine, 1, 1);
    SGSingEngineSetMashOff(sg_engine, 0);
    // Each part of this song goes as the next one's has its turn (SGSingBase's turns): the drums and the bass on that beat, the melody over some bars.
    SGSingEngineSetMashFade(sg_engine, kSGSingMashVocals, 0.1);
    SGSingEngineSetMashFade(sg_engine, kSGSingMashRest, sg_bedPlan.fade * sg_bedPlan.period / sg_rate);
    SGSingEngineSetMashFade(sg_engine, kSGSingMashDrums, 0.018);
    SGSingEngineSetMashFade(sg_engine, kSGSingMashBass, 0.018);
    sg_rests = 0;
    SGSingEngineSetBase(sg_engine, &bed->base);
    setMask(kD | kB | kR, 4);
    double beat = sg_song.period / sg_rate;
    SGLog(@"stems: %s, %@, its bass %.1f s on, its drums after %.1f s, and its beat drops after %.1f s", why, out ? @"the mashup goes over to the song under it" : @"the next song's melody comes in", sg_bedPlan.turns[kSGSingMashBass] * beat,
          sg_bedPlan.turns[kSGSingMashDrums] * beat, (sg_autoEnd - from) / sg_rate);
}

// Which of its parts had their turn, by the beat of it that is heard.
static void countTurns(double beat) {
    if (beat >= 0.4 * sg_bedPlan.fade - 0.05) sg_turned |= kR;
    if (beat >= sg_bedPlan.turns[kSGSingMashBass]) sg_turned |= kB;
    if (beat >= sg_bedPlan.turns[kSGSingMashDrums]) sg_turned |= kD;
    if (beat >= (sg_rides ? sg_bedPlan.key : sg_bedPlan.glide) - 0.5 && sg_now == SGSingStemCrossing) sg_turned |= kV;
}

// This song's voice through the beats in which the tempo goes to the next song's, along with it and at its own pitch: made once that much
// of it is separated ahead, which takes a phone some tenths of a second and so is done away from here.
static void makeRide(SGSingEnginePlace at) {
    SGSingLoop *bed = sg_loop.owner ?: sg_loop;
    if (!sg_auto || sg_rideOf == bed || at.generation != sg_song.generation) return;
    const SGSingBedPlan plan = sg_bedPlan;
    const double period = plan.period, own = plan.own * plan.rate / kSGSingRate, turns = plan.glide * period;
    if (fabs(own / period - 1) > kMostRide) {
        sg_rideOf = bed;
        return;
    }
    const uint64_t lead = (uint64_t)(0.05 * sg_rate), from = (uint64_t)llround(sg_fromRest + turns) - lead, whole = (uint64_t)llround((plan.key - plan.glide) * period) + 2 * lead;
    if (at.base > from) return;
    uint64_t frames = whole;
    if (at.ready < from + whole + lead) {
        // Not all of it is separated yet. Shortly before the next song is asked for what there is has to do.
        if (sg_autoEnd - (double)at.played > (readyIn() + 0.7) * sg_rate || at.ready < from + 2 * lead + (uint64_t)sg_rate) return;
        frames = at.ready - lead - from;
    }
    sg_rideOf = bed;
    float *in = malloc(2 * (size_t)frames * sizeof(float));
    static float room[4][8192];
    for (uint64_t done = 0; in && done < frames;) {
        uint64_t count = MIN(frames - done, 8192);
        float *song[2] = {room[0], room[1]}, *parts[1][2] = {{in + done, in + frames + done}};
        if (!SGSingEngineCopy(sg_engine, at.generation, from + done, count, song, parts, 1)) free(in), in = NULL;
        done += count;
    }
    if (!in) return;
    const uint64_t made = (uint64_t)llround(SGSingBedPlace(&plan, fmin(plan.key, plan.glide + ((double)frames - 2 * (double)lead) / period)) - turns) + lead;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableData *out = [NSMutableData dataWithLength:2 * (size_t)made * sizeof(float)];
        const float *const voice[2] = {in, in + frames};
        float *const to[2] = {out.mutableBytes, (float *)out.mutableBytes + made};
        BOOL rides = out && SGSingStretchMelody(voice, frames, ^double(double frame) {
            return (double)lead + (SGSingBedBeat(&plan, turns + frame - (double)lead) - plan.glide) * period;
        }, 0, to, made, plan.rate);
        free(in);
        dispatch_async(sg_queue, ^{
            if (!rides || sg_rideOf != bed || !sg_auto) return;
            sg_ride = out;
            sg_rideFrames = made;
        });
    });
}

// Its first beat is there: for the player to show the two.
static void wentOver(void) {
    sg_now = SGSingStemOver;
    NSString *of = sg_underOf;
    onMain(^{
        sg_base = of;
        sg_byHand = NO;
        tell();
    });
}

// The parts a mashup by hand has from the other song: all but the voice, unless set otherwise.
static unsigned partsUnder(void) {
    unsigned parts = (unsigned)SGInt(SGKeyStemParts, kD | kB | kR) & (kV | kD | kB | kR);
    if (!sg_apart) parts = parts & kR ? parts | kD | kB : parts & ~(kD | kB);
    return parts ?: kD | kB | kR;
}

// Its music in and out, and made ready before it is asked for.
static void under(SGSingEnginePlace at) {
    if (!sg_song.known || (sg_now != SGSingStemAlone && sg_now != SGSingStemOver)) return;
    if (sg_auto) {
        if (sg_now == SGSingStemAlone && (double)at.played >= sg_fromRest - 0.05 * sg_rate) wentOver();
        if (sg_now == SGSingStemOver) countTurns(((double)at.played - sg_fromRest) / sg_song.period);
        makeRide(at);
        return;
    }
    NSString *uri = sg_under ?: sg_now == SGSingStemOver ? nil : sg_likeliest;
    SGSingClip *clip = clipOf(uri);
    if (clip.refined && sg_now == SGSingStemAlone && !sg_underMaking) {
        clip.refined = NO;
        clip->pulse = clip->better;
        if ([sg_underOf isEqualToString:uri]) sg_underOf = nil;   // made again on the better beat
    }
    // The more of this song was heard, the surer its key: what is in hand is made again where that is told otherwise by now.
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (sg_now == SGSingStemAlone && !sg_under && clip.heard && [sg_underOf isEqualToString:uri] && !sg_bed && !sg_bedMaking && !sg_underMaking && now - sg_shiftedAt > 8) {
        sg_shiftedAt = now;
        if (fabs(shiftOf(clip) - sg_shifted) > 0.3) sg_underOf = nil;
    }
    if (sg_rekeys && !sg_underMaking && !sg_bedMaking) {
        sg_rekeys = NO;
        if (clip.heard && [sg_underOf isEqualToString:uri] && fabs(shiftOf(clip) - sg_shifted) > 0.01) sg_underOf = nil, sg_bed = nil;
    }
    BOOL off = ![sg_underOf isEqualToString:uri] || (sg_now == SGSingStemAlone && fabs(sg_underPeriod / sg_song.period - 1) > 0.006);
    if (clip.heard && off) makeUnder(uri, clip);
    if (sg_under && sg_underLoop && [sg_underOf isEqualToString:sg_under] && sg_loop != sg_underLoop && sg_loop.owner != sg_underLoop) {
        BOOL first = sg_now == SGSingStemAlone;
        // It may have been made a while ago, and let go of by the sweep since.
        keep(sg_underLoop);
        sg_underLoop->base.beat = sg_song.beat;
        sg_underLoop->base.period = sg_song.period;
        sg_underLoop->base.from = at.played;
        sg_underLoop->base.generation = at.generation;
        sg_underLoop->base.over = 0;
        sg_overAt = (double)at.played;
        sg_aim = 0;
        if (!first) {
            // Another song under the same voice: on the next bar, over as many beats as was asked for.
            static const double kOver[] = {4, 1, 8, 16, 0.05};
            NSInteger how = setting(SGKeyStemFade);
            const double bar = 4 * sg_song.period;
            sg_underLoop->base.from = (uint64_t)fmax(0, sg_song.beat + ceil(((double)at.played + 0.05 * sg_rate - sg_song.beat) / bar) * bar);
            sg_underLoop->base.over = (float)(kOver[how < 0 || how > 4 ? 0 : how] * sg_song.period / sg_rate);
        }
        sg_loop = sg_underLoop;
        sg_now = SGSingStemOver;
        atomic_store(&sg_two, true);
        tellHold(sg_engine);
        SGSingEngineSetGlide(sg_engine, 1, 1);
        SGSingEngineSetBase(sg_engine, &sg_loop->base);
        if (first) {
            fadeAll(0.6);
            SGSingEngineSetMashFade(sg_engine, kSGSingMashBass, 0.02);
            SGSingEngineSetMashFade(sg_engine, kSGSingMashDrums, 0.02);
            setMask(partsUnder(), 4);
        }
        NSString *of = sg_under;
        onMain(^{
            sg_base = of;
            sg_byHand = YES;
            tell();
        });
        return;
    }
    if (sg_now != SGSingStemOver || sg_under) return;
    if (sg_mask) {
        sg_rests = 0;
        fadeAll(0.4);
        SGSingEngineSetMashFade(sg_engine, kSGSingMashBass, 0.02);
        SGSingEngineSetMashFade(sg_engine, kSGSingMashDrums, 0.02);
        setMask(0, 4);
        return;
    }
    if (SGSingEngineMashNow(sg_engine)) return;
    for (int p = 0; p < kSGSingMashParts; p++) if (SGSingEngineMashShare(sg_engine, p) > 0.001) return;
    alone();
    sg_underOf = nil;   // its beat has slid along with the song
}

static void cross(SGSingEnginePlace at) {
    static BOOL met;
    SGSingTailState tail = SGSingEngineTail(sg_engine);
    if (at.generation == sg_leaves) {
        met = NO;
        return;   // the flush is on its way
    }
    if (tail == kSGSingTailJoined && sg_song.begun && sg_song.known) {
        sg_now = SGSingStemMixed;
        sg_joined = SGSingEngineLoopPlace(sg_engine);
        if (sg_kept_mix >= 0) {
            sg_hand = YES;
            SGSingEngineLoopSings(sg_engine);
            fadeAll(kByHand);
            setMask((unsigned)sg_kept_mix, 4);
            onMain(^{ sg_byHand = YES; });
        }
        SGSingEngineSetMashLead(sg_engine, kMixLead);
        SGLog(@"stems: the next song is in");
        return;
    }
    if (tail == kSGSingTailNone) {
        SGLog(@"stems: the way to the next song ended before it was in");
        double from = sg_soughtAt ? sg_startAt : 0;
        alone();
        begin(at.generation, at.base);
        sg_begins = from;
        return;
    }
    // Until Spotify has landed, what comes in is still the old song.
    if (SGSingEngineLandedIn(sg_engine) != at.generation) return;
    if (sg_startAt > 0) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (!sg_soughtAt) {
            // The song is there: sought to where it is best come into, with the way over going on.
            sg_soughtAt = now;
            sg_soughtFrom = at.generation;
            SGSingEngineKeepTail(sg_engine, true);
            double to = sg_startAt;
            onMain(^{ SGKaraokeSeekTo(to); });
            return;
        }
        if (at.generation == sg_soughtFrom) {
            if (now - sg_soughtAt < kSeekWithin) return;
            SGLog(@"stems: Spotify did not go to %.1f s of the next song, so that begins at its beginning", sg_startAt);
            sg_startAt = 0;
        }
        SGSingEngineKeepTail(sg_engine, false);
    }
    if (!sg_song.begun || sg_song.generation != at.generation) {
        begin(at.generation, at.base);
        // The new song from its first frame, or from where it was sought to.
        sg_clock.offset = sg_startAt - (double)at.base / sg_rate;
        sg_clock.generation = at.generation;
        sg_clock.known = YES;
        met = NO;
    }
    take(at);
    // As much as it takes, or as there is to be had: a song Spotify hands over slowly.
    BOOL dry = sg_song.heard >= 3.5 * sg_rate && CFAbsoluteTimeGetCurrent() - sg_moved > 2;
    SGSingClip *clip = clipOf(sg_uri);
    double known = clip.heard ? clip->pulse.period * sg_rate / kSGSingRate : 0;
    if (met || (sg_song.heard < (known ? kHeardKnown : kHeardIn) * sg_rate && !dry)) return;
    met = YES;
    // Its tempo is known from its clip, told from far more of it: only where its beats are is to be heard.
    BOOL heard = hearQuick(known);
    if (known && !heard) heard = hearQuick(0);
    if (!heard) {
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
    double place = SGSingEngineLoopPlace(sg_engine), way = (place - sg_joined) / fmax(1 - sg_joined, 0.01);
    BOOL over = SGSingEngineLoopOver(sg_engine);
    if (sg_hurry) {
        sg_rests = 0;
        if (sg_mask) fadeAll(4 * sg_song.period / sg_rate), setMask(0, 4);
    } else {
        // Each at the bar that follows; by hand, only the end is the way's: whatever is left of the old song goes in its last bars.
        unsigned mask = sg_mask;
        for (int p = 0; p < kSGSingMashParts; p++) if (way >= (sg_hand ? startOf(kSGSingMashVocals) : startOf(p))) mask &= ~(1u << p);
        BOOL drops = sg_rests && (sg_hand || way >= kDrops);
        if (drops) sg_rests = 0;
        if (mask != sg_mask || drops) {
            if (sg_hand && mask != sg_mask) fadeAll(1.8 * 4 * sg_song.period / sg_rate);
            setMask(mask, 4);
        }
    }
    BOOL left = sg_mask || SGSingEngineMashNow(sg_engine);
    for (int p = 0; p < kSGSingMashParts; p++) left = left || SGSingEngineMashShare(sg_engine, p) > 0.001;
    if (!over && left) return;
    SGLog(@"stems: the next song is alone");
    alone();
    sg_begins = sg_clock.known && sg_clock.generation == at.generation ? fmax(0, secondsAt((double)at.played)) : 0;
}

// The bar as the player draws it, and how far ahead the engine is to be; and the time for the next song, once.
static void keepTime(SGSingEnginePlace at) {
    SGSingStemBar bar = {.mark = -1};
    double mark = -1, to = 0;
    BOOL crossed = sg_now == SGSingStemCrossing || sg_now == SGSingStemMixed;
    if (crossed) {
        bar.known = YES;
        // By itself it goes on as it was shown; asked for, it is another stretch, and shown as it is.
        BOOL as = sg_how == SGSingLeaveAuto && sg_shown.known && sg_shown.mark > 0 && sg_tail.mark > 0;
        mark = sg_tail.mark, to = sg_tail.to;
        bar.mark = as ? sg_shown.mark : mark;
        bar.to = as ? sg_shown.to : to;
        bar.at = onBar(sg_tail.from + SGSingEngineLoopPlace(sg_engine) * sg_tail.lasts, mark, to, bar.mark, bar.to);
    } else if (sg_clock.known && sg_clock.generation == at.generation && sg_clock.duration > 0) {
        Plan plan = planNow();
        double heard = secondsAt((double)at.played);
        // Sought out of its stretch, the song begins another there; and so it does as the models come in, as there was no mark until then.
        NSInteger how = kindOfMix();
        static NSInteger before = -1;
        BOOL comes = before == kNoMix && how != kNoMix;
        before = how;
        BOOL past = heard > secondsAt(plan.end) + kComes + 3 || (sg_sought && heard > secondsAt(plan.end) - 5);
        sg_sought = NO;
        if (heard < sg_begins - 1 || past || (comes && !sg_auto)) {
            if (sg_auto && sg_now == SGSingStemAlone) alone();
            sg_auto = NO;
            sg_begins = fmax(0, heard < 5 ? 0 : heard);
            sg_asked = NO;
            plan = planNow();
        }
        bar.known = YES;
        if (!sg_shown.known || sg_shown.how != how || fabs(sg_shown.begins - sg_begins) > 0.01 || fabs(sg_shown.duration - sg_clock.duration) > 0.5) {
            // From nothing ahead (the first song, one sought in) the mark waits for what the way over takes, rather than go by unused.
            double ahead = at.ready > at.played ? (at.ready - at.played) / sg_rate : 0, first = fmax(0, kFullAhead - ahead) / kFills + kGetsReady;
            double more = kStretch[how].length > 0 ? fmax(0, first - (kStretch[how].length - kStretch[how].shared)) : 0;
            double last = fmax(1, sg_clock.duration - kLeavesEnd - sg_begins), ends = kStretch[how].length > 0 ? fmin(kStretch[how].length + more, last) : last;
            sg_shown = (__typeof__(sg_shown)){YES, how, sg_begins, sg_clock.duration, plan.marks && ends - kStretch[how].shared > 1 ? ends - kStretch[how].shared : -1, ends, more};
            plan = planNow();
        }
        to = secondsAt(plan.end) - sg_begins;
        mark = plan.marks && secondsAt(plan.mark) > sg_begins ? secondsAt(plan.mark) - sg_begins : -1;
        bar.mark = sg_shown.mark;
        bar.to = sg_shown.to;
        bar.at = onBar(heard - sg_begins, mark, to, bar.mark, bar.to);
        // Past the mark with the next song's music still on its way, or a mashup only just begun: it waits at the mark for the way over.
        const BOOL waits = sg_under || blends() || SGSingMashupOverNear(sg_likeliest) >= 0.1;
        sg_late = bar.mark > 0 && plan.marks && !sg_asked && (sg_auto ? sg_late : waits && (double)at.played >= plan.mark && kStretch[how].length > 0);
        if (sg_late) bar.at = sg_auto ? fmax(bar.at, bar.mark) : bar.mark;
        // To the end of the stretch and a window more, but never into the song Spotify has after this one.
        double ahead = fmin(fmax(plan.end + 2.5 * sg_rate, at.played + 28 * sg_rate), plan.last + 4 * sg_rate) - at.played;
        SGSingEngineSetMashLead(sg_engine, ahead / sg_rate);
        const double barOf = 4 * sg_song.period, now = (double)at.played;
        const BOOL mash = mashed();
        BOOL rush = atomic_load(&sg_rush) && (sg_now == SGSingStemAlone || mash) && !sg_auto;
        BOOL may = atomic_load(&sg_may) && (plan.marks || rush) && (!sg_asked || rush) && (!sg_under || sg_auto || mash) && (rush || plan.end < plan.last + sg_rate);
        if (may && !sg_auto && (sg_now == SGSingStemAlone || mash) && sg_song.known && blends() && (rush || now > plan.mark - 7 * sg_rate)) {
            // At the mark this song plays on, and the next one's music comes in under its voice. Where that is in hand only after the mark
            // was gone by, it does from here on, as if asked for now: a stretch of its own, or what is left of the song.
            BOOL own = rush || now > plan.mark + 0.5 * barOf;
            double from = sg_song.beat + ceil((now + 0.15 * sg_rate - sg_song.beat) / barOf) * barOf;
            if (!own && plan.mark > now + 0.15 * sg_rate) from = plan.mark;
            int phase = -1;
            if (mash) {
                // Out of a mashup by hand it goes over to the song whose music is there already, on from where that is: from the mark, or once
                // the mashup has been heard for a while. Its bar is picked ahead, for the way over to be made to go on from it.
                if (sg_aim <= now + 0.1 * sg_rate) {
                    double soonest = fmax(now + 3.5 * sg_rate, rush ? 0 : sg_overAt + kLeastMash * sg_rate);
                    sg_aim = sg_song.beat + ceil((soonest - sg_song.beat) / barOf) * barOf;
                    if (!rush && plan.mark > sg_aim) sg_aim = plan.mark;
                }
                from = sg_song.beat + round((sg_aim - sg_song.beat) / barOf) * barOf;
                own = own || from > plan.mark + 0.5 * barOf;
                const int beats = (int)lround(sg_loop->base.beats);
                phase = (int)(llround((from - sg_loop->base.beat) / sg_loop->base.period) % beats);
                if (phase < 0) phase += beats;
            }
            int bars = (int)round((plan.end - plan.mark) / barOf), room = (int)floor((plan.last - from) / barOf);
            if (own) bars = (int)ceil(kRushed * sg_rate / barOf);
            bars = MIN(MAX(bars, 3), room);
            if (bars >= 3 && bars * barOf > (readyIn() + 0.8) * sg_rate) {
                if (!sg_bed || sg_bedBars != bars || (mash ? !sg_bedPlan.on || sg_bedPlan.phase != phase : sg_bedPlan.on)) {
                    makeBed(bars, phase);
                } else if (at.ready > at.played + (uint64_t)(kLeastUnder * sg_rate) && from - now < 3 * sg_rate) {
                    goOver(from, rush ? "asked for" : own ? "late" : "at its mark");
                    // Begun after its mark, it is shown as from there.
                    if (!rush && from > plan.mark + 0.1 * barOf) sg_late = YES;
                    if (rush) {
                        double shown = fmax(0.1, secondsAt(from) - sg_begins);
                        sg_shown.mark = shown, sg_shown.to = shown + (sg_autoEnd - from) / sg_rate;
                    }
                    sg_asked = NO;
                }
            }
            may = NO;
        }
        // The next song asked for ahead of where the two part. With none of its music to be had it is that song itself that comes in at the
        // mark; while its music is on its way that is waited for, to the end and a little past it.
        NSString *goes = sg_goesTo ?: (mash ? sg_under : nil);
        double near = SGSingMashupOverNear(goes ?: sg_likeliest), until = kStretch[how].length > 0 ? plan.end + (near >= 0.1 ? kComes : 0) * sg_rate : plan.end - (kGetsReady + 3) * sg_rate;
        double asks = sg_auto ? sg_autoEnd - readyIn() * sg_rate : near < 0 ? fmin(plan.mark - kGetsReady * sg_rate, plan.end - (kGetsReady + 3) * sg_rate) : until;
        const char *why = NULL;
        if (may && !rush && atomic_load(&sg_canCross) && now > asks) {
            sg_asked = YES;
            SGLog(@"stems: %.1f s before its %@, the next song is asked for", ((sg_auto ? sg_autoEnd : plan.mark) - now) / sg_rate, sg_auto ? @"end" : @"mark");
            onMain(^{ SGSingMashupGoTo(goes, SGSingLeaveAuto); });
        } else if (mash && !sg_auto && !sg_asked && plan.marks && now > plan.last - 2 * sg_rate) {
            why = "the song ends in a mashup";
        } else if (sg_auto && !sg_asked && now > sg_autoEnd + barOf) {
            why = "too little of its voice is separated";
        } else if (plan.marks && !sg_auto && !sg_asked && !sg_under && sg_now == SGSingStemAlone && kStretch[how].length > 0 && now > until) {
            // Whatever kept the two from going together, the bar's end is the next song's.
            why = !sg_song.known ? "no beat is heard" : !blends() ? "none of the next song's music is in hand" : "too little is separated ahead";
        }
        if (why) {
            sg_asked = YES;
            SGLog(@"stems: at its end with nothing to go over with (%s, %.1f s ahead): the next song begins", why, ((double)at.ready - now) / sg_rate);
            onMain(^{ SGSingMashupGoTo(goes, SGSingLeaveAuto); });   // which is a skip like any other where there is nothing to leave with
        }
    }
    if (sg_song.known) SGSingEngineSetGrid(sg_engine, sg_song.generation, sg_song.beat, sg_song.period);
    os_unfair_lock_lock(&sg_barLock);
    if (bar.known || crossed) sg_bar = bar;
    BOOL loop = crossed;
    sg_pulse = (__typeof__(sg_pulse)){sg_song.known && sg_now != SGSingStemCrossing, sg_song.generation, sg_song.beat, sg_song.period, sg_rate};
    if (bar.known) {
        sg_barRuns.loop = loop;
        sg_barRuns.late = !loop && sg_late;
        sg_barRuns.goes = sg_auto;
        sg_barRuns.generation = at.generation;
        sg_barRuns.from = loop ? sg_tail.from : sg_clock.offset - sg_begins;
        sg_barRuns.lasts = sg_tail.lasts;
        sg_barRuns.rate = sg_rate;
        sg_barRuns.mark = mark;
        sg_barRuns.to = to;
    }
    os_unfair_lock_unlock(&sg_barLock);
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
        if (sg_now == SGSingStemCrossing && sg_blend) countTurns(SGSingBedBeat(&sg_bedPlan, SGSingEngineLoopPlace(sg_engine) * (double)sg_loop->base.frames - sg_bedEntry));
        keepTime(at);
        say(sg_song.begun && sg_song.generation == at.generation ? fmin(0.99, sg_song.heard / (kHeardIn * sg_rate)) : 0, NO);
        return;
    }
    if (!sg_song.begun || at.generation != sg_song.generation) {
        // A seek, or a song with nothing to go over from.
        if (sg_now != SGSingStemAlone || sg_auto) alone();
        begin(at.generation, MAX(at.base, MIN(at.played, at.ready)));
        sg_asked = NO;
        sg_sought = YES;
        sg_moved = CFAbsoluteTimeGetCurrent();
    }
    take(at);
    BOOL first = !sg_song.known && sg_song.heard >= kHeardIn * sg_rate;
    if (first && sg_song.looks == 0) {
        // Heard again a little later, where there was nothing to hear yet.
        if (hearQuick(0)) hearByModel();
        else if (++sg_song.misses < kMisses) sg_song.heard = 0, sg_song.from = sg_song.keptTo;
        else keepNoBeat();
    } else if (sg_song.known && !sg_song.looks && sg_song.total >= kHeardAgain * sg_rate) {
        sg_song.looks++;
        // In a mix the loop goes by the tempo it was made for: another one is only taken up alone.
        if (sg_now == SGSingStemAlone) hearByModel();
        else settle(), slideLoop();
    } else if (sg_song.known && sg_song.keptTo - sg_song.settled >= kSettles * sg_rate) {
        settle();
        slideLoop();
    }
    if (sg_now == SGSingStemMixed) mix(at);
    under(at);
    // Ready to go over: a beat, the clock, and enough of the song ahead to play on with. With the next one's music under it that is no
    // more than its voice for the while until that song is asked for.
    BOOL here = sg_song.known && sg_clock.known && sg_clock.generation == at.generation;
    double least = sg_auto ? 0.8 : fmax(kLeastAhead, kLeastShared + 0.3 + 4 * sg_song.period / sg_rate), ahead = at.ready > at.played ? (at.ready - at.played) / sg_rate : 0;
    SGSingEngineSetAsideAhead(sg_engine, (sg_under && !sg_auto) || (sg_now == SGSingStemAlone && !clipOf(sg_likeliest).heard) ? 2 : kLeastAhead + 1);
    BOOL can = here && (sg_now == SGSingStemAlone ? !sg_auto : sg_now == SGSingStemOver && sg_auto) && ahead > least;
    atomic_store(&sg_canCross, can);
    atomic_store(&sg_near, can ? 1 : (float)fmin(ahead / least, sg_song.known ? 0.98 : 0.9));
    keepTime(at);
    // With the models still on their way nothing is told apart for a while: the song plays, and the rest comes when they do.
    say(sg_song.known ? 1 : fmin(0.99, sg_song.heard / (kHeardIn * sg_rate)), NO);
}

#pragma mark - on and off

static void letGo(void) {
    if (sg_timer) dispatch_source_cancel(sg_timer);
    sg_timer = nil;
    if (sg_engine) {
        alone();
        SGSingEngineSetMash(sg_engine, false);
        SGSingEngineSetAside(sg_engine, nil);
    }
    sg_underLoop = sg_bed = nil;
    sg_underOf = sg_likeliest = nil;
    atomic_store(&sg_canCross, false);
    os_unfair_lock_lock(&sg_barLock);
    sg_bar = (SGSingStemBar){0};
    sg_pulse.known = NO;
    os_unfair_lock_unlock(&sg_barLock);
    memset(&sg_clock, 0, sizeof sg_clock);
    sg_shown.known = NO;
    if (sg_engine) SGSingEngineSetMashLead(sg_engine, 0);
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
    sg_parts = sg_off = sg_next = 0;
    sg_solo = 0;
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
        sg_begins = -1;   // from where it is, at the clock's first word
        sg_whole = malloc((size_t)((kHeardMost + 1) * sg_rate) * sizeof(float));
        sg_rest = malloc((size_t)((kHeardMost + 1) * sg_rate) * sizeof(float));
        BOOL made = sg_whole && sg_rest;
        if (!made) {
            say(0, YES);
            return;
        }
        SGSingEngineSetMash(engine, true);
        SGSingEngineMashFrom(engine, 0);   // as sung from here on, whatever the mix was
        SGSingEngineSetHeldSnap(engine, gridBeats(), SGHidden(SGKeyStemRestore));
        sg_keySet = setting(SGKeyStemKey), sg_partsSet = partsUnder();
        sg_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, sg_queue);
        // repeats: what the engine has separated and played is only there to be read; ends with the stem mode (letGo)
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
    sg_parts = sg_off = sg_next = 0;
    sg_solo = 0;
    sg_base = nil;
    sg_likely = nil;
    sg_fetches = sg_frugal = NO;
    atomic_store(&sg_rush, false);
    @synchronized (clips()) {
        [clips() removeAllObjects];
    }
    sg_run++;
    dispatch_async(sg_queue, ^{
        letGo();
        // The last loop goes once the render has faded it out; while Spotify is paused, with the next start.
        for (int s = 1; s <= 3; s++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * s * NSEC_PER_SEC), sg_queue, ^{ if (sg_engine && !sg_timer) sweep(); });
    });
    tell();
}

void SGSingMashupClock(double heard, double duration) {
    if (sg_state == SGSingMashupOff || heard < 0 || duration <= 0) return;
    dispatch_async(sg_queue, ^{
        if (!sg_engine || !sg_timer) return;
        SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
        // Told once for each stretch of sound without a break: from there on what has played is a better clock than Spotify's, whose
        // word of what is held ahead can be seconds off.
        if (!sg_clock.known || sg_clock.generation != at.generation) sg_clock.offset = heard - at.played / sg_rate;
        sg_clock.known = YES;
        sg_clock.generation = at.generation;
        sg_clock.duration = duration;
        if (sg_begins < 0) sg_begins = heard < 5 ? 0 : heard;
    });
}

void SGSingMashupHurry(BOOL on) { atomic_store(&sg_rush, on); }

BOOL SGSingMashupLeave(SGSingLeave how) {
    if (how == SGSingLeaveNow || !atomic_load(&sg_canCross)) return NO;
    __block BOOL left = NO;
    dispatch_sync(sg_queue, ^{
        // With no wait for the new song's sound there is nothing to cover.
        if (!sg_engine || !sg_timer || !(sg_now == SGSingStemAlone ? !sg_auto : sg_now == SGSingStemOver && sg_auto) || !atomic_load(&sg_may)) return;
        SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
        if (at.generation != sg_song.generation) return;
        take(at);
        double joins = 0;
        BOOL both = sg_auto;
        SGSingLoop *tail = both ? restOfBoth(at, &joins) : restOfSong(at, how, &joins);
        if (!tail) {
            SGLog(@"stems: not enough of the song ahead to go over with, so the next song starts as ever");
            return;
        }
        sg_loudOf = loudness(sg_rest, sg_song.heard);
        memcpy(sg_tailNotes, sg_song.notes, sizeof sg_tailNotes);
        sg_leaves = at.generation;
        sg_leftUri = sg_uri;
        sg_loop = tail;
        sg_now = SGSingStemCrossing;
        sg_how = how;
        sg_hand = sg_hurry = sg_auto = NO;
        sg_blend = both;
        sg_under = nil;
        sg_song.begun = NO;
        sg_startAt = both ? startNext() : 0;
        sg_soughtAt = 0;
        atomic_store(&sg_canCross, false);
        // Before the flush that follows: the next song is waited for, with this one over the wait.
        atomic_store(&sg_two, true);
        tellHold(sg_engine);
        SGSingEngineSetBase(sg_engine, &tail->base);
        SGSingEngineSetMashOff(sg_engine, 0);
        SGSingEngineArmTail(sg_engine, joins);
        left = YES;
        SGLog(@"stems: %.0f bars of this song play on, the next one comes in %.1f s from now at the soonest", tail->base.beats / 4,
              fmax(0, tail->base.beat + joins * tail->base.frames - at.played) / sg_rate);
        onMain(^{
            sg_phase = SGSingStemCrossing;
            sg_byHand = NO;
            sg_off = 0;
            sg_base = sg_playing;
            tell();
        });
    });
    return left;
}

void SGSingMashupSongBegan(uint64_t position, NSString *track) {
    if (sg_state == SGSingMashupOff) return;
    sg_playing = track;
    if (sg_phase == SGSingStemAlone && sg_off) sg_off = 0, tellHold(sg_mixes);
    dispatch_async(sg_queue, ^{
        sg_uri = track;
        sg_under = nil;
        if (sg_engine && sg_now == SGSingStemAlone) sg_begins = 0, sg_asked = NO, SGSingEngineSetMashOff(sg_engine, 0);
        if (!sg_engine || !sg_timer || sg_now == SGSingStemCrossing) return;
        SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
        // A skip's or a seek's new sound is begun already; this is a song that follows on from the last without a break.
        if (!sg_song.begun || at.generation != sg_song.generation || position < sg_song.start + (uint64_t)(3 * sg_rate)) return;
        if (sg_now != SGSingStemAlone || sg_auto) alone();
        begin(at.generation, MAX(position, at.base));
        sg_begins = 0;
        // Its first frame is at `position`; how long it is comes with the clock's next word.
        sg_clock.offset = -(double)position / sg_rate;
        sg_clock.generation = at.generation;
        sg_clock.known = YES;
    });
    tell();
}

#pragma mark - the clips

static void fetchNext(void) {
    if (sg_fetches || sg_state == SGSingMashupOff) return;
    NSString *uri = nil;
    @synchronized (clips()) {
        for (NSString *likely in sg_likely) if (!uri && !clips()[likely]) uri = likely;
        // The three likeliest at most: each is some 17 MB.
        for (NSString *kept in clips().allKeys) if (![sg_likely containsObject:kept] && ![kept isEqualToString:sg_base] && ![kept isEqualToString:sg_playing]) [clips() removeObjectForKey:kept];
    }
    if (!uri) return;
    sg_fetches = YES;
    NSUInteger run = sg_run;
    void (^over)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (run != sg_run) return;
            sg_fetches = NO;
            if (sg_state != SGSingMashupOff) tell();
            fetchNext();
        });
    };
    SGSingFetchClip(uri, ^(SGSingClip *clip) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL on = run == sg_run && sg_state != SGSingMashupOff && sg_mixes;
            if (on || !clip) {
                @synchronized (clips()) {
                    clips()[uri] = clip ?: (id)NSNull.null;
                }
            }
            if (!on || !clip) {
                over();
                return;
            }
            [clip separateOn:sg_mixes done:^{
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    if (!clip.failed) [clip hear];
                    over();
                });
            }];
        });
    });
}

// Where the next song is best come into, once for each: a little into this one, when the lyrics' sources have been told that song's name.
static void findStart(NSString *uri) {
    static NSMutableSet<NSString *> *found;
    if (!uri || [found containsObject:uri]) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kNamedAfter * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (sg_state == SGSingMashupOff || ![sg_likely.firstObject isEqualToString:uri] || [found containsObject:uri]) return;
        if (!found || found.count > 200) found = [NSMutableSet set];
        [found addObject:uri];
        SGSingFindStart(uri, ^(double seconds) {
            dispatch_async(sg_queue, ^{
                if (!sg_starts || sg_starts.count > 200) sg_starts = [NSMutableDictionary dictionary];
                sg_starts[uri] = @(seconds);
            });
        });
    });
}

void SGSingMashupClips(NSArray<NSString *> *uris) {
    if (sg_frugal && uris.count > 1) uris = @[uris.firstObject];
    if (sg_state == SGSingMashupOff || [uris isEqualToArray:sg_likely]) return;
    sg_likely = [uris copy];
    NSString *first = uris.firstObject;
    dispatch_async(sg_queue, ^{ sg_likeliest = first; });
    findStart(first);
    fetchNext();
}

BOOL SGSingMashupShed(void) {
    if (sg_state == SGSingMashupOff || sg_frugal) return NO;
    sg_frugal = YES;
    BOOL any = NO;
    @synchronized (clips()) {
        for (NSString *kept in clips().allKeys) {
            if ([kept isEqualToString:sg_likely.firstObject] || [kept isEqualToString:sg_base] || clips()[kept] == NSNull.null) continue;
            [clips() removeObjectForKey:kept];
            any = YES;
        }
    }
    if (sg_likely.count > 1) sg_likely = @[sg_likely.firstObject];
    return any;
}

double SGSingMashupOverNear(NSString *uri) {
    if (!uri) return 0;
    @synchronized (clips()) {
        id clip = clips()[uri];
        if (!clip) return 0;
        if (![clip isKindOfClass:SGSingClip.class] || ((SGSingClip *)clip).failed) return -1;
        return 0.1 + 0.88 * ((SGSingClip *)clip).progress;
    }
}

void SGSingMashupOver(NSString *uri) {
    if (sg_state == SGSingMashupOff || !sg_queue) return;
    if (uri && ![sg_likely containsObject:uri]) SGSingMashupClips(@[uri]);
    dispatch_async(sg_queue, ^{
        if (sg_auto && uri && [uri isEqualToString:sg_goesTo]) return;   // on the way to it already
        // The one that plays whole again near its mark or past it: it has another stretch from here on, rather than being left at once.
        if (!uri && (sg_auto || sg_under) && sg_clock.known && sg_song.known) {
            const double now = (double)SGSingEngineWhere(sg_engine).played;
            if (sg_auto || now > planNow().mark - 4 * sg_rate) sg_begins = fmax(0, secondsAt(now)), sg_shown.known = NO, sg_late = NO;
        }
        if (sg_auto) {
            // A hand on it: this song plays on, and is not left at this mark any more.
            if (sg_now == SGSingStemAlone) alone();
            sg_auto = NO;
            sg_goesTo = nil;
            sg_asked = uri == nil;
            sg_rests = 0;
        }
        if (uri && !sg_under) sg_asked = NO;
        if (uri && sg_under && ![uri isEqualToString:sg_under]) sg_overAt = (double)SGSingEngineWhere(sg_engine).played, sg_aim = 0, sg_bed = nil;
        if (sg_now == SGSingStemAlone || sg_now == SGSingStemOver) sg_under = uri;
    });
}

SGSingMashupState SGSingMashupNow(void) { return sg_state; }
SGSingStemPhase SGSingMashupPhase(void) { return sg_phase; }
double SGSingMashupProgress(void) { return fmin(1, sg_progress); }
BOOL SGSingMashupFailed(void) { return sg_failed; }
BOOL SGSingMashupCanCross(void) { return sg_state != SGSingMashupOff && atomic_load(&sg_canCross); }
double SGSingMashupNear(void) { return SGSingMashupCanCross() ? 1 : fmin(0.98, atomic_load(&sg_near)); }
NSString *SGSingMashupBaseTrack(void) { return sg_base; }
NSString *SGSingMashupGoingTo(void) { return sg_going; }

SGSingStemBar SGSingMashupBar(void) {
    os_unfair_lock_lock(&sg_barLock);
    SGSingStemBar bar = sg_bar;
    __typeof__(sg_barRuns) runs = sg_barRuns;
    os_unfair_lock_unlock(&sg_barLock);
    if (!bar.known || !sg_mixes || runs.rate <= 0) return bar;
    if (runs.loop) {
        bar.at = onBar(runs.from + SGSingEngineLoopPlace(sg_mixes) * runs.lasts, runs.mark, runs.to, bar.mark, bar.to);
    } else {
        SGSingEnginePlace now = SGSingEngineWhere(sg_mixes);
        if (now.generation == runs.generation) bar.at = onBar(now.played / runs.rate + runs.from, runs.mark, runs.to, bar.mark, bar.to);
        if (runs.late) bar.at = runs.goes ? fmax(bar.at, bar.mark) : bar.mark;
    }
    bar.at = fmax(0, fmin(bar.at, bar.to));
    return bar;
}

BOOL SGSingMashupBeat(double *period, double *next) {
    os_unfair_lock_lock(&sg_barLock);
    __typeof__(sg_pulse) pulse = sg_pulse;
    os_unfair_lock_unlock(&sg_barLock);
    if (!pulse.known || !sg_mixes || pulse.period < 1 || pulse.rate <= 0) return NO;
    SGSingEnginePlace now = SGSingEngineWhere(sg_mixes);
    if (now.generation != pulse.generation) return NO;
    double beats = ((double)now.played - pulse.beat) / pulse.period;
    *period = pulse.period / pulse.rate / SGSingEnginePace(sg_mixes);
    *next = (ceil(beats) - beats) * *period;
    return YES;
}

void SGSingMashupSeek(double seconds) {
    if (sg_state == SGSingMashupOff || sg_phase != SGSingStemAlone) return;
    dispatch_async(sg_queue, ^{
        os_unfair_lock_lock(&sg_barLock);
        double at = onBar(seconds, sg_bar.mark, sg_bar.to, sg_barRuns.mark, sg_barRuns.to);
        os_unfair_lock_unlock(&sg_barLock);
        double to = fmax(0, sg_begins + at);
        if (sg_begins < 0) return;
        onMain(^{ SGKaraokeSeekTo(to); });
    });
}

double SGSingMashupShare(void) {
    if (sg_phase == SGSingStemOver) return 0.5;
    if (!sg_mixes || sg_phase != SGSingStemMixed) return 1;
    double sum = 0;
    for (int p = 0; p < kSGSingMashParts; p++) sum += SGSingEngineMashShare(sg_mixes, p);
    return sum / kSGSingMashParts;
}

BOOL SGSingMashupPartOn(SGSingMixPart part) { return !(sg_off >> part & 1); }

void SGSingMashupSetPartOn(SGSingMixPart part, BOOL on) {
    if (!sg_mixes || sg_phase != SGSingStemAlone || (!on && !SGSingMashupHasPart(part))) return;
    unsigned bits = 1u << part;
    if (!sg_fourParts && part == SGSingMixMelody) bits |= kD | kB;
    sg_off = on ? sg_off & ~bits : sg_off | bits;
    SGSingEngineSetMashOff(sg_mixes, sg_off);
    tellHold(sg_mixes);
    tell();
}

void SGSingMashupHearSong(NSInteger which) {
    if (sg_mixes) SGSingEngineSetMashSolo(sg_mixes, which < 0 ? -1 : which ? kSGSingMashNewSong : kSGSingMashOldSong);
}

#pragma mark - the parts

BOOL SGSingMashupHasPart(SGSingMixPart part) {
    return part == SGSingMixVocals || part == SGSingMixMelody || (sg_fourParts && sg_mixes && SGSingEngineTellsParts(sg_mixes));
}
BOOL SGSingMashupFromBase(SGSingMixPart part) { return sg_parts >> part & 1; }
BOOL SGSingMashupIsNext(SGSingMixPart part) { return sg_next >> part & 1; }

BOOL SGSingMashupSettled(SGSingMixPart part) {
    // On its way over by itself, a part whose turn is still to come is where it is to be.
    unsigned parts = sg_phase == SGSingStemOver && !sg_byHand ? sg_next : sg_parts;
    return !sg_mixes || (sg_phase != SGSingStemMixed && sg_phase != SGSingStemOver) || fabs(SGSingEngineMashShare(sg_mixes, part) - (parts >> part & 1)) < 0.05;
}

void SGSingMashupSettingsChanged(void) {
    if (sg_state == SGSingMashupOff || !sg_mixes) return;
    SGSingEngineSetHeldSnap(sg_mixes, gridBeats(), SGHidden(SGKeyStemRestore));
    dispatch_async(sg_queue, ^{
        // Under a voice already, its parts go where they are set to now; and what is in hand is made again in the key asked for.
        const NSInteger key = setting(SGKeyStemKey);
        const unsigned parts = partsUnder();
        if (key != sg_keySet) sg_rekeys = !sg_auto;
        if (parts != sg_partsSet && mashed()) {
            fadeAll(kByHand);
            setMask(parts, gridBeats());
        }
        sg_keySet = key, sg_partsSet = parts;
    });
}

// `keeps`, for the next time these two meet.
static void setParts(unsigned parts, BOOL keeps) {
    if (!parts) {
        if (sg_phase == SGSingStemOver) SGSingMashupOver(nil);
        else SGSingMashupFinish();
        return;
    }
    sg_parts = parts;
    sg_next = sg_phase == SGSingStemMixed ? ~parts & ((1u << kSGSingMashParts) - 1) : parts;
    sg_byHand = YES;
    double snap = gridBeats();
    SGSingEngineLoopSings(sg_mixes);
    if (keeps && sg_phase == SGSingStemMixed) keepMix(pairOf(sg_base, sg_playing), parts);
    dispatch_async(sg_queue, ^{
        if (sg_now != SGSingStemMixed && sg_now != SGSingStemOver) return;
        sg_hand = YES;
        unsigned mask = sg_loop->base.loop[kSGSingMashVocals][0] ? parts : parts & ~kV;   // the way over has none of the next song's voice
        for (int p = 0; p < kSGSingMashParts; p++) SGSingEngineSetMashFade(sg_engine, p, p == kSGSingMashBass ? 0.05 : kByHand);
        setMask(mask, snap);
    });
    tell();
}

void SGSingMashupSetFromBase(SGSingMixPart part, BOOL fromBase) {
    if (!sg_mixes || (sg_phase != SGSingStemMixed && sg_phase != SGSingStemOver) || !SGSingMashupHasPart(part)) return;
    unsigned parts = fromBase ? sg_parts | 1u << part : sg_parts & ~(1u << part);
    // The drums and the bass a model does not tell apart are in the melody, and go where it goes.
    if (!sg_fourParts && part == SGSingMixMelody) parts = fromBase ? parts | kD | kB : parts & ~(kD | kB);
    setParts(parts, YES);
}

void SGSingMashupShuffle(void) {
    if (!sg_mixes || sg_phase != SGSingStemMixed) return;
    // The old song's voice over the new one, the new voice over the old song, the old voice and melody on the new beat, and the
    // new ones on the old beat.
    const unsigned mixes[] = {kV, kD | kB | kR, kV | kR, kD | kB};
    unsigned count = sg_fourParts ? 4 : 2, next = 0;
    for (unsigned i = 0; i < count; i++) if (mixes[i] == sg_parts) next = (i + 1) % count;
    setParts(mixes[next], NO);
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

void SGSingMashupSolo(unsigned parts) {
    if (!sg_mixes) return;
    // What a model does not tell apart is in the melody.
    if (!sg_fourParts && parts >> SGSingMixMelody & 1) parts |= kD | kB;
    sg_solo = parts;
    tellHold(sg_mixes);
    SGSingEngineSetMashSolo(sg_mixes, parts ? (int)parts : -1);
}
