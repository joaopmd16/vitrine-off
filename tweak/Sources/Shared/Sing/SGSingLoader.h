// Sing's models in memory (Sing.h): loaded, warmed, kept a minute after the mic goes off, and dropped. There can be two: the
// one that finds the vocals, which comes first in everything, and, under Feature Beta, the one that finds the drums and the
// bass in what they leave. Switching the second on or off leaves the first alone.
//
// Each has up to two copies. Once Core ML has kept the Neural Engine's compiled form, that copy loads in under a second and is
// the only one. Before that (after every install, as an install moves the app's container) it compiles for about a minute, and
// a copy on the CPU alone works meanwhile. Too little memory for a copy is not an answer for good: it is asked again
// (SGSingLoaderTick).
//
// Core ML cannot cancel a load, and on an iPhone 15 Pro one has never come back. So each load runs on a queue of its
// own, has a deadline, and is abandoned when the deadline passes or the model is dropped: abandoned, it is left to
// finish or hang where it is, and whatever it brings back later is let go. A CPU copy past its deadline makes Sing
// Failed until the mic is switched off and on; a Neural Engine copy past its deadline leaves Sing on the CPU's.
//
// Threading: main thread, but for SGSingLoaderSeparator's separator, which the engine's worker runs.
#import <CoreML/CoreML.h>

@class SGSingSeparator;

typedef NS_ENUM(NSInteger, SGSingLoaderState) {
    SGSingLoaderIdle,      // nothing loaded or loading
    SGSingLoaderLoading,   // its first copy loading or warming
    SGSingLoaderReady,     // a copy warm: SGSingLoaderSeparator separates
    SGSingLoaderFailed,    // no copy loaded (SGSingLoaderError says why); stays so until a retry
};

// What became of the Neural Engine copy (the "fast" one).
typedef NS_ENUM(NSInteger, SGSingFastState) {
    SGSingFastNone,        // none asked for, or not yet started
    SGSingFastLoading,
    SGSingFastReady,
    SGSingFastSkipped,     // too little memory for it
    SGSingFastFailed,      // Core ML refused it, or its warm-up failed
    SGSingFastTimedOut,    // past its deadline
};

// Run on the main thread whenever the state, the separator or the Neural Engine copy changes.
void SGSingLoaderSetChanged(void (^changed)(void));
typedef NS_ENUM(NSInteger, SGSingRunsOn) {
    SGSingRunsOnAutomatic,   // both: the CPU until the Neural Engine's copy is in
    SGSingRunsOnCPU,
    SGSingRunsOnNeural,      // nothing is separated until it is in
};
// Whether Core ML has kept the Neural Engine's compiled form of a model, as far as is known.
void SGSingLoaderSetCompiled(BOOL (^compiled)(NSURL *url));
// Loads the model at `url`, for the vocals, or joins the load already running, and then the one at `parts`, for the drums and
// the bass (nil for none). Another `url` than the last drops the copies of that one (and a Failed) first, and leaves the other
// be. Does nothing for one that Failed. Call it only while Spotify is in the foreground.
void SGSingLoaderWant(NSURL *url, NSURL *parts, SGSingRunsOn runsOn);
// Gives up a copy that compiles ahead of the mic, unless the mic has taken it over.
void SGSingLoaderStopPreparing(void);
NSURL *SGSingLoaderPartsURL(void);
SGSingLoaderState SGSingLoaderPartsState(void);
SGSingFastState SGSingLoaderPartsFastState(void);
// Now and then while the mic is on: a copy there was no memory for is asked for again.
void SGSingLoaderTick(void);
// A Neural Engine copy failed a window (SGSingSeparatorStats): it goes, and the CPU's comes in.
void SGSingLoaderFastFailed(void);
// The drums' and the bass's Neural Engine copy failed a window: SGSingLoaderFastFailed is for that too.
BOOL SGSingLoaderPartsLost(void);
// The user asks again for what failed or was left out.
void SGSingLoaderRetry(void);
// Compiles the Neural Engine copy of `url` ahead of the mic, with nothing else loading and the memory for it,
// then lets it go: Core ML keeps the compiled form. A Neural Engine copy wanted meanwhile takes this load over. `done`
// runs on the main thread with whether it loaded, unless the copy wanted took it over. NO when it did not start.
BOOL SGSingLoaderPrepareNeural(NSURL *url, void (^done)(BOOL loaded));
// Seconds the compile ahead of the mic has run, -1 when none runs (or the mic's copy took it over).
NSTimeInterval SGSingLoaderPreparingSeconds(void);
// The model last wanted, nil before the first want.
NSURL *SGSingLoaderURL(void);
// The mic is off: the copies are kept for SGSingLoaderKeepSeconds, then dropped unless wanted again by then.
// Failed is cleared, so the next want is a fresh load whatever an abandoned one is still doing.
void SGSingLoaderRelease(void);
// Both copies dropped at once and any load abandoned, `why` logged when there was something to drop.
void SGSingLoaderPurge(NSString *why);
// Spotify became active or stopped being active: a load starts only while it is, the Neural Engine copy's when it
// becomes so.
void SGSingLoaderSetForeground(BOOL foreground);

SGSingLoaderState SGSingLoaderCurrentState(void);
// Whether the process has the memory left for a CPU copy (always, where the OS does not say).
BOOL SGSingLoaderHasRoom(void);
// Nil until Ready.
SGSingSeparator *SGSingLoaderSeparator(void);
NSString *SGSingLoaderError(void);
// Seconds since the CPU copy began loading, while Loading.
NSTimeInterval SGSingLoaderSeconds(void);
SGSingFastState SGSingLoaderFastState(void);
// Seconds since the Neural Engine copy began loading, while it loads.
NSTimeInterval SGSingLoaderFastSeconds(void);
// Loads started since launch, and loads not come back yet (abandoned ones with them), for the harness.
unsigned SGSingLoaderAttempts(void);
unsigned SGSingLoaderOutstanding(void);

// The deadlines (the Neural Engine copy's covers its first compile) and the minute kept, in seconds; changed only by the
// harness.
extern double SGSingLoaderCPUDeadline, SGSingLoaderNeuralDeadline, SGSingLoaderKeepSeconds;
