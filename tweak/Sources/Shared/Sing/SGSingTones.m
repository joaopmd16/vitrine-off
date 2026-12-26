#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "SGSingTones.h"

enum { kPiece = kSGSingTonesPiece, kEvery = 8 };

// In place, `re` and `im` of kPiece.
static void transform(float *re, float *im) {
    for (int i = 1, j = 0; i < kPiece; i++) {
        int bit = kPiece >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i >= j) continue;
        float a = re[i], b = im[i];
        re[i] = re[j], im[i] = im[j], re[j] = a, im[j] = b;
    }
    for (int size = 2; size <= kPiece; size <<= 1) {
        const double turn = -2 * M_PI / size;
        const int half = size / 2;
        for (int k = 0; k < half; k++) {
            const float c = (float)cos(turn * k), s = (float)sin(turn * k);
            for (int i = k; i < kPiece; i += size) {
                float a = re[i + half] * c - im[i + half] * s, b = re[i + half] * s + im[i + half] * c;
                re[i + half] = re[i] - a, im[i + half] = im[i] - b;
                re[i] += a, im[i] += b;
            }
        }
    }
}

static void hearPiece(SGSingTones *tones, double rate) {
    float *room = calloc(3 * kPiece, sizeof(float));
    if (!room) return;
    float *re = room, *im = room + kPiece, *mag = room + 2 * kPiece;
    for (int i = 0; i < kPiece; i++) re[i] = tones->held[i] * (float)(0.5 - 0.5 * cos(2 * M_PI * i / kPiece));
    transform(re, im);
    const double step = rate / kEvery / kPiece;
    const int from = (int)(60 / step), to = (int)fmin(1900 / step, kPiece / 2 - 9);
    float most = 0;
    for (int b = from - 8; b < to + 8; b++) mag[b] = hypotf(re[b], im[b]), most = fmaxf(most, mag[b]);
    for (int b = from; b < to && most > 0.01f; b++) {
        if (mag[b] < 0.02f * most || mag[b] <= mag[b - 1] || mag[b] < mag[b + 1] || mag[b] <= mag[b - 2] || mag[b] < mag[b + 2]) continue;
        // A tone stands out from what is around it; a drum's noise does not.
        float around = 0;
        for (int k = 4; k <= 7; k++) around += mag[b - k] + mag[b + k];
        if (mag[b] < 2.2f * around / 8) continue;
        double a = log(mag[b - 1] + 1e-9), m = log(mag[b]), c = log(mag[b + 1] + 1e-9), off = 0.5 * (a - c) / (a - 2 * m + c);
        double pitch = 12 * log2((b + off) * step / 440) + 69, place = (pitch - 12 * floor(pitch / 12)) * (kSGSingFine / 12.0);
        // By ear rather than by power, and the low notes, a bass's, as much as the ones over them.
        double loud = sqrt(mag[b]) * (pitch > 84 ? 0.5 : 1);
        int one = (int)floor(place);
        double part = place - one;
        tones->fine[one % kSGSingFine] += loud * (1 - part);
        tones->fine[(one + 1) % kSGSingFine] += loud * part;
    }
    free(room);
    tones->heard += kPiece / 2 * kEvery / rate;
}

void SGSingTonesAdd(SGSingTones *tones, const float *mono, uint64_t frames, double rate) {
    for (uint64_t i = 0; i < frames; i++) {
        tones->sum += mono[i];
        if (++tones->kept < kEvery) continue;
        tones->held[tones->count++] = tones->sum / kEvery;
        tones->sum = 0;
        tones->kept = 0;
        if (tones->count < kPiece) continue;
        hearPiece(tones, rate);
        memmove(tones->held, tones->held + kPiece / 2, kPiece / 2 * sizeof(float));
        tones->count = kPiece / 2;
    }
}

double SGSingTonesTuning(const SGSingTones *tones) {
    double c = 0, s = 0;
    for (int i = 0; i < kSGSingFine; i++) {
        double turn = 2 * M_PI * i * 12 / kSGSingFine;
        c += tones->fine[i] * cos(turn), s += tones->fine[i] * sin(turn);
    }
    return c == 0 && s == 0 ? 0 : atan2(s, c) / (2 * M_PI);
}

// How much of each note, none below 0, the most 1.
static void amounts(const SGSingTones *tones, double all[12]) {
    const double tuning = SGSingTonesTuning(tones);
    double most = 0;
    for (int n = 0; n < 12; n++) {
        all[n] = 0;
        for (int i = 0; i < kSGSingFine; i++) {
            double off = remainder(i * 12.0 / kSGSingFine - n - tuning, 12);
            if (fabs(off) < 0.5) all[n] += tones->fine[i] * exp(-off * off / 0.08);
        }
        most = fmax(most, all[n]);
    }
    for (int n = 0; n < 12 && most > 0; n++) all[n] /= most;
}

void SGSingTonesNotes(const SGSingTones *tones, float notes[12]) {
    double all[12], mean = 0, length = 0;
    amounts(tones, all);
    for (int n = 0; n < 12; n++) mean += all[n] / 12;
    for (int n = 0; n < 12; n++) length += (all[n] - mean) * (all[n] - mean);
    length = sqrt(length);
    for (int n = 0; n < 12; n++) notes[n] = length > 0 ? (float)((all[n] - mean) / length) : 0;
}

// How likely each key is, major and minor, all of them together 1. Temperley's weights of the notes in a key.
static void keysOf(const float notes[12], double likely[24]) {
    static const double kOf[2][12] = {{5, 2, 3.5, 2, 4.5, 4, 2, 4.5, 2, 3.5, 1.5, 4}, {5, 2, 3.5, 4.5, 2, 4, 2, 4.5, 3.5, 2, 3.2, 2.6}};
    double sum = 0;
    for (int key = 0; key < 24; key++) {
        const double *of = kOf[key / 12];
        double mean = 0, length = 0, like = 0;
        for (int n = 0; n < 12; n++) mean += of[n] / 12;
        for (int n = 0; n < 12; n++) length += (of[n] - mean) * (of[n] - mean);
        for (int n = 0; n < 12; n++) like += notes[(n + key) % 12] * (of[n] - mean) / sqrt(length);
        sum += likely[key] = exp(14 * like);
    }
    for (int key = 0; key < 24; key++) likely[key] /= sum;
}

double SGSingTonesShift(const SGSingTones *base, const SGSingTones *music, const SGSingTones *voice, bool own, int *keys) {
    if (base->heard < 3 || music->heard + voice->heard < 3) return 0;
    float ofBase[12], ofMusic[12];
    double sings[12], plays[12], one[24], two[24];
    // A song that is hardly more than its voice is in the key of that.
    const SGSingTones *song = music->heard < 3 ? voice : music;
    SGSingTonesNotes(base, ofBase);
    SGSingTonesNotes(song, ofMusic);
    amounts(voice, sings);
    amounts(base, plays);
    keysOf(ofBase, one);
    keysOf(ofMusic, two);
    double sung = 0, played = 0;
    for (int n = 0; n < 12; n++) sung += sings[n], played += plays[n];
    // How two notes sound together, by the semitones between them.
    static const double kTogether[12] = {1, -1, -0.15, 0.45, 0.45, 0.6, -0.5, 0.6, 0.45, 0.45, -0.15, -1};
    // The notes of each are named by its own tuning, so what lies between the two tunings comes on top.
    const double off = SGSingTonesTuning(song) - SGSingTonesTuning(base);
    int best = 0;
    double most = -INFINITY;
    for (int shift = own ? -6 : -4; shift <= (own ? 5 : 4); shift++) {
        double keysGo = 0, alike = 0, sounds = 0;
        for (int a = 0; a < 24; a++) {
            int moved = ((a % 12 + shift) % 12 + 12) % 12, hour = (a < 12 ? moved : (moved + 3) % 12) * 7 % 12;
            for (int b = 0; b < 24; b++) {
                int apart = abs(hour - (b < 12 ? b : (b + 3) % 12) * 7 % 12);
                apart = apart > 6 ? 12 - apart : apart;
                bool same = a / 12 == b / 12;
                double goes = apart == 0 ? (same ? 1 : 0.95) : own ? 0 : apart == 1 ? (same ? 0.8 : 0.55) : 0;
                keysGo += one[a] * two[b] * goes;
            }
        }
        for (int n = 0; n < 12; n++) {
            alike += ofBase[((n - shift) % 12 + 12) % 12] * ofMusic[n];
            for (int m = 0; m < 12 && sung > 0 && played > 0; m++) sounds += sings[n] / sung * plays[m] / played * kTogether[((m + shift - n) % 12 + 12) % 12];
        }
        double like = keysGo + 0.35 * alike + (voice->heard >= 3 ? 1.5 * sounds : 0) - 0.05 * fabs(shift + off);
        if (like > most) most = like, best = shift;
    }
    if (keys) {
        for (int k = 0; k < 2; k++) {
            const double *of = k ? two : one;
            keys[k] = 0;
            for (int key = 1; key < 24; key++) if (of[key] > of[keys[k]]) keys[k] = key;
        }
    }
    return best + (fabs(off) < 0.04 ? 0 : off);
}
