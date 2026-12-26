// The stem mode's way from one song into the next, on the Mac: the engine, SGSingMashup.m and the beat as the tweak compiles them,
// two made-up songs, a Spotify that takes a while to skip, and a separator that takes a while and calls fixed shares of the sound
// its parts. What was played is looked at afterward: no silence, the old song on its own beat until its end, the new song's parts in one
// after another under the old one's voice, on its beats, no low end in the last bar and all of it as the new song drops in.
// First a mashup by hand in the first song, with the third one's clip under it, given up again; then the way over to the second song by
// itself, which goes on under a seek, as that is come into at 40 s, where its lyrics would have its chorus; then in that one a mashup with
// the third left alone, which at the mark goes over to it, at a far tempo. The bar is watched for going backward all along.
// The stretcher, the way over's own key, the keys of made-up chords and the drop in a made-up analysis by themselves come first. With a word
// after it, another day: `slow`, a model hardly faster than the song; `noclip`, no music of the next song to be had; `loads`, the model
// there only after 45 s; `held`, a mashup with next held in it. There the next song is to come in all the same.
//     stems/build.sh [folder with VitrineBeat.mlmodelc]; then build/stems/stems [slow|noclip|loads|held] [file.wav]
#import <Foundation/Foundation.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <stdatomic.h>
#import "Shared/Sing/SGSingEngine.h"
#import "Shared/Sing/SGSingSeparator.h"
#import "Shared/Sing/SGSingMashup.h"
#import "Shared/Sing/SGSingGlide.h"
#import "Shared/Sing/SGSingClip.h"
#import "Shared/Sing/SGSingBed.h"
#import "Shared/Sing/SGSingDrop.h"
#import "Shared/Sing/SGSingStart.h"
#import "Shared/Sing/SGSingStretch.h"
#import "Shared/Sing/SGSingTones.h"
#import "SGPrefs.h"

enum { kRate = 44100, kSlice = 512, kSeconds = 130 };
static const double kOverAt = 9, kBackAt = 24;   // the mashup asked for and given up, before the first song's mark
static NSInteger sg_cross = 1, sg_key = 2;
NSInteger SGInt(NSString *key, NSInteger fallback) {
    if ([key isEqualToString:SGKeyStemCross]) return sg_cross;
    if ([key isEqualToString:SGKeyStemKey]) return sg_key;
    return fallback;
}
BOOL SGHidden(NSString *key) { return NO; }
BOOL SGEnabled(NSString *key) { return YES; }
BOOL SGStagePartsApart(void) { return YES; }

typedef struct { double bpm, first, tone; } Song;
static const Song kSongs[3] = {{120, 0.31, 1000}, {126.5, 1.24, 2000}, {98, 0.12, 3000}};
static float *sg_sound[3];

// Kick, snare and hat, and a short tone of its own on each beat, twice as loud on the first of a bar.
static void make(int s) {
    long n = 200L * kRate;
    float *o = sg_sound[s] = calloc((size_t)n, sizeof(float));
    double beat = 60 / kSongs[s].bpm;
    srand(s + 1);
    for (long b = 0; kSongs[s].first + b * beat < 199; b++) {
        long at = lround((kSongs[s].first + b * beat) * kRate);
        for (long i = 0; i < kRate / 5; i++) {
            double t = i / (double)kRate, noise = rand() / (double)RAND_MAX * 2 - 1;
            if (b % 2 == 0) o[at + i] += 0.35 * exp(-t / 0.05) * sin(2 * M_PI * (50 * t + 1.2 * (1 - exp(-t / 0.02))));
            else o[at + i] += 0.14 * exp(-t / 0.04) * noise;
            o[at + i] += 0.04 * exp(-t / 0.008) * noise;
            if (t < 0.03) o[at + i] += (b % 4 == 0 ? 0.24 : 0.12) * sin(2 * M_PI * kSongs[s].tone * t);
            o[at + i] += 0.02 * sin(2 * M_PI * 110 * pow(2, (b / 4 % 4) * 5 / 12.0) * t);
        }
    }
}

static double now(void) {
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    return mach_absolute_time() * (double)base.numer / base.denom / 1e9;
}

static bool sg_slow, sg_noClip, sg_loads, sg_holds;
@interface Shares : SGSingSeparator
@end
@implementation Shares {
    float *_left, *_right;
}
- (int)stems { return kSGSingMostStems; }
- (BOOL)separateLeft:(const float *)left right:(const float *)right vocalsLeft:(float *)l vocalsRight:(float *)r error:(NSError **)error {
    if (!_left) _left = malloc(kSGSingWindowFrames * 4), _right = malloc(kSGSingWindowFrames * 4);
    memcpy(_left, left, kSGSingWindowFrames * 4);
    memcpy(_right, right, kSGSingWindowFrames * 4);
    for (int i = 0; i < kSGSingWindowFrames; i++) l[i] = left[i] * 0.1f, r[i] = right[i] * 0.1f;
    usleep(sg_slow ? 1250000 : 300000);
    return YES;
}
- (void)readStem:(int)stem left:(float *)left right:(float *)right {
    float share = stem == 1 ? 0.4f : 0.2f;
    for (int i = 0; i < kSGSingWindowFrames; i++) left[i] = _left[i] * share, right[i] = _right[i] * share;
}
@end

static atomic_int sg_track, sg_next = -1;
static atomic_long sg_seek = -1;
static double sg_from[3];   // where in each song it was gone into last, in seconds
static atomic_ulong sg_place;
static double sg_decoded = kRate * 1.6, sg_due;
static bool sg_refills;
// As Spotify was heard to on an iPhone (2026-12-25): it has 1.6 s, and the next so much a while after that runs low, in the middle of a
// pull as well as between two; read faster, it hands over zeros and says nothing. A decoded song is hardly ever exactly 0, as these
// are between two beats: a noise 90 dB down.
static OSStatus pull(void *context, UInt32 frames, float *left, float *right, UInt32 *sounding) {
    int track = atomic_load(&sg_track);
    unsigned long at = atomic_load(&sg_place);
    UInt32 dry = 0;
    for (UInt32 i = 0; i < frames; i++) {
        if ((double)at >= sg_decoded && sg_refills && dry >= 100) sg_decoded = at + 1.6 * kRate, sg_refills = false, sg_due = 0;
        if ((double)at < sg_decoded) left[i] = right[i] = sg_sound[track][at] + (at & 1 ? 3e-5f : -3e-5f), at++;
        else left[i] = right[i] = 0, dry++;
    }
    if (sounding) *sounding = frames;
    atomic_store(&sg_place, at);
    return noErr;
}

static SGSingEngine *sg_engine;
static float *sg_out;
static atomic_bool sg_done;
static void *play(void *context) {
    float left[kSlice], right[kSlice];
    double began = now();
    for (long b = 0; b * kSlice < (long)kSeconds * kRate; b++) {
        while (now() - began < b * kSlice / (double)kRate) usleep(1000);
        int next = atomic_exchange(&sg_next, -1);
        if (next >= 0) {
            atomic_store(&sg_track, next);
            atomic_store(&sg_place, 0);
            sg_decoded = kRate * 1.6, sg_due = 0, sg_refills = false;
        }
        long seek = atomic_exchange(&sg_seek, -1);
        if (seek >= 0) {
            atomic_store(&sg_place, seek);
            sg_from[atomic_load(&sg_track)] = seek / (double)kRate;
            sg_decoded = seek + kRate * 1.6, sg_due = 0, sg_refills = false;
        }
        double at = b * kSlice / (double)kRate, has = sg_decoded - atomic_load(&sg_place);
        if (!sg_due && has < 1.2 * kRate) sg_due = at + 1.15;
        sg_refills = sg_due && at >= sg_due;
        if (sg_refills && has > 0) sg_decoded = atomic_load(&sg_place) + 1.6 * kRate, sg_due = 0, sg_refills = false;
        struct { AudioBufferList list; AudioBuffer second; } out = {{2, {{1, sizeof left, left}}}, {1, sizeof right, right}};
        SGSingGlideRender(sg_engine, kSlice, &out.list, pull, NULL);
        memcpy(sg_out + b * kSlice, left, sizeof left);
    }
    atomic_store(&sg_done, true);
    return NULL;
}

static void after(double seconds, void (^does)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), does);
}

static double sg_began;
static atomic_bool sg_skips;
static void skipTo(int track, SGSingLeave how) {
    printf("%.1f s: asked for song %d (%d): ready to go over %d, it does %d\n", now() - sg_began, track, (int)how, SGSingMashupCanCross(), SGSingMashupLeave(how));
    atomic_store(&sg_skips, true);
    SGSingEngineFlush(sg_engine);
    SGSingEngineSetLeadCap(sg_engine, 0);
    after(0.7, ^{ atomic_store(&sg_next, track); });
    after(0.8, ^{
        SGSingMashupSongBegan(SGSingEngineWhere(sg_engine).written, [NSString stringWithFormat:@"song %d", track]);
        SGSingEngineLanded(sg_engine, atomic_load(&sg_place) / (double)kRate);
        SGSingEngineSetLeadCap(sg_engine, INFINITY);
        atomic_store(&sg_skips, false);
    });
}

void SGSingMashupGo(id track, SGSingLeave how) { if (atomic_load(&sg_track) < 2) skipTo(MIN(atomic_load(&sg_track) + 1, 2), how); }
// Spotify's seek runs through methods of its own, and each drops the sound held.
void SGSingMashupGoTo(NSString *uri, SGSingLeave how) {
    if (!uri) SGSingMashupGo(nil, how);
    else if (atomic_load(&sg_track) < 2) skipTo([uri characterAtIndex:uri.length - 1] - '0', how);
}
void SGKaraokeSeekTo(double seconds) {
    printf("%.1f s: sought to %.1f s\n", now() - sg_began, seconds);
    atomic_store(&sg_skips, true);
    SGSingEngineFlush(sg_engine);
    SGSingEngineSetLeadCap(sg_engine, 0);
    after(0.05, ^{ SGSingEngineFlush(sg_engine); });
    long to = lround(seconds * kRate);
    after(0.45, ^{ atomic_store(&sg_seek, to); });
    after(0.55, ^{
        SGSingEngineLanded(sg_engine, (atomic_load(&sg_place) - to) / (double)kRate);
        SGSingEngineSetLeadCap(sg_engine, INFINITY);
        atomic_store(&sg_skips, false);
    });
}
void SGSingFindStart(NSString *uri, void (^done)(double seconds)) { done([uri isEqualToString:@"song 1"] ? 40 : 0); }
// The first 18 s of the song the URI names, off the main thread as a fetch answers.
void SGSingFetchClip(NSString *uri, void (^done)(SGSingClip *clip)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SGSingClip *clip = nil;
        for (int s = 0; s < 3 && !sg_noClip; s++) {
            if (![uri isEqualToString:[NSString stringWithFormat:@"song %d", s]]) continue;
            clip = [[SGSingClip alloc] initWithLeft:sg_sound[s] right:sg_sound[s] frames:18 * kRate];
            clip.uri = uri;
        }
        done(clip);
    });
}

// What Sing.x tells twice a second, and the bar as the player draws it.
static void clocks(void) {
    static int count;
    if (!atomic_load(&sg_skips) && SGSingMashupPhase() != SGSingStemCrossing) {
        SGSingEnginePlace at = SGSingEngineWhere(sg_engine);
        SGSingMashupClock(fmax(0, atomic_load(&sg_place) / (double)kRate - (at.written - (double)at.played) / kRate), 180);
    }
    SGSingStemBar bar = SGSingMashupBar();
    if (++count % 4 == 0) printf("%.1f s: phase %d, bar %.1f of %.1f, mark %.1f, old parts %d%d%d%d, share %.2f\n", now() - sg_began, (int)SGSingMashupPhase(), bar.at, bar.to, bar.mark,
                                 SGSingMashupFromBase(0), SGSingMashupFromBase(1), SGSingMashupFromBase(2), SGSingMashupFromBase(3), SGSingMashupShare());
    if (count % 8 == 0) {
        SGSingEngineStats stats = SGSingEngineReadStats(sg_engine);
        printf("%.1f s: lead %.1f, separated %.1f, %llu windows, mixing %d, gave up %d, %llu stops, beat heard %.2f, ready to go over %d\n", now() - sg_began, stats.lead, stats.ready, stats.windows,
               stats.mixing, SGSingEngineGaveUp(sg_engine), stats.aheadStops, SGSingMashupProgress(), SGSingMashupCanCross());
    }
    after(0.5, ^{ clocks(); });
}

static int sg_drops;
static double sg_drop, sg_dropAt;
static double sg_joined[3];   // as each song came in for the one before
// (Up to half a second, as a beat is heard better, the player hides: PlayerStemBar.m.)
// The bar between two looks at it: a fall is a fault unless the song or its stretch changed (one begins again near 0).
static void watch(void) {
    static SGSingStemBar last;
    static int song;
    static bool crossed;
    SGSingStemPhase phase = SGSingMashupPhase();
    if (crossed && phase != SGSingStemCrossing) sg_joined[atomic_load(&sg_track)] = now() - sg_began;
    crossed = phase == SGSingStemCrossing;
    if (SGSingMashupPhase() == SGSingStemCrossing) {
        last.known = NO;
    } else {
        SGSingStemBar bar = SGSingMashupBar();
        int track = atomic_load(&sg_track);
        double fall = last.at - bar.at;
        if (last.known && bar.known && track == song && fabs(bar.to - last.to) < 0.01 && fall > 0.5 && bar.at >= 1) {
            sg_drops++;
            if (fall > sg_drop) sg_drop = fall, sg_dropAt = now() - sg_began;
        }
        last = bar, song = track;
    }
    after(0.1, ^{ watch(); });
}

// How loud a tone is in 30 ms from `at`.
static double tone(long at, double hertz) {
    double a = 0, b = 0;
    int n = kRate * 3 / 100;
    for (int i = 0; i < n; i++) a += sg_out[at + i] * cos(2 * M_PI * hertz * i / kRate), b += sg_out[at + i] * sin(2 * M_PI * hertz * i / kRate);
    return 2 * hypot(a, b) / n;
}

typedef struct { double at, loud; } Hit;
static int hits(double hertz, double from, double to, Hit *into) {
    int count = 0;
    double last = 0, before = 0;
    for (double t = from; t < to; t += 0.002) {
        double loud = tone((long)(t * kRate), hertz), next = tone((long)((t + 0.002) * kRate), hertz);
        if (loud > 0.012 && loud >= before && loud > next && t - last > 0.15) into[count++] = (Hit){t, loud}, last = t;
        before = loud;
    }
    return count;
}

// A tone and clicks, a fifth longer and at another key: how loud, how high and how far off the clicks are.
static int stretches(void) {
    enum { kIn = kRate * 6, kOut = kRate * 7 };
    float *in = calloc(2 * kIn, 4), *out = calloc(2 * kOut, 4);
    for (int i = 0; i < kIn; i++) in[i] = 0.5f * sinf(2 * (float)M_PI * 440 * i / kRate), in[kIn + i] = 0.25f * sinf(2 * (float)M_PI * 660 * i / kRate);
    const float *from[2] = {in, in + kIn};
    float *to[2] = {out, out + kOut};
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    bool made = SGSingStretchMelody(from, kIn, ^double(double y) { return y / 1.2; }, 2, to, kOut, kRate);
    double took = CFAbsoluteTimeGetCurrent() - began, loud[2] = {0}, high[2] = {0};
    for (int c = 0; c < 2; c++) {
        double sum = 0, first = 0, last = 0;
        int turns = 0;
        for (int i = kRate; i < 5 * kRate; i++) {
            sum += to[c][i] * to[c][i];
            if (to[c][i - 1] < 0 && to[c][i] >= 0) {
                double at = i - to[c][i] / (to[c][i] - to[c][i - 1]);
                if (!turns++) first = at;
                last = at;
            }
        }
        loud[c] = sqrt(2 * sum / (4 * kRate));
        high[c] = (turns - 1) * kRate / (last - first);
    }
    printf("stretch: a tone of 440 is now %.2f (493.88 asked for), of 660 %.2f (740.83), %.3f and %.3f loud (0.5 and 0.25), in %.0f ms\n", high[0], high[1], loud[0], loud[1], took * 1000);
    int bad = !made || fabs(high[0] - 493.88) > 0.7 || fabs(high[1] - 740.83) > 1.2 || fabs(loud[0] - 0.5) > 0.03 || fabs(loud[1] - 0.25) > 0.02;
    memset(in, 0, 2 * kIn * 4);
    for (int k = 1; k < 11; k++) for (int i = 0; i < 1500; i++) in[k * kRate / 2 + i] = in[kIn + k * kRate / 2 + i] = 0.6f * expf(-i / 300.0f) * sinf(i * 0.4f);
    made = SGSingStretchDrums(from, kIn, ^double(double y) { return y / 1.1; }, ^double(double x) { return x * 1.1; }, to, kOut, kRate);
    double off = 0, change = 0;
    for (int k = 1; k < 11; k++) {
        // Where it fits the click as it was best, and how much is left of the difference there.
        int want = (int)lround(k * kRate / 2 * 1.1), best = 0;
        double most = -1;
        for (int d = -400; d <= 400; d++) {
            double sum = 0;
            for (int i = 0; i < 1200; i++) sum += to[0][want + d + i] * in[k * kRate / 2 + i];
            if (sum > most) most = sum, best = d;
        }
        double left = 0, all = 0;
        for (int i = 0; i < 1200; i++) left += pow(to[0][want + best + i] - in[k * kRate / 2 + i], 2), all += pow(in[k * kRate / 2 + i], 2);
        off = fmax(off, abs(best)), change = fmax(change, sqrt(left / all));
    }
    printf("stretch: a click is %.1f ms off its place at most, and %.0f%% other than it was\n", off * 1000 / kRate, change * 100);
    bad += !made || off > 0.003 * kRate || change > 0.1;
    free(in);
    free(out);
    return bad;
}

// A steady sound's pitch, from where it goes up through 0.
static double pitch(const int16_t *sound, long from, long to) {
    double first = 0, last = 0;
    int turns = 0;
    for (long i = from; i < to; i++) {
        if (sound[i - 1] >= 0 || sound[i] < 0) continue;
        double at = i - sound[i] / (double)(sound[i] - sound[i - 1]);
        if (!turns++) first = at;
        last = at;
    }
    return turns > 1 ? (turns - 1) * kRate / (last - first) : 0;
}

// The way over by itself, of three steady tones: each part silent to its turn, two semitones up to where it goes to its own key.
static int beds(void) {
    float *sound = calloc(18 * kRate, 4);
    SGSingClip *clip = [[SGSingClip alloc] initWithLeft:sound right:sound frames:18 * kRate];
    free(sound);
    const double up = pow(2, 2 / 12.0), tones[kSGSingMashParts] = {0, 700, 110, 445};
    SGSingBase loop = {.frames = 16 * 22050, .beats = 16, .period = 22050, .gain = 1}, bed;
    for (int p = kSGSingMashDrums; p < kSGSingMashParts; p++) {
        double shifted = p == kSGSingMashDrums ? tones[p] : tones[p] * up;
        for (int c = 0; c < 2; c++) {
            loop.loop[p][c] = malloc(loop.frames * 2);
            for (uint64_t i = 0; i < loop.frames; i++) loop.loop[p][c][i] = (int16_t)(8000 * sin(2 * M_PI * shifted * i / kRate));
            for (uint64_t i = 0; i < clip->frames; i++) clip->parts[p][c][i] = (int16_t)(8000 * sin(2 * M_PI * tones[p] * i / kRate));
        }
    }
    SGSingBedPlan plan = {.rate = kRate, .period = 22050, .own = 22050 * 120 / 126.0, .first = 1000, .shift = 2, .bars = 4, .gain = 1};
    SGSingBedTurns(&plan, 8, true);
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    int bad = !SGSingBedMake(clip, &loop, &plan, &bed);
    if (bad) return printf("bed: not made\n"), bad;
    printf("bed: melody over %d beats, bass at %d, cymbals from %d and drums at %d, the tempo from %d, its own key from %d, thin for %d, in at %d, made in %.0f ms\n", plan.fade, plan.turns[2], plan.hats, plan.turns[1], plan.glide, plan.key, plan.breaks, plan.join, (CFAbsoluteTimeGetCurrent() - began) * 1000);
    bad += plan.turns[2] != 12 || plan.turns[1] != 16 || plan.turns[3] || plan.key != 28;
    for (int p = kSGSingMashBass; p < kSGSingMashParts; p++) {
        double turn = bed.entry + SGSingBedPlace(&plan, plan.turns[p]), key = bed.entry + SGSingBedPlace(&plan, plan.key);
        int before = 0;
        for (long i = 0; i < (long)(turn - 0.04 * kRate); i++) before = MAX(before, abs(bed.loop[p][0][i]));
        if (p == kSGSingMashBass) {
            // None of it in the last bar, and all of it as that ends.
            int thin = 0, whole = 0;
            for (long i = (long)(key + 0.05 * kRate); i < (long)(bed.entry + SGSingBedPlace(&plan, plan.join) - 0.05 * kRate); i++) thin = MAX(thin, abs(bed.loop[p][0][i]));
            for (long i = (long)(bed.entry + SGSingBedPlace(&plan, plan.join)); i < (long)bed.frames; i++) whole = MAX(whole, abs(bed.loop[p][0][i]));
            printf("bed: the bass is %d at most in the last bar, and %d after it\n", thin, whole);
            bad += thin > 0 || whole < 7500;
        }
        double first = pitch(bed.loop[p][0], (long)(turn + 2 * kRate), (long)(turn + 3 * kRate)), late = pitch(bed.loop[p][0], (long)(key - kRate), (long)(key - 0.1 * kRate)), after = pitch(bed.loop[p][0], (long)(key + 0.1 * kRate), (long)(key + kRate)),
               alone = pitch(bed.loop[p][0], (long)(bed.entry + SGSingBedPlace(&plan, plan.join) + 0.1 * kRate), (long)bed.frames - 2000);
        printf("bed: part %d is %d before its turn, then %.2f and %.2f Hz (%.2f asked for), %.2f from its key on, %.2f alone (%.0f)\n", p, before, first, late, tones[p] * up, after, alone, tones[p]);
        bad += before > 0 || fabs(first / (tones[p] * up) - 1) > 0.002 || fabs(late / (tones[p] * up) - 1) > 0.004 || (p != kSGSingMashBass && fabs(after / tones[p] - 1) > 0.004) || fabs(alone / tones[p] - 1) > 0.002;
    }
    // Out of a mashup it goes on from the very frame of the loop that is heard there.
    SGSingBase on;
    SGSingBedPlan out = plan;
    out.on = true, out.phase = 8;
    SGSingBedTurns(&out, 8, true);
    int apart = 0;
    if (SGSingBedMake(clip, &loop, &out, &on)) {
        for (long i = 0; i < 4 * kRate; i++) apart = MAX(apart, abs(on.loop[kSGSingMashRest][0][(long)on.entry + i] - loop.loop[kSGSingMashRest][0][(8 * 22050 + i) % (long)loop.frames]));
        for (int p = 0; p < kSGSingMashParts; p++) for (int c = 0; c < 2; c++) free(on.loop[p][c]);
    } else apart = 32767;
    printf("bed: out of a mashup it is %d of 8000 off the loop at most\n", apart);
    bad += apart > 40;
    for (double beat = 0; beat < 40; beat += 0.37) bad += fabs(SGSingBedBeat(&plan, SGSingBedPlace(&plan, beat)) - beat) > 1e-6;
    for (int p = 0; p < kSGSingMashParts; p++) for (int c = 0; c < 2; c++) free(loop.loop[p][c]), free(bed.loop[p][c]);
    return bad;
}

// Four chords of a key, a voice on their notes, tuned off concert pitch: the other song's are to end up in tune with it, in the same key or the next one.
static void chords(SGSingTones *music, SGSingTones *voice, int key, const int prog[4], double off) {
    static const int kScale[2][7] = {{0, 2, 4, 5, 7, 9, 11}, {0, 2, 3, 5, 7, 8, 10}};
    const int *scale = kScale[key / 12];
    float *room = calloc(2 * 8 * kRate, 4), *sung = room + 8 * kRate;
    memset(music, 0, sizeof *music), memset(voice, 0, sizeof *voice);
    for (int b = 0; b < 4; b++) {
        for (int n = 0; n < 5; n++) {
            int step = prog[b] + (n < 4 ? 2 * (n % 3) : 1), note = (n == 0 ? 36 : n == 4 ? 60 : 48) + key % 12 + scale[step % 7] + 12 * (step / 7);
            double hertz = 440 * pow(2, (note + off - 69) / 12);
            for (int i = 0; i < 2 * kRate; i++) {
                double t = i / (double)kRate, x = 0;
                for (int h = 1; h < 6; h++) x += sin(2 * M_PI * hertz * h * t) * pow(0.6, h) * exp(-t);
                if (n < 4) room[2 * b * kRate + i] += 0.2 * x;
                if (n == 1 || (n == 4 && i > kRate)) sung[2 * b * kRate + i] += 0.3 * x;
            }
        }
    }
    SGSingTonesAdd(music, room, 8 * kRate, kRate);
    SGSingTonesAdd(voice, sung, 8 * kRate, kRate);
    free(room);
}

static int keys(void) {
    static const int kProgs[2][4] = {{0, 4, 5, 3}, {0, 5, 2, 6}};
    static SGSingTones mine, sings, theirs, other;
    int bad = 0, pairs = 0;
    double worst = 0;
    CFAbsoluteTime took = 0;
    for (int a = 0; a < 24; a += 5) {
        for (int b = 1; b < 24; b += 6) {
            double tuned = (a * 7 % 9 - 4) / 10.0, tunedB = (b * 5 % 9 - 4) / 10.0;
            chords(&mine, &sings, a, kProgs[a / 12], tuned);
            chords(&theirs, &other, b, kProgs[b / 12], tunedB);
            CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
            double shift = SGSingTonesShift(&theirs, &mine, &sings, false, NULL), whole = shift - (tuned - tunedB);
            took = fmax(took, CFAbsoluteTimeGetCurrent() - began);
            int hours[2] = {a, b};
            hours[1] = ((b % 12 + (int)lround(whole)) % 12 + 12) % 12 + b / 12 * 12;
            for (int k = 0; k < 2; k++) hours[k] = (hours[k] < 12 ? hours[k] : (hours[k] + 3) % 12) * 7 % 12;
            int apart = abs(hours[0] - hours[1]);
            apart = MIN(apart, 12 - apart);
            worst = fmax(worst, fabs(whole - round(whole)));
            bad += apart > 1 || fabs(whole - round(whole)) > 0.07;
            pairs++;
        }
    }
    printf("keys: %d of %d pairs do not go together, %.2f of a semitone out of tune at most, told in %.1f ms\n", bad, pairs, worst, took * 1000);
    return bad;
}

// Three minutes with a quiet verse and a beat that drops at 48 s, on the bar after its chorus begins to be sung.
static int drops(void) {
    NSMutableArray *bars = [NSMutableArray array], *segments = [NSMutableArray array];
    for (double t = 0.4; t < 180; t += 2) [bars addObject:@{@"start": @(t), @"duration": @2, @"confidence": @0.7}];
    for (double t = 0; t < 180; t += 0.25) {
        bool loud = (t >= 48.4 && t < 80) || t >= 112.4;
        [segments addObject:@{@"start": @(t), @"duration": @0.25, @"loudness_start": @(loud ? -14 : -24), @"loudness_max": @(loud ? -5 : -13)}];
    }
    NSDictionary *analysis = @{@"bars": bars, @"segments": segments, @"sections": @[@{@"start": @0}, @{@"start": @48}, @{@"start": @"none"}]};
    double bar = 0, found = SGSingDropIn(analysis, @[@47.9], 12, 105, &bar), none = SGSingDropIn(@{@"bars": bars, @"segments": @[]}, nil, 12, 105, NULL), odd = SGSingDropIn((NSDictionary *)@[], nil, 12, 105, NULL);
    printf("drop: found at %.1f s (48.4), %.1f with nothing to go by, %.1f with nonsense\n", found, none, odd);
    return fabs(found - 48.4) > 0.01 || bar != 2 || none != -1 || odd != -1;
}

// How loud the low end is from `from` on, in dB.
static double lowEnd(double from, double seconds) {
    double sum = 0;
    float a = 0, b = 0;
    for (long i = (long)(from * kRate) - 4000; i < (long)((from + seconds) * kRate); i++) {
        a += (sg_out[i] - a) * 0.014f, b += (a - b) * 0.014f;
        if (i >= (long)(from * kRate)) sum += b * b;
    }
    return 10 * log10(sum / (seconds * kRate) + 1e-9);
}

// What was played from `from` on, a line for each half second: how loud it is (dB), its low end and its top alone, its loudest frame, and each song's own tone.
static void levels(const char *name, double from, double to) {
    for (double t = from; t < to; t += 0.5) {
        double all = 0, low = 0, high = 0, top = 0, tones[3] = {0};
        float a = 0, b = 0, c = 0;
        long at = (long)(t * kRate);
        for (long i = at - 4000; i < at + kRate / 2; i++) {
            float x = sg_out[i];
            a += (x - a) * 0.014f, b += (a - b) * 0.014f, c += (x - c) * 0.4f;
            if (i < at) continue;
            all += x * x, low += b * b, high += (x - c) * (x - c), top = fmax(top, fabsf(x));
        }
        for (int s = 0; s < 3; s++) for (double u = t; u < t + 0.5; u += 0.01) tones[s] = fmax(tones[s], tone((long)(u * kRate), kSongs[s].tone));
        printf("%s %.1f s: %.1f dB, low %.1f, high %.1f, top %.2f, tones %.3f %.3f %.3f\n", name, t, 10 * log10(all / (kRate / 2) + 1e-9), 10 * log10(low / (kRate / 2) + 1e-9), 10 * log10(high / (kRate / 2) + 1e-9), top,
               tones[0], tones[1], tones[2]);
    }
}

static double sg_second = -1;
static void mashInSecond(void) {
    if (atomic_load(&sg_track) == 1 && SGSingMashupPhase() == SGSingStemAlone) {
        after(4, ^{
            sg_second = now() - sg_began;
            SGSingMashupClips(@[@"song 2"]);
            SGSingMashupOver(@"song 2");
        });
        return;
    }
    after(0.2, ^{ mashInSecond(); });
}

static void writeSound(const char *path) {
    FILE *file = fopen(path, "wb");
    if (!file) return;
    uint32_t frames = kSeconds * kRate, bytes = frames * 2, head[11] = {0x46464952, 36 + bytes, 0x45564157, 0x20746d66, 16, 0x00010001, kRate, kRate * 2, 0x00100002, 0x61746164, bytes};
    fwrite(head, 4, 11, file);
    for (uint32_t i = 0; i < frames; i++) {
        int16_t value = (int16_t)(fmaxf(-1, fminf(sg_out[i], 1)) * 32767);
        fwrite(&value, 2, 1, file);
    }
    fclose(file);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        for (int i = 1; i < argc; i++) sg_slow |= !strcmp(argv[i], "slow"), sg_noClip |= !strcmp(argv[i], "noclip"), sg_loads |= !strcmp(argv[i], "loads"), sg_holds |= !strcmp(argv[i], "held");
        const bool worse = sg_slow || sg_noClip || sg_loads || sg_holds;
        int bad = 0;
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (!worse) bad += stretches() + beds() + keys() + drops();
        for (int s = 0; s < 3; s++) make(s);
        sg_out = calloc((size_t)(kSeconds + 1) * kRate, sizeof(float));
        sg_engine = SGSingEngineCreate();
        SGSingEngineSetSeparator(sg_engine, [[Shares alloc] initWithModel:nil]);
        SGSingEngineSetLevel(sg_engine, 1);
        SGSingMashupMayHold(!sg_loads);
        if (sg_loads) after(45, ^{ SGSingMashupMayHold(true); });
        SGSingEngineSetOn(sg_engine, true);
        SGSingGlideOn(sg_engine, YES);
        SGSingMashupStart(sg_engine, @"song 0");
        pthread_t thread;
        pthread_create(&thread, NULL, play, NULL);
        sg_began = now();
        clocks();
        watch();
        if (worse) SGSingMashupClips(@[@"song 1"]);
        if (sg_holds) {
            after(kOverAt, ^{ SGSingMashupOver(@"song 1"); });
            after(17, ^{ SGSingMashupHurry(YES); });
        }
        if (!worse) {
            after(kOverAt, ^{
                SGSingMashupClips(@[@"song 2", @"song 1"]);
                SGSingMashupOver(@"song 2");
            });
            after(kBackAt, ^{
                SGSingMashupOver(nil);
                SGSingMashupClips(@[@"song 1", @"song 2"]);
            });
            // The second song has it with the third from where it is alone on.
            dispatch_async(dispatch_get_main_queue(), ^{ mashInSecond(); });
        }
        after(110, ^{ SGSingMashupClips(@[]); });
        while (!atomic_load(&sg_done)) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        if (argc > 1 && strstr(argv[argc - 1], ".wav")) writeSound(argv[argc - 1]);
        // Silence: nothing at all for longer than a beat of the slowest and a little.
        long quiet = 0, longest = 0, where = 0;
        for (long i = 4 * kRate; i < (kSeconds - 1L) * kRate; i++) {
            quiet = fabsf(sg_out[i]) < 1e-4f ? quiet + 1 : 0;
            if (quiet > longest) longest = quiet, where = i;
        }
        printf("longest silence %.3f s, ending at %.2f s\n", longest / (double)kRate, where / (double)kRate);
        bad += longest > kRate * 0.45;
        static Hit one[600], two[600];
        if (worse) {
            int a = hits(kSongs[0].tone, 6, kSeconds - 5, one), b = hits(kSongs[1].tone, 6, kSeconds - 5, two), both = 0;
            for (int i = 0; i < b; i++) for (int k = 0; k < a; k++) both += fabs(one[k].at - two[i].at) < 0.04;
            printf("the new song in at %.1f s, the old one over at %.1f s, %d beats of both; the bar went backward %d times\n", b ? two[0].at : -1, a ? one[a - 1].at : -1, both, sg_drops);
            bad += !b || !a || one[a - 1].at > (sg_loads ? 105 : sg_holds ? 40 : 62) || both < (sg_noClip ? 0 : sg_slow ? 3 : 6) || sg_drops > 0;
            printf(bad ? "FAILED: %d\n" : "all right (%d)\n", bad);
            return bad != 0;
        }
        // The mashup: the clip's beat heard between, on the first song's (as heard before it), and gone 3 s after.
        int main0 = hits(kSongs[0].tone, 4, kOverAt - 0.2, one), all = hits(kSongs[2].tone, kOverAt, kBackAt, two), clip = 0, close = 0;
        for (int i = 0; i < all; i++) if (two[i].loud > 0.02) two[clip++] = two[i];
        double beat = 60 / kSongs[0].bpm, shift = 0, apart = 0;
        for (int i = 0; i < main0; i++) shift += remainder(one[i].at - one[0].at, beat) / main0;
        // At double the tempo every other beat is halfway between the song's.
        for (int i = 1; i < clip; i++) close += two[i].at - two[i - 1].at < 0.75 * beat;
        double grid = close > clip / 2 ? beat / 2 : beat;
        for (int i = 0; i < clip && main0; i++) apart = fmax(apart, fabs(remainder(two[i].at - one[0].at - shift, grid)));
        double started = clip ? two[0].at - kOverAt : -1;
        int left = 0, late = hits(kSongs[2].tone, kBackAt + 3, 42, two);
        for (int i = 0; i < late; i++) left += two[i].loud > 0.02;
        printf("mashup: started %.1f s after it was asked for, %d beats of the clip, %.0f ms off the song's at most (grid %.3f s), %d still heard 3 s after its end\n", started, clip, apart * 1000, grid, left);
        bad += !main0 || clip < 8 || apart > 0.03 || left > 0;
        printf("the bar went backward %d times, %.2f s at worst (at %.1f s)\n", sg_drops, sg_drop, sg_dropAt);
        bad += sg_drops > 0;
        for (int c = 0; c < 2; c++) {
            // From where the way over began, by itself or out of the mashup, to a while after the next song came in.
            const double joined = sg_joined[c + 1], from = c ? sg_second : kBackAt + 2, barLasts = 240 / kSongs[c].bpm;
            if (joined < from + 6 || joined > kSeconds - 12) {
                printf("song %d never came in (%.1f)\n", c + 1, joined);
                bad++;
                continue;
            }
            int a = hits(kSongs[c].tone, from, joined + 8, one), b = hits(kSongs[c + 1].tone, from, joined + 8, two);
            levels(c ? "over 1:" : "over 0:", joined - 14, joined + 5);
            double worst = 0, whole = 0, last = 0;
            int both = 0;
            for (int i = 0; i < b; i++) {
                double near = 9;
                for (int k = 0; k < a; k++) if (fabs(one[k].at - two[i].at) < fabs(near)) near = one[k].at - two[i].at;
                if (fabs(near) < 0.12) worst = fmax(worst, fabs(near)), both++;
            }
            // How much of the old song's tone is there, bar for bar, back from where the next song came in: down a part at a time, its voice the last of it.
            double shares[10] = {0};
            for (double t = (c ? sg_second : kOverAt) - 5; t < (c ? sg_second : kOverAt); t += 0.004) whole = fmax(whole, tone((long)(t * kRate), kSongs[c].tone));
            for (int k = 9; k >= -1; k--) {
                double most = 0, theirs = 0;
                for (double t = joined - (k + 1) * barLasts; t < joined - k * barLasts; t += 0.004) most = fmax(most, tone((long)(t * kRate), kSongs[c].tone)), theirs = fmax(theirs, tone((long)(t * kRate), kSongs[c + 1].tone));
                if (k >= 0) shares[k] = most / whole;
                else last = most / whole;
                printf("song %d, %d bars before the next one: %.2f of it, %.3f of the next one, the low end %.1f dB\n", c, k + 1, most / whole, theirs, lowEnd(joined - (k + 1) * barLasts, barLasts));
            }
            double before = lowEnd(joined - 0.55 * barLasts, 0.4 * barLasts), after = lowEnd(joined + 0.1, barLasts);
            printf("song %d came in at %.1f s; %d beats of both, %.0f ms apart at most; its low end drops in by %.1f dB\n", c + 1, joined, both, worst * 1000, after - before);
            bad += both < 8 || worst > 0.04 || last > 0.08 || after - before < 8;
            for (int k = 8; k >= 1; k--) bad += shares[k] > shares[k + 1] + 0.1;
            // By itself its melody goes first, and its drums stay for half of the way.
            if (!c) bad += shares[6] < 0.7 || shares[5] < 0.35 || shares[3] > 0.2 || shares[3] < 0.06;
        }
        printf("the second song was gone into at %.1f s (40), the third at %.1f s (0)\n", sg_from[1], sg_from[2]);
        bad += fabs(sg_from[1] - 40) > 0.1 || sg_from[2] != 0;
        printf(bad ? "FAILED: %d\n" : "all right (%d)\n", bad);
        return bad != 0;
    }
}
