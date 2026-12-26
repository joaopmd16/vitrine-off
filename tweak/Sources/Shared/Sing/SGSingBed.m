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
    // There already, it has no more turns. Without a drum and a bass of its own the music comes in as one, and this song's go once that is up.
    const int drums = plan->on ? 0 : MAX(1, MIN((int)lround(bars * 0.5), bars - 2)), bass = plan->on ? 0 : apart ? MAX(1, MIN((int)lround(bars * 0.35), drums)) : drums;
    plan->turns[kSGSingMashBass] = 4 * bass;
    plan->turns[kSGSingMashDrums] = 4 * drums;
    plan->fade = plan->on ? 0 : MIN(12, 4 * bass);
    plan->hats = MAX(0, 4 * drums - MAX(4, 4 * (drums - bass)));
    plan->breaks = bars < 4 || 4 * to > 2.7 * plan->rate ? 2 : 4;
    // This song's melody and drums are gone before the tempo goes: only its voice goes along with that.
    const int least = MAX(4 * drums, plan->fade);
    // Too far for the voice to go along with, it is a short one, as that is over by then.
    int glides = off < 0.02 ? 4 : off < 0.06 || off > 0.2 ? 8 : 12;
    while (glides > 4 && (glides * (plan->period + to) / 2 > kGlides * plan->rate || plan->join - glides < least)) glides -= 4;
    plan->glide = MAX(0, plan->join - glides);
    // Out of the key the voice is in only once that is over, unless what is between them is no more than how the two are tuned.
    plan->key = fabs(plan->shift) < 0.5 ? plan->join : plan->join - plan->breaks;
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

// A second-order filter (Simper's state variable one), its corner set now and then: what is over that, or under it.
typedef struct { float one, two, a1, a2, a3, k; } Pass;

static void setPass(Pass *pass, double hertz, double rate) {
    double g = tan(M_PI * fmin(hertz, 0.45 * rate) / rate);
    pass->k = (float)M_SQRT2;
    pass->a1 = (float)(1 / (1 + g * (g + pass->k))), pass->a2 = (float)g * pass->a1, pass->a3 = (float)g * pass->a2;
}

static inline float highOf(Pass *pass, float x) {
    float v3 = x - pass->two, v1 = pass->a1 * pass->one + pass->a2 * v3, v2 = pass->two + pass->a2 * pass->one + pass->a3 * v3;
    pass->one = 2 * v1 - pass->one, pass->two = 2 * v2 - pass->two;
    return x - pass->k * v1 - v2;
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
    const int follows = plan.bar + (plan.phase + plan.glide) / 4 % MAX(plan.bars, 1), from = MAX(0, MIN(follows, all - (glides + after) / 4));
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
            const double perBeat = (double)loop->frames / loop->beats, pace = perBeat / plan.period, phase = pre * pace - plan.phase * perBeat;
            const double early = kEarly * plan.rate, comes = pre + plan.turns[p] * plan.period - early, takes = p == kSGSingMashRest && plan.fade ? plan.fade * plan.period : 0.015 * plan.rate;
            // Where it is without its low end, from and to; and where nothing of the drums is struck any more.
            const double thins = pre + SGSingBedPlace(&plan, plan.join - plan.breaks) - early, drops = joins - early, silent = pre + SGSingBedPlace(&plan, plan.join - 0.5) - early;
            const double hats = pre + plan.hats * plan.period - early, struck = pre + plan.turns[kSGSingMashDrums] * plan.period - early;
            const bool brings = p == kSGSingMashRest && loop->loop[kSGSingMashDrums][0] && struck > hats;
            for (int c = 0; c < 2 && !failed; c++) {
                Pass opens = {0}, thin = {0}, tops = {0};
                setPass(&tops, 4000, plan.rate);
                for (uint64_t i = 0; i < frames; i++) {
                    double at = (double)i;
                    float up = plan.on ? 1 : ramp(at, comes, takes), over = ramp(at, turns - 0.03 * plan.rate, 0.025 * plan.rate), value = 0;
                    if (up > 0) {
                        if (over < 1) value = (1 - over) * plan.gain * loopAt(loop->loop[p][c], loop->frames, at * pace - phase) * (1.0f / kSGSingLoopScale);
                        int64_t place = (int64_t)i - offset;
                        // As loud as the song it is of by the time that comes in.
                        if (over > 0 && place >= 0 && place < (int64_t)has) value += over * (plan.gain + (1 - plan.gain) * ramp(at, turns, lasts)) * next[c][place];
                        if (up < 1) {
                            // Out of the highs, all of it there a little before the end of its time; up as this song's own goes down (mashGains).
                            if (p == kSGSingMashRest && i % 32 == 0) setPass(&opens, 900 * pow(30 / 900.0, up), plan.rate);
                            if (p == kSGSingMashRest) value += (highOf(&opens, value) - value) * (1 - ramp(up, 0.8, 0.2));
                            value *= sinf(up * (float)M_PI_2);
                        }
                    }
                    // Its cymbals before its drums, which have them too from there on.
                    if (brings && at > hats && at < struck + 0.015 * plan.rate) {
                        float top = highOf(&tops, plan.gain * loopAt(loop->loop[kSGSingMashDrums][c], loop->frames, at * pace - phase) * (1.0f / kSGSingLoopScale));
                        value += top * ramp(at, hats, 0.8 * (struck - hats)) * (1 - ramp(at, struck, 0.015 * plan.rate));
                    }
                    if (at > thins && at < drops) {
                        const float back = 1 - ramp(at, drops - 0.006 * plan.rate, 0.006 * plan.rate);
                        double way = ramp(at, thins, drops - thins);
                        if (p == kSGSingMashBass) {
                            value *= 1 - ramp(at, thins, 0.02 * plan.rate) * back;
                        } else {
                            bool drums = p == kSGSingMashDrums;
                            if (i % 32 == 0) setPass(&thin, drums ? 260 * pow(3200 / 260.0, way) : 90 * pow(700 / 90.0, way), plan.rate);
                            float high = highOf(&thin, value);
                            value += (high - value) * ramp(at, thins, 0.01 * plan.rate) * back;
                            if (drums) value *= 1 - ramp(at, silent, 0.012 * plan.rate) * back;
                        }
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
    bed->carries = plan.on;
    for (int p = 0; p < kSGSingMashParts; p++) bed->turns[p] = plan.turns[p];
    return true;
}
