// The stem mode's way from one song into the next, on the Mac: the engine, SGSingMashup.m and the beat as the tweak compiles them,
// two made-up songs, a Spotify that takes a while to skip, and a separator that takes a while and calls fixed shares of the sound
// its parts. What was played is looked at afterward: no silence, the old song on its own beat until its end, the new song in at the
// mark with its beats on the old one's, a part at a time under the old one's voice, and alone where that ends; by itself from the first
// song to the second, and asked for from the second to the third, at a far tempo.
// Before that a mashup by hand in the first song, with the third one's clip under it; and the bar is watched for going backward.
// The stretcher by itself comes first. With a word after it, a worse day: `slow`, a model hardly faster than the song; `noclip`, no
// music of the next song to be had; `loads`, the model there only after 45 s. There the next song is to come in all the same.
//     stems/build.sh [folder with VitrineBeat.mlmodelc]; then build/stems/stems [slow|noclip|loads] [file.wav]
#import <Foundation/Foundation.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <stdatomic.h>
#import "Shared/Sing/SGSingEngine.h"
#import "Shared/Sing/SGSingSeparator.h"
#import "Shared/Sing/SGSingMashup.h"
#import "Shared/Sing/SGSingGlide.h"
#import "Shared/Sing/SGSingClip.h"
#import "Shared/Sing/SGSingStretch.h"
#import "SGPrefs.h"

enum { kRate = 44100, kSlice = 512, kSeconds = 160 };
static const double kOverAt = 20, kBackAt = 38;   // the mashup asked for and given up, well before the first song's mark
static NSInteger sg_cross = 1, sg_key = 2;
NSInteger SGInt(NSString *key, NSInteger fallback) {
    if ([key isEqualToString:SGKeyStemCross]) return sg_cross;
    if ([key isEqualToString:SGKeyStemKey]) return sg_key;
    return fallback;
}
BOOL SGHidden(NSString *key) { return NO; }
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

static bool sg_slow, sg_noClip, sg_loads;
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
void SGKaraokeSeekTo(double seconds) {}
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
// (Up to half a second, as a beat is heard better, the player hides: PlayerStemBar.m.)
// The bar between two looks at it: a fall is a fault unless the song or its stretch changed (one begins again near 0).
static void watch(void) {
    static SGSingStemBar last;
    static int song;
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
        for (int i = 1; i < argc; i++) sg_slow |= !strcmp(argv[i], "slow"), sg_noClip |= !strcmp(argv[i], "noclip"), sg_loads |= !strcmp(argv[i], "loads");
        const bool worse = sg_slow || sg_noClip || sg_loads;
        int bad = 0;
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (!worse) bad += stretches();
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
        else after(kOverAt, ^{
            SGSingMashupClips(@[@"song 2"]);
            SGSingMashupOver(@"song 2");
        });
        if (!worse) after(kBackAt, ^{
            SGSingMashupOver(nil);
            SGSingMashupClips(@[@"song 1"]);
        });
        if (!worse) after(64, ^{ SGSingMashupClips(@[@"song 2"]); });
        if (!worse) after(65, ^{ SGSingMashupHurry(YES); });
        after(worse ? 110 : 88, ^{ SGSingMashupClips(@[]); });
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
            int a = hits(kSongs[0].tone, 6, 150, one), b = hits(kSongs[1].tone, 6, 150, two), both = 0;
            for (int i = 0; i < b; i++) for (int k = 0; k < a; k++) both += fabs(one[k].at - two[i].at) < 0.04;
            printf("the new song in at %.1f s, the old one over at %.1f s, %d beats of both; the bar went backward %d times\n", b ? two[0].at : -1, a ? one[a - 1].at : -1, both, sg_drops);
            bad += !b || !a || one[a - 1].at > (sg_loads ? 105 : 62) || both < (sg_noClip ? 0 : sg_slow ? 3 : 6) || sg_drops > 0;
            printf(bad ? "FAILED: %d\n" : "all right (%d)\n", bad);
            return bad != 0;
        }
        // The mashup: the clip's beat heard between, on the first song's (as heard before it), and gone 3 s after.
        int main0 = hits(kSongs[0].tone, 6, kOverAt - 1, one), all = hits(kSongs[2].tone, kOverAt, kBackAt, two), clip = 0, close = 0;
        for (int i = 0; i < all; i++) if (two[i].loud > 0.02) two[clip++] = two[i];
        double beat = 60 / kSongs[0].bpm, shift = 0, apart = 0;
        for (int i = 0; i < main0; i++) shift += remainder(one[i].at - one[0].at, beat) / main0;
        // At double the tempo every other beat is halfway between the song's.
        for (int i = 1; i < clip; i++) close += two[i].at - two[i - 1].at < 0.75 * beat;
        double grid = close > clip / 2 ? beat / 2 : beat;
        for (int i = 0; i < clip && main0; i++) apart = fmax(apart, fabs(remainder(two[i].at - one[0].at - shift, grid)));
        double started = clip ? two[0].at - kOverAt : -1;
        int left = 0, late = hits(kSongs[2].tone, kBackAt + 3, 55, two);
        for (int i = 0; i < late; i++) left += two[i].loud > 0.02;
        printf("mashup: started %.1f s after it was asked for, %d beats of the clip, %.0f ms off the song's at most (grid %.3f s), %d still heard 3 s after its end\n", started, clip, apart * 1000, grid, left);
        bad += !main0 || clip < 8 || apart > 0.03 || left > 0;
        printf("the bar went backward %d times, %.2f s at worst (at %.1f s)\n", sg_drops, sg_drop, sg_dropAt);
        bad += sg_drops > 0;
        const double spans[2][2] = {{6, 63}, {61, 120}};
        for (int c = 0; c < 2; c++) {
            int a = hits(kSongs[c].tone, spans[c][0], spans[c][1], one), b = hits(kSongs[c + 1].tone, spans[c][0], spans[c][1], two);
            printf("going over %d: the old song's beats:", c);
            for (int i = 0; i < a; i++) printf(" %.3f%s", one[i].at, i && one[i].loud > 1.5 * one[i - 1].loud ? "*" : "");
            printf("\nthe new one's:");
            for (int i = 0; i < b; i++) printf(" %.3f/%.3f", two[i].at, two[i].loud);
            if (b) levels(c ? "over 1:" : "over 0:", two[0].at - 3, fmin(two[0].at + 24, kSeconds - 2));
            // The new one's beats beside the old one's while both are there.
            double worst = 0;
            int both = 0;
            for (int i = 0; i < b; i++) {
                double near = 9;
                for (int k = 0; k < a; k++) if (fabs(one[k].at - two[i].at) < fabs(near)) near = one[k].at - two[i].at;
                if (fabs(near) < 0.2) worst = fmax(worst, fabs(near)), both++;
            }
            // The old one keeps its beat through the skip, up to where the new one comes in.
            double off = 0;
            // Not across the mashup, where only the old one's voice is left of its tone, too faint to time.
            for (int i = 1; i < a && b && one[i].at < two[0].at - 4; i++) {
                if (one[i].at > kOverAt && one[i - 1].at < kBackAt + 3) continue;
                off = fmax(off, fabs(one[i].at - one[i - 1].at - 60 / kSongs[c].bpm));
            }
            printf("\nthe new one in at %.1f s, the old one over at %.1f s, off its beat by %.0f ms at most before", b ? two[0].at : -1, a ? one[a - 1].at : -1, off * 1000);
            bad += off > 0.02 || !b || !a || (c == 0 && (two[0].at < 38 || two[0].at > 72)) || (c && (two[0].at < 65 || two[0].at > 78)) || one[a - 1].at - two[0].at < (c ? 4 : 5) || one[a - 1].at - two[0].at > (c ? 35 : 20);
            printf("\n%d beats of both, %.0f ms apart at most\n", both, worst * 1000);
            bad += both < 8 || worst > 0.04;   // as far as a stretch moves two tones apart in the last bars, where the tempo goes over
        }
        printf(bad ? "FAILED: %d\n" : "all right (%d)\n", bad);
        return bad != 0;
    }
}
