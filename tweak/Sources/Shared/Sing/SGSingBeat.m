// See SGSingBeat.h. The beat: how much louder each of eight bands gets, two hundred times a second, compared with itself a beat
// later, then beats laid over it at every tempo and offset nearby. The notes: how strongly each of four octaves of semitones rings.
// The loop: short pieces of it, each taken where it best carries on the one before, laid over one another at the new pace.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "SGSingBeat.h"

enum { kEnvelopeRate = 200, kBands = 8 };
static const float kEar = 20;   // how much the quiet counts: of 5 s of 144 songs less their vocals, 20 told the tempo best
static const double kSlowest = 62, kFastest = 190, kUsual = 112, kSpread = 0.55;   // beats a minute, and octaves

static float at(const float *values, int count, double place) {
    int i = (int)floor(place);
    if (i < 0 || i + 1 >= count) return 0;
    float part = (float)(place - i);
    return values[i] * (1 - part) + values[i + 1] * part;
}

// How strong the beats every `step` from `offset` are, on average.
static float comb(const float *values, int count, double step, double offset) {
    float sum = 0;
    int beats = 0;
    for (double place = offset; place < count - 1; place += step, beats++) sum += at(values, count, place);
    return beats ? sum / beats : 0;
}

static void hearNotes(const float *mono, uint64_t frames, double rate, float notes[12]) {
    enum { kEvery = 8, kPiece = 2048, kOctaves = 4 };
    double slow = rate / kEvery, sums[12] = {0};
    uint64_t count = frames / kEvery;
    float *low = malloc((size_t)(count + 1) * sizeof(float));
    if (!low) return;
    for (uint64_t i = 0; i < count; i++) {
        float sum = 0;
        for (int k = 0; k < kEvery; k++) sum += mono[i * kEvery + (uint64_t)k];
        low[i] = sum / kEvery;
    }
    for (uint64_t start = 0; start + kPiece <= count; start += kPiece) {
        for (int n = 0; n < 12 * kOctaves; n++) {
            double w = 2 * M_PI * 130.8128 * pow(2, n / 12.0) / slow, c = 2 * cos(w), a = 0, b = 0;
            for (int i = 0; i < kPiece; i++) {
                double hann = 0.5 - 0.5 * cos(2 * M_PI * i / kPiece), next = low[start + (uint64_t)i] * hann + c * a - b;
                b = a;
                a = next;
            }
            sums[n % 12] += sqrt(fmax(0, a * a + b * b - c * a * b));
        }
    }
    free(low);
    double mean = 0, length = 0;
    for (int n = 0; n < 12; n++) mean += sums[n] / 12;
    for (int n = 0; n < 12; n++) length += (sums[n] - mean) * (sums[n] - mean);
    length = sqrt(length);
    for (int n = 0; n < 12; n++) notes[n] = length > 0 ? (float)((sums[n] - mean) / length) : 0;
}

bool SGSingHearPulse(const float *mono, uint64_t frames, double rate, double near, SGSingPulse *pulse) {
    memset(pulse, 0, sizeof *pulse);
    double hop = rate / kEnvelopeRate;
    int count = (int)(frames / hop);
    if (count < 3 * kEnvelopeRate) return false;
    float *rises = calloc((size_t)count * 2, sizeof(float));
    if (!rises) return false;
    float *bass = rises + count;
    // Eight bands, two octave filters in a row each: how much louder each gets, by ear (a log that lets the quiet be).
    double c[kBands][3], state[kBands][4] = {{0}};
    float before[kBands] = {0};
    for (int b = 0; b < kBands; b++) {
        double w = 2 * M_PI * 60 * pow(2, b * 0.95) / rate, alpha = sin(w) / 2.0, by = 1 + alpha;
        c[b][0] = alpha / by, c[b][1] = -2 * cos(w) / by, c[b][2] = (1 - alpha) / by;
    }
    double loud = 0;
    for (int i = 0; i < count; i++) {
        uint64_t from = (uint64_t)(i * hop), to = (uint64_t)((i + 1) * hop);
        double power[kBands] = {0};
        for (uint64_t f = from; f < to; f++) {
            double x = mono[f];
            loud += x * x;
            for (int b = 0; b < kBands; b++) {
                // A band pass: y = a (x - x2) - b1 y1 - b2 y2, kept as two sums.
                double y = c[b][0] * x + state[b][0];
                state[b][0] = -c[b][1] * y + state[b][1];
                state[b][1] = -c[b][0] * x - c[b][2] * y;
                power[b] += y * y;
            }
        }
        for (int b = 0; b < kBands; b++) {
            float level = log1pf(kEar * (float)sqrt(power[b] / (to - from)));
            float rise = i ? fmaxf(0, level - before[b]) : 0;
            before[b] = level;
            rises[i] += rise;
            if (b < 2) bass[i] += rise;
        }
    }
    if (loud / frames < 1e-7) {
        free(rises);
        return false;
    }
    // A little smoothing, so a beat a hair early or late still counts, and the mean out.
    for (int band = 0; band < 2; band++) {
        float *values = band ? bass : rises, last = 0, mean = 0;
        for (int i = 0; i < count; i++) {
            float now = values[i], next = i + 1 < count ? values[i + 1] : 0;
            values[i] = (last + 2 * now + next) / 4;
            last = now;
            mean += values[i] / count;
        }
        for (int i = 0; i < count; i++) values[i] -= mean;
    }

    // The tempo: likeness to itself one, two and four beats on, weighed by how usual the tempo is.
    double best = -INFINITY, period = kEnvelopeRate * 60 / kUsual;
    double nearStep = near > 0 ? near / hop : 0;
    for (double bpm = kSlowest; bpm <= kFastest; bpm *= 1.004) {
        double step = kEnvelopeRate * 60 / bpm;
        if (nearStep > 0 && fabs(log2(step / nearStep)) > 0.05) continue;
        double like = 0;
        for (int k = 1; k <= 4; k *= 2) {
            double sum = 0;
            int lag = (int)(step * k), some = 0;
            float part = (float)(step * k - lag);
            for (int i = 0; i + lag + 1 < count; i++, some++) sum += rises[i] * (rises[i + lag] * (1 - part) + rises[i + lag + 1] * part);
            if (some > kEnvelopeRate / 2) like += sum / some;
        }
        double octaves = log2(bpm / kUsual);
        if (nearStep <= 0) like *= exp(-0.5 * octaves * octaves / (kSpread * kSpread));
        if (like > best) best = like, period = step;
    }
    // Beats laid over it nearby, to a thousandth of the tempo and a frame of the envelope.
    double coarse = period, offset = 0;
    float strongest = -INFINITY;
    for (double step = coarse * 0.985; step <= coarse * 1.015; step += coarse * 0.0005) {
        for (double from = 0; from < step; from += 1) {
            float strong = comb(rises, count, step, from);
            if (strong > strongest) strongest = strong, period = step, offset = from;
        }
    }
    // Which of four begins the bar: where the bass comes in.
    int first = 0;
    float heaviest = -INFINITY;
    for (int k = 0; k < 4; k++) {
        float heavy = comb(bass, count, period * 4, offset + k * period) + 0.25f * comb(rises, count, period * 4, offset + k * period);
        if (heavy > heaviest) heaviest = heavy, first = k;
    }
    double power = 0;
    for (int i = 0; i < count; i++) power += rises[i] * rises[i];
    pulse->sure = (float)fmax(0, fmin(1, strongest / (4 * sqrt(power / count) + 1e-9)));
    pulse->period = period * hop;
    pulse->beat = (offset + first * period) * hop;
    free(rises);
    hearNotes(mono, frames, rate, pulse->notes);
    return true;
}

int SGSingKeyShift(const float base[12], const float song[12]) {
    int best = 0;
    float most = -INFINITY;
    for (int shift = -3; shift <= 3; shift++) {
        float like = -0.04f * (float)abs(shift);   // each semitone costs a little of the sound
        for (int n = 0; n < 12; n++) like += base[((n - shift) % 12 + 12) % 12] * song[n];
        if (like > most) most = like, best = shift;
    }
    return best;
}

double SGSingFoldPeriod(double period, double to) {
    while (period / to > M_SQRT2) period /= 2;
    while (period / to < M_SQRT1_2) period *= 2;
    return period;
}

// The loop at a fractional frame, going round.
static float loopAt(const float *loop, uint64_t frames, double place) {
    place = fmod(place, (double)frames);
    if (place < 0) place += frames;
    uint64_t i = (uint64_t)place;
    if (i >= frames) i = 0;
    float part = (float)(place - (double)i);
    return loop[i] * (1 - part) + loop[(i + 1) % frames] * part;
}

// How alike the loop around `there` is to what would come around `here`, over half a piece either side.
static float alike(const float *loop, uint64_t frames, double here, double there, double half, double up, double step) {
    float sum = 0, power = 1e-6f;
    for (double d = -half; d < half; d += step) {
        float a = loopAt(loop, frames, here + d * up), b = loopAt(loop, frames, there + d * up);
        sum += a * b;
        power += b * b;
    }
    return sum / sqrtf(power);
}

static float packedAt(const int16_t *loop, uint64_t frames, double place) {
    place = fmod(place, (double)frames);
    if (place < 0) place += (double)frames;
    uint64_t i = (uint64_t)place;
    if (i >= frames) i = 0;
    float part = (float)(place - (double)i);
    return loop[i] * (1 - part) + loop[i + 1 < frames ? i + 1 : 0] * part;
}

bool SGSingStretchLoop(const float *guide, const int16_t *const *from, int channels, uint64_t frames, int16_t *const *to, uint64_t outFrames, int semitones, double rate) {
    if (!frames || !outFrames) return false;
    double up = pow(2, semitones / 12.0), pace = (double)frames / (double)outFrames;
    // Pieces of about 60 ms, each half over the next, a whole number of them to the loop, the last over the first.
    uint64_t pieces = (uint64_t)fmax(4, round((double)outFrames / (rate * 0.03)));
    double half = (double)outFrames / (double)pieces, reach = rate * 0.012;
    bool same = !semitones && fabs(pace - 1) < 1e-6;
    // Where each piece's middle is taken: the same for every channel, so the parts stay together.
    double *places = malloc((size_t)pieces * sizeof(double));
    float *sum = malloc((size_t)outFrames * sizeof(float));
    if (!places || !sum) {
        free(places);
        free(sum);
        return false;
    }
    for (uint64_t k = 0; k < pieces; k++) {
        double wanted = (double)k * half * pace;
        places[k] = wanted;
        if (!k || same) continue;
        double on = places[k - 1] + half * up, coarse = wanted;
        float most = -INFINITY;
        for (double off = -reach; off <= reach; off += 6) {
            float like = alike(guide, frames, on, wanted + off, half, up, 9);
            if (like > most) most = like, coarse = wanted + off;
        }
        most = -INFINITY;
        for (double off = -5; off <= 5; off += 1) {
            float like = alike(guide, frames, on, coarse + off, half, up, 5);
            if (like > most) most = like, places[k] = coarse + off;
        }
    }
    for (int c = 0; c < channels; c++) {
        memset(sum, 0, (size_t)outFrames * sizeof(float));
        for (uint64_t k = 0; k < pieces; k++) {
            double middle = (double)k * half;
            for (int64_t out = (int64_t)ceil(middle - half); (double)out < middle + half; out++) {
                double d = (double)out - middle;
                float window = (float)(0.5 + 0.5 * cos(M_PI * d / half));
                sum[(out + (int64_t)outFrames) % (int64_t)outFrames] += window * packedAt(from[c], frames, places[k] + d * up);
            }
        }
        for (uint64_t i = 0; i < outFrames; i++) to[c][i] = (int16_t)fmaxf(-32767, fminf(sum[i], 32767));
    }
    free(places);
    free(sum);
    return true;
}
