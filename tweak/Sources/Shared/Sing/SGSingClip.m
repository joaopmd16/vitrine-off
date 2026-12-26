#import "SGSingClip.h"
#import "Core/SGLog.h"
#import "SGSingBeatModel.h"
#import "SGSingSeparator.h"

static const uint64_t kMost = 18 * kSGSingRate, kLeast = 8 * kSGSingRate;
static const uint64_t kOver = kSGSingRate / 4, kHop = kSGSingWindowFrames - kOver;   // a window goes over into the next for a quarter of a second

@implementation SGSingClip {
    float *_song[2];
}

- (instancetype)initWithLeft:(const float *)left right:(const float *)right frames:(uint64_t)count {
    if (!(self = [super init])) return nil;
    frames = MIN(count, kMost);
    if (frames < kLeast) return nil;
    for (int c = 0; c < 2; c++) {
        if (!(_song[c] = malloc((size_t)frames * sizeof(float)))) return nil;
        memcpy(_song[c], c ? right : left, (size_t)frames * sizeof(float));
        for (int p = 0; p < kSGSingMashParts; p++) if (!(parts[p][c] = calloc((size_t)frames, sizeof(int16_t)))) return nil;
    }
    return self;
}

- (void)dealloc {
    for (int c = 0; c < 2; c++) {
        free(_song[c]);
        for (int p = 0; p < kSGSingMashParts; p++) free(parts[p][c]);
    }
}

- (void)separateOn:(SGSingEngine *)engine done:(void (^)(void))done {
    [self windowAt:0 on:engine done:done];
}

- (void)windowAt:(uint64_t)start on:(SGSingEngine *)engine done:(void (^)(void))done {
    __weak SGSingClip *weakSelf = self;
    SGSingEngineSetAside(engine, ^(SGSingSeparator *separator) {
        SGSingClip *clip = weakSelf;
        if (!clip) return;
        if (![clip separate:separator from:start]) {
            clip.failed = YES;
            done();
            return;
        }
        uint64_t next = start + kHop;
        clip.progress = 0.9 * fmin(1, (double)next / (double)clip->frames);
        if (next + kOver < clip->frames) {
            [clip windowAt:next on:engine done:done];
            return;
        }
        done();
    });
}

- (BOOL)separate:(SGSingSeparator *)separator from:(uint64_t)start {
    static float in[2][kSGSingWindowFrames], stems[kSGSingMostStems][2][kSGSingWindowFrames];   // the worker's alone
    uint64_t count = MIN(kSGSingWindowFrames, frames - start);
    for (int c = 0; c < 2; c++) {
        memset(in[c], 0, sizeof in[c]);
        memcpy(in[c], _song[c] + start, (size_t)count * sizeof(float));
    }
    // Each part goes over at a time of its own, so the drums and the bass are told apart where their model is in.
    int stemCount = start && !self.apart ? 1 : separator.stems;
    if (start && self.apart && stemCount == 1) return NO;   // that model went meanwhile
    if (stemCount == 1) [separator vocalsAlone];
    if (![separator separateLeft:in[0] right:in[1] vocalsLeft:stems[0][0] vocalsRight:stems[0][1] error:nil]) return NO;
    for (int s = 1; s < stemCount; s++) [separator readStem:s left:stems[s][0] right:stems[s][1]];
    if (!start) self.apart = stemCount > 1;
    for (int c = 0; c < 2; c++) {
        for (uint64_t i = 0; i < count; i++) {
            float in0 = start && i < kOver ? (float)i / kOver : 1, rest = in[c][i];
            for (int p = 0; p < kSGSingMashParts; p++) {
                float value = p == kSGSingMashRest ? rest : p < stemCount ? stems[p][c][i] : 0;
                if (!isfinite(value)) value = 0;
                if (p != kSGSingMashRest) rest -= value;
                int16_t *at = &parts[p][c][start + i];
                *at = (int16_t)(*at * (1 - in0) + fmaxf(-1.99f, fminf(value, 1.99f)) * kSGSingLoopScale * in0);
            }
        }
    }
    return YES;
}

- (void)hear {
    float *rest = malloc((size_t)frames * sizeof(float));
    if (rest) {
        double sum = 0;
        for (uint64_t i = 0; i < frames; i++) sum += (_song[0][i] + _song[1][i]) * (_song[0][i] + _song[1][i]) / 4;
        self.loud = sqrt(sum / (double)frames);
        for (uint64_t i = 0; i < frames; i++) {
            rest[i] = (_song[0][i] + _song[1][i]) / 2 - (parts[kSGSingMashVocals][0][i] + parts[kSGSingMashVocals][1][i]) * (0.5f / kSGSingLoopScale);
        }
        // At once without the beat model, which takes an iPhone some seconds.
        BOOL told = SGSingHearPulse(rest, frames, kSGSingRate, 0, &pulse);
        if (told) SGSingSharpenPulse(rest, frames, kSGSingRate, &pulse);
        memset(&tones, 0, sizeof tones);
        for (uint64_t from = 0; told && from < frames; from += 4096) {
            float piece[4096];
            uint64_t count = MIN(4096, frames - from);
            for (uint64_t i = 0; i < count; i++) {
                int sum = 0;
                for (int c = 0; c < 2; c++) sum += parts[kSGSingMashBass][c][from + i] + parts[kSGSingMashRest][c][from + i];
                piece[i] = (float)sum * (0.5f / kSGSingLoopScale);
            }
            SGSingTonesAdd(&tones, piece, count, kSGSingRate);
        }
        self.failed = !told;
        self.progress = 1;
        self.heard = told;
    } else {
        self.failed = YES;
    }
    float *whole = self.heard ? malloc((size_t)frames * sizeof(float)) : NULL;
    if (whole) {
        for (uint64_t i = 0; i < frames; i++) whole[i] = (_song[0][i] + _song[1][i]) / 2;
        SGSingPulse model;
        if (SGSingBeatModelHear(whole, frames, kSGSingRate, &model)) {
            SGSingSharpenPulse(rest, frames, kSGSingRate, &model);
            better = model;
            self.refined = YES;
        }
        free(whole);
    }
    free(rest);
    // As it came it is not needed any more.
    for (int c = 0; c < 2; c++) free(_song[c]), _song[c] = NULL;
}

@end
