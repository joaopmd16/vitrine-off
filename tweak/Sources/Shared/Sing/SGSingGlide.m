#import "SGSingGlide.h"
#import <stdatomic.h>
#import "Core/SGLog.h"
#import "Shared/Player/SGTimePitch.h"

static _Atomic(SGTimePitch *) sg_unit;
static atomic_bool sg_on;
// The audio thread's: what the unit's source pulls from, set around each render, and the rate the unit has.
static struct { SGSingEngine *engine; SGSingPull pull; void *context; } sg_pulls;
static float sg_rate = 1;

static OSStatus source(void *context, UInt32 frames, AudioBufferList *data) {
    if (!sg_pulls.engine || data->mNumberBuffers < 2) return kAudioUnitErr_NoConnection;
    return SGSingEngineRender(sg_pulls.engine, frames, data->mBuffers[0].mData, data->mBuffers[1].mData, sg_pulls.pull, sg_pulls.context);
}

void SGSingGlideOn(SGSingEngine *engine, BOOL on) {
    atomic_store(&sg_on, false);
    if (!on || !engine) {
        if (engine) SGSingEngineSetGlides(engine, false);
        return;
    }
    double rate = SGSingEngineRate(engine);
    SGTimePitch *unit = atomic_load(&sg_unit);
    if (!unit || SGTimePitchSampleRate(unit) != rate) {
        // One of another rate is let go of, not freed: the audio thread may be in it. An output's rate changes a few times a day.
        unit = SGTimePitchCreate(rate, 2, source, NULL);
        atomic_store(&sg_unit, unit);
    }
    if (unit) {
        SGTimePitchSetFollows(unit, false);   // the key is kept
        SGTimePitchSetRate(unit, 1);
        SGTimePitchReset(unit);
    }
    SGSingEngineSetGlides(engine, unit != NULL);
    atomic_store(&sg_on, unit != NULL);
    SGLog(@"stems: %@", unit ? @"the two songs share a tempo as one goes over into the other" : @"no unit for a shared tempo, so the old song is brought to the new one's");
}

OSStatus SGSingGlideRender(SGSingEngine *engine, UInt32 frames, AudioBufferList *data, SGSingPull pull, void *context) {
    SGTimePitch *unit = atomic_load_explicit(&sg_on, memory_order_acquire) ? atomic_load(&sg_unit) : NULL;
    if (!unit || frames > kSGTimePitchMaxFrames || SGTimePitchSampleRate(unit) != SGSingEngineRate(engine)) {
        return SGSingEngineRender(engine, frames, data->mBuffers[0].mData, data->mBuffers[1].mData, pull, context);
    }
    float rate = SGSingEnginePace(engine);
    if (rate != sg_rate) SGTimePitchSetRate(unit, sg_rate = rate);
    sg_pulls.engine = engine, sg_pulls.pull = pull, sg_pulls.context = context;
    OSStatus status = SGTimePitchRender(unit, frames, data);
    sg_pulls.engine = NULL;
    return status;
}
