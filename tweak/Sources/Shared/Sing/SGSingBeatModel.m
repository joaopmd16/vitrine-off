// The spectrogram is the model's own (beat_this/preprocessing.py): 22050 Hz, a 1024-point FFT every 441 frames through a periodic
// Hann window, reflected at the ends, 128 bands from 30 Hz to 11 kHz on Slaney's scale, each log(1 + 1000 x). What it answers
// is how much each fiftieth of a second is a beat and the first of a bar; a steady grid is laid over that.
#import <Accelerate/Accelerate.h>
#import <CoreML/CoreML.h>
#import "Core/SGLog.h"
#import "SGSingBeatModel.h"
#import <pthread.h>

enum { kRate = 22050, kFFT = 1024, kHop = 441, kBins = kFFT / 2 + 1, kBands = 128, kFrames = 1500, kPerSecond = 50, kMostSound = kFrames * kHop };

static MLModel *sg_model;
static BOOL sg_missing;

static MLModel *model(void) {
    if (sg_model || sg_missing) return sg_model;
    NSURL *url = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"VitrineBeat.mlmodelc" isDirectory:YES];
    NSError *error;
    if ([url checkResourceIsReachableAndReturnError:&error]) {
        MLModelConfiguration *configuration = [MLModelConfiguration new];
        // The Neural Engine is Karaoke's, and this comes a few times a song.
        configuration.computeUnits = MLComputeUnitsCPUOnly;
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        sg_model = [MLModel modelWithContentsOfURL:url configuration:configuration error:&error];
        if (sg_model) SGLog(@"beat: the model is in, in %.1f s", CFAbsoluteTimeGetCurrent() - began);
    }
    if (!sg_model) {
        sg_missing = YES;
        SGLog(@"beat: no model (%@), so the beat is heard without it", SGErrorCode(error));
    }
    return sg_model;
}

static void letGoAlone(void) {
    sg_model = nil;
}

// `frames` of `from` at `rate` as `count` at kRate, through a windowed sinc.
static void resample(const float *from, uint64_t frames, double rate, float *to, int count) {
    enum { kReach = 24, kSteps = 64 };
    double pace = rate / kRate;
    float table[kSteps + 1][2 * kReach];
    for (int s = 0; s <= kSteps; s++) {
        double sum = 0;
        for (int i = 0; i < 2 * kReach; i++) {
            double x = (i - kReach + 1) - (double)s / kSteps, a = M_PI * x / pace * 0.95;
            double value = (fabs(a) < 1e-9 ? 1 : sin(a) / a) * (0.5 + 0.5 * cos(M_PI * x / (kReach + 1)));
            table[s][i] = (float)value;
            sum += value;
        }
        for (int i = 0; i < 2 * kReach; i++) table[s][i] /= (float)sum;
    }
    for (int i = 0; i < count; i++) {
        double at = i * pace;
        int64_t whole = (int64_t)at, first = whole - kReach + 1;
        const float *taps = table[(int)lround((at - (double)whole) * kSteps)];
        float sum = 0;
        for (int k = 0; k < 2 * kReach; k++) {
            int64_t place = first + k;
            if (place >= 0 && place < (int64_t)frames) sum += taps[k] * from[place];
        }
        to[i] = sum;
    }
}

static double bandOf(double hertz) {
    return hertz < 1000 ? hertz * 3 / 200 : 15 + log(hertz / 1000) * 27 / log(6.4);
}

static double hertzOf(double band) {
    return band < 15 ? band * 200 / 3 : 1000 * exp((band - 15) * log(6.4) / 27);
}

static const float *bands(void) {
    static float *weights;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        weights = calloc(kBands * kBins, sizeof(float));
        double edges[kBands + 2], low = bandOf(30), high = bandOf(11000);
        for (int b = 0; b < kBands + 2; b++) edges[b] = hertzOf(low + (high - low) * b / (kBands + 1));
        for (int b = 0; b < kBands && weights; b++) {
            for (int k = 0; k < kBins; k++) {
                double hertz = (double)k * kRate / kFFT;
                double value = fmin((hertz - edges[b]) / (edges[b + 1] - edges[b]), (edges[b + 2] - hertz) / (edges[b + 2] - edges[b + 1]));
                weights[b * kBins + k] = (float)fmax(0, value);
            }
        }
    });
    return weights;
}

// The spectrogram of `count` frames of sound into `into`, kBands a row; the rows written.
static int spectrogram(const float *sound, int count, float *into) {
    const float *weights = bands();
    vDSP_DFT_Setup setup = vDSP_DFT_zrop_CreateSetup(NULL, kFFT, vDSP_DFT_FORWARD);
    if (!setup || !weights) return 0;
    float window[kFFT], piece[kFFT], real[kFFT / 2], imag[kFFT / 2], outReal[kFFT / 2], outImag[kFFT / 2], power[kBins];
    for (int n = 0; n < kFFT; n++) window[n] = 0.5f * (1 - cosf(2 * (float)M_PI * n / kFFT));
    int rows = MIN(kFrames, count / kHop + 1);
    const float scale = 0.5f / sqrtf(kFFT);   // vDSP's comes out twice the transform
    for (int t = 0; t < rows; t++) {
        for (int n = 0; n < kFFT; n++) {
            int at = t * kHop - kFFT / 2 + n;
            if (at < 0) at = -at;
            if (at >= count) at = 2 * (count - 1) - at;
            piece[n] = at >= 0 && at < count ? sound[at] * window[n] : 0;
        }
        DSPSplitComplex split = {real, imag};
        vDSP_ctoz((const DSPComplex *)piece, 2, &split, 1, kFFT / 2);
        vDSP_DFT_Execute(setup, real, imag, outReal, outImag);
        power[0] = fabsf(outReal[0]) * scale;
        power[kFFT / 2] = fabsf(outImag[0]) * scale;
        for (int k = 1; k < kFFT / 2; k++) power[k] = hypotf(outReal[k], outImag[k]) * scale;
        for (int b = 0; b < kBands; b++) {
            float sum;
            vDSP_dotpr(weights + b * kBins, 1, power, 1, &sum, kBins);
            into[t * kBands + b] = log1pf(1000 * sum);
        }
    }
    vDSP_DFT_DestroySetup(setup);
    return rows;
}

static BOOL chances(MLMultiArray *array, float *into) {
    if (array.count != kFrames || array.dataType != MLMultiArrayDataTypeFloat32) return NO;
    [array getBytesWithHandler:^(const void *bytes, NSInteger size) {
        for (int i = 0; i < kFrames && (i + 1) * (NSInteger)sizeof(float) <= size; i++) into[i] = 1 / (1 + expf(-((const float *)bytes)[i]));
    }];
    return YES;
}

// How much of a beat the moments every `step` from `offset` are, on average.
static float along(const float *values, int rows, double step, double offset) {
    float sum = 0;
    int beats = 0;
    for (double at = offset; at < rows - 1.01; at += step, beats++) {
        int i = (int)at;
        float part = (float)(at - i);
        sum += values[i] * (1 - part) + values[i + 1] * part;
    }
    return beats ? sum / beats : 0;
}

static BOOL hearAlone(const float *song, uint64_t frames, double rate, SGSingPulse *pulse) {
    memset(pulse, 0, sizeof *pulse);
    MLModel *hears = model();
    // The last of it, where there is more than it takes.
    uint64_t most = (uint64_t)((double)(kMostSound - kHop) / kRate * rate), from = frames > most ? frames - most : 0;
    int count = (int)((double)(frames - from) / rate * kRate);
    if (!hears || count < 3 * kRate) return NO;
    float *sound = malloc((size_t)count * sizeof(float));
    MLMultiArray *input = [[MLMultiArray alloc] initWithShape:@[@1, @(kFrames), @(kBands)] dataType:MLMultiArrayDataTypeFloat32 error:nil];
    __block int rows = 0;
    if (sound && input) {
        resample(song + from, frames - from, rate, sound, count);
        [input getMutableBytesWithHandler:^(void *bytes, NSInteger size, NSArray<NSNumber *> *strides) {
            if (size < (NSInteger)(kFrames * kBands * sizeof(float)) || strides[1].intValue != kBands || strides[2].intValue != 1) return;
            memset(bytes, 0, (size_t)size);
            rows = spectrogram(sound, count, bytes);
        }];
    }
    free(sound);
    if (!rows) return NO;
    static float beats[kFrames], firsts[kFrames];
    @autoreleasepool {
        NSError *error;
        id<MLFeatureProvider> features = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"spectrogram": input} error:&error];
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        id<MLFeatureProvider> heard = features ? [hears predictionFromFeatures:features error:&error] : nil;
        static BOOL told;
        if (!told) SGLog(@"beat: the model took %.0f ms", (CFAbsoluteTimeGetCurrent() - began) * 1000);
        told = YES;
        MLMultiArray *beat = [heard featureValueForName:@"beat"].multiArrayValue, *first = [heard featureValueForName:@"downbeat"].multiArrayValue;
        if (!beat || !first || !chances(beat, beats) || !chances(first, firsts)) {
            SGLog(@"beat: the model failed: %@", SGErrorCode(error) ?: @"an answer in another shape");
            return NO;
        }
    }
    // The grids whose moments are most of a beat, and the ones between them least: a few tempos apart from one another. In a
    // few seconds the model can take the hats for beats, and two of three fit then too: the ear without it has a say, small enough
    // that it is right more often and wrong no more (59 stretches of six seconds of five songs).
    enum { kTempos = 552, kChoices = 6 };
    static struct { float score; double step, offset; } tried[kTempos];
    for (int i = 0; i < kTempos; i++) {
        double by = 60.0 * kPerSecond / (62 + i * 0.25);
        tried[i].score = -INFINITY;
        tried[i].step = by;
        for (double at = 0; at < by; at += 1) {
            float score = along(beats, rows, by, at) - 0.5f * along(beats, rows, by, at + by / 2);
            if (score > tried[i].score) tried[i].score = score, tried[i].offset = at;
        }
    }
    SGSingPulse choices[kChoices];
    int found = 0;
    const double unit = (double)kHop / kRate * rate;
    while (found < kChoices) {
        int top = -1;
        for (int i = 0; i < kTempos; i++) {
            BOOL near = NO;
            for (int c = 0; c < found; c++) near |= fabs(log2(tried[i].step * unit / choices[c].period)) < 0.05;
            if (!near && (top < 0 || tried[i].score > tried[top].score)) top = i;
        }
        if (top < 0) break;
        choices[found++] = (SGSingPulse){.period = tried[top].step * unit, .beat = tried[top].offset * unit, .sure = tried[top].score};
    }
    SGSingPulse other;
    BOOL has = SGSingHearPulse(song + from, frames - from, rate, 0, &other);
    int chosen = 0;
    float leads = -INFINITY;
    for (int c = 0; c < found; c++) {
        double off = has ? log2(choices[c].period / other.period) : 9;
        BOOL agrees = fabs(off) < 0.04 || fabs(fabs(off) - 1) < 0.04;
        float score = choices[c].sure + (agrees ? 0.2f : 0);
        if (score > leads) leads = score, chosen = c;
    }
    double step = choices[chosen].period / unit, offset = choices[chosen].beat / unit;
    float best = -INFINITY;
    double coarse = step, about = offset;
    for (double by = coarse * 0.997; by <= coarse * 1.003; by += coarse * 0.0002) {
        for (double at = about - 1.5; at <= about + 1.5; at += 0.25) {
            double start = at < 0 ? at + by : at;
            float score = along(beats, rows, by, start);
            if (score > best) best = score, step = by, offset = start;
        }
    }
    int first = 0;
    leads = -INFINITY;
    for (int k = 0; k < 4; k++) {
        float score = along(firsts, rows, step * 4, offset + k * step);
        if (score > leads) leads = score, first = k;
    }
    if (best < 0.25f) return NO;
    pulse->sure = best;
    pulse->period = step * unit;
    pulse->beat = (offset + first * step) * unit;
    if (has && SGSingMovePulse(song + from, frames - from, rate, &other, pulse)) SGLog(@"beat: moved onto the attacks");
    pulse->beat = fmod(pulse->beat + (double)from, pulse->period * 4);
    return YES;
}

// The song that plays and a clip of the next (SGSingClip.h) are heard on queues of their own, one at a time here.
static pthread_mutex_t sg_one = PTHREAD_MUTEX_INITIALIZER;

BOOL SGSingBeatModelHear(const float *song, uint64_t frames, double rate, SGSingPulse *pulse) {
    pthread_mutex_lock(&sg_one);
    BOOL heard = hearAlone(song, frames, rate, pulse);
    pthread_mutex_unlock(&sg_one);
    return heard;
}

void SGSingBeatModelRelease(void) {
    pthread_mutex_lock(&sg_one);
    letGoAlone();
    pthread_mutex_unlock(&sg_one);
}
