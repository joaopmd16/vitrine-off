// Sing on Spotify's sound (Sing.h): the engine put between Spotify's mixer and its output, the voice model
// loaded while the mic is on, Spotify's clock and seeks kept true to what plays, the heat, and what Sing is
// doing for the button and the page.
//
// The engine sits in the chain Speed and pitch takes over (Shared/Player/SpeedPitch.x): its stage is handed
// the mixer's pull, so the engine can pull the mixer ahead of what plays. It takes Spotify's sound as Spotify
// hands it to the music's output, whose format this file reads each time Shared/Player says that output changed,
// started again or changed format (SGPlayerWatchMusicOutput; voice search's unit or a second chain's is not the
// music's): Sing needs it at 44.1 or 48 kHz (SGSingEngineSetRate), float, a buffer per channel, two channels, and otherwise passes
// it as it is. A new output or a new format drops the sound held ahead, which was in the old one.
//
// The lead is sound Spotify's decoder has handed over and the speaker has not played yet, and Spotify's clock
// counts what the decoder handed over when the player reports. -[SPTPlayerState position] is [self
// positionAsOfTimestamp] run on by the time since [self timestamp] (disassembly at 0x1057735ec, its -1 kept for no
// position), and the player reports on a change (a seek, a pause, a track), not as it plays. So what is heard is the
// reported position less the lead held when that line of the clock began, less what was dropped since, and not
// less the lead now: a lead filling after a report does not move what is heard, and taking it off lagged the lyrics
// by it. A state stamped again on the same line (the same position run on at the same speed) is the same report, so
// the lead is looked up by the line, not by the state's stamp (SGSingLeadOf). positionAsOfTimestamp and position are
// hooked to take that off: the scrubber, the lyrics, the Live Activity and the lock screen follow what is heard. Run on
// (position), the lead comes off after running on and never below 0: the next track is reported as its first frames
// are handed over, with the last one's end still held, and its clock holds at 0 until that end has played rather than
// running on from the title change. A seek, a
// skip or a stop drops the lead (-[SPTEsperantoPlayer seekTo:...] and skipTo...TrackWithOptions:track:loggingParams:
// in the binary's method list, each returning Spotify's own result for the command; the shorter skips are
// trampolines into those two through objc_msgSend, 0x1096da9e4-0x1096daa08), and so does a track changing well
// before the last one ended: something new was played. The next track in the queue coming up to 12 s early is
// crossfade, which keeps it. Until a seek or a skip lands (Spotify reports the target or the new track, or 5 s pass)
// nothing is read ahead, as Spotify's mixer still hands over what came before it; and on the queue's last track the
// lead drains a second before Spotify's decoder reaches the end, where Spotify may stop its output with it held
// (SGSingEngineSetLeadCap).
//
// The engine runs while Karaoke or the stage is on (SGSingRuns), Karaoke's levels only while Karaoke is. The model is
// loaded by SGSingLoader.m, only while Spotify is active and one of them is on, and kept a minute after both are off: a CPU copy, then on Automatic a Neural Engine copy beside it, which runs the windows once it is in. From the thermal state Serious up the engine is held, plays the song as it is and lets the model go,
// unless Ignore heat warnings is on; it loads again once the iPhone is back at Fair. The model is what heats it, so
// Sing does not keep a hot iPhone hot. A model that falls 8 s behind stops Sing for the rest of the song, which then
// plays as it is; Sing tries again with the next track, when the iPhone cools or when Runs on changes, and stays
// stopped after three in a row with no song kept up. While the Neural Engine copy loads (its first compile among
// them), the CPU's falling behind counts for none of that: the song plays with what vocals are in.
// With the vocals as sung, the stage off or doing nothing and the Sing page's lines not on screen, what Sing plays is the song
// itself, so it rests: the engine is held as for the heat and the model kept a minute as for a mic switched off.
// Whenever Sing does not separate (stopped, held, resting, standing aside), the engine plays the sound it holds ahead
// on as it is, dry, and the clock stays corrected for it: letting it go mid-song would skip that much of the song.
// It goes where nothing heard is lost: a seek, a skip, Spotify's output stopping, or a pause, where Spotify is
// seeked back to what was heard (SGSingTrackWatcher), as it is when the headphones it played on go.
//
// Sing stands aside, the model kept, over AirPlay, for what is not a song, and while Spotify plays but its output has
// not rendered for 3 s (another device plays, through Connect). An interruption (a call, Siri, another app's audio)
// holds the worker and keeps the model and the lead for when Spotify plays again, until iOS says it ended or the sound
// comes back; Spotify decides whether it resumes.
//
// The stage's Head tracking listens to Shared/HeadGestures' motion (the app's one CMHeadphoneMotionManager) while the
// stage is on and Spotify plays, and hands the engine the head's yaw off a front that follows where the head points (Recenter,
// 5 s unless set), so the stage drifts back ahead of a head that stays turned and the attitude's own drift never carries
// it off. With no motion (no such headphones, Motion & Fitness not allowed) the stage stays ahead. iOS's own
// spatial audio on the route already holds the whole song in place, so Head tracking stands down for it.
//
// Threading: the render on Spotify's render thread (`stage` below, the chain's name for it, not the Stage page's); Spotify starts its output on a thread of its own; the head's
// motion on HeadGestures' queue; the rest main.
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreML/CoreML.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Shared/HeadGestures/HeadGestures.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Player/EpisodeStep.h"
#import "Shared/Player/EpisodeStep.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import "Sing.h"
#import "SGSingMix.h"
#import "SGSingEngine.h"
#import "SGSingMashup.h"
#import "SGSingGlide.h"
#import "SGSingLoader.h"
#import "SGSingSeparator.h"
#import "SingParts.h"

#if SG_DRIVER
// Test builds only: a stand-in for the voice model that hands every window back as all vocals, as harness/sing's does,
// with no model and no heat. The engine reads ahead and builds its lead as it would, and the stage places the
// whole song as the voice, so the clock, the lead and the placing can be checked on a phone too hot for the model.
// pref --key spotifyglass.sing.devStandIn --value 1, then a relaunch.
@interface SGSingWholeSeparator : SGSingSeparator
@end

@implementation SGSingWholeSeparator
- (BOOL)separateLeft:(const float *)left right:(const float *)right vocalsLeft:(float *)vocalsLeft vocalsRight:(float *)vocalsRight error:(NSError **)error {
    memcpy(vocalsLeft, left, kSGSingWindowFrames * sizeof(float));
    memcpy(vocalsRight, right, kSGSingWindowFrames * sizeof(float));
    return YES;
}
@end

static SGSingSeparator *standIn(void) {
    static SGSingSeparator *separator;
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        on = SGFlag(@"spotifyglass.sing.devStandIn", NO);
        if (on) separator = [[SGSingWholeSeparator alloc] initWithModel:nil];
        if (on) SGLog(@"sing: STAND-IN: every window is all vocals, no model and no heat hold");
    });
    return separator;
}
#else
static SGSingSeparator *standIn(void) {
    return nil;
}
#endif

static SGSingSeparator *separatorNow(void) {
    return standIn() ?: SGSingLoaderSeparator();
}

static double speedOf(SPTPlayerState *state) {
    double speed = [state respondsToSelector:@selector(playbackSpeed)] ? state.playbackSpeed : 1;
    return speed > 0 ? speed : 1;
}

// The vocals' level until one is chosen: down to a guide.
static const float kDefaultLevel = 0.15f;
// How often what Sing is doing is read while the mic is on.
static const NSTimeInterval kWatchEvery = 0.5;
// A track changing more than this before the last one's end is something new played, not the next track; the next
// track in the queue, up to Spotify's longest crossfade more.
static const double kEndSlack = 2;
static const double kCrossfadeMost = 12;
// Spotify playing with its music output silent this long: it plays on another device.
static const NSTimeInterval kNoOutputFor = 3;

static _Atomic(SGSingEngine *) sg_engine;   // made the first time the mic is on, never freed
static atomic_bool sg_formatTaken;          // Spotify's output is in a format Sing takes
static _Atomic double sg_rate = kSGSingRate; // its rate, for an engine made after it was seen
static atomic_bool sg_staged;               // the stage has run: Spotify's sound comes through the chain
static atomic_bool sg_formatRefused;        // the stage was handed buffers it does not take
static _Atomic double sg_refusedRate;       // the last format Sing did not take, for the failure's details; 0 unread
static atomic_uint sg_refusedChannels;
static atomic_bool sg_outputStarted;        // Spotify has started or connected the music's output
static atomic_bool sg_rendered;             // the stage ran since tick last looked
static BOOL sg_outputReachable;             // Shared/Player watches the music's output for Sing
static _Atomic CFAbsoluteTime sg_commandAt; // a seek or a skip on its way (commanded), 0 with none

#pragma mark - the render thread

typedef struct {
    SGPlayerPull pull;
    void *context;
} ChainPull;

static OSStatus pullChain(void *context, UInt32 frames, float *left, float *right, UInt32 *sounding) {
    ChainPull *chain = context;
    struct { AudioBufferList list; AudioBuffer second; } buffers = {{2, {{1, frames * 4, left}}}, {1, frames * 4, right}};
    return chain->pull(chain->context, frames, &buffers.list, sounding);
}

#if SG_DRIVER
static atomic_bool sg_anchorStageActive;
BOOL SGSingAnchorStageActive(void) { return atomic_load(&sg_anchorStageActive); }
#endif

static OSStatus stage(UInt32 frames, AudioBufferList *data, SGPlayerPull pull, void *context) {
    SGSingEngine *engine = atomic_load_explicit(&sg_engine, memory_order_acquire);
    #if SG_DRIVER
    atomic_store(&sg_anchorStageActive, false);
    #endif
    if (!engine) return pull(context, frames, data, NULL);
    atomic_store_explicit(&sg_staged, true, memory_order_relaxed);
    atomic_store_explicit(&sg_rendered, true, memory_order_relaxed);
    BOOL takes = atomic_load_explicit(&sg_formatTaken, memory_order_relaxed) && data->mNumberBuffers == 2;
    for (UInt32 b = 0; takes && b < 2; b++) {
        takes = data->mBuffers[b].mData && data->mBuffers[b].mNumberChannels == 1 && data->mBuffers[b].mDataByteSize == frames * sizeof(float);
    }
    if (!takes) {
        atomic_store_explicit(&sg_formatRefused, true, memory_order_relaxed);
        return pull(context, frames, data, NULL);
    }
    #if SG_DRIVER
    atomic_store(&sg_anchorStageActive, true);
    #endif
    ChainPull chain = {pull, context};
    return SGSingGlideRender(engine, frames, data, pullChain, &chain);
}

#pragma mark - Spotify's audio thread

// Under Shared/Player's lock, one call at a time: the last output and format seen are this function's own.
static void musicOutputChanged(AudioUnit output) {
    static AudioUnit last;
    static AudioStreamBasicDescription lastFormat;
    AudioStreamBasicDescription format = {0};
    BOOL known = output && SGPlayerMusicClientFormat(&format);
    atomic_store_explicit(&sg_outputStarted, output != NULL, memory_order_relaxed);
    BOOL takes = known && format.mFormatID == kAudioFormatLinearPCM && SGSingEngineTakesRate(format.mSampleRate)
                 && format.mChannelsPerFrame == 2 && format.mBitsPerChannel == 32 && (format.mFormatFlags & kAudioFormatFlagIsFloat)
                 && (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved);
    BOOL changed = output != last || memcmp(&format, &lastFormat, sizeof format) != 0;
    last = output;
    lastFormat = format;
    // The sound held ahead is the old output's or the old format's: dropped before the next render plays any of it.
    // The rate before the engine is read, and apply() the reverse: one of the two always sees the other's.
    if (takes) atomic_store(&sg_rate, format.mSampleRate);
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (changed && engine) SGSingEngineFlush(engine);
    if (takes && engine) SGSingEngineSetRate(engine, format.mSampleRate);
    if (output && !takes) {
        atomic_store(&sg_refusedRate, known ? format.mSampleRate : 0);
        atomic_store(&sg_refusedChannels, known ? format.mChannelsPerFrame : 0);
    }
    BOOL wasTaken = atomic_exchange(&sg_formatTaken, takes);
    // Once Spotify hands a format Sing takes, a refusal seen before was the old format's; with no output nothing is
    // refused, and Sing waits for Spotify to play rather than showing a failure.
    if (takes || !output) atomic_store(&sg_formatRefused, false);
    if (takes != wasTaken || (changed && !takes)) {
        SGLog(@"sing: Spotify hands the music's output %.0f Hz, %u channels, %u bits, flags 0x%x: %@", format.mSampleRate,
              (unsigned)format.mChannelsPerFrame, (unsigned)format.mBitsPerChannel, (unsigned)format.mFormatFlags,
              takes ? @"Sing takes it" : output ? @"not a format Sing takes, its sound passes as it is" : @"no music output now");
    }
}

#pragma mark - the model

static NSString *sg_setupError;   // the engine could not be made
static NSString *sg_stopped;      // why Sing stopped by itself, with the switch still on
static NSString *sg_refused;      // why Sing stands aside for what plays now (AirPlay, not a song); clears by itself

// What stopped it. Falling behind tries again with the next track, when the iPhone cools or when Runs on changes;
// a memory warning with the next track once there is room for the model; this many falls behind in a row, with no
// song kept up between them, stay stopped until the switch goes off and on, so a phone that can never keep up does
// not start and give up all day.
typedef NS_ENUM(NSInteger, SGSingStop) { SGSingStopNone, SGSingStopBehind, SGSingStopMemory, SGSingStopForGood };
static SGSingStop sg_stopKind;
static const int kGiveUpsKept = 3;
static int sg_giveUps;            // falls behind since a song was last kept up
static BOOL sg_sangThisTrack;     // the vocals were down at some point of the track playing

// AirPlay's delay changes as it plays, Spotify playing on another device leaves this iPhone nothing to take the vocals
// from, nor does a podcast or an ad: Sing stands aside, the song plays as it is, and the model is kept for when it can
// run again. Whether that changed.
static NSString *const kOverAirPlay = @"Karaoke does not run over AirPlay, whose delay changes as it plays, so the song plays as it is.";
static NSString *const kElsewhere = @"Spotify plays, but this iPhone has not played any of it for 3 s (it plays on another device), and Karaoke works on "
                                    @"what this iPhone plays itself. It starts once the song plays here.";
static NSString *const kNotASong = @"Karaoke works on songs, and what plays now is not one, so it plays as it is.";
static BOOL sg_elsewhere;         // Spotify plays and its music output has not rendered for 3 s (tick)
static BOOL overAirPlay(void) {
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.currentRoute.outputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortAirPlay]) return YES;
    }
    return NO;
}
static BOOL playsASong(void) {
    NSString *uri = SGURIString(SGPlayerState().track.URI);
    return !uri || [uri hasPrefix:@"spotify:track:"] || [uri hasPrefix:@"spotify:local:"];
}
static BOOL readRefusal(void) {
    NSString *refused = overAirPlay() ? kOverAirPlay : sg_elsewhere ? kElsewhere : playsASong() ? nil : kNotASong;
    if (refused == sg_refused || [refused isEqualToString:sg_refused]) return NO;
    sg_refused = refused;
    SGLog(@"sing: %@", refused ?: @"runs again: what plays is a song, on this iPhone, not over AirPlay");
    return YES;
}
static BOOL sg_hot;
static BOOL sg_active;            // Spotify is the active app: the only time a load starts
static BOOL sg_interrupted;       // a call, Siri or another app's audio holds the session: the worker is held
static CFAbsoluteTime sg_interruptedAt;

static void announce(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:SGSingChangedNotification object:nil];
}

// Runs on: Automatic, CPU only or Neural Engine only. Automatic is the Neural Engine's copy, with the CPU's while Core ML
// compiles it for the first time after an install or where it fails, on an iPhone with a Neural Engine (A12 on): on an iPhone
// 15 Pro it takes 231-325 ms a window there, against 632-723 ms on the CPU (which keeps up, warmer).
// The iOS, the app's bundle and the model's folder the Neural Engine copy last loaded on and from: Core ML has kept its
// compiled form, so it loads in seconds. An install moves the bundle (device 2026-10-07: 48-65 s again after each).
static NSString *const kNeuralReadyOn = @"spotifyglass.sing.neuralReadyOn";

static NSString *osBuild(void) {
    return NSProcessInfo.processInfo.operatingSystemVersionString;
}

static NSInteger runsOn(void) {
    return SGInt(SGKeySingComputeUnits, 0);
}

static NSString *runsOnName(void) {
    NSInteger chosen = runsOn();
    return SGSingComputeUnitNames()[chosen > 0 && chosen < 3 ? chosen : 0];
}

static BOOL hasNeuralEngine(void) {
    static int has = -1;
    if (has < 0) {
        has = 0;
        if (@available(iOS 17.0, *)) {
            for (id<MLComputeDeviceProtocol> device in MLAllComputeDevices()) {
                if ([device isKindOfClass:MLNeuralEngineComputeDevice.class]) has = 1;
            }
        }
    }
    return has;
}

// Where the models are to run: the CPU, whatever is chosen, on an iPhone with no Neural Engine and for the old model, which the
// Neural Engine does not run.
static SGSingRunsOn runsWhere(void) {
    NSInteger chosen = runsOn();
    if (chosen == 1 || !hasNeuralEngine() || SGSingModelUpdateAvailable()) return SGSingRunsOnCPU;
    return chosen == 2 ? SGSingRunsOnNeural : SGSingRunsOnAutomatic;
}

static BOOL neuralWanted(void) {
    return runsWhere() != SGSingRunsOnCPU;
}

// What Core ML keeps a compiled model for: this iOS, this install and the model's folder. Kept for each model, so going
// from one to another and back (Feature Beta) does not forget the first.
static NSString *neuralCompiled(NSURL *model) {
    return [NSString stringWithFormat:@"%@ %@ %@", osBuild(), NSBundle.mainBundle.bundlePath, model.path];
}

static NSString *neuralReadyKey(NSURL *model) {
    return [NSString stringWithFormat:@"%@.%@", kNeuralReadyOn, model.lastPathComponent];
}

static BOOL neuralReady(NSURL *model) {
    return [[NSUserDefaults.standardUserDefaults stringForKey:neuralReadyKey(model)] isEqualToString:neuralCompiled(model)];
}

// Written only when it is news: every write tells the whole app.
static void setNeuralReady(NSURL *model) {
    if (model && !neuralReady(model)) [NSUserDefaults.standardUserDefaults setObject:neuralCompiled(model) forKey:neuralReadyKey(model)];
}

// The vocals are Best quality's wherever it is on the iPhone, Feature Beta on or off, so switching that loads nothing again.
static NSURL *vocalsURL(void) {
    return SGSingVoiceModelURL() ?: SGSingModelURL();
}

// The drums and the bass are Instruments', beside it under Feature Beta. They go first where the two are too much: the two
// could not keep up, or iOS ran short of memory. Until the next song, or for good after a second time.
static BOOL sg_partsOut;
static int sg_partsOuts;

static NSURL *partsURL(void) {
    if (sg_partsOut) return nil;
    if (SGSingVoiceModelURL()) return SGSingModelURL();
    // With the stem mode there to be opened they are loaded beside the vocals' before Feature Beta comes on with it, and stay as it
    // goes: let go each time, they came back a while after the four parts were on screen.
    return SGEnabled(SGKeyStemMode) && SGSingChosenModel() == SGSingModelFull && SGSingModelURLOf(SGSingModelFull) ? SGSingModelURLOf(SGSingModelStems) : nil;
}

static void wantModel(void) {
    SGSingLoaderWant(vocalsURL(), partsURL(), runsWhere());
}

static void apply(void);
static void partsOut(NSString *why) {
    sg_partsOut = YES;
    sg_partsOuts++;
    // The stem mode is its four parts: they are tried again in a while, not with the next song alone.
    if (SGSingMashupNow() != SGSingMashupOff) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (!sg_partsOut || SGSingMashupNow() == SGSingMashupOff) return;
            sg_partsOut = NO;
            if (SGSingRuns()) apply();
        });
    }
    SGLog(@"sing: %@, so the drums and the bass are not told apart %@; the vocals go on", why, sg_partsOuts > 1 ? @"until Runs on or Feature Beta is switched" : @"until the next song");
    wantModel();   // in the background too, where nothing would load
    apply();
}

// The first load on this iOS, from this folder, compiles the model for the Neural Engine.
static BOOL preparingNeural(void) {
    return SGSingLoaderFastState() == SGSingFastLoading && !neuralReady(vocalsURL());
}

static void applyHold(SGSingEngine *engine);
static void updateNeeds(void);
static void prepareAhead(void);
// While the Neural Engine copy loads or warms up, the CPU's falling behind is "not yet", not "cannot": the engine's
// budget is held, so no song is given up and no strike counted, until the copy is in or has failed.
static void holdBudget(SGSingEngine *engine) {
    static BOOL held;
    BOOL hold = SGSingLoaderFastState() == SGSingFastLoading;
    if (engine) SGSingEngineHoldBudget(engine, hold);
    if (hold == held) return;
    held = hold;
    applyHold(engine);
    SGLog(@"sing: %@", hold ? @"falling behind spends none of the 8 s while the Neural Engine copy loads" : @"falling behind counts again");
}

// The loader's news: the separator into the engine, and the Neural Engine copies that loaded remembered.
static void loaderChanged(void) {
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (engine) SGSingEngineSetSeparator(engine, separatorNow());
    if (SGSingLoaderFastState() == SGSingFastReady) setNeuralReady(SGSingLoaderURL());
    if (SGSingLoaderPartsFastState() == SGSingFastReady) setNeuralReady(SGSingLoaderPartsURL());
    updateNeeds();
    holdBudget(engine);
    applyHold(engine);
    // Room for the other model's compile, once this one is in.
    if (!SGSingLoaderOutstanding()) prepareAhead();
    announce();
}

// After an install or an iOS update the Neural Engine copy compiles again (48-65 s on an iPhone 15 Pro), a minute in
// which the mic has only the CPU's copy, which a warm iPhone cannot keep up with. So each model on the iPhone compiles
// ahead, as soon as Spotify is in front, the iPhone is below Serious and nothing else loads, the mic on or off.
static const NSTimeInterval kPrepareAfter = 4;

// The model chosen first, then the other of the two the mix goes between, where it is on the iPhone (Best quality, and
// Instruments under Feature Beta), so neither starts on the CPU for its first minute. nil for none left.
static NSURL *toPrepare(NSSet<NSURL *> *failed) {
    NSURL *chosen = vocalsURL();
    if (chosen && !neuralReady(chosen) && ![failed containsObject:chosen]) return chosen;
    for (NSNumber *kind in @[@(SGSingModelFull), @(SGSingModelStems)]) {
        NSURL *url = SGSingModelURLOf((SGSingModelKind)kind.integerValue);
        if (url && !neuralReady(url) && ![failed containsObject:url]) return url;
    }
    return nil;
}

static void prepareAhead(void) {
    static NSMutableSet<NSURL *> *failed;   // this launch: not tried again and again
    if (!failed) failed = [NSMutableSet set];
    if (!SGEnabled(SGKeySingPrepareAhead) || !sg_active || !neuralWanted() || SGSingModelCurrentState() != SGSingModelReady) return;
    NSURL *model = toPrepare(failed);
    if (!model) return;
    if (NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious) {
        static BOOL told;
        if (!told) SGLog(@"sing: the Neural Engine copy waits to be prepared until the iPhone is cooler (thermal state %s)", SGSingThermalName());
        told = YES;
        return;
    }
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    BOOL started = SGSingLoaderPrepareNeural(model, ^(BOOL loaded) {
        if (loaded) setNeuralReady(model);
        else [failed addObject:model];
        // The next one, once this one's memory is back.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ prepareAhead(); });
        SGLog(@"sing: the Neural Engine copy of %@ %@ ahead of the mic in %.0f s, and is let go (thermal state now %s)", model.lastPathComponent,
              loaded ? @"is prepared" : @"was not prepared", CFAbsoluteTimeGetCurrent() - began, SGSingThermalName());
    });
    if (started) SGLog(@"sing: prepares the Neural Engine copy of %@ ahead of the mic, for this install", model.lastPathComponent);
}

static void prepareAheadSoon(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPrepareAfter * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        prepareAhead();
    });
}

#pragma mark - the stage

static BOOL sg_headListening;
static CFAbsoluteTime sg_listensSince;
// When the head was last heard, 0 once its motion has stopped. Written on HeadGestures' motion queue.
static _Atomic CFAbsoluteTime sg_headHeard;
// Whether a head turns the stage now (readHead). Main thread.
static BOOL sg_headTurns;
static const CFTimeInterval kHeadGone = 2;
// On HeadGestures' motion queue only.
static SGStageFront sg_front;
// Recenter, read on the motion queue: stored on the main thread.
static _Atomic double sg_frontSeconds = 5;

static void updateRest(void);

static void turnsNow(BOOL turns) {
    if (turns == sg_headTurns) return;
    sg_headTurns = turns;
    SGLog(@"sing: %@", turns ? @"a head turns the stage" : @"no head turns the stage");
    updateRest();
}

// Head tracking is on for headphones to come too, and on the speaker, or with Motion & Fitness off, no motion does: the
// stage then has nothing to follow, and the model may rest. Listening asks nothing of the engine, so motion is heard
// while it rests. Each song that plays on after a pause gives the headphones kHeadGone to send their first again.
static void readHead(void) {
    if (!sg_headListening) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    turnsNow(now - atomic_load(&sg_headHeard) < kHeadGone || (sg_headTurns && now - sg_listensSince < kHeadGone));
}

static void headMoved(CMDeviceMotion *motion) {
    CFAbsoluteTime before = atomic_exchange(&sg_headHeard, motion ? CFAbsoluteTimeGetCurrent() : 0);
    if (!before != !motion) dispatch_async(dispatch_get_main_queue(), ^{ readHead(); });
    SGSingEngine *engine = atomic_load_explicit(&sg_engine, memory_order_acquire);
    if (!motion) sg_front.hasFront = false;
    double angle = motion ? SGStageHeadAngle(&sg_front, motion.attitude.yaw, motion.timestamp, sg_frontSeconds) : 0;
    if (engine) SGSingStageSetHead(SGSingEngineStage(engine), (float)angle);
}

// iOS's own spatial audio (Spatialize Stereo, or a spatial headphone's own) on the route.
BOOL SGStageSystemSpatial(void) {
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.currentRoute.outputs) {
        if (port.spatialAudioEnabled) return YES;
    }
    return NO;
}

// Listens to the head while the stage turns with it and Spotify plays, and iOS does not hold the song in
// place itself; otherwise the stage goes back ahead (HeadGestures hands a listener taken out nil).
static void updateHead(void) {
    SPTPlayerState *player = SGPlayerState();
    BOOL follows = SGStageOn() && !SGSingMissing() && SGStageHead();
    BOOL wanted = follows && !sg_refused && !sg_stopped && player.isPlaying && !player.isPaused;
    BOOL listen = wanted && !SGStageSystemSpatial();
    // A pause stops the listening and keeps the rest, so the song plays on with the stage as it was.
    if (!listen && (wanted || !follows)) turnsNow(NO);
    if (listen == sg_headListening) return;
    sg_listensSince = CFAbsoluteTimeGetCurrent();
    sg_headListening = listen;
    SGLog(@"sing: the stage %@", listen ? @"follows the head" : wanted ? @"stands down for iOS's own spatial audio" : @"is ahead");
    SGHeadMotionListen(@"sing", listen ? ^(CMDeviceMotion *motion) { headMoved(motion); } : nil);
}

BOOL SGStageOn(void) {
    return SGHidden(SGKeyStage);
}

BOOL SGStageHeadAvailable(void) {
    return SGSingOSSupported() && SGHeadGesturesAvailable();
}

BOOL SGStageHead(void) {
    return SGHidden(SGKeyStageHead) && SGStageHeadAvailable();
}

static double storedNumber(NSString *key, double fallback, double low, double high) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:key];
    double number = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : fallback;
    return isfinite(number) ? fmin(high, fmax(low, number)) : fallback;
}

double SGStageNumber(NSString *key) {
    if ([key isEqualToString:SGKeyStageFront]) return storedNumber(key, 5, 5, 60);
    if ([key isEqualToString:SGKeyStageWidth]) return storedNumber(key, 100, 0, 200);
    return storedNumber(key, 50, 0, 100);
}

SGStageVenue SGStageVenueNow(void) {
    NSInteger venue = SGInt(SGKeyStageVenue, SGStageVenueOff);
    return venue > 0 && venue < SGStageVenueCount ? (SGStageVenue)venue : SGStageVenueOff;
}

// The voice's distance is Spatial voice's, stored before the stage was.
static NSString *spotKey(SGStagePlace place, BOOL angle) {
    if (place == SGStageVoice && !angle) return SGKeyStageVoiceDistance;
    return [NSString stringWithFormat:@"spotifyglass.sing.stage.%@.%@", @[@"voice", @"drums", @"bass", @"other", @"band"][place], angle ? @"angle" : @"distance"];
}

SGStageSpot SGStageSpotOf(SGStagePlace place) {
    SGStageSpot home = SGStageHome(place);
    return (SGStageSpot){(float)storedNumber(spotKey(place, YES), home.degrees, -90, 90),
                         (float)storedNumber(spotKey(place, NO), home.meters, SGStageNearest, SGStageFarthest)};
}

BOOL SGStagePartsApart(void) {
    return SGSingChosenModel() == SGSingModelStems;
}

// Whether the stage changes anything: something is off its home, a venue or a width is in play, or a head turns it.
static BOOL stageActs(void) {
    if (!SGStageOn()) return NO;
    if (sg_headTurns || SGStageNumber(SGKeyStageWidth) != 100 || (SGStageVenueNow() && SGStageNumber(SGKeyStageRoom) > 0)) return YES;
    for (int place = 0; place < SGStagePlaces; place++) {
        BOOL shown = place == SGStageVoice || (place == SGStageBand) != SGStagePartsApart();
        SGStageSpot spot = SGStageSpotOf(place), home = SGStageHome(place);
        if (shown && (spot.degrees != home.degrees || spot.meters != home.meters)) return YES;
    }
    return NO;
}

// The stage as stored, or everything home while it is off.
static void applyStage(SGSingEngine *engine) {
    if (!engine) return;
    SGSingStage *stage = SGSingEngineStage(engine);
    BOOL on = SGStageOn(), apart = SGStagePartsApart();
    for (int part = 0; part < SGStageParts; part++) {
        SGStagePlace place = apart || part != SGStageOther ? (SGStagePlace)part : SGStageBand;
        // A model that gives the voice alone gives no drums and no bass to place.
        BOOL given = apart || place == SGStageVoice || place == SGStageBand;
        SGSingStageSetPlace(stage, place, on && given ? SGStageSpotOf(place) : SGStageHome(place));
    }
    SGSingStageSetWidth(stage, on ? (float)SGStageNumber(SGKeyStageWidth) / 100 : 1);
    SGSingStageSetVenue(stage, on ? SGStageVenueNow() : SGStageVenueOff, (float)SGStageNumber(SGKeyStageRoom) / 100);
}

float SGSingInstrument(NSString *key) {
    return SGStagePartsApart() ? storedNumber(key, 1, 0, 1) : 1;
}

// An instrument's level as heard: its own only while Karaoke is on.
static float instrumentNow(NSString *key) {
    return SGSingOn() ? SGSingInstrument(key) : 1;
}

// Whether what is heard needs the drums and the bass apart: levels of their own, a place on the stage, the mashup's parts.
// With all three instruments at one level nothing does, and the vocals' model works alone.
static void updateNeeds(void) {
    float drums = instrumentNow(SGKeySingDrums), bass = instrumentNow(SGKeySingBass), other = instrumentNow(SGKeySingOther);
    BOOL needed = SGStagePartsApart() && (drums != other || bass != other || SGStageOn() || SGSingMashupNow() != SGSingMashupOff);
    [SGSingLoaderSeparator() setPartsNeeded:needed];
    [SGSingLoaderSeparator() setPartsSpare:SGStagePartsApart()];
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (engine) SGSingEngineSetPartsNeeded(engine, needed);
}

static void applyInstruments(SGSingEngine *engine) {
    updateNeeds();
    if (engine) SGSingEngineSetInstruments(engine, instrumentNow(SGKeySingDrums), instrumentNow(SGKeySingBass), instrumentNow(SGKeySingOther));
    applyHold(engine);
}

// With the vocals or an instrument away from as sung, the next song (or a seek) waits a moment for its own separated
// sound instead of starting as it is and changing a few seconds in. Not while the Neural Engine copy loads and the CPU's is
// too slow: the song would stop again and again.
static void applyHold(SGSingEngine *engine) {
    if (!engine) return;
    BOOL stems = SGSingMashupNow() != SGSingMashupOff, mixed = stems ? SGSingMashupHolds() || atomic_load(&sg_commandAt) : (SGSingOn() && (fabsf(SGSingLevel() - 1) > 0.001f || instrumentNow(SGKeySingDrums) != 1 || instrumentNow(SGKeySingBass) != 1
                                || instrumentNow(SGKeySingOther) != 1));
    // The CPU's copy may do while the other loads, if it has shown that it keeps up.
    SGSingEngineStats stats = SGSingEngineReadStats(engine);
    BOOL quick = SGSingLoaderFastState() != SGSingFastLoading || (stats.windows > 2 && stats.averageMS < 1100);
    SGSingMashupMayHold(quick && SGSingLoaderCurrentState() == SGSingLoaderReady && SGSingEngineSeparating(engine));
    SGSingEngineSetHold(engine, mixed && quick);
}

void SGStageChanged(void) {
    sg_frontSeconds = SGStageNumber(SGKeyStageFront);
    applyStage(atomic_load(&sg_engine));
    updateHead();
    updateRest();
}

void SGSetStageSpot(SGStagePlace place, SGStageSpot spot) {
    [NSUserDefaults.standardUserDefaults setDouble:spot.degrees forKey:spotKey(place, YES)];
    [NSUserDefaults.standardUserDefaults setDouble:spot.meters forKey:spotKey(place, NO)];
    SGStageChanged();
}

void SGStageResetSpots(void) {
    for (int place = 0; place < SGStagePlaces; place++) {
        for (int angle = 0; angle < 2; angle++) [NSUserDefaults.standardUserDefaults removeObjectForKey:spotKey(place, angle)];
    }
    SGStageChanged();
}

void SGSetStageHead(BOOL on) {
    SGSetEnabled(SGKeyStageHead, on);
    // Asked while the page is in front, rather than with the next song.
    if (on) SGHeadMotionAskPermission();
    SGStageChanged();
}

// Spatial voice, which the stage took over, was on with its own sound where none was stored: 1.5 m off, a room for the
// voice alone at 25%, the instruments at 110%, turned by the head. Stored now, as the stage starts with nothing changed.
// It was only heard with Karaoke on, so with it off the stage is too: a voice model starts for nobody by itself.
static void takeOverSpatialVoice(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (!SGStageOn() || [defaults objectForKey:SGKeyStageVenue]) return;
    [defaults setDouble:storedNumber(SGKeyStageVoiceDistance, 1.5, SGStageNearest, SGStageFarthest) forKey:SGKeyStageVoiceDistance];
    [defaults setDouble:storedNumber(SGKeyStageRoom, 25, 0, 100) forKey:SGKeyStageRoom];
    [defaults setDouble:storedNumber(SGKeyStageWidth, 110, 0, 200) forKey:SGKeyStageWidth];
    SGSetInt(SGKeyStageVenue, SGStageVenueVoice);
    SGSetEnabled(SGKeyStageHead, YES);
    if (!SGSingOn()) SGSetEnabled(SGKeyStage, NO);
    SGLog(@"sing: Spatial voice is the stage's now, %@", SGSingOn() ? @"on as it was" : @"off, as it was not heard without Karaoke");
}

#pragma mark - the state

static void watch(void);

// Resting: nothing needs the model, so the engine is held as for the heat and the song plays straight. The vocals and
// the instruments are as sung (which plays exactly the song), the stage is off or changes nothing, and no page traces the lines: the Sing page's card
// reads them thirty times a second while it shows with Spotify in front (SGSingReadLevels), so a second without a
// read is the page gone (popped, covered or in the background). The lyrics page reads none: it is not a viewer. The
// Stage page says when it shows (SGStageShown), as its lights read nothing until the parts are told apart.
static const CFTimeInterval kLinesGoneAfter = 1;
static CFAbsoluteTime sg_linesReadAt;
static int sg_stagesShown;
static BOOL sg_resting;

// Whether nothing but the vocals' level needs the model: nothing on the stage, no level for an instrument, no page
// reading the lines or showing the stage.
static BOOL onlyTheVocals(void) {
    return SGSingMashupNow() == SGSingMashupOff && !stageActs() && !(sg_stagesShown && SGStageOn()) && instrumentNow(SGKeySingDrums) == 1 && instrumentNow(SGKeySingBass) == 1 && instrumentNow(SGKeySingOther) == 1
           && (!SGSingOn() || CFAbsoluteTimeGetCurrent() - sg_linesReadAt > kLinesGoneAfter);
}

static BOOL restful(void) {
    BOOL held = sg_hot && !SGHidden(SGKeySingIgnoreHeat) && !standIn();
    return SGSingRuns() && !SGSingMissing() && !held && !sg_stopped && !sg_refused && (!SGSingOn() || fabsf(SGSingLevel() - 1) <= 0.001f) && onlyTheVocals();
}

#pragma mark - the parts the lyrics name

// Another part is sung, so the vocals stay in (updatePart). Main thread.
static BOOL sg_stays;

// The vocals' level as heard: the slider's while Karaoke is on, or as sung while only what stays is sung.
static float levelNow(void) {
    if (!SGSingOn()) return 1;
    float level = SGSingLevel();
    return sg_stays ? fmaxf(level, 1) : level;
}

static void setPart(SGSingEngine *engine, BOOL stays) {
    if (stays == sg_stays) return;
    sg_stays = stays;
    SGLog(@"sing: the vocals %@ (%.2f s into the song)", stays ? @"stay in: another part is sung" : @"go: the user's part is next", SGKaraokePositionMs() / 1000.0);
    SGSingEngineSetLevel(engine, levelNow());
}

// Reads who sings now (SingParts.h), sets the vocals by it, and comes back when that changes. Every tick, state of the
// player and change of its settings starts it over, so a turn is aimed at from half a second off at most and a seek is
// caught up with.
static void updatePart(void) {
    static unsigned turn;
    static BOOL followed;
    static NSArray<SGKaraokeLine *> *lines;
    static SGSingPart part;
    static BOOL keep, breaks;
    static NSIndexSet *others, *idle;
    static const CFTimeInterval kAskAgain = 10;
    static NSString *asked;
    static CFAbsoluteTime askedAt;
    SGSingEngine *engine = atomic_load(&sg_engine);
    // Above as sung the slider is after the vocals alone: no part of them is taken out.
    BOOL follows = engine && SGKaraokeRuns() && SGSingFollowsLyrics() && SGSingOn() && SGSingLevel() < 1;
    if (!follows && !followed) return;
    followed = follows;
    unsigned thisTurn = ++turn;
    NSString *track = follows ? SGKaraokePlayingTrack() : nil;
    NSArray<SGKaraokeLine *> *now = track ? SGKaraokeLinesForTrack(track) : nil;
    // Again now and then, as an answer can be lost; not at every tick, which for a song no source has starts the search over.
    if (track && !now && (![track isEqualToString:asked] || CFAbsoluteTimeGetCurrent() - askedAt >= kAskAgain)) {
        asked = track;
        askedAt = CFAbsoluteTimeGetCurrent();
        SGKaraokeRequestLyrics(track);
    }
    NSInteger ms = now ? SGKaraokePositionMs() : -1;
    if (ms < 0) {
        setPart(engine, NO);
        SGSingEngineSetBreak(engine, 0, 0);
        return;
    }
    SGSingPart partNow = (SGSingPart)SGInt(SGKeySingPart, SGSingPartAll);
    BOOL keepNow = SGHidden(SGKeySingKeepBacking), breaksNow = SGHidden(SGKeySingBreaks);
    if (now != lines || partNow != part || keepNow != keep || breaksNow != breaks) {
        lines = now;
        part = partNow;
        keep = keepNow;
        breaks = breaksNow;
        NSIndexSet *mine, *theirs;
        SGSingWhoSings(lines, part, keep, &mine, &theirs);
        others = theirs;
        // Through another part the vocals are in whether the model runs or not, so it rests there without being asked to.
        idle = breaks ? SGSingOutside(mine) : others;
    }
    // The song's own offset moves its lyrics onto its sound; the Lyrics page's Delay is for headphones that play late,
    // which this sound has yet to reach.
    ms -= SGLyricsTrackOffsetMs(track);
    setPart(engine, ms >= 0 && [others containsIndex:(NSUInteger)ms]);

    SPTPlayerState *state = SGPlayerState();
    BOOL plays = state.isPlaying && !state.isPaused;
    // A seek on its way: the position is not yet the sound's.
    NSRange gap = plays && !atomic_load(&sg_commandAt) && onlyTheVocals() ? SGSingBreak(idle, ms, (NSInteger)(state.duration * 1000)) : NSMakeRange(0, 0);
    SGSingEngineSetBreak(engine, ((double)gap.location - ms) / 1000, gap.length ? ((double)NSMaxRange(gap) - ms) / 1000 : 0);

    NSInteger next = plays ? SGSingNextTurn(others, ms) : -1;
    double seconds = next / 1000.0 / speedOf(state);
    if (next < 0 || seconds > 1.5 * kWatchEvery) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (thisTurn == turn) updatePart();
    });
}

void SGSingPartChanged(void) {
    updatePart();
}

#pragma mark - on and off

static void apply(void) {
    BOOL on = SGSingRuns() && !SGSingMissing();
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (on && !engine) {
        engine = SGSingEngineCreate();
        if (!engine) {
            sg_setupError = SGL(@"Karaoke could not set aside memory for the song.");
            return;
        }
        atomic_store(&sg_engine, engine);
        // musicOutputChanged may tell the engine a newer rate while this runs: told again until the rate is still sg_rate.
        double rate;
        do {
            rate = atomic_load(&sg_rate);
            SGSingEngineSetRate(engine, rate);
        } while (atomic_load(&sg_rate) != rate);
    }
    if (engine) SGSingEngineSetLevel(engine, levelNow());
    applyInstruments(engine);
    applyStage(engine);
    BOOL held = sg_hot && !SGHidden(SGKeySingIgnoreHeat) && !standIn();
    // Off, the model is kept a minute for a quick off and on. Held for the heat, it is let go at once, which frees
    // its memory and stops its work; it loads again once the iPhone cools.
    // ponytail: a phone flickering about Serious loads and drops the model each time; add a cooling-off delay if logs show it.
    // Stopped by itself, the song plays as it is and the switch stays on to say why; the model is kept, but for a
    // memory warning's stop, which let it go. Resting, the model is kept as for a mic switched off.
    BOOL rest = restful(), toRest = rest && !sg_resting;
    if (rest != sg_resting) {
        sg_resting = rest;
        if (rest) SGLog(@"sing: rests, the vocals and the instruments as sung, nothing on the stage and no page shown: the song plays as it is, the model kept %.0f s",
                        SGSingLoaderKeepSeconds);
        else if (on && !held && !sg_stopped && !sg_refused) SGLog(@"sing: separates again (the vocals at %.2f, the drums, the bass and the rest at %.2f, %.2f and %.2f, the stage %@, the lines %@)",
                   levelNow(), instrumentNow(SGKeySingDrums), instrumentNow(SGKeySingBass), instrumentNow(SGKeySingOther), stageActs() ? @"in use" : @"not in use", CFAbsoluteTimeGetCurrent() - sg_linesReadAt > kLinesGoneAfter ? @"not shown" : @"shown");
    }
    if (sg_stopped || sg_refused) on = NO;
    else if (!on) SGSingLoaderRelease();
    else if (held) SGSingLoaderPurge(@"the iPhone is too hot (thermal state serious or above)");
    else if (rest) { if (toRest) SGSingLoaderRelease(); }
    else if (sg_active && !standIn()) wantModel();
    if (!engine) return;
    SGSingEngineSetSeparator(engine, separatorNow());
    holdBudget(engine);
    SGSingEngineSetPaused(engine, held || rest || sg_interrupted);
    SGSingEngineSetOn(engine, on);
    double lead = SGSingEngineLead(engine);
    if ((!on || held || rest || sg_interrupted) && lead > 0.05) SGLog(@"sing: keeps the %.2f s held ahead, played as it is, until Spotify pauses, seeks or skips", lead);
    updateHead();
    updatePart();
    watch();
}

// Called as often as the slider moves: applies only when resting would change.
static void updateRest(void) {
    if (restful() != sg_resting) apply();
}

// The panel with the instruments' levels, on screen or gone. Both models run for as long as Instruments is chosen, so there is nothing to
// start for it; what it shows is read as it is.
void SGSingInstrumentsShown(__unused BOOL shown) {
    updateRest();
}

void SGStageShown(BOOL shown) {
    sg_stagesShown += shown ? 1 : -1;
    updateRest();
}

BOOL SGSingOn(void) {
    return SGHidden(SGKeySing);
}

BOOL SGSingRuns(void) {
    return SGSingOn() || SGStageOn();
}

BOOL SGSingChangesSound(void) {
    return SGSingOn() || (SGStageOn() && !sg_resting);
}

// Karaoke or the stage switched on or off: a fresh try, whatever stopped it before.
static void switched(void) {
    if (!SGSingOn()) SGSingMashupStop();   // before Karaoke is applied, so it may rest
    sg_stopped = nil;
    sg_stopKind = SGSingStopNone;
    sg_giveUps = 0;
    // A failed load too, which stays failed while the other of the two keeps the loader wanted.
    if (SGSingLoaderCurrentState() == SGSingLoaderFailed) SGSingLoaderRelease();
    // Read only while on: what it was when last on may be gone.
    readRefusal();
    apply();
    announce();
}

void SGSetSingOn(BOOL on) {
    SGSetEnabled(SGKeySing, on);
    SGLog(@"sing: the mic is %@", on ? @"on" : @"off");
    switched();
}

void SGSetStageOn(BOOL on) {
    SGSetEnabled(SGKeyStage, on);
    // Stored, so the next launch does not take it for Spatial voice's switch (takeOverSpatialVoice).
    SGSetInt(SGKeyStageVenue, SGStageVenueNow());
    SGLog(@"sing: the stage is %@", on ? @"on" : @"off");
    switched();
}

// A stop for falling behind is over (and one for memory too, with `memory` and room for the model): Sing tries again.
static void retry(NSString *why, BOOL memory) {
    BOOL behind = sg_stopKind == SGSingStopBehind, lowMemory = memory && sg_stopKind == SGSingStopMemory && SGSingLoaderHasRoom();
    if (!SGSingRuns() || (!behind && !lowMemory)) return;
    sg_stopped = nil;
    sg_stopKind = SGSingStopNone;
    SGLog(@"sing: tries again, %@ (%d fell behind in a row)", why, sg_giveUps);
    apply();
    announce();
}

BOOL SGSingReadLevels(float *vocals, float *rest, int count) {
    // A page tracing the lines is on screen: Sing separates for it.
    sg_linesReadAt = CFAbsoluteTimeGetCurrent();
    if (sg_resting) updateRest();
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (!engine || SGSingCurrentState() != SGSingStateSinging) return NO;
    SGSingEngineReadLevels(engine, vocals, rest, count);
    // As heard: the vocals' gain up to 1, then the rest's down to nothing at 2.
    float level = levelNow(), vocalsGain = fminf(level, 1), restGain = level <= 1 ? 1 : 2 - level;
    for (int k = 0; k < count; k++) {
        vocals[k] *= vocalsGain;
        rest[k] *= restGain;
    }
    return YES;
}

BOOL SGStageReadLoudness(float loudness[SGStageParts]) {
    _Static_assert(SGStageVoice == 0 && SGStageDrums == 1 && SGStageBass == 2 && SGStageOther == 3 && SGStageParts == 4, "the engine's order");
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (!engine || SGStageCurrentState() != SGSingStateSinging || !SGSingEngineReadParts(engine, loudness)) return NO;
    float level = levelNow(), restGain = level <= 1 ? 1 : 2 - level;
    for (int part = 0; part < SGStageParts; part++) loudness[part] *= part == SGStageVoice ? fminf(level, 1) : restGain;
    return YES;
}

float SGSingLevel(void) {
    NSNumber *stored = [NSUserDefaults.standardUserDefaults objectForKey:SGKeySingLevel];
    return [stored isKindOfClass:NSNumber.class] ? fmaxf(0, fminf(stored.floatValue, 2)) : kDefaultLevel;
}

void SGSetSingLevel(float level) {
    level = fmaxf(0, fminf(level, 2));
    BOOL crosses = (SGSingLevel() < 1) != (level < 1);
    [NSUserDefaults.standardUserDefaults setFloat:level forKey:SGKeySingLevel];
    // The parts are followed only below as sung.
    if (crosses) updatePart();
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (engine) SGSingEngineSetLevel(engine, levelNow());
    applyHold(engine);
    updateRest();
}

void SGSetSingInstrument(NSString *key, float level) {
    BOOL only = onlyTheVocals();
    [NSUserDefaults.standardUserDefaults setFloat:level forKey:key];
    applyInstruments(atomic_load(&sg_engine));
    // A break goes by without the model only while no instrument needs it: ended now, not at the next tick.
    if (onlyTheVocals() != only) updatePart();
    updateRest();
}

void SGSingComputeUnitsChanged(void) {
    // A choice made is a new try, the Neural Engine's included.
    sg_partsOut = NO;
    sg_partsOuts = 0;
    SGLog(@"sing: Runs on is now %@", runsOnName());
    // Somewhere else to run is a fresh try, however often it fell behind before.
    sg_giveUps = 0;
    if (sg_stopKind == SGSingStopForGood) sg_stopKind = SGSingStopBehind;
    retry(@"Runs on changed", NO);
    if (SGSingRuns()) {
        apply();
        SGSingLoaderRetry();
    }
    announce();
}

#pragma mark - where the models run, for the mix card

static NSString *whereText(SGSingLoaderState state, SGSingFastState fast) {
    BOOL only = runsWhere() == SGSingRunsOnNeural;
    if (fast == SGSingFastReady) return SGL(@"Neural Engine");
    if (state == SGSingLoaderFailed) return SGL(@"did not load");
    if (state == SGSingLoaderIdle) return SGL(@"waiting");
    if (state == SGSingLoaderLoading) return only && fast == SGSingFastSkipped ? SGL(@"waiting for memory") : SGL(@"preparing");
    switch (fast) {
        case SGSingFastLoading: return SGL(@"CPU, preparing the Neural Engine");
        case SGSingFastSkipped: return SGL(@"CPU, no memory left for the Neural Engine");
        case SGSingFastFailed:
        case SGSingFastTimedOut: return SGL(@"CPU, the Neural Engine failed");
        default: return SGL(@"CPU");
    }
}

NSString *SGSingWhereText(void) {
    if (!SGSingRuns() || SGSingMissing() || sg_resting) return nil;
    NSString *vocals = [NSString stringWithFormat:SGL(@"Vocals: %@"), whereText(SGSingLoaderCurrentState(), SGSingLoaderFastState())];
    if (!SGStagePartsApart() || !SGSingVoiceModelURL()) return vocals;
    NSString *parts = sg_partsOut ? SGL(@"off, too much for this iPhone now") : whereText(SGSingLoaderPartsState(), SGSingLoaderPartsFastState());
    return [NSString stringWithFormat:@"%@\n%@", vocals, [NSString stringWithFormat:SGL(@"Drums and bass: %@"), parts]];
}

// Off and on reads what stands in the way again (AirPlay, another device, a podcast, Spotify's output), and a window that
// failed is tried again without it: only a stop and a load are begun afresh.
BOOL SGSingCanRestart(void) {
    if (SGSingCurrentState() != SGSingStateFailed) return NO;
    return sg_stopped || (!sg_refused && (SGSingLoaderError() || !atomic_load(&sg_engine)));
}

BOOL SGSingCanRetry(void) {
    if (!SGSingRuns() || SGSingMissing()) return NO;
    SGSingFastState fast = SGSingLoaderFastState(), theirs = SGSingLoaderPartsFastState();
    return sg_partsOut || SGSingLoaderCurrentState() == SGSingLoaderFailed || SGSingLoaderPartsState() == SGSingLoaderFailed
           || (neuralWanted() && (fast == SGSingFastFailed || fast == SGSingFastTimedOut || fast == SGSingFastSkipped
                                  || theirs == SGSingFastFailed || theirs == SGSingFastTimedOut || theirs == SGSingFastSkipped));
}

NSString *SGSingRunsOnName(void) {
    return runsOnName();
}

void SGSetSingIgnoresHeat(BOOL ignores) {
    SGSetEnabled(SGKeySingIgnoreHeat, ignores);
    apply();
    announce();
}

NSString *SGSingMissing(void) {
    if (standIn()) return nil;
    if (!SGSingOSSupported()) return [NSString stringWithFormat:SGL(@"Karaoke needs iOS 18, the first its voice model runs on. This iPhone has iOS %@."), UIDevice.currentDevice.systemVersion];
    if (SGSingModelCurrentState() != SGSingModelReady) return [NSString stringWithFormat:SGL(@"Karaoke needs its voice model, which is downloaded from Vitrine settings > Karaoke (%@)."), SGSingModelSizeText()];
    return nil;
}

static SGSingState stateNow(void);
static NSString *textOf(SGSingState state);

// Not sg_refused, which is read only while Karaoke or the stage is on, and not sg_elsewhere, which only the watch keeps true.
NSString *SGSingRefusedText(void) {
    if (SGSingMissing()) return textOf(stateNow());
    return overAirPlay() ? SGL(@"Off over AirPlay") : SGPlaysElsewhere() ? SGL(@"Not on this iPhone") : playsASong() ? nil : SGL(@"Songs only");
}

BOOL SGSingMenuOffered(void) {
    return !SGSingRefusedText();
}

// What the engine is doing, for Karaoke, the stage or both.
static SGSingState stateNow(void) {
    if (!SGSingOSSupported()) return SGSingStateUnavailable;
    SGSingModelState model = standIn() ? SGSingModelReady : SGSingModelCurrentState();
    if (model == SGSingModelDownloading) return SGSingStateDownloading;
    if (model != SGSingModelReady) return SGSingStateNoModel;
    if (!SGSingRuns()) return SGSingStateOff;
    // Held for the heat, the model is let go: held, not loading.
    if (sg_hot && !SGHidden(SGKeySingIgnoreHeat)) return SGSingStateHot;
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (sg_stopped || sg_refused || SGSingLoaderError() || !engine || SGSingEngineError(engine)) return SGSingStateFailed;
    // Resting, ready for the level to move, whether the model is still kept or not.
    if (sg_resting) return SGSingStateWaiting;
    // Interrupted: held, nothing plays, nothing is behind.
    if (sg_interrupted && separatorNow()) return SGSingStateWaiting;
    if (!separatorNow()) return SGSingStatePreparing;
    // Spotify plays and Speed and pitch never took its output over: the stage, and so Sing, never runs.
    if (!atomic_load(&sg_staged) && atomic_load(&sg_outputStarted) && !SGPlayerSpeedAllowed()) return SGSingStateFailed;
    if (!sg_outputReachable || (atomic_load(&sg_staged) && atomic_load(&sg_formatRefused) && !atomic_load(&sg_formatTaken))) return SGSingStateFailed;
    SGSingEngineStats stats = SGSingEngineReadStats(engine);
    if (!atomic_load(&sg_staged) || stats.lead < 0.05) return SGSingStateWaiting;
    if (stats.mixing) return SGSingStateSinging;
    // The lead is full and the vocals are still not in: the model is slower than the song.
    if (stats.windows && (stats.averageMS > kSGSingEngineHop * 1000.0 / kSGSingRate || stats.lead >= stats.targetLead - 0.25)) return SGSingStateBehind;
    return SGSingStateBuffering;
}

SGSingState SGSingCurrentState(void) {
    SGSingState state = stateNow();
    return SGSingOn() ? state : MIN(state, SGSingStateOff);
}

SGSingState SGStageCurrentState(void) {
    SGSingState state = stateNow();
    return SGStageOn() ? state : MIN(state, SGSingStateOff);
}

BOOL SGStageSounds(void) {
    SPTPlayerState *player = SGPlayerState();
    return player.isPlaying && !player.isPaused && SGStageCurrentState() == SGSingStateSinging;
}

// English but for the two with a number in them: whoever shows it asks SGL for it, the log reads it as it is, and
// harness/sing/sim compares it.
static NSString *textOf(SGSingState state) {
    switch (state) {
        case SGSingStateUnavailable: return SGL(@"Unavailable");
        case SGSingStateNoModel: return SGL(@"Needs its voice model");
        case SGSingStateDownloading:
            if (SGSingModelChecking()) return SGL(@"Checking the download");
            if (SGSingModelWaitingForNetwork()) return SGSingModelOverCellular() ? SGL(@"Waiting for the network") : SGL(@"Waiting for Wi-Fi");
            return [NSString stringWithFormat:SGL(@"Downloading %.0f%%"), SGSingModelProgress() * 100];
        case SGSingStateOff: return SGSingLoaderPreparingSeconds() >= 0 ? SGL(@"Off · preparing for the Neural Engine") : SGL(@"Off");
        case SGSingStatePreparing: {
            NSTimeInterval seconds = SGSingLoaderSeconds();
            if (SGSingLoaderFastState() == SGSingFastLoading) return SGL(@"Preparing for the Neural Engine");
            return seconds >= 1 ? [NSString stringWithFormat:SGL(@"Loading the voice model, %.0f s"), seconds] : SGL(@"Loading the voice model");
        }
        case SGSingStateWaiting: return !sg_resting ? SGL(@"Ready") : SGSingOn() ? SGL(@"As sung") : SGL(@"As recorded");
        case SGSingStateBuffering: return SGL(@"Listening ahead");
        case SGSingStateSinging: {
            SGSingSeparator *separator = SGSingLoaderSeparator();
            return separator && [separator stats].fast ? SGL(@"On, Neural Engine") : SGL(@"On, CPU");
        }
        // The Neural Engine copy on its way: the budget is held (holdBudget), so this is not yet Too slow.
        case SGSingStateBehind:
            return SGSingLoaderFastState() == SGSingFastLoading ? SGL(@"Preparing for the Neural Engine") : SGL(@"Too slow");
        case SGSingStateHot: return SGL(@"Held, too hot");
        case SGSingStateFailed:
            if (!sg_stopped && sg_refused) return sg_refused == kOverAirPlay ? SGL(@"Off over AirPlay") : sg_refused == kElsewhere ? SGL(@"Not on this iPhone") : SGL(@"Songs only");
            return sg_stopped ? SGL(@"Stopped") : SGL(@"Failed");
    }
    return @"";
}

// Where the model runs now, for the details of a working Sing.
static NSString *runsOnNote(void) {
    if (SGSingModelUpdateAvailable()) {
        return [NSString stringWithFormat:SGL(@"Karaoke runs on the CPU with the voice model it had before. Its update (%@, on the Voice model row) runs "
                                          @"on the Neural Engine, faster and cooler."), SGSingModelSizeText()];
    }
    if (runsOn() == 1) return SGL(@"Karaoke runs on the CPU alone, as Runs on says.");
    if (!hasNeuralEngine()) return SGL(@"This iPhone has no Neural Engine Karaoke can use, so it runs on the CPU.");
    if (preparingNeural()) {
        if (runsOn() == 2) return [NSString stringWithFormat:SGL(@"Preparing the Neural Engine, once after each install (%.0f s so far). The song plays as it is until then."), SGSingLoaderFastSeconds()];
        return [NSString stringWithFormat:SGL(@"Preparing for the Neural Engine, first time only (%.0f s so far). Karaoke runs on the CPU until then."),
                SGSingLoaderFastSeconds()];
    }
    switch (SGSingLoaderFastState()) {
        case SGSingFastNone: return SGL(@"Karaoke runs on the CPU; the Neural Engine copy loads once Spotify is open.");
        case SGSingFastLoading: return SGL(@"Karaoke runs on the CPU while the Neural Engine copy loads.");
        case SGSingFastReady: return SGL(@"Karaoke runs on the Neural Engine.");
        case SGSingFastSkipped: return SGL(@"Too little memory is left for the Neural Engine copy, so Karaoke runs on the CPU alone.");
        case SGSingFastFailed: return SGL(@"The Neural Engine could not load the voice model, so Karaoke runs on the CPU alone.");
        case SGSingFastTimedOut: return [NSString stringWithFormat:SGL(@"The Neural Engine did not load the voice model in %.0f minutes, so Karaoke runs on the CPU alone."),
                                         SGSingLoaderNeuralDeadline / 60];
    }
    return nil;
}

NSString *SGSingStatusText(void) {
    return textOf(SGSingCurrentState());
}

NSString *SGSingShortStatusText(void) {
    return SGSingCurrentState() == SGSingStateSinging ? SGL(@"On") : SGSingStatusText();
}

NSString *SGStageStatusText(void) {
    return textOf(SGStageCurrentState());
}

static NSString *detailOf(SGSingState state) {
    switch (state) {
        case SGSingStateUnavailable:
        case SGSingStateNoModel:
            return SGSingMissing();
        case SGSingStateDownloading:
            if (SGSingModelWaitingForNetwork()) {
                if (!SGSingModelOverCellular()) {
                    return [NSString stringWithFormat:SGL(@"The voice model's download waits for Wi-Fi, as %@ is a lot of a cellular plan, and carries on from %.0f%% once "
                                                      @"the iPhone is on Wi-Fi. The Voice model row on the Karaoke page can let it use cellular."),
                            SGSingModelSizeText(), SGSingModelProgress() * 100];
                }
                return [NSString stringWithFormat:SGL(@"The iPhone is offline. The voice model's download carries on from %.0f%% of %@ once it is online again."),
                        SGSingModelProgress() * 100, SGSingModelSizeText()];
            }
            return [NSString stringWithFormat:SGL(@"The voice model is coming in, %.0f%% of %@. Karaoke starts once it is checked."), SGSingModelProgress() * 100, SGSingModelSizeText()];
        case SGSingStateOff: {
            NSTimeInterval seconds = SGSingLoaderPreparingSeconds();
            if (seconds < 0) return nil;
            return [NSString stringWithFormat:SGL(@"After an update, the iPhone prepares the voice model for the Neural Engine once, which takes about a minute. "
                                              @"Vitrine does it now, in the background, so Karaoke starts at full speed when it is switched on (%.0f s so far)."), seconds];
        }
        case SGSingStateWaiting:
            if (sg_resting) {
                return SGL(@"Nothing changes the song, so it plays as it is and the voice model rests. Karaoke starts again "
                       @"when a level or something on the stage moves, or the Karaoke page opens.");
            }
            return [NSString stringWithFormat:SGL(@"The voice model is ready, and Karaoke starts once Spotify plays a song. %@"), runsOnNote()];
        case SGSingStatePreparing:
            if (SGSingLoaderCurrentState() == SGSingLoaderIdle) return SGL(@"The voice model loads once Spotify is open.");
            if (runsOn() == 2 && neuralWanted()) return runsOnNote();
            return [NSString stringWithFormat:SGL(@"Core ML prepares the voice model for this iPhone's CPU, %.0f s so far, then Karaoke starts. The first time, that can take a minute."),
                    SGSingLoaderSeconds()];
        case SGSingStateBuffering:
            return SGL(@"Karaoke listens a few seconds ahead of what plays, so the vocals are separated before you hear them. Until then the song plays as it is.");
        case SGSingStateSinging:
            return runsOnNote();
        case SGSingStateBehind: {
            SGSingEngine *engine = atomic_load(&sg_engine);
            double ms = engine ? SGSingEngineReadStats(engine).averageMS : 0;
            return [NSString stringWithFormat:SGL(@"The voice model takes %.1f s for every 1.75 s of song on this iPhone, so the song plays as it is until it catches up. %@"),
                    ms / 1000, runsOnNote()];
        }
        case SGSingStateHot:
            return SGL(@"The iPhone is hot, so Karaoke has let go of the voice model and the song plays as it is. Karaoke loads it again once the iPhone cools. "
                   @"Ignore heat warnings keeps Karaoke going.");
        case SGSingStateFailed: {
            SGSingEngine *engine = atomic_load(&sg_engine);
            if (sg_stopped ?: sg_refused) return sg_stopped ?: SGL(sg_refused);
            NSString *error = SGSingLoaderError() ?: (engine ? SGSingEngineError(engine) : sg_setupError);
            if (SGSingLoaderError()) return [error stringByAppendingString:@" Switch Karaoke off and on again to try again."];
            if (error) return error;
            if (!sg_outputReachable) return SGL(@"Spotify's output could not be reached.");
            if (!atomic_load(&sg_staged) && !SGPlayerSpeedAllowed()) return SGL(@"Spotify's output could not be taken over, so Karaoke cannot reach its sound.");
            // Only rate and channels can be what Sing refuses: the stage runs only where Speed and pitch took the output
            // over, which it does only for float with a buffer per channel.
            double rate = atomic_load(&sg_refusedRate);
            unsigned channels = atomic_load(&sg_refusedChannels);
            if (rate > 0 && channels > 0) {
                return [NSString stringWithFormat:SGL(@"Spotify's output is %g kHz, %u %@, not 44.1 or 48 kHz stereo, which the voice model needs, so the song plays as it is."),
                        rate / 1000, channels, channels == 1 ? SGL(@"channel") : SGL(@"channels")];
            }
            return SGL(@"Spotify's output is not 44.1 or 48 kHz stereo, which the voice model needs, so the song plays as it is.");
        }
        default:
            return nil;
    }
}

NSString *SGSingStatusDetail(void) {
    return detailOf(SGSingCurrentState());
}

NSString *SGStageStatusDetail(void) {
    // The same engine and the same reasons, told under the name the user switched on.
    return [detailOf(SGStageCurrentState()) stringByReplacingOccurrencesOfString:SGL(@"Karaoke") withString:SGL(@"Stage")];
}

NSString *SGSingSummary(void) {
    switch (SGSingCurrentState()) {
        case SGSingStateUnavailable: return @"Unavailable";
        case SGSingStateNoModel: return @"Off";
        case SGSingStateDownloading: return [NSString stringWithFormat:@"%.0f%%", SGSingModelProgress() * 100];
        case SGSingStateOff: return @"Off";
        default: return @"On";
    }
}

#pragma mark - watching while the mic is on

static NSTimer *sg_watch;
static SGSingState sg_shown = -1;
static NSString *sg_shownText;
static NSString *sg_lastTrack;
static double sg_lastRaw = -1, sg_lastDuration;
static _Atomic CFAbsoluteTime sg_lastFlush;   // Sing.x's own flushes: each comes with a report of Spotify's
static __thread BOOL sg_rawPosition;   // the hook below hands Spotify's own value back

static double rawPosition(SPTPlayerState *state) {
    BOOL was = sg_rawPosition;
    sg_rawPosition = YES;
    double position = state.position;
    sg_rawPosition = was;
    return position;
}

double SGSingSourcePosition(SPTPlayerState *state) { return rawPosition(state); }

double SGSingHeldLead(void) {
    return SGSingEngineLead(atomic_load_explicit(&sg_engine, memory_order_acquire));
}

// Spotify's clock runs on lines: a position at a moment, run on at the playback speed (paused, it holds). A seek, a
// track, a pause or a resume starts a new line; a state that is the same line stamped again later is not a new
// report of what the decoder handed over, so its lead is the one at the line's first state seen, not at its own
// timestamp. Two states are one line when they put the clock within kSameLine of each other at the same speed.
typedef struct {
    double origin;           // the position at the reference date, running; the held position, paused
    double speed;
    bool paused;
    CFAbsoluteTime firstAt;  // when the line began, by the first state of it seen
} ClockLine;
enum { kLines = 8 };
static const double kSameLine = 0.25;
static ClockLine sg_lines[kLines];
static unsigned sg_lineCount;
static os_unfair_lock sg_linesLock = OS_UNFAIR_LOCK_INIT;

static double rawAsOf(SPTPlayerState *state) {
    BOOL was = sg_rawPosition;
    sg_rawPosition = YES;
    double position = state.positionAsOfTimestamp;
    sg_rawPosition = was;
    return position;
}

// When the line `state` is on began, for the lead held then: the stamp of the first state of it seen. The stamp is this
// iPhone's clock, as -position runs on from it by timeIntervalSinceNow.
// ponytail: a line first seen through a state stamped after it began reads the lead of that later moment; Spotify's
// own UI, the lyrics and tick read the player at least twice a second, so that is a fill's half second at most.
static CFAbsoluteTime lineStart(SPTPlayerState *state, CFAbsoluteTime at, double asOf) {
    double speed = speedOf(state);
    bool paused = state.isPaused;
    double origin = paused ? asOf : asOf - at * speed;
    CFAbsoluteTime first = at;
    os_unfair_lock_lock(&sg_linesLock);
    bool found = false;
    for (unsigned k = 0; k < MIN(sg_lineCount, (unsigned)kLines) && !found; k++) {
        ClockLine *line = &sg_lines[(sg_lineCount - 1 - k) % kLines];
        // A state stamped after a seek, a skip or a pause's seek back is that report, a new line even where it runs on
        // from the last (a seek back to what was heard).
        CFAbsoluteTime flushed = atomic_load_explicit(&sg_lastFlush, memory_order_relaxed);
        bool reported = line->firstAt < flushed && flushed <= at;
        if (!reported && line->paused == paused && fabs(line->speed - speed) < 1e-3 && fabs(line->origin - origin) < kSameLine * (paused ? 1 : speed)) {
            first = line->firstAt;
            found = true;
        }
    }
    if (!found) sg_lines[sg_lineCount++ % kLines] = (ClockLine){origin, speed, paused, at};
    os_unfair_lock_unlock(&sg_linesLock);
    return first;
}

double SGSingLeadOf(SPTPlayerState *state) {
    SGSingEngine *engine = atomic_load_explicit(&sg_engine, memory_order_acquire);
    if (!engine || !state) return 0;
    NSDate *at = [state respondsToSelector:@selector(timestamp)] ? state.timestamp : nil;
    double asOf = rawAsOf(state);
    if (![at isKindOfClass:NSDate.class] || asOf < 0) return SGSingEngineLead(engine);
    return SGSingEngineLeadAt(engine, lineStart(state, at.timeIntervalSinceReferenceDate, asOf));
}

// The last absolute seek's target and the frames pulled when it was asked: from then to the next track, what is heard
// is the target run on by the frames played since, whatever Spotify's clock does. For the log only.
static double sg_seekTarget = -1;
static uint64_t sg_seekWritten;

static void seekAnchor(double target) {
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (!engine) return;
    sg_seekTarget = target;
    sg_seekWritten = SGSingEngineReadStats(engine).written;
}

// Every 5 s while a lead is held or was: Spotify's clock against what the engine pulled and played, for the state
// Shared/Player reports and the one the lyrics read, so a phone's log says which clock Spotify keeps.
static void logClock(SGSingEngine *engine) {
    static CFAbsoluteTime last;
    static SGSingEngineStats before;
    static double rawBefore = -1;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!engine || now - last < 5) return;
    SGSingEngineStats stats = SGSingEngineReadStats(engine);
    double rate = SGSingEngineRate(engine);
    if (stats.lead <= 0 && stats.dropped == before.dropped && last) {
        last = now;
        return;
    }
    NSMutableString *line = [NSMutableString stringWithFormat:@"sing: clock: lead %.2f s held, %.2f s dropped", stats.lead, stats.dropped];
    double elapsed = last ? now - last : 0;
    if (elapsed > 0) {
        [line appendFormat:@"; over %.1f s Spotify's mixer gave %.2f s, %.2f s played", elapsed, (double)(stats.written - before.written) / rate,
                           (double)(stats.played - before.played) / rate];
    }
    SPTPlayerState *reported = SGPlayerState();
    id player = SGKaraokePlayer();
    SPTPlayerState *read = [player respondsToSelector:@selector(state)] ? [(id<SPTPlayer>)player state] : nil;
    NSArray *states = read && read != reported ? @[reported ?: (id)NSNull.null, read] : @[reported ?: (id)NSNull.null];
    for (NSUInteger i = 0; i < states.count; i++) {
        SPTPlayerState *state = states[i];
        if (![state isKindOfClass:objc_getClass("SPTPlayerState")]) continue;
        double raw = rawPosition(state), correction = SGSingLeadOf(state);
        NSDate *at = [state respondsToSelector:@selector(timestamp)] ? state.timestamp : nil;
        [line appendFormat:@"; %@ state: Spotify's position %.2f s (as of %.2f s, stamped %.2f s ago%@), %.2f s taken off", i ? @"the lyrics'" : @"the reported",
                           raw, rawAsOf(state), at ? now - at.timeIntervalSinceReferenceDate : -1, state.isPaused ? @", paused" : @"", correction];
        if (i == 0 && rawBefore >= 0 && elapsed > 0) [line appendFormat:@", moved %.2f s", raw - rawBefore];
        if (i == 0) rawBefore = raw;
        if (i == 0 && sg_seekTarget >= 0) {
            double heard = sg_seekTarget + ((double)stats.played - (double)sg_seekWritten) / rate;
            [line appendFormat:@", heard by the last seek %.2f s (Spotify's position less that: %.2f s)", heard, raw - heard];
        }
    }
    SGLog(@"%@", line);
    last = now;
    before = stats;
}

// Reading ahead stopped where Spotify's mixer had no sound yet (SGSingEngineRender): the first few times a launch, then
// how often a minute.
static void logAheadStops(SGSingEngine *engine) {
    static const int kTold = 3;
    static int told;
    static unsigned long long seen, atMinute;
    static CFAbsoluteTime minute;
    if (!engine) return;
    unsigned long long stops = SGSingEngineReadStats(engine).aheadStops;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (stops > seen && told < kTold) {
        told++;
        SGLog(@"sing: read ahead: Spotify's mixer marked the sound past what plays silent (not decoded yet), so it is not "
              @"taken into the lead and reading ahead stops until the next buffer (%llu so far, %.2f s held)", stops, SGSingEngineLead(engine));
    }
    seen = stops;
    if (!minute) {
        minute = now;
        atMinute = stops;
    } else if (now - minute >= 60) {
        if (stops > atMinute) SGLog(@"sing: read ahead: stopped %llu times in the last minute where Spotify had not decoded the sound yet", stops - atMinute);
        minute = now;
        atMinute = stops;
    }
}


// What was separated and kept for a seek back (SGSingMemory.h): all of it, or only what is not the song's that plays.
static void forget(NSString *why, BOOL all) {
    SGSingEngine *engine = atomic_load(&sg_engine);
    size_t bytes = engine ? SGSingEngineForget(engine, all) : 0;
    if (bytes) SGLog(@"sing: %@, %.0f MB of separated sound let go", why, bytes / 1048576.0);
}

static void flush(NSString *why) {
    SGSingEngine *engine = atomic_load(&sg_engine);
    double lead = SGSingHeldLead();
    // With nothing held it still tells the engine to wait for the new sound's vocals (SGSingEngineSetHold).
    if (!engine || (lead <= 0 && !SGSingEngineHolds(engine))) return;
    sg_lastFlush = CFAbsoluteTimeGetCurrent();
    SGSingEngineFlush(engine);
    SGLog(@"sing: %@, the %.1f s held ahead are dropped", why, lead);
}

// The lead let go with nothing heard lost: Spotify is seeked back to what was heard, so it resumes in step.
static void dropLead(NSString *why, SPTPlayerState *state) {
    if (!state || SGSingHeldLead() <= 0.05) return;
    // Hooked: what is heard, held while paused and run on while playing.
    double heard = state.isPaused ? state.positionAsOfTimestamp : state.position;
    if (heard < 0) return;
    flush([NSString stringWithFormat:@"%@, Spotify seeked back to %.2f s", why, heard]);
    SGKaraokeSeek((NSInteger)llround(heard * 1000));
}

// A seek or a skip Spotify was asked for and has not carried out yet: until then its mixer hands over what came before
// it, which read ahead would play after the jump, so nothing is read ahead (a cap of 0) until Spotify reports the new
// track or the target (a seek's, 0 for a skip's), or kLandWithin passes. Hooks set it from any thread, tick and the
// track watcher clear it on main.
static const NSTimeInterval kLandWithin = 5;
static const double kLandedNear = 0.3;
// The two below with sg_commandAt are one record: Spotify may ask for a seek or a skip on any thread, the main one looks for
// where it lands.
static os_unfair_lock sg_commandLock = OS_UNFAIR_LOCK_INIT;
static double sg_commandTarget;               // -1 where it is not known (a relative seek)
static NSString *sg_commandTrack;
// On the queue's last track the lead is let play out a second before Spotify's decoder reaches the end, where Spotify
// may stop its output with the lead still held.
static const double kEndMargin = 1;

// The track after this one, the same one on repeat; nil at the end of the queue.
static NSString *nextTrack(SPTPlayerState *state) {
    if (state.options.repeatingTrack) return SGURIString(state.track.URI);
    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    id next = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    return [next isKindOfClass:objc_getClass("SPTPlayerTrack")] ? SGURIString([(SPTPlayerTrack *)next URI]) : nil;
}

static void commanded(NSString *why, double target) {
    NSString *track = SGURIString(SGPlayerState().track.URI);
    os_unfair_lock_lock(&sg_commandLock);
    sg_commandTarget = target;
    sg_commandTrack = track;
    atomic_store(&sg_commandAt, CFAbsoluteTimeGetCurrent());
    os_unfair_lock_unlock(&sg_commandLock);
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (engine) SGSingEngineSetLeadCap(engine, 0);
    // The stem mode drops half a minute here: until Spotify is there, its mixer's sound is from that far on, and not to be heard.
    if (engine && SGSingMashupNow() != SGSingMashupOff) SGSingEngineSetHold(engine, true);
    // Last: flushed before the cap, the worker could read ahead again what comes before the jump.
    flush(why);
}

static void updateCap(void) {
    SGSingEngine *engine = atomic_load(&sg_engine);
    SPTPlayerState *state = SGPlayerState();
    if (!engine) return;
    static BOOL wasLast;
    BOOL last = state.duration > 0 && !nextTrack(state) && !state.options.repeatingContext;
    if (last != wasLast) {
        wasLast = last;
        SGLog(@"sing: %@", last ? @"the queue's last track: the lead is let play out a second before its end" : @"a track follows: the lead is read ahead to the end");
    }
    double cap = atomic_load(&sg_commandAt) ? 0 : last ? fmax(0, state.duration - rawPosition(state) - kEndMargin) : INFINITY;
    SGSingEngineSetLeadCap(engine, cap);
}

// The seek or skip on its way landed, or is given up on: the lead is read ahead again.
static void checkLanding(SPTPlayerState *state) {
    if (!atomic_load(&sg_commandAt)) return;
    os_unfair_lock_lock(&sg_commandLock);
    CFAbsoluteTime asked = atomic_load(&sg_commandAt);
    double target = sg_commandTarget;
    NSString *from = sg_commandTrack;
    os_unfair_lock_unlock(&sg_commandLock);
    NSString *track = SGURIString(state.track.URI);
    NSDate *stamp = [state respondsToSelector:@selector(timestamp)] ? state.timestamp : nil;
    double at = state ? rawAsOf(state) : -1;
    BOOL after = [stamp isKindOfClass:NSDate.class] && stamp.timeIntervalSinceReferenceDate >= asked;
    // The report from before the command can be near the target too: the start of a song asked for again at its start.
    BOOL there = after && (target < 0 || fabs(at - target) < kLandedNear);
    BOOL landed = state && (there || (target >= 0 && track && from && ![track isEqualToString:from]));
    double waited = CFAbsoluteTimeGetCurrent() - asked;
    if (!landed && waited < kLandWithin) return;
    // Another asked for meanwhile is still on its way.
    if (!atomic_compare_exchange_strong(&sg_commandAt, &asked, 0)) return;
    // What of the new sound Spotify has handed over since, by its own clock: what plays starts from there, not after it.
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (engine) SGSingEngineLanded(engine, landed && target >= 0 ? rawPosition(state) - target : 0);
    applyHold(engine);
    SGLog(@"sing: %@ %.2f s after it was asked, the lead is read ahead again", landed ? [NSString stringWithFormat:@"Spotify landed at %.2f s", at]
          : [NSString stringWithFormat:@"no landing reported (Spotify at %.2f s, %@)", at, target < 0 ? @"a relative seek" : [NSString stringWithFormat:@"asked for %.2f s", target]], waited);
    updateCap();
}

// A call, Siri or another app's audio began or ended. iOS does not always say it ended: sound rendered with Spotify
// playing, a second on, says it (tick).
static void interrupted(BOOL began, NSString *why) {
    if (began) sg_interruptedAt = CFAbsoluteTimeGetCurrent();
    SGLog(@"sing: an interruption (a call, Siri, another app's audio) %@%@", why, began == sg_interrupted ? @""
          : began ? [NSString stringWithFormat:@": the worker is held, the model and the %.2f s held ahead kept", SGSingHeldLead()] : @": Karaoke separates again");
    if (began == sg_interrupted) return;
    sg_interrupted = began;
    apply();
    announce();
}

// The headphones Spotify played on are gone, and iOS has it pause: the lead is let go there with nothing heard lost, so
// the song resumes in step on the new route whatever Spotify does with its output meanwhile. A route that plays on
// keeps it, where a seek would be heard; iOS's spatial audio and AirPlay are read again for any.
static void routeChanged(AVAudioSessionRouteChangeReason reason) {
    if (!atomic_load(&sg_engine)) return;
    NSArray *outputs = [AVAudioSession.sharedInstance.currentRoute.outputs valueForKey:@"portType"];
    SGLog(@"sing: the route changed (reason %lu), now %@", (unsigned long)reason, [outputs componentsJoinedByString:@", "]);
    if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) dropLead(@"the headphones it played on are gone", SGPlayerState());
}

// Announces a state, its words or the stage falling silent, once each.
static SGSingState tell(void) {
    static BOOL sounded;
    SGSingState state = stateNow();
    NSString *text = textOf(state);
    BOOL sounds = SGStageSounds();
    if (state != sg_shown || ![text isEqualToString:sg_shownText] || sounds != sounded) {
        sg_shown = state;
        sg_shownText = text;
        sounded = sounds;
        announce();
    }
    return state;
}

static void tellStems(void);
static _Atomic NSInteger sg_leaving = SGSingLeaveNow;   // what the skip on its way was asked for as
static NSString *sg_picked;   // SGSingMashupPick

static void tick(void) {
    readHead();
    // The Sing page gone a second ago: Sing may rest.
    updateRest();
    updatePart();
    SGSingState state = tell();
    SPTPlayerState *player = SGPlayerState();
    if (player) {
        sg_lastRaw = rawPosition(player);
        sg_lastDuration = player.duration;
        // Seen soon after it is reported, its lead is kept for as long as it stands (SGSingEngineLeadAt).
        SGSingLeadOf(player);
    }
    checkLanding(player);
    updateCap();
    tellStems();
    // Spotify plays and its music output has not rendered for 3 s, outside an interruption: it plays on another device.
    // Its output reached but not taken over is a failure of its own (SGSingCurrentState).
    static CFAbsoluteTime silentSince;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL rendered = atomic_exchange(&sg_rendered, false), playing = player.isPlaying && !player.isPaused && !player.isLoading;
    if (rendered || !playing || sg_interrupted) silentSince = 0;
    else if (!silentSince) silentSince = now;
    BOOL elsewhere = silentSince && now - silentSince >= kNoOutputFor && !(atomic_load(&sg_outputStarted) && !SGPlayerSpeedAllowed());
    if (elsewhere != sg_elsewhere) {
        sg_elsewhere = elsewhere;
        if (SGSingRuns() && readRefusal()) {
            apply();
            announce();
        }
    }
    if (sg_interrupted && rendered && playing && now - sg_interruptedAt > 1) interrupted(NO, @"is over: Spotify plays again");
    SGSingEngine *engine = atomic_load(&sg_engine);
    logClock(engine);
    logAheadStops(engine);
    if (state == SGSingStateSinging) sg_sangThisTrack = YES;
    // A Neural Engine copy that failed a window (Core ML's error) goes. One that is only slow stays: falling behind is the
    // budget's, as on any copy.
    if ([SGSingLoaderSeparator() stats].fastFailed || SGSingLoaderPartsLost()) SGSingLoaderFastFailed();
    if (SGSingRuns() && !sg_resting && !sg_stopped) SGSingLoaderTick();
    if (engine && SGSingRuns() && !sg_stopped && SGSingEngineGaveUp(engine) && partsURL() && SGSingLoaderPartsState() != SGSingLoaderIdle) {
        // Two models a window were too much: the second goes before Karaoke stops.
        SGSingEngineSetOn(engine, false);   // off and on: a fresh budget
        partsOut(@"the vocals fell short for 8 s with two models");
    }
    if (engine && SGSingRuns() && !sg_stopped && SGSingEngineGaveUp(engine)) {
        BOOL forGood = ++sg_giveUps >= kGiveUpsKept;
        sg_stopKind = forGood ? SGSingStopForGood : SGSingStopBehind;
        sg_stopped = forGood ? [NSString stringWithFormat:SGL(@"Karaoke could not keep up on this iPhone %d times in a row, so it stopped and songs play as they are. "
                                                          @"Switch Karaoke off and on, or choose another Runs on, to try again."), sg_giveUps]
                             : SGL(@"Karaoke could not keep up with this song on this iPhone, so it plays as it is. Karaoke tries again with the next song.");
        SGLog(@"sing: stopped, the vocals fell short for 8 s, %d in a row%@; %@", sg_giveUps, forGood ? @", so until switched off and on" : @"",
              textOf(stateNow()));
        apply();
    }
    // Now and then while on, what the model costs on this iPhone.
    static CFAbsoluteTime summarized;
    if (engine && SGSingRuns() && CFAbsoluteTimeGetCurrent() - summarized >= 30) {
        summarized = CFAbsoluteTimeGetCurrent();
        SGSingEngineStats stats = SGSingEngineReadStats(engine);
        SGSingSeparator *separator = SGSingLoaderSeparator();
        SGSingSeparatorStats copies = separator ? [separator stats] : (SGSingSeparatorStats){0};
        NSString *fastPart = !neuralWanted() && SGSingLoaderFastState() == SGSingFastNone ? @"no Neural Engine copy"
            : [NSString stringWithFormat:@"Neural Engine copy %@, %llu at %.0f ms",
               @[@"not started", @"loading", @"ready", @"skipped", @"failed", @"timed out"][(NSUInteger)SGSingLoaderFastState()], copies.windows[1], copies.averageMS[1]];
        NSString *last = copies.windows[0] + copies.windows[1] == 0 ? @"none run yet" : copies.fast ? @"the last on the Neural Engine" : @"the last on the CPU";
        SGLog(@"sing: %@, %llu windows at %.0f ms each and %llu passed in breaks, %.1f s from memory (1750 ms keeps up; CPU copy %llu at %.0f ms, %@, %llu redone on the CPU, %@), "
              @"lead %.2f s of %.2f s (the clock's %.2f s), %.2f s separated ahead, %llu frames dry, %.1f s dropped, %.1f s of 8 s short%@, %llu failures, Spotify %@, "
              @"thermal state %s, %@, Runs on %@%@",
              textOf(state), stats.windows, stats.averageMS, stats.rested, stats.recalled, copies.windows[0], copies.averageMS[0], fastPart,
              copies.fallbacks, last, stats.lead, stats.targetLead, player ? SGSingLeadOf(player) : 0, stats.ready,
              stats.dryFrames, stats.dropped, stats.budgetSpent, stats.budgetHeld ? @" (held while the Neural Engine copy loads)" : @"", stats.failures, sg_active ? @"active" : @"not active", SGSingThermalName(),
              SGSingMemoryText(), [runsOnName() stringByAppendingString:partsURL() ? @", with the drums and the bass" : @""],
              sg_headListening ? @", the stage follows the head" : @"");
    }
    // Off, with the lead let go: nothing left to watch.
    if (!SGSingRuns() && SGSingHeldLead() <= 0) {
        [sg_watch invalidate];
        sg_watch = nil;
    }
}

static void watch(void) {
    if (sg_watch) return;
    sg_watch = [NSTimer scheduledTimerWithTimeInterval:kWatchEvery repeats:YES block:^(NSTimer *timer) { tick(); }];
    sg_watch.tolerance = kWatchEvery / 10;
    tick();
}

@interface SGSingTrackWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGSingTrackWatcher
// A new track well before the last one's end was played, not reached: the lead is the old track's.
- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (SGSingRuns() && readRefusal()) {
        apply();
        announce();
    }
    updateHead();
    checkLanding(state);
    updatePart();
    if (sg_watch) tell();
    // Paused while not separating: the lead is dropped with nothing heard lost. Not through an interruption, which
    // holds the worker and keeps the lead for when Spotify plays again.
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (state.isPaused && !sg_interrupted && !SGSingEngineSeparating(engine)) dropLead(@"paused while not separating", state);
    NSString *track = SGURIString(state.track.URI);
    BOOL another = track && sg_lastTrack && ![track isEqualToString:sg_lastTrack];
    if (another) sg_seekTarget = -1;
    // The queue's next track, up to a crossfade early, is reached: its lead is kept.
    static NSString *expected;
    double slack = kEndSlack + kWatchEvery + (another && [track isEqualToString:expected] ? kCrossfadeMost : 0);
    if (another && sg_lastRaw >= 0 && sg_lastDuration > 0 && sg_lastDuration - sg_lastRaw > slack && CFAbsoluteTimeGetCurrent() - sg_lastFlush > 1) {
        flush(@"another track was played");
        if (engine) SGSingEngineLanded(engine, rawPosition(state));
    }
    if (track) sg_lastTrack = track;
    expected = nextTrack(state);
    updateCap();
    if (another) {
        // A track Sing kept up with to its end clears the count of falls behind.
        if (!sg_stopped && sg_sangThisTrack) sg_giveUps = 0;
        sg_sangThisTrack = NO;
        if (engine) {
            // Where Spotify's clock says the song began, in what its mixer has handed over.
            SGSingEnginePlace at = SGSingEngineWhere(engine);
            double since = fmax(0, rawPosition(state)) * SGSingEngineRate(engine);
            SGSingMashupSongBegan(at.written > since ? at.written - (uint64_t)since : 0, track);
            if ([track isEqualToString:sg_picked]) SGSingMashupPick(nil);
        }
        forget(@"another song plays", NO);
        // The stem mode is its four parts, so there they are tried again with each song.
        if (sg_partsOut && (sg_partsOuts < 2 || SGSingMashupNow() != SGSingMashupOff)) {
            sg_partsOut = NO;
            if (SGSingRuns()) apply();
        }
        retry(@"a new track", YES);
    }
}
@end

#pragma mark - the stem mode

NSString *SGSingMashupPicked(void) { return sg_picked; }

void SGSingMashupPick(NSString *uri) {
    if (uri == sg_picked || [uri isEqualToString:sg_picked]) return;
    sg_picked = [uri copy];
    [NSNotificationCenter.defaultCenter postNotificationName:SGSingMashupDidChangeNotification object:nil];
}

// The track to come with this URI, nil where it is no longer there.
static SPTPlayerTrack *comingTrack(NSString *uri) {
    SPTPlayerState *state = SGPlayerState();
    id future = uri && [state respondsToSelector:@selector(future)] ? state.future : nil;
    if (![future isKindOfClass:NSArray.class]) return nil;
    for (id track in (NSArray *)future) {
        if ([track isKindOfClass:objc_getClass("SPTPlayerTrack")] && [SGURIString([(SPTPlayerTrack *)track URI]) isEqualToString:uri]) return track;
    }
    return nil;
}

void SGKaraokeSeekTo(double seconds) {
    SGKaraokeSeek((NSInteger)llround(seconds * 1000));
}

void SGSingMashupGo(id track, SGSingLeave how) {
    if (how == SGSingLeaveAuto && SGPlayerState().options.repeatingTrack) return;
    SPTPlayerTrack *to = [track isKindOfClass:objc_getClass("SPTPlayerTrack")] ? track : comingTrack(sg_picked);
    if (!to && !nextTrack(SGPlayerState())) {
        SGLog(@"stems: the queue has no next song");
        return;
    }
    id player = SGKaraokePlayer();
    // The hook on Spotify's skip lets this song go on (SGSingMashupLeave).
    sg_leaving = how;
    if (to && [player respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) [(id<SPTPlayer>)player skipToNextTrackWithOptions:nil track:to];
    else if ([player respondsToSelector:@selector(skipToNextTrackWithOptions:)]) [(id<SPTPlayer>)player skipToNextTrackWithOptions:nil];
    else SGLog(@"stems: Spotify could not be asked for the next song");
    sg_leaving = SGSingLeaveNow;
}

void SGSingNameTrack(NSString *uri) {
    SPTPlayerTrack *track = comingTrack(uri);
    if (track) SGKaraokeRememberTrack(track, [uri componentsSeparatedByString:@":"].lastObject);
}

void SGSingMashupGoTo(NSString *uri, SGSingLeave how) {
    SGSingMashupGo(comingTrack(uri), how);
}

// At each tick: where the song is, for its mark and its bar.
static void tellStems(void) {
    if (SGSingMashupNow() == SGSingMashupOff) return;
    applyHold(atomic_load(&sg_engine));
    if (SGSingMashupPhase() == SGSingStemCrossing) return;
    SPTPlayerState *state = SGPlayerState();
    if (!state.isPlaying || state.isPaused || atomic_load(&sg_commandAt)) return;
    SGSingMashupClock(state.position, state.duration);
}

NSString *SGSingMashupNote(void) {
    if (SGSingMashupNow() == SGSingMashupOff) return nil;
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (sg_hot && !SGHidden(SGKeySingIgnoreHeat)) return SGL(@"The iPhone is too hot, so the stems wait until it cools down");
    if (sg_stopped || sg_refused || SGSingLoaderCurrentState() == SGSingLoaderFailed) return SGL(SGSingStatusText());
    SGSingEngineStats stats = engine ? SGSingEngineReadStats(engine) : (SGSingEngineStats){0};
    BOOL slow = SGSingLoaderFastState() == SGSingFastLoading && !(stats.windows > 2 && stats.averageMS < 1100);
    if (SGSingLoaderCurrentState() != SGSingLoaderReady || slow) return SGL(@"Preparing the stems, which takes a minute or two after each install");
    if (sg_partsOut || !partsURL() || (engine && SGSingEngineTellsParts(engine))) return nil;
    return SGL(@"Drums and bass are still being prepared");
}

NSString *SGSingMashupReport(void) {
    SGSingEngine *engine = atomic_load(&sg_engine);
    if (!engine || SGSingMashupNow() == SGSingMashupOff) return nil;
    SGSingEngineStats stats = SGSingEngineReadStats(engine);
    NSString *numbers = [NSString stringWithFormat:SGL(@"%.0f s ahead · next song %.0f%% · %.0f ms a window"), fmax(0, stats.ready), fmax(0, SGSingMashupOverNear(nextTrack(SGPlayerState()))) * 100, stats.averageMS];
    NSString *where = SGSingWhereText();
    return where ? [NSString stringWithFormat:@"%@\n%@", numbers, where] : numbers;
}

static void readHeat(void);

void SGSingMashupTurn(BOOL on) {
    // What Karaoke was before, put back as the mode goes, unless it was changed meanwhile.
    static BOOL lent;
    static float level;
    if (!on) {
        SGSingMashupStop();
        readHeat();
        SGSingGlideOn(atomic_load(&sg_engine), NO);
        sg_picked = nil;
        if (lent && SGSingOn() && SGSingLevel() == 1) {
            SGSetSingOn(NO);
            SGSetSingLevel(level);
        }
        lent = NO;
        apply();
        updateNeeds();
        return;
    }
    if (SGSingMissing() || SGSingMashupNow() != SGSingMashupOff) return;
    if (!SGSingOn()) {
        lent = YES;
        level = SGSingLevel();
        SGSetSingLevel(1);
        SGSetSingOn(YES);
    }
    dispatch_async(dispatch_get_main_queue(), ^{ readHeat(); });   // which has another limit there
    SGSingGlideOn(atomic_load(&sg_engine), YES);
    SGSingMashupStart(atomic_load(&sg_engine), SGURIString(SGPlayerState().track.URI));
    apply();
    updateNeeds();
}

#pragma mark - the heat

static void readHeat(void) {
    static NSProcessInfoThermalState last;
    NSProcessInfoThermalState thermal = NSProcessInfo.processInfo.thermalState;
    BOOL cooler = thermal < last;
    last = thermal;
    // A cooler iPhone runs the model faster.
    if (cooler) retry([NSString stringWithFormat:@"the iPhone is cooler (%s)", SGSingThermalName()], NO);
    if (cooler) prepareAhead();
    // The stem mode goes on at Serious, which charging alone brings: iOS slows the Neural Engine down by itself, and without the model
    // no song goes over into the next.
    BOOL hot = thermal >= (SGSingMashupNow() != SGSingMashupOff ? NSProcessInfoThermalStateCritical : NSProcessInfoThermalStateSerious);
    if (hot == sg_hot) return;
    sg_hot = hot;
    SGLog(@"sing: the iPhone is %@ (thermal state %s)%@", hot ? @"hot" : @"cool again", SGSingThermalName(),
          hot && SGHidden(SGKeySingIgnoreHeat) ? @", and heat warnings are ignored" : @", the engine held");
    apply();
    announce();
}

#pragma mark - Spotify's clock and commands

%hook SPTPlayerState
// For a paused state, which holds still there.
- (double)positionAsOfTimestamp {
    if (sg_rawPosition || !atomic_load_explicit(&sg_engine, memory_order_acquire)) return %orig;
    double position = %orig;
    if (position < 0) return position;
    double lead = SGSingLeadOf(self);
    return lead != 0 ? MAX(0, position - lead) : position;
}
// Run on, the lead is taken off after, not before: a track reached as the last one ends is reported with less of it
// handed over than the lead holds, and its clock stays at 0 until its first frame plays rather than running on from the
// title change.
- (double)position {
    // With no engine there is no lead to take off, and this runs many times a second.
    if (sg_rawPosition || !atomic_load_explicit(&sg_engine, memory_order_acquire)) return %orig;
    double position = rawPosition(self);
    if (position < 0) return position;
    double lead = SGSingLeadOf(self);
    return lead != 0 ? MAX(0, position - lead) : position;
}
%end

// The lock screen's elapsed time, when Spotify gives it its own count, which runs off what is heard by the state's
// lead. Which of the player's getters Spotify's now playing code reads is not known, so the time is moved only when it
// is nearer Spotify's own count than the heard one: one already taken through the hook above is left as it is.
%hook MPNowPlayingInfoCenter
- (void)setNowPlayingInfo:(NSDictionary *)info {
    SPTPlayerState *state = SGPlayerState();
    double lead = state ? SGSingLeadOf(state) : 0;
    NSNumber *elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime];
    if (fabs(lead) > 0.05 && [elapsed isKindOfClass:NSNumber.class]) {
        double raw = rawPosition(state), at = elapsed.doubleValue;
        if (raw >= 0 && fabs(at - raw) < fabs(at - (raw - lead))) {
            NSMutableDictionary *heard = [info mutableCopy];
            heard[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(MAX(0, at - lead));
            %orig(heard);
            return;
        }
    }
    %orig;
}
%end

%hook SPTEsperantoPlayer
// Each seek runs on into the last one with the creator's timestamp (seekTo: 0x1096db0c0 into seekTo:options:, that
// and seekTo:relative: into seekTo:relative:options:, that into the last, which sends the position times 1000 as
// milliseconds), so the anchor is taken there, for an absolute seek (relative 0).
- (id)seekTo:(double)position {
    flush(@"Spotify seeks");
    return %orig;
}
- (id)seekTo:(double)position relative:(long long)relative {
    flush(@"Spotify seeks");
    return %orig;
}
- (id)seekTo:(double)position options:(id)options {
    flush(@"Spotify seeks");
    return %orig;
}
- (id)seekTo:(double)position relative:(long long)relative options:(id)options {
    flush(@"Spotify seeks");
    return %orig;
}
- (id)seekTo:(double)position relative:(long long)relative options:(id)options creatorTimestampPositionMs:(double)creator {
    commanded(@"Spotify seeks", relative == 0 ? position : -1);
    if (relative == 0) seekAnchor(position);
    return %orig;
}
// Every skip of Spotify's ends up in one of these two; a skip back early in a track starts it again, at 0.
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    SGSingMashupLeave(sg_leaving);
    commanded(@"Spotify skips", 0);
    return %orig;
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    commanded(@"Spotify skips back", 0);
    return %orig;
}
- (id)stop {
    flush(@"Spotify stops");
    return %orig;
}
%end

%ctor {
    SGSingMixMoveToTwoParts();
    sg_outputReachable = SGPlayerWatchMusicOutput(musicOutputChanged);
    if (!sg_outputReachable) SGLog(@"sing: Spotify's output cannot be watched, Sing cannot read its format");
    SGPlayerSetStage(stage);
    SGPlayerSetLeadReaders(SGSingHeldLead, SGSingLeadOf);
    takeOverSpatialVoice();
    sg_frontSeconds = SGStageNumber(SGKeyStageFront);
    %init;
    SGRequireClasses(@[@"SPTPlayerState", @"SPTEsperantoPlayer"]);
    // Runs on is Automatic, CPU only or Neural Engine: GPU and Neural Engine and the like (3, 4) are Automatic now, as is every
    // value of the earlier key (GPU, GPU and Neural Engine, Neural Engine). The GPU's memory of a stuck load and the
    // one-model test's switch are gone with them.
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (runsOn() > 2) {
        SGLog(@"sing: Runs on was %ld, which is gone, so it is Automatic", (long)runsOn());
        [defaults removeObjectForKey:SGKeySingComputeUnits];
    }
    for (NSString *key in @[SGKeySingComputeUnitsBefore, @"spotifyglass.sing.gpuStuckOn", @"spotifyglass.sing.oneModel"]) [defaults removeObjectForKey:key];
    // The 489 MB model this one replaces, deleted off the main thread once this one is in (kept and run until then).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ SGSingRemoveOldModel(); });
    dispatch_async(dispatch_get_main_queue(), ^{
        static SGSingTrackWatcher *watcher;
        watcher = [SGSingTrackWatcher new];
        SGAddPlayerStateObserver(watcher);
        SGSingLoaderSetChanged(^{ loaderChanged(); });
        SGSingLoaderSetCompiled(^BOOL(NSURL *url) { return neuralReady(url); });
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        // Posted on whichever thread saw the change: handed to main without waiting.
        [center addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ readHeat(); });
        }];
        for (NSNotificationName name in @[AVAudioSessionRouteChangeNotification, AVAudioSessionSpatialPlaybackCapabilitiesChangedNotification]) {
            // Posted on the audio session's thread: handed to main without waiting, so it cannot deadlock against main.
            [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                NSNumber *reason = [note.name isEqualToString:AVAudioSessionRouteChangeNotification] ? note.userInfo[AVAudioSessionRouteChangeReasonKey] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (reason) routeChanged(reason.unsignedIntegerValue);
                    if (SGSingRuns() && readRefusal()) {
                        apply();
                        announce();
                    }
                    updateHead();
                });
            }];
        }
        // Posted on the audio session's thread too.
        [center addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            BOOL began = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeBegan;
            BOOL resume = [note.userInfo[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue] & AVAudioSessionInterruptionOptionShouldResume;
            dispatch_async(dispatch_get_main_queue(), ^{
                interrupted(began, began ? @"began" : resume ? @"ended, iOS says Spotify may resume" : @"ended, iOS says Spotify should not resume");
            });
        }];
        // A load starts only while Spotify is active, so never in a launch into the background.
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            sg_active = YES;
            SGSingLoaderSetForeground(YES);
            if (SGSingRuns()) apply();
            prepareAheadSoon();
        }];
        [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            sg_active = NO;
            SGSingLoaderSetForeground(NO);
        }];
        // Low on memory, the model goes at once, before iOS closes Spotify for it.
        [center addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            forget(@"iOS warned that memory is low", YES);
            if (SGHidden(SGKeySingIgnoreMemory)) {
                SGLog(@"sing: iOS warned that memory is low; the model is kept (Ignore memory warnings)");
                return;
            }
            // The stem mode's songs to come are let go of first: they are fetched again, and the four parts go on.
            static CFAbsoluteTime shed;
            if (CFAbsoluteTimeGetCurrent() - shed > 20 && SGSingMashupShed()) {
                shed = CFAbsoluteTimeGetCurrent();
                SGLog(@"sing: iOS warned that memory is low: the stem mode lets go of the songs after the next");
                return;
            }
            if (SGSingRuns() && partsURL() && SGSingLoaderPartsState() != SGSingLoaderIdle) {
                partsOut(@"iOS warned that memory is low");
                announce();
                return;
            }
            SGSingLoaderPurge(@"iOS warned that memory is low");
            SGSingLoaderStopPreparing();
            // Over a stop for falling behind, which would load the model again with the next track whatever the memory.
            if (!SGSingRuns() || (sg_stopped && sg_stopKind != SGSingStopBehind)) return;
            sg_stopKind = SGSingStopMemory;
            sg_stopped = SGL(@"Karaoke stopped to free memory, so the song plays as it is. It loads the voice model again with the next song if there is room, "
                         @"or switch Karaoke off and on.");
            apply();
            announce();
        }];
        [center addObserverForName:SGSingChangedNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            // The model chosen may be another, with or without the instruments apart: what the last one found is its own.
            static SGSingModelKind kind = -1;
            if (kind != SGSingChosenModel()) {
                if (kind != -1) {
                    SGSingMashupStop();   // its base is of the last one's parts
                    sg_partsOut = NO;
                    sg_partsOuts = 0;
                    // Between Best quality and it with Instruments the vocals are the same, and so is what is kept of them.
                    if (![vocalsURL() isEqual:SGSingLoaderURL()]) forget(@"another model was chosen", YES);
                }
                kind = SGSingChosenModel();
            }
            applyInstruments(atomic_load(&sg_engine));
            applyStage(atomic_load(&sg_engine));
            updateRest();
            if (SGSingModelCurrentState() != SGSingModelReady) {
                SGSingLoaderPurge(@"the voice model is gone from the iPhone");
            } else if (SGSingRuns() && sg_active && !sg_resting && !(sg_hot && !SGHidden(SGKeySingIgnoreHeat))
                       && (SGSingLoaderCurrentState() == SGSingLoaderIdle || ![SGSingLoaderURL() isEqual:vocalsURL()]
                           || (partsURL() != SGSingLoaderPartsURL() && ![partsURL() isEqual:SGSingLoaderPartsURL()]))) {
                // A download finishing with the mic already on loads the model, or the update in place of the old one
                // (whose files are gone; its copies in memory run until the new ones are in).
                apply();
            }
        }];
        sg_active = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
        SGSingLoaderSetForeground(sg_active);
        readHeat();
        readRefusal();
        if (SGSingRuns()) apply();
        prepareAheadSoon();
    });
}
