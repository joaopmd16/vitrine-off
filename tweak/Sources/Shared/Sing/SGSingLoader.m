#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <os/proc.h>
#endif
#import "Core/SGLog.h"
#import "SGSingLoader.h"
#import "SGSingSeparator.h"

// The CPU copy loaded in 0.9-5 s on an M4. The Neural Engine's first load compiles the model, which Core ML then
// keeps: 24-63 s on an M4 and 32-46 s on an iPhone 15 Pro, then 0.4-0.7 s; it has ten minutes.
double SGSingLoaderCPUDeadline = 120, SGSingLoaderNeuralDeadline = 600, SGSingLoaderKeepSeconds = 60;
// A CPU copy loads beside an abandoned load still out (or again after a memory warning) only with this much left: a
// second copy took 1.07-1.15 GB more of the process's footprint on an M4.
static const unsigned long long kCopyRoom = 1600ull * 1000 * 1000;
// The first CPU copy loads only with this much left, in place of a floor on the iPhone's memory. On an iPhone 15 Pro both
// copies warm added 0.1 GB of footprint (0.20 to 0.30 GB); the weights are mapped from disk and counted only as resident.
// 1 GB leaves the Neural Engine copy its 0.5 GB after the CPU's.
static const unsigned long long kFirstRoom = 1000ull * 1000 * 1000;
// The Neural Engine copy loads beside the CPU's only with this much left. On an iPhone 15 Pro it added 0.06-0.1 GB of
// footprint (resident 1.06 to 1.13 GB); 0.5 GB is that five times over, for its first compile, which was not measured
// apart, and for Spotify's own memory to grow without iOS closing it for a copy Sing can do without.
static const unsigned long long kNeuralRoom = 500ull * 1000 * 1000;
// The light model's (separator-light.mlmodelc, 31 MB) rooms. Measured in harness/sing on an M4 with both models, the
// copies' footprint barely differs (a warm CPU copy 0.13 GB light, 0.12 GB full) and resident memory follows the
// model's size: two CPU copies warm 0.29 GB light against 0.72 GB full, a ratio of 0.40, which scales the first and
// second copies' rooms: 0.4 GB and 0.65 GB. Its Neural Engine copy added 0.03-0.05 GB of footprint against the full
// one's 0.08 GB; 0.25 GB is five times that, as the full one's is. An earlier export took 0.3 GB of footprint on an
// iPhone 15 Pro with the CPU copy warm, so 0.4 GB still covers it, and leaves the Neural Engine copy its room after.
static const unsigned long long kSmallFirstRoom = 400ull * 1000 * 1000, kSmallCopyRoom = 650ull * 1000 * 1000,
                                kSmallNeuralRoom = 250ull * 1000 * 1000;
static const int kStillEvery = 30;

// The rooms of the model at `url`, by its folder's name, which its dev copy shares. Instruments (separator-stems.mlmodelc,
// 22 MB) has the light model's: on an M4 its CPU copy warm took 0.02 GB of footprint, its Neural Engine copy 0.16 GB more.
static BOOL isSmall(NSURL *url) {
    NSString *name = url.lastPathComponent;
    return [name isEqualToString:@"separator-light.mlmodelc"] || [name isEqualToString:@"separator-stems.mlmodelc"];
}

static unsigned long long firstRoom(NSURL *url) {
    return isSmall(url) ? kSmallFirstRoom : kFirstRoom;
}

static unsigned long long copyRoom(NSURL *url) {
    return isSmall(url) ? kSmallCopyRoom : kCopyRoom;
}

static unsigned long long neuralRoom(NSURL *url) {
    return isSmall(url) ? kSmallNeuralRoom : kNeuralRoom;
}

// One load of one copy.
@interface SGSingLoad : NSObject
@property (nonatomic) unsigned number;
@property (nonatomic, copy) NSString *name;   // the copy's, for the log
@property (nonatomic, copy) NSURL *url;
@property (nonatomic) CFAbsoluteTime began;
@property (nonatomic) BOOL finished, abandoned;
@end

@implementation SGSingLoad
@end

static void (^sg_changed)(void);
static BOOL (^sg_compiled)(NSURL *url);
static unsigned sg_outstanding;                 // loads not come back yet, abandoned ones with them
static unsigned sg_attempts;
static SGSingRunsOn sg_runsOn;
static BOOL sg_foreground;
static NSUInteger sg_keepToken;                 // counts the mic's releases and wants, so a stale minute drops nothing
static BOOL sg_wanted;                          // the mic is on: the copies are worth loading

// A model wanted, with its two copies. The first finds the vocals, the second the drums and the bass in what they leave.
@interface SGSingSlot : NSObject
@property (nonatomic, copy) NSString *what;
@property (nonatomic, copy) NSURL *url;
@property (nonatomic) SGSingLoaderState state;
@property (nonatomic) SGSingFastState fast;
@property (nonatomic, copy) NSString *error;
@property (nonatomic) SGSingSeparator *separator;
@property (nonatomic) SGSingLoad *cpuLoad, *fastLoad;   // the loads that count; abandoned ones are let go
@property (nonatomic) BOOL hasCPU;                      // the separator has the CPU's copy to fall back on
@end

@implementation SGSingSlot
@end

static SGSingSlot *sg_vocals, *sg_parts;

static void makeSlots(void) {
    if (sg_vocals) return;
    sg_vocals = [SGSingSlot new];
    sg_vocals.what = @"the vocals";
    sg_parts = [SGSingSlot new];
    sg_parts.what = @"the drums and the bass";
}

// Run after the caller returns, so a listener that wants or purges again does not run inside it.
static void changed(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (sg_changed) sg_changed();
    });
}

// The memory the process has left before iOS closes it; 0 where the OS does not say (the Mac).
static unsigned long long memoryLeft(void) {
#if TARGET_OS_IPHONE
    return os_proc_available_memory();
#else
    return 0;
#endif
}

static NSString *memoryText(void) {
    unsigned long long left = memoryLeft();
    return left ? [NSString stringWithFormat:@"%.2f GB left to the process", left / 1e9] : @"memory left unknown";
}

// Whether `room` is left for a copy beside what is already in memory or still loading.
static BOOL roomFor(unsigned long long room) {
    unsigned long long left = memoryLeft();
    return !left || left >= room;
}

static void still(SGSingLoad *load, int seconds) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kStillEvery * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (load.finished || load.abandoned) return;
        SGLog(@"sing: still loading the %@ copy (load %u), %d s", load.name, load.number, seconds + kStillEvery);
        still(load, seconds + kStillEvery);
    });
}

// Loads and warms a copy on a queue of its own; `done` runs on the main thread unless the load was abandoned
// first, and `late` when its deadline passes before it comes back.
static SGSingLoad *startLoad(NSURL *url, BOOL neural, double deadline, void (^done)(MLModel *model, NSError *error), void (^late)(void)) {
    SGSingLoad *load = [SGSingLoad new];
    load.number = ++sg_attempts;
    load.name = neural ? @"Neural Engine" : @"CPU";
    load.url = url;
    load.began = CFAbsoluteTimeGetCurrent();
    sg_outstanding++;
    SGLog(@"sing: load %u, the %@ copy of %@, starts (Spotify %@, thermal state %s, %@, %@, %u loads out)", load.number, load.name,
          url.lastPathComponent, sg_foreground ? @"active" : @"not active", SGSingThermalName(), memoryText(), SGSingMemoryText(), sg_outstanding);
    NSString *name = [NSString stringWithFormat:@"spotifyglass.sing.load.%u", load.number];
    dispatch_queue_t queue = dispatch_queue_create(name.UTF8String, dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    dispatch_async(queue, ^{
        MLModelConfiguration *configuration = [MLModelConfiguration new];
        configuration.computeUnits = neural ? MLComputeUnitsCPUAndNeuralEngine : MLComputeUnitsCPUOnly;
        NSError *error;
        MLModel *model = [MLModel modelWithContentsOfURL:url configuration:configuration error:&error];
        double loaded = CFAbsoluteTimeGetCurrent() - load.began;
        NSString *loadedMemory = SGSingMemoryText();
        double warm = model ? [SGSingSeparator warmUp:model error:&error] : -1;
        NSString *warmMemory = SGSingMemoryText();
        dispatch_async(dispatch_get_main_queue(), ^{
            sg_outstanding--;
            load.finished = YES;
            NSString *outcome = !model ? [NSString stringWithFormat:@"did not load after %.1f s: %@", loaded, error.localizedDescription]
                              : warm < 0 ? [NSString stringWithFormat:@"loaded in %.1f s, and its warm-up failed: %@", loaded, error.localizedDescription]
                                         : [NSString stringWithFormat:@"loaded in %.1f s, and its warm-up window of silence took %.1f s", loaded, warm];
            SGLog(@"sing: load %u, the %@ copy, %@ (memory loaded: %@; warm: %@)%@", load.number, load.name, outcome, loadedMemory, warmMemory,
                  load.abandoned ? @"; it was abandoned before, so it is let go" : @"");
            if (load.abandoned) return;
            done(warm >= 0 ? model : nil, error);
        });
    });
    still(load, 0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(deadline * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (load.finished || load.abandoned) return;
        load.abandoned = YES;
        SGLog(@"sing: load %u, the %@ copy, has not come back in %.0f s: abandoned", load.number, load.name, deadline);
        late();
    });
    return load;
}

#pragma mark - the two models

static SGSingLoad *sg_prepareLoad;   // SGSingLoaderPrepareNeural's, until it comes back or is taken over

static void advance(void);

static BOOL running(SGSingLoad *load) {
    return load && !load.finished && !load.abandoned;
}

static void abandon(SGSingLoad *load) {
    if (load && !load.finished) load.abandoned = YES;
}

void SGSingLoaderStopPreparing(void) {
    if (sg_vocals.fastLoad != sg_prepareLoad && sg_parts.fastLoad != sg_prepareLoad) abandon(sg_prepareLoad);
}

// A copy in: into the model's separator, made for the first of them.
static void takeIn(SGSingSlot *slot, MLModel *model, BOOL neural) {
    if (!slot.separator) slot.separator = [[SGSingSeparator alloc] initWithModel:neural ? nil : model like:model];
    else if (!neural) [slot.separator setModel:model];
    if (!slot.separator) {
        slot.state = SGSingLoaderFailed;
        slot.error = @"Karaoke could not set aside memory for the voice model.";
        return;
    }
    if (neural) [slot.separator setFastModel:model named:@"Neural Engine"];
    else slot.hasCPU = YES;
    slot.state = SGSingLoaderReady;
    slot.error = nil;
    if (sg_parts.state == SGSingLoaderReady && sg_vocals.separator) [sg_vocals.separator setParts:sg_parts.separator];
}

static void fastDone(SGSingSlot *slot, MLModel *model, SGSingFastState failure) {
    slot.fastLoad = nil;
    slot.fast = model ? SGSingFastReady : failure;
    if (model) takeIn(slot, model, YES);
    changed();
    advance();
}

static void startFast(SGSingSlot *slot) {
    // The compile running ahead of the mic is this copy's: a second load would compile it again beside it.
    if (running(sg_prepareLoad) && [sg_prepareLoad.url isEqual:slot.url]) {
        slot.fast = SGSingFastLoading;
        slot.fastLoad = sg_prepareLoad;
        SGLog(@"sing: the Neural Engine copy for %@ is the one already compiling (load %u)", slot.what, slot.fastLoad.number);
        changed();
        return;
    }
    if (!roomFor(neuralRoom(slot.url))) {
        if (slot.fast == SGSingFastSkipped) return;
        slot.fast = SGSingFastSkipped;
        SGLog(@"sing: no Neural Engine copy for %@ yet: %@, it wants %.2f GB; asked again as memory comes back", slot.what, memoryText(), neuralRoom(slot.url) / 1e9);
        changed();
        return;
    }
    slot.fast = SGSingFastLoading;
    slot.fastLoad = startLoad(slot.url, YES, SGSingLoaderNeuralDeadline, ^(MLModel *model, NSError *error) {
        fastDone(slot, model, SGSingFastFailed);
    }, ^{
        fastDone(slot, nil, SGSingFastTimedOut);
    });
    changed();
}

static void startCPU(SGSingSlot *slot) {
    if (!roomFor(sg_outstanding ? copyRoom(slot.url) : firstRoom(slot.url))) {
        slot.state = SGSingLoaderFailed;
        slot.error = sg_outstanding
            ? [NSString stringWithFormat:@"A load abandoned earlier still holds memory, and %@. Close Spotify and open it again to load the voice model.", memoryText()]
            : [NSString stringWithFormat:@"iOS leaves Spotify too little memory for the voice model: %@, and it needs %.1f GB. Closing Spotify and opening it again can free some.", memoryText(), firstRoom(slot.url) / 1e9];
        SGLog(@"sing: no new load for %@: %@", slot.what, slot.error);
        changed();
        return;
    }
    if (!slot.separator) slot.state = SGSingLoaderLoading;
    slot.error = nil;
    slot.cpuLoad = startLoad(slot.url, NO, SGSingLoaderCPUDeadline, ^(MLModel *model, NSError *error) {
        slot.cpuLoad = nil;
        if (model) {
            takeIn(slot, model, NO);
        } else if (!slot.separator) {
            slot.state = SGSingLoaderFailed;
            slot.error = [NSString stringWithFormat:@"The voice model did not load: %@", error.localizedDescription ?: @"Core ML gave no reason."];
        }
        changed();
        advance();
    }, ^{
        slot.cpuLoad = nil;
        if (!slot.separator) {
            slot.state = SGSingLoaderFailed;
            slot.error = [NSString stringWithFormat:@"The voice model did not load in %.0f s, so that load was given up.", SGSingLoaderCPUDeadline];
        }
        changed();
        advance();
    });
    changed();
}

// What a model still needs, started. YES once nothing of it is on its way.
//
// Where Core ML has kept the Neural Engine's compiled form, that copy comes in under a second and is the only one: the CPU's
// is loaded only if it fails. Where it has yet to compile (a minute, once an install), the CPU's works meanwhile, unless the
// Neural Engine alone is asked for.
static BOOL settle(SGSingSlot *slot) {
    if (!slot.url || slot.state == SGSingLoaderFailed) return YES;
    if (running(slot.cpuLoad)) return NO;
    BOOL neural = sg_runsOn != SGSingRunsOnCPU, only = sg_runsOn == SGSingRunsOnNeural;
    BOOL refused = slot.fast == SGSingFastFailed || slot.fast == SGSingFastTimedOut;
    if (running(slot.fastLoad)) {
        // Longer than a kept form takes: it compiles after all, so the CPU's fills in.
        if (!only && !slot.hasCPU && CFAbsoluteTimeGetCurrent() - slot.fastLoad.began > 4) startCPU(slot);
        return NO;
    }
    if (neural && slot.fast != SGSingFastReady && !refused) {
        BOOL kept = sg_compiled && sg_compiled(slot.url);
        if (only || kept || slot.hasCPU) {
            if (only && !slot.separator) slot.state = SGSingLoaderLoading;
            startFast(slot);
            if (slot.fast == SGSingFastLoading) {
                if (!slot.separator) {
                    slot.state = SGSingLoaderLoading;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ advance(); });
                }
                return NO;
            }
        }
    }
    if (only) {
        if (slot.fast != SGSingFastReady && !slot.separator) {
            slot.state = refused ? SGSingLoaderFailed : SGSingLoaderLoading;
            if (refused) slot.error = @"The Neural Engine did not take the voice model.";
        }
        return YES;
    }
    if (!slot.hasCPU && slot.fast != SGSingFastReady) {
        startCPU(slot);
        return slot.state == SGSingLoaderFailed;
    }
    return YES;
}

// The vocals' model first, whole; then the other. The one waits for the other's compile too, as two at once take longer each.
static void advance(void) {
    makeSlots();
    if (!sg_wanted || !sg_foreground) return;
    if (!settle(sg_vocals) || sg_vocals.state != SGSingLoaderReady) return;
    settle(sg_parts);
}

BOOL SGSingLoaderPrepareNeural(NSURL *url, void (^done)(BOOL loaded)) {
    makeSlots();
    if (!url || sg_outstanding || !sg_foreground || !roomFor(neuralRoom(url))) return NO;
    if ([url isEqual:sg_vocals.url] && sg_vocals.fast == SGSingFastReady) return NO;
    __block SGSingLoad *load = startLoad(url, YES, SGSingLoaderNeuralDeadline, ^(MLModel *model, NSError *error) {
        SGSingSlot *slot = sg_vocals.fastLoad == load ? sg_vocals : sg_parts.fastLoad == load ? sg_parts : nil;
        sg_prepareLoad = nil;
        if (slot) fastDone(slot, model, SGSingFastFailed);
        else if (done) done(model != nil);
    }, ^{
        SGSingSlot *slot = sg_vocals.fastLoad == load ? sg_vocals : sg_parts.fastLoad == load ? sg_parts : nil;
        sg_prepareLoad = nil;
        if (slot) fastDone(slot, nil, SGSingFastTimedOut);
        else if (done) done(NO);
    });
    sg_prepareLoad = load;
    return YES;
}

void SGSingLoaderSetChanged(void (^block)(void)) {
    sg_changed = block;
}

void SGSingLoaderSetCompiled(BOOL (^compiled)(NSURL *url)) {
    sg_compiled = compiled;
}

static BOOL drop(SGSingSlot *slot) {
    BOOL had = slot.separator || slot.cpuLoad || slot.fastLoad;
    abandon(slot.cpuLoad);
    // A compile ahead of the mic it took over runs on as one of those.
    if (slot.fastLoad != sg_prepareLoad) abandon(slot.fastLoad);
    slot.cpuLoad = slot.fastLoad = nil;
    slot.separator = nil;
    slot.hasCPU = NO;
    slot.fast = SGSingFastNone;
    slot.state = SGSingLoaderIdle;
    slot.error = nil;
    if (slot == sg_parts) [sg_vocals.separator setParts:nil];
    return had;
}

void SGSingLoaderWant(NSURL *url, NSURL *parts, SGSingRunsOn runsOn) {
    makeSlots();
    // Another model (its update in): the copies of the one before go, a failure with them, and this one loads.
    if (sg_vocals.url && ![sg_vocals.url isEqual:url] && drop(sg_vocals)) SGLog(@"sing: the model for the vocals is now %@", url.lastPathComponent);
    if (sg_parts.url && ![sg_parts.url isEqual:parts] && drop(sg_parts)) SGLog(@"sing: the model for the drums and the bass is now %@", parts.lastPathComponent ?: @"none");
    sg_vocals.url = url;
    sg_parts.url = parts;
    if (runsOn != sg_runsOn) {
        sg_runsOn = runsOn;
        for (SGSingSlot *slot in @[sg_vocals, sg_parts]) {
            // The copy kept is the one still asked for; a failure is tried again.
            BOOL keep = runsOn == SGSingRunsOnCPU ? slot.hasCPU : slot.fast == SGSingFastReady;
            if (!keep && runsOn == SGSingRunsOnNeural && running(slot.fastLoad)) {
                // On its way already: only the CPU's goes.
                SGSingLoad *load = slot.fastLoad;
                slot.fastLoad = nil;
                drop(slot);
                slot.fastLoad = load;
                slot.fast = SGSingFastLoading;
                slot.state = SGSingLoaderLoading;
                continue;
            }
            if (!keep) {
                if (runsOn != SGSingRunsOnAutomatic || slot.state == SGSingLoaderFailed) drop(slot);
                else if (!running(slot.fastLoad)) slot.fast = SGSingFastNone;
                continue;
            }
            if (runsOn != SGSingRunsOnCPU) continue;
            if (slot.fastLoad != sg_prepareLoad) abandon(slot.fastLoad);
            slot.fastLoad = nil;
            slot.fast = SGSingFastNone;
            [slot.separator setFastModel:nil named:nil];
        }
        changed();
    }
    sg_keepToken++;
    sg_wanted = YES;
    advance();
}

BOOL SGSingLoaderPartsLost(void) {
    return sg_parts.fast == SGSingFastReady && [sg_parts.separator stats].fastFailed;
}

void SGSingLoaderFastFailed(void) {
    makeSlots();
    for (SGSingSlot *slot in @[sg_vocals, sg_parts]) {
        if (slot.fast != SGSingFastReady || ![slot.separator stats].fastFailed) continue;
        SGLog(@"sing: the Neural Engine copy for %@ is dropped: it failed a window", slot.what);
        BOOL cpu = slot.hasCPU;
        [slot.separator setFastModel:nil named:nil];
        if (!cpu) drop(slot);
        slot.fast = SGSingFastFailed;
        changed();
    }
    advance();
}

void SGSingLoaderRetry(void) {
    makeSlots();
    for (SGSingSlot *slot in @[sg_vocals, sg_parts]) {
        if (slot.fast == SGSingFastFailed || slot.fast == SGSingFastTimedOut || slot.fast == SGSingFastSkipped) slot.fast = SGSingFastNone;
        if (slot.state == SGSingLoaderFailed) slot.state = SGSingLoaderIdle, slot.error = nil;
    }
    advance();
    changed();
}

void SGSingLoaderTick(void) {
    advance();
}

void SGSingLoaderPurge(NSString *why) {
    makeSlots();
    sg_keepToken++;
    sg_wanted = NO;
    BOOL had = drop(sg_parts);
    had = drop(sg_vocals) || had;
    if (!had) return;
    SGLog(@"sing: the voice model is dropped: %@", why);
    changed();
}

void SGSingLoaderRelease(void) {
    makeSlots();
    NSUInteger token = ++sg_keepToken;
    sg_wanted = NO;
    for (SGSingSlot *slot in @[sg_vocals, sg_parts]) {
        if (slot.state == SGSingLoaderFailed) drop(slot);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SGSingLoaderKeepSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token == sg_keepToken) SGSingLoaderPurge([NSString stringWithFormat:@"the mic has been off for %.0f s", SGSingLoaderKeepSeconds]);
    });
}

void SGSingLoaderSetForeground(BOOL foreground) {
    sg_foreground = foreground;
    if (foreground) advance();
}

BOOL SGSingLoaderHasRoom(void) {
    return roomFor(copyRoom(sg_vocals.url));
}

NSURL *SGSingLoaderURL(void) {
    return sg_vocals.url;
}

NSURL *SGSingLoaderPartsURL(void) {
    return sg_parts.url;
}

SGSingLoaderState SGSingLoaderCurrentState(void) {
    return sg_vocals.state;
}

SGSingLoaderState SGSingLoaderPartsState(void) {
    return sg_parts.state;
}

SGSingSeparator *SGSingLoaderSeparator(void) {
    return sg_vocals.state == SGSingLoaderReady ? sg_vocals.separator : nil;
}

NSString *SGSingLoaderError(void) {
    return sg_vocals.state == SGSingLoaderFailed ? sg_vocals.error : nil;
}

NSTimeInterval SGSingLoaderSeconds(void) {
    return sg_vocals.cpuLoad ? CFAbsoluteTimeGetCurrent() - sg_vocals.cpuLoad.began : 0;
}

SGSingFastState SGSingLoaderFastState(void) {
    return sg_vocals.fast;
}

SGSingFastState SGSingLoaderPartsFastState(void) {
    return sg_parts.fast;
}

NSTimeInterval SGSingLoaderFastSeconds(void) {
    return sg_vocals.fastLoad ? CFAbsoluteTimeGetCurrent() - sg_vocals.fastLoad.began : 0;
}

unsigned SGSingLoaderAttempts(void) {
    return sg_attempts;
}

unsigned SGSingLoaderOutstanding(void) {
    return sg_outstanding;
}

NSTimeInterval SGSingLoaderPreparingSeconds(void) {
    if (!running(sg_prepareLoad) || sg_vocals.fastLoad == sg_prepareLoad || sg_parts.fastLoad == sg_prepareLoad) return -1;
    return CFAbsoluteTimeGetCurrent() - sg_prepareLoad.began;
}
