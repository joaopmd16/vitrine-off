#import <stdatomic.h>
#import "SGSingBed.h"
#import "SGSingStretch.h"

static const double kPre = 0.05;            // seconds made ahead of the first beat, and of each place where one sound goes over into another
static const double kEarly = 0.022;         // and what comes in on a beat is there this much before it
static const double kGlides = 7;            // seconds the tempo takes from the one song's to the other's, at the most
static const int kAfter = 16;               // beats of the next song's own tempo, and as many again for as long as it is late

static double ownPeriod(const SGSingBedPlan *plan) {
    return plan->own * plan->rate / kSGSingRate;
}

// The tempo goes evenly from the one to the other: the frames it takes to a beat of the glide, and the beat after so many frames.
static double glideTo(double period, double to, int beats, double beat) {
    double begins = 1 / period, lasts = 2 * beats / (1 / period + 1 / to), by = (1 / to - 1 / period) / (2 * lasts);
    return fabs(by) < 1e-15 ? beat / begins : 2 * beat / (begins + sqrt(begins * begins + 4 * by * beat));
}

static double glideAt(double period, double to, int beats, double frames) {
    double lasts = 2 * beats / (1 / period + 1 / to);
    return frames / period + frames * frames * (1 / to - 1 / period) / (2 * lasts);
}

double SGSingBedPlace(const SGSingBedPlan *plan, double beat) {
    const double to = ownPeriod(plan);
    if (beat <= plan->glide) return beat * plan->period;
    double place = plan->glide * plan->period;
    if (beat <= plan->join) return place + glideTo(plan->period, to, plan->join - plan->glide, beat - plan->glide);
    return place + glideTo(plan->period, to, plan->join - plan->glide, plan->join - plan->glide) + (beat - plan->join) * to;
}

double SGSingBedBeat(const SGSingBedPlan *plan, double frames) {
    const double begins = plan->glide * plan->period, joins = SGSingBedPlace(plan, plan->join);
    if (frames <= begins) return frames / plan->period;
    if (frames <= joins) return plan->glide + glideAt(plan->period, ownPeriod(plan), plan->join - plan->glide, frames - begins);
    return plan->join + (frames - joins) / ownPeriod(plan);
}

void SGSingBedTurns(SGSingBedPlan *plan, int bars, bool apart) {
    const double to = ownPeriod(plan), off = fabs(to / plan->period - 1);
    memset(plan->turns, 0, sizeof plan->turns);
    plan->join = 4 * bars;
    // Without a drum and a bass of its own to bring, the music comes in as one.
    const int melody = apart ? MAX(1, MIN(bars / 2, bars - 2)) : 0, bass = apart ? MAX(1, MIN((int)lround(bars * 0.25), melody)) : 0;
    plan->turns[kSGSingMashBass] = 4 * bass;
    plan->turns[kSGSingMashRest] = 4 * melody;
    // This song's melody is gone before the tempo goes: only its voice goes along with that.
    const int takes = bars < 6 ? 4 : 8;
    int glides = off < 0.02 ? 4 : off < 0.06 ? 8 : 12;
    while (glides > 4 && (glides * (plan->period + to) / 2 > kGlides * plan->rate || plan->join - glides < 4 * melody + takes)) glides -= 4;
    plan->glide = MAX(0, plan->join - glides);
    plan->fade = MAX(2, MIN(takes, plan->glide - 4 * melody));
    // Out of the key the voice is in only once that is over, unless what is between them is no more than how the two are tuned.
    plan->key = fabs(plan->shift) < 0.5 ? plan->join : plan->join - 4;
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
    const double turns = pre + plan.glide * plan.period, joins = pre + SGSingBedPlace(&plan, plan.join), lasts = joins - turns;
    const uint64_t frames = (uint64_t)llround(joins + after * to);
    // The bars of the clip from there on: the ones that follow in the loop, unless the clip is over too soon.
    const int follows = plan.bar + plan.glide / 4 % MAX(plan.bars, 1), from = MAX(0, MIN(follows, all - (glides + after) / 4));
    const double start = plan.first + 4 * from * plan.own, own = plan.own, period = plan.period / ratio, glide = lasts / ratio;
    const int64_t lead = llround(kPre * kSGSingRate);
    const uint64_t count = (uint64_t)llround((double)(frames - (uint64_t)llround(turns)) / ratio) + (uint64_t)lead + 2, bends = MIN(count, (uint64_t)(lead + llround(glide) + lead));
    // The frame of those from which on it is in its own key.
    const double keyed = (double)lead + (SGSingBedPlace(&plan, plan.key) + pre - turns) / ratio;
    const bool shifts = fabs(plan.shift) > 0.01;
    memset(bed, 0, sizeof *bed);
    __block atomic_bool failed = false;
    static const int kParts[] = {kSGSingMashRest, kSGSingMashDrums, kSGSingMashBass};
    dispatch_apply(3, DISPATCH_APPLY_AUTO, ^(size_t k) {
        const int p = kParts[k];
        if (!loop->loop[p][0]) return;
        const bool drums = p == kSGSingMashDrums, two = !drums && shifts && plan.key < plan.join;
        float *room = calloc((size_t)((two ? 6 : 4) * count), sizeof(float)), *in = malloc(2 * (size_t)clip->frames * sizeof(float)), *other = ratio != 1 ? calloc(2 * (size_t)((double)count * ratio + 64), sizeof(float)) : NULL;
        for (int c = 0; c < 2; c++) bed->loop[p][c] = malloc((size_t)frames * sizeof(int16_t));
        if (!room || !in || (ratio != 1 && !other) || !bed->loop[p][0] || !bed->loop[p][1]) {
            failed = true;
        } else {
            const float *const parts[2] = {in, in + clip->frames};
            float *const bent[2] = {room, room + count}, *const made[2] = {room + 2 * count, room + 3 * count}, *const back[2] = {room + 4 * count, room + 5 * count};
            for (int c = 0; c < 2; c++) for (uint64_t i = 0; i < clip->frames; i++) in[(uint64_t)c * clip->frames + i] = clip->parts[p][c][i] * (1.0f / kSGSingLoopScale);
            // Beats on from `start` at a frame, the tempo going evenly over; and the frame of one.
            SGSingMap source = ^double(double frame) {
                double t = frame - (double)lead;
                return start + own * (t <= 0 ? t / period : t < glide ? glideAt(period, own, glides, t) : glides + (t - glide) / own);
            };
            SGSingMap output = ^double(double frame) {
                double beats = (frame - start) / own;
                return (double)lead + (beats <= 0 ? beats * period : beats >= glides ? glide + (beats - glides) * own : glideTo(period, own, glides, beats));
            };
            if (!(drums ? SGSingStretchDrums(parts, clip->frames, source, output, bent, bends, kSGSingRate) : SGSingStretchMelody(parts, clip->frames, source, shifts ? plan.shift : 0, bent, bends, kSGSingRate))) failed = true;
            if (two && !SGSingStretchMelody(parts, clip->frames, source, 0, back, bends, kSGSingRate)) failed = true;
            // From the next song's own tempo on, the clip as it is.
            const double turn = (double)lead + glide;
            const int64_t as = llround(source(turn) - turn);
            for (int c = 0; c < 2; c++) {
                for (uint64_t i = 0; i < count; i++) {
                    float straight = ramp((double)i, turn - 0.03 * kSGSingRate, 0.025 * kSGSingRate);
                    int64_t at = (int64_t)i + as;
                    float value = straight > 0 && at >= 0 && at < (int64_t)clip->frames ? parts[c][at] : 0, way = i < bends ? bent[c][i] : 0;
                    if (two && i < bends) {
                        float keys = ramp((double)i, keyed - 0.03 * kSGSingRate, 0.025 * kSGSingRate);
                        way += keys * (back[c][i] - way);
                    }
                    made[c][i] = way * (1 - straight) + value * straight;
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
            const double pace = (double)loop->frames / loop->beats / plan.period, comes = pre + plan.turns[p] * plan.period - kEarly * plan.rate;
            const double takes = p == kSGSingMashRest ? plan.fade * plan.period : 0.015 * plan.rate;
            for (int c = 0; c < 2 && !failed; c++) {
                for (uint64_t i = 0; i < frames; i++) {
                    double at = (double)i;
                    // Up as this song's own goes down, as loud together all the way (mashGains).
                    float up = ramp(at, comes, takes), over = ramp(at, turns - 0.03 * plan.rate, 0.025 * plan.rate), value = 0;
                    if (up <= 0) {
                        bed->loop[p][c][i] = 0;
                        continue;
                    }
                    if (over < 1) value = (1 - over) * plan.gain * loopAt(loop->loop[p][c], loop->frames, (at - pre) * pace) * (1.0f / kSGSingLoopScale);
                    int64_t place = (int64_t)i - offset;
                    // As loud as the song it is of by the time that comes in.
                    if (over > 0 && place >= 0 && place < (int64_t)has) value += over * (plan.gain + (1 - plan.gain) * ramp(at, turns, lasts)) * next[c][place];
                    if (up < 1) value *= sinf(up * (float)M_PI_2);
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
    for (int p = 0; p < kSGSingMashParts; p++) bed->turns[p] = plan.turns[p];
    return true;
}
