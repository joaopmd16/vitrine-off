#import <stdatomic.h>
#import "SGSingBed.h"
#import "SGSingStretch.h"

static const double kPre = 0.05;            // seconds made ahead of the first beat, and of each place where one sound goes over into another
static const double kEarly = 0.022;         // and what comes in on a beat is there this much before it
static const double kOpens = 700, kOpen = 25;   // hertz: what is under it is left out as the melody comes in, down to nothing left out
static const int kAfter = 16;               // beats of the next song's own tempo, and as many again for as long as it is late

int SGSingBedGlide(double period, double to, double rate, int most) {
    double off = fabs(to / period - 1);
    int beats = off < 0.035 ? 4 : off < 0.09 ? 8 : 12;
    while (beats > 4 && (beats > most || beats * (period + to) / 2 > 6 * rate)) beats -= 4;
    return beats;
}

// How long `beats` last with the tempo going evenly from the one to the other.
static double glideLasts(double period, double to, int beats) {
    return 2 * beats / (1 / period + 1 / to);
}

static double ownPeriod(const SGSingBedPlan *plan) {
    return plan->own * plan->rate / kSGSingRate;
}

double SGSingBedJoin(const SGSingBedPlan *plan) {
    return plan->glide * plan->period + glideLasts(plan->period, ownPeriod(plan), plan->join - plan->glide);
}

static float loopAt(const int16_t *loop, uint64_t frames, double place) {
    place = fmod(place, (double)frames);
    if (place < 0) place += (double)frames;
    uint64_t i = MIN((uint64_t)place, frames - 1), next = i + 1 < frames ? i + 1 : 0, before = i ? i - 1 : frames - 1, last = next + 1 < frames ? next + 1 : 0;
    float t = (float)(place - (double)i), a = loop[before], b = loop[i], c = loop[next], d = loop[last];
    if (t < 1e-4f) return b;
    return b + 0.5f * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)));
}

static inline float ramp(double at, double from, double over) {
    return (float)fmax(0, fmin((at - from) / over, 1));
}

bool SGSingBedMake(SGSingClip *clip, const SGSingBase *loop, const SGSingBedPlan *asked, SGSingBase *bed) {
    const SGSingBedPlan plan = *asked;
    const double ratio = plan.rate / kSGSingRate, to = ownPeriod(&plan), pre = round(kPre * plan.rate);
    const int glides = plan.join - plan.glide, all = (int)floor(((double)clip->frames - plan.first) / (4 * plan.own));
    int after = MIN(kAfter, 4 * all - glides) / 4 * 4;
    if (after < 4) after = 4;
    const double lasts = glideLasts(plan.period, to, glides), turns = pre + plan.glide * plan.period, joins = turns + lasts;
    const uint64_t frames = (uint64_t)llround(joins + after * to);
    // The bars of the clip from there on: the ones that follow in the loop, unless the clip is over too soon.
    const int follows = plan.bar + plan.glide / 4 % MAX(plan.bars, 1), from = MAX(0, MIN(follows, all - (glides + after) / 4));
    const double start = plan.first + 4 * from * plan.own, own = plan.own, period = plan.period / ratio, glide = lasts / ratio;
    const int64_t lead = llround(kPre * kSGSingRate);
    const uint64_t count = (uint64_t)llround((double)(frames - (uint64_t)llround(turns)) / ratio) + (uint64_t)lead + 2, bends = MIN(count, (uint64_t)(lead + llround(glide) + lead));
    memset(bed, 0, sizeof *bed);
    __block atomic_bool failed = false;
    static const int kParts[] = {kSGSingMashRest, kSGSingMashDrums, kSGSingMashBass};
    dispatch_apply(3, DISPATCH_APPLY_AUTO, ^(size_t k) {
        const int p = kParts[k];
        if (!loop->loop[p][0]) return;
        float *room = calloc((size_t)(4 * count), sizeof(float)), *in = malloc(2 * (size_t)clip->frames * sizeof(float)), *other = ratio != 1 ? calloc(2 * (size_t)((double)count * ratio + 64), sizeof(float)) : NULL;
        for (int c = 0; c < 2; c++) bed->loop[p][c] = malloc((size_t)frames * sizeof(int16_t));
        if (!room || !in || (ratio != 1 && !other) || !bed->loop[p][0] || !bed->loop[p][1]) {
            failed = true;
        } else {
            const float *const parts[2] = {in, in + clip->frames};
            float *const bent[2] = {room, room + count}, *const made[2] = {room + 2 * count, room + 3 * count};
            for (int c = 0; c < 2; c++) for (uint64_t i = 0; i < clip->frames; i++) in[(uint64_t)c * clip->frames + i] = clip->parts[p][c][i] * (1.0f / kSGSingLoopScale);
            // Beats on from `start` at a frame, the tempo going evenly over; and the frame of one.
            const double begins = 1 / period, by = (1 / own - 1 / period) / (2 * glide);
            SGSingMap source = ^double(double frame) {
                double t = frame - (double)lead, beats = t <= 0 ? t * begins : t < glide ? t * begins + t * t * by : glides + (t - glide) / own;
                return start + beats * own;
            };
            SGSingMap output = ^double(double frame) {
                double beats = (frame - start) / own, t;
                if (beats <= 0) t = beats / begins;
                else if (beats >= glides) t = glide + (beats - glides) * own;
                else t = fabs(by) < 1e-15 ? beats / begins : 2 * beats / (begins + sqrt(begins * begins + 4 * by * beats));
                return t + (double)lead;
            };
            if (!(p == kSGSingMashDrums ? SGSingStretchDrums(parts, clip->frames, source, output, bent, bends, kSGSingRate) : SGSingStretchMelody(parts, clip->frames, source, 0, bent, bends, kSGSingRate))) failed = true;
            // From the next song's own tempo on, the clip as it is.
            const double turn = (double)lead + glide;
            const int64_t as = llround(source(turn) - turn);
            for (int c = 0; c < 2; c++) {
                for (uint64_t i = 0; i < count; i++) {
                    float straight = ramp((double)i, turn - 0.03 * kSGSingRate, 0.025 * kSGSingRate);
                    int64_t at = (int64_t)i + as;
                    float value = straight > 0 && at >= 0 && at < (int64_t)clip->frames ? parts[c][at] : 0;
                    made[c][i] = (i < bends ? bent[c][i] : 0) * (1 - straight) + value * straight;
                }
            }
            const float *next[2] = {made[0], made[1]};
            uint64_t has = count;
            if (ratio != 1) {
                has = (uint64_t)((double)count * ratio);
                for (int c = 0; c < 2; c++) {
                    if (!SGSingResample(made[c], count, 1 / ratio, other + (uint64_t)c * has, has)) failed = true;
                    next[c] = other + (uint64_t)c * has;
                }
            }
            const int64_t offset = llround(turns) - llround((double)lead * ratio);
            const double pace = (double)loop->frames / loop->beats / plan.period, drops = pre + plan.drop * plan.period - kEarly * plan.rate;
            const bool opens = p == kSGSingMashRest, low = p != kSGSingMashRest;
            const double opened = pre + 4 * plan.period;
            for (int c = 0; c < 2 && !failed; c++) {
                float one = 0, two = 0, a1 = 0, a2 = 0, a3 = 0, k1 = (float)M_SQRT2;
                for (uint64_t i = 0; i < frames; i++) {
                    double at = (double)i;
                    float over = ramp(at, turns - 0.03 * plan.rate, 0.025 * plan.rate), value = 0;
                    if (over < 1) value = (1 - over) * plan.gain * loopAt(loop->loop[p][c], loop->frames, (at - pre) * pace) * (1.0f / kSGSingLoopScale);
                    int64_t place = (int64_t)i - offset;
                    // As loud as the song it is of by the time that comes in.
                    if (over > 0 && place >= 0 && place < (int64_t)has) value += over * (plan.gain + (1 - plan.gain) * ramp(at, turns, lasts)) * next[c][place];
                    if (low) value *= ramp(at, drops, 0.015 * plan.rate);
                    if (opens && at < opened) {
                        // A second-order high pass going down (Simper's state variable filter).
                        if (i % 32 == 0) {
                            double way = ramp(at, pre, opened - pre), g = tan(M_PI * kOpens * pow(kOpen / kOpens, way) / plan.rate);
                            a1 = (float)(1 / (1 + g * (g + k1))), a2 = (float)g * a1, a3 = (float)g * a2;
                        }
                        float v3 = value - two, v1 = a1 * one + a2 * v3, v2 = two + a2 * one + a3 * v3;
                        one = 2 * v1 - one, two = 2 * v2 - two;
                        float high = value - k1 * v1 - v2;
                        value = high + (value - high) * ramp(at, opened - plan.period, plan.period);
                    }
                    bed->loop[p][c][i] = (int16_t)(fmaxf(-1.99f, fminf(value, 1.99f)) * kSGSingLoopScale);
                }
            }
        }
        free(room);
        free(in);
        free(other);
    });
    if (failed) {
        for (int p = 0; p < kSGSingMashParts; p++) for (int c = 0; c < 2; c++) free(bed->loop[p][c]), bed->loop[p][c] = NULL;
        return false;
    }
    // At its end, where it goes round, the bars just before where it goes on lead into it.
    const uint64_t again = (uint64_t)llround(after * to), over = (uint64_t)(0.02 * plan.rate);
    for (int p = 0; p < kSGSingMashParts; p++) {
        for (int c = 0; c < 2 && bed->loop[p][0]; c++) {
            int16_t *sound = bed->loop[p][c];
            for (uint64_t i = 0; i < over; i++) {
                float in = (float)(i + 1) / (float)over;
                uint64_t at = frames - over + i;
                sound[at] = (int16_t)(sound[at] * (1 - in) + sound[at - again] * in);
            }
        }
    }
    bed->frames = frames;
    bed->period = plan.period;
    bed->beats = (double)frames / plan.period;
    bed->entry = pre;
    bed->again = (double)again;
    bed->gain = 1;
    bed->headroom = loop->headroom;
    bed->baked = true;
    return true;
}
