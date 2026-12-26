#import <Accelerate/Accelerate.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "SGSingStretch.h"

#pragma mark - attacks

enum { kFluxSize = 1024 };

// Where in `mono` something is struck, going up, by how much each spectrum has that the one 10 ms before had not. `sensitivity`
// is the share of the strongest around it a peak needs. The caller frees `*into`.
static int attacks(const float *mono, uint64_t frames, double rate, float sensitivity, int64_t **into) {
    *into = NULL;
    const int hop = (int)lround(rate / 100), count = (int)(frames / (uint64_t)hop), half = kFluxSize / 2;
    if (count < 9) return 0;
    FFTSetup setup = vDSP_create_fftsetup(10, kFFTRadix2);
    float *window = malloc(kFluxSize * sizeof(float)), *room = calloc((size_t)(kFluxSize + 4 * half), sizeof(float));
    float *flux = calloc((size_t)count, sizeof(float)), *sums = calloc((size_t)count + 1, sizeof(float)), *peaks = calloc((size_t)count, sizeof(float));
    int found = 0;
    if (setup && window && room && flux && sums && peaks) {
        float *frame = room, *re = room + kFluxSize, *im = re + half, *now = im + half, *before = now + half;
        DSPSplitComplex split = {re, im};
        vDSP_hann_window(window, kFluxSize, vDSP_HANN_NORM);
        for (int f = 0; f < count; f++) {
            int64_t start = (int64_t)f * hop - half;
            for (int k = 0; k < kFluxSize; k++) {
                int64_t i = start + k;
                frame[k] = i >= 0 && i < (int64_t)frames ? mono[i] * window[k] : 0;
            }
            vDSP_ctoz((const DSPComplex *)frame, 2, &split, 1, (vDSP_Length)half);
            vDSP_fft_zrip(setup, &split, 1, 10, kFFTDirection_Forward);
            vDSP_zvabs(&split, 1, now, 1, (vDSP_Length)half);
            // log(1 + 100 x), so a quiet hat counts too; vDSP's transform comes out twice the size.
            float gain = 50, one = 1, sum = 0;
            vDSP_vsmsa(now, 1, &gain, &one, now, 1, (vDSP_Length)half);
            int bins = half;
            vvlogf(now, now, &bins);
            for (int k = 1; k < half; k++) sum += fmaxf(0, now[k] - before[k]);
            flux[f] = f ? sum : 0;
            memcpy(before, now, (size_t)half * sizeof(float));
        }
        for (int i = 0; i < count; i++) sums[i + 1] = sums[i] + flux[i];
        float most = 0;
        for (int i = 0; i < count; i++) {
            int lo = MAX(0, i - 10), hi = MIN(count, i + 11);
            peaks[i] = fmaxf(0, flux[i] - 1.2f * (sums[hi] - sums[lo]) / (float)(hi - lo));
            most = fmaxf(most, peaks[i]);
        }
        int64_t *list = most > 0 ? malloc((size_t)count * sizeof(int64_t)) : NULL;
        for (int i = 0; list && i < count; i++) {
            // Two seconds either side: one loud crash hides nothing further off.
            float near = 0;
            for (int j = MAX(0, i - 200); j < MIN(count, i + 201); j += 1) near = fmaxf(near, peaks[j]);
            if (peaks[i] <= fmaxf(0.08f * sensitivity * most, sensitivity * near)) continue;
            bool top = true;
            for (int j = MAX(0, i - 3); j <= MIN(count - 1, i + 3); j++) top &= j < i ? peaks[j] < peaks[i] : peaks[j] <= peaks[i];
            if (top) list[found++] = (int64_t)i * hop;
        }
        *into = list;
    }
    free(window);
    free(room);
    free(flux);
    free(sums);
    free(peaks);
    if (setup) vDSP_destroy_fftsetup(setup);
    return found;
}

static float *monoOf(const float *const from[2], uint64_t frames) {
    float *mono = malloc((size_t)frames * sizeof(float)), half = 0.5f;
    if (mono) vDSP_vasm(from[0], 1, from[1], 1, &half, mono, 1, (vDSP_Length)frames);
    return mono;
}

#pragma mark - the vocoder

static void load(const float *x, int64_t frames, int64_t start, const float *window, int n, float *into) {
    int64_t lo = MAX(0, -start), hi = MIN((int64_t)n, frames - start);
    memset(into, 0, (size_t)n * sizeof(float));
    if (hi > lo) vDSP_vmul(x + start + lo, 1, window + lo, 1, into + lo, 1, (vDSP_Length)(hi - lo));
}

static inline float wrapped(float phase) {
    return phase - 2 * (float)M_PI * roundf(phase / (2 * (float)M_PI));
}

// One set of turns for both channels, told by the two together, so what is left and right stays there. `keepsLows` leaves what
// is under 250 Hz going on through an attack, where a fresh phase would thump.
static bool vocoder(const float *const from[2], uint64_t frames, SGSingMap source, const int64_t *onsets, int onsetCount, bool keepsLows, int log2n, int overlap,
                    double rate, float *const to[2], uint64_t count) {
    const int n = 1 << log2n, hop = n / overlap, bins = n / 2, half = n / 2;
    const float step = 2 * (float)M_PI / (float)n;
    FFTSetup setup = vDSP_create_fftsetup((vDSP_Length)log2n, kFFTRadix2);
    enum { kWindow, kLeft, kRight, kRooms };
    float *wide = malloc((size_t)n * kRooms * sizeof(float));
    enum { kLRe, kLIm, kRRe, kRIm, kRefRe, kRefIm, kMag, kPhase, kExact, kBefore, kWas, kSynth, kOn, kTurn, kCos, kSin, kNarrow };
    float *narrow = calloc((size_t)bins * kNarrow, sizeof(float));
    bool *peak = malloc((size_t)bins * sizeof(bool));
    float *out[2] = {calloc((size_t)(count + (uint64_t)(n + hop)), sizeof(float)), calloc((size_t)(count + (uint64_t)(n + hop)), sizeof(float))};
    bool made = setup && wide && narrow && peak && out[0] && out[1];
    if (made) {
#define ROOM(k) (narrow + (size_t)bins * (k))
        float *window = wide, *frame[2] = {wide + n * kLeft, wide + n * kRight};
        DSPSplitComplex side[2] = {{ROOM(kLRe), ROOM(kLIm)}, {ROOM(kRRe), ROOM(kRIm)}}, ref = {ROOM(kRefRe), ROOM(kRefIm)};
        float *mag = ROOM(kMag), *phase = ROOM(kPhase), *exact = ROOM(kExact), *before = ROOM(kBefore), *was = ROOM(kWas), *synth = ROOM(kSynth), *on = ROOM(kOn);
        float *turn = ROOM(kTurn), *cosines = ROOM(kCos), *sines = ROOM(kSin), power;
#undef ROOM
        vDSP_hann_window(window, (vDSP_Length)n, vDSP_HANN_DENORM);
        vDSP_svesq(window, 1, &power, (vDSP_Length)n);
        const float scale = (float)hop / power / (float)(2 * n);
        const int lows = keepsLows ? MAX(1, (int)(250 * n / rate)) : 1;
        bool first = true;
        double last = 0;
        int next = 0;
        for (int64_t k = -(half / hop) + 1; k * hop - half < (int64_t)count; k++) {
            const int64_t s = k * hop;
            const double place = source((double)s), moved = first ? hop : place - last;
            const int64_t a = llround(place);
            const float part = (float)(place - (double)a), by = (float)moved;
            for (int c = 0; c < 2; c++) {
                load(from[c], (int64_t)frames, a - half, window, n, frame[c]);
                vDSP_ctoz((const DSPComplex *)frame[c], 2, &side[c], 1, (vDSP_Length)bins);
                vDSP_fft_zrip(setup, &side[c], 1, (vDSP_Length)log2n, kFFTDirection_Forward);
            }
            for (int b = 1; b < bins; b++) {
                float lr = side[0].realp[b], li = side[0].imagp[b], rr = side[1].realp[b], ri = side[1].imagp[b], re = lr + rr, im = li + ri;
                float left = lr * lr + li * li, right = rr * rr + ri * ri;
                if (re * re + im * im < 0.01f * (left + right)) re = left >= right ? lr : rr, im = left >= right ? li : ri;
                ref.realp[b] = re, ref.imagp[b] = im;
            }
            ref.realp[0] = ref.imagp[0] = 0;
            int size = bins;
            vvatan2f(phase, ref.imagp, ref.realp, &size);
            vDSP_zvabs(&ref, 1, mag, 1, (vDSP_Length)bins);
            for (int b = 0; b < bins; b++) exact[b] = phase[b] + (float)b * step * part;
            bool struck = false;
            const int64_t reach = llroundf(by * 0.5f);
            while (next < onsetCount && onsets[next] <= a + reach) struck |= onsets[next++] > a - reach;
            if (first || moved <= 0 || (struck && lows <= 1)) {
                for (int b = 1; b < bins; b++) synth[b] = wrapped(exact[b]);
            } else {
                for (int b = 1; b < bins; b++) {
                    float turns = (float)b * step;
                    on[b] = was[b] + (turns + wrapped(exact[b] - before[b] - turns * by) / by) * (float)hop;
                }
                if (struck) {
                    for (int b = 1; b < bins; b++) synth[b] = wrapped(b < lows ? on[b] : exact[b]);
                } else {
                    int peaks = 0;
                    for (int b = 1; b < bins; b++) {
                        float m = mag[b];
                        peak[b] = m > 0 && m > mag[b - 1] && (b + 1 >= bins || m >= mag[b + 1]) && (b < 2 || m > mag[b - 2]) && (b + 2 >= bins || m >= mag[b + 2]);
                        peaks += peak[b];
                    }
                    if (!peaks) memcpy(synth, on, (size_t)bins * sizeof(float));
                    for (int b = 1, held = -1; peaks && b < bins;) {
                        int top = b;
                        while (top < bins && !peak[top]) top++;
                        int end = top < bins ? top : bins - 1, valley = held;
                        // Two peaks part where it is quietest between them.
                        for (int m = held + 1; held >= 0 && top < bins && m < top; m++) if (mag[m] < mag[valley]) valley = m;
                        for (int j = b; j <= end; j++) {
                            int p = held < 0 ? top : top >= bins || j <= valley ? held : top;
                            synth[j] = on[p] + exact[j] - exact[p];
                        }
                        held = top;
                        b = end + 1;
                    }
                    for (int b = 1; b < bins; b++) synth[b] = wrapped(synth[b]);
                }
            }
            vDSP_vsub(phase, 1, synth, 1, turn, 1, (vDSP_Length)bins);
            turn[0] = 0;
            vvsincosf(sines, cosines, turn, &size);
            for (int c = 0; c < 2; c++) {
                for (int b = 1; b < bins; b++) {
                    float x = side[c].realp[b], y = side[c].imagp[b];
                    side[c].realp[b] = x * cosines[b] - y * sines[b];
                    side[c].imagp[b] = x * sines[b] + y * cosines[b];
                }
                vDSP_fft_zrip(setup, &side[c], 1, (vDSP_Length)log2n, kFFTDirection_Inverse);
                vDSP_ztoc(&side[c], 1, (DSPComplex *)frame[c], 2, (vDSP_Length)bins);
                vDSP_vmul(frame[c], 1, window, 1, frame[c], 1, (vDSP_Length)n);
                int64_t lo = MAX(0, -s), hi = MIN((int64_t)n, (int64_t)count + half - s);
                if (hi > lo) vDSP_vadd(out[c] + s + lo, 1, frame[c] + lo, 1, out[c] + s + lo, 1, (vDSP_Length)(hi - lo));
            }
            memcpy(before, exact, (size_t)bins * sizeof(float));
            memcpy(was, synth, (size_t)bins * sizeof(float));
            last = place;
            first = false;
        }
        for (int c = 0; c < 2; c++) vDSP_vsmul(out[c] + half, 1, &scale, to[c], 1, (vDSP_Length)count);
    }
    free(wide);
    free(narrow);
    free(peak);
    free(out[0]);
    free(out[1]);
    if (setup) vDSP_destroy_fftsetup(setup);
    return made;
}

#pragma mark - another rate

bool SGSingResample(const float *from, uint64_t frames, double step, float *to, uint64_t count) {
    enum { kCrossings = 16, kPhases = 512 };
    const double cut = 0.97 * fmin(1, 1 / step);
    const int w = (int)ceil(kCrossings / cut), taps = 2 * w;
    float *table = malloc((size_t)((kPhases + 1) * taps) * sizeof(float)), *padded = calloc((size_t)frames + 2 * (size_t)w + 2, sizeof(float));
    if (table && padded) {
        for (int p = 0; p <= kPhases; p++) {
            for (int j = 0; j < taps; j++) {
                double d = j - w + 1 - p / (double)kPhases, t = d / w, x = M_PI * cut * d;
                double fade = fabs(t) < 1 ? 0.42 + 0.5 * cos(M_PI * t) + 0.08 * cos(2 * M_PI * t) : 0;
                table[p * taps + j] = (float)(cut * (d == 0 ? 1 : sin(x) / x) * fade);
            }
        }
        memcpy(padded + w, from, (size_t)frames * sizeof(float));
        for (uint64_t i = 0; i < count; i++) {
            double place = (double)i * step;
            int64_t whole = (int64_t)place;
            to[i] = 0;
            if (whole + 1 + taps > (int64_t)frames + 2 * w + 2) continue;
            vDSP_dotpr(padded + whole + 1, 1, table + lround((place - (double)whole) * kPhases) * taps, 1, to + i, (vDSP_Length)taps);
        }
    }
    bool made = table && padded;
    free(table);
    free(padded);
    return made;
}

#pragma mark - the two kinds

bool SGSingStretchMelody(const float *const from[2], uint64_t frames, SGSingMap source, double semitones, float *const to[2], uint64_t count, double rate) {
    if (!frames || !count) return false;
    float *mono = monoOf(from, frames);
    int64_t *onsets = NULL;
    if (!mono) return false;
    int struck = attacks(mono, frames, rate, 0.18f, &onsets);
    free(mono);
    const double pitch = pow(2, semitones / 12);
    bool made;
    if (fabs(pitch - 1) < 1e-9) {
        made = vocoder(from, frames, source, onsets, struck, true, 12, 8, rate, to, count);
    } else {
        // Longer or shorter by the pitch too, then played that much faster or slower.
        uint64_t longer = (uint64_t)ceil((double)count * pitch) + 40;
        float *room = malloc(2 * (size_t)longer * sizeof(float)), *side[2] = {room, room + longer};
        made = room && vocoder(from, frames, ^double(double frame) { return source(frame / pitch); }, onsets, struck, true, 12, 8, rate, side, longer);
        for (int c = 0; c < 2 && made; c++) made = SGSingResample(side[c], longer, pitch, to[c], count);
        free(room);
    }
    free(onsets);
    return made;
}

bool SGSingStretchDrums(const float *const from[2], uint64_t frames, SGSingMap source, SGSingMap output, float *const to[2], uint64_t count, double rate) {
    if (!frames || !count) return false;
    float *mono = monoOf(from, frames);
    int64_t *onsets = NULL;
    if (!mono) return false;
    int struck = attacks(mono, frames, rate, 0.06f, &onsets);
    free(mono);
    bool made = vocoder(from, frames, source, onsets, struck, false, 11, 4, rate, to, count);
    const int64_t before = (int64_t)(0.015 * rate), in = (int64_t)(0.002 * rate), out = (int64_t)(0.005 * rate), limit = (int64_t)count;
    for (int i = 0; made && i < struck; i++) {
        const int64_t x = onsets[i], after = i + 1 < struck ? onsets[i + 1] : (int64_t)frames + before + in;
        const int64_t y = llround(output((double)x)), then = i + 1 < struck ? llround(output((double)after)) : limit + before + in;
        // From a little ahead of the hit to a little ahead of the next, there or in the source, whichever comes first.
        const int64_t start = y - before - in, stop = MIN(y + (after - x), then) - before - in;
        if (stop - start <= in + out + 16) continue;
        if (start >= limit) break;
        for (int64_t t = MAX(0, start); t < MIN(stop, limit); t++) {
            const int64_t s = t + x - y, into = t - start, left = stop - t;
            if (s < 0 || s >= (int64_t)frames) continue;
            float g = into < in ? 0.5f * (1 - cosf((float)M_PI * (float)into / (float)in)) : 1;
            if (left < out) g = fminf(g, 0.5f * (1 - cosf((float)M_PI * (float)left / (float)out)));
            for (int c = 0; c < 2; c++) to[c][t] = to[c][t] * (1 - g) + from[c][s] * g;
        }
    }
    free(onsets);
    return made;
}
