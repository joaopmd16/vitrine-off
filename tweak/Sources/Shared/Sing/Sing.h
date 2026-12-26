// Sing: a song's vocals turned down while it plays, from a mic button on the redesigned player's lyrics
// (Redesigned/Lyrics/SGRSingButton.m) and the Sing page (Sing on Mod Settings' main page, and Lyrics > Karaoke),
// under either look: the work is on Spotify's sound.
//
//     SGSingModel.m       the voice models and their files' sizes and SHA-256 (Shared/ModelDownload/ downloads them)
//     SGSingLoader.m      the model in memory: a CPU copy, then a Neural Engine one beside it, each load with a deadline
//     SGSingSeparator.m   the STFT around the model: two seconds in, their vocals out, on the faster copy in
//     SGSingEngine.m      Spotify's mixer pulled ahead of what plays, the vocals separated in the lead, mixed down
//     SGSingStage.m       the parts placed around the listener and the venue: the stage's sound
//     Sing.x              the engine put between Spotify's mixer and its output (through Shared/Player/SpeedPitch.x's
//                         chain), Spotify's clock and seeks kept true to what plays, the heat, what Sing is doing,
//                         and the head's turn for the stage (Shared/HeadGestures' motion)
//     SingSettings.m      the Sing page
//     StageSettings.m     the Stage page, and its drawing in SGStageView.m: the parts dragged to their places
//     SGSingModelPicker.m the Sing page's Voice model: a segmented control over one card for the model chosen
//     SGSingCard.m        the Sing page's card: the song, Sing's state, the vocals and the rest traced live, the level
//
// The voice model is public and MIT licensed: Mel-Band RoFormer (Ju-Chiang Wang, Wei-Tsung Lu, Minz Won) with
// KimberleyJensen's vocal checkpoint, its spectral core exported for Core ML with two-second windows, from
// https://huggingface.co/My-Name-Is-Jeff/vitrine-sing's separator-ane.mlmodelc (App/About/Licenses.m carries its
// notice): Vitrine's export of that checkpoint for the Neural Engine (its layout (B, C, 1, S), 1x1 convolutions,
// attention per head, an RMSNorm that divides by the row's largest value first so half precision does not overflow),
// palettized to 6 bits. Every operation runs on the Neural Engine, and the CPU runs it too, more slowly. Its floor is
// iOS 18, the Core ML it was built with. No audio leaves the phone. Voice model can choose a light model instead, from
// the same repo's separator-light.mlmodelc: the vocals of HiDolen's Mini-BS-RoFormer-18M (MIT), exported in float16
// by harness/sing/export_light.py with the same input and output, smaller and less clean. Or Instruments,
// separator-stems.mlmodelc: SCNet (starrytong, MIT), exported by harness/sing/export_stems.py, which gives the drums and
// the bass besides the vocals, so the page has a level for each of them and for the rest. With both on the
// iPhone the full one takes the vocals out and Instruments splits what is left (SGSingLoader.h).
//
// Threading: main thread, but for what Sing.x's render side and the engine say.
#import <UIKit/UIKit.h>
#import "Core/SGPrefs.h"
#import "SGSingStage.h"

@class SPTPlayerState, SGModelStore;

// The mic: on and off at once, from the button or the Sing page; off until switched on.
#define SGKeySing @"spotifyglass.sing"
// Whether the redesign's lyrics show the mic in their corner (issue #12); until switched, on where Karaoke can run
// and off below iOS 18, where the mic could only say it cannot (SGSingButtonShown). Karaoke itself stays on its own
// switch, which this does not touch.
#define SGKeySingButton @"spotifyglass.sing.button"
extern NSNotificationName const SGSingButtonDidChangeNotification;
BOOL SGSingButtonShown(void);
// The vocals' level, 0 (gone) through 1 (as the song has them) to 2 (the vocals alone) at the slider's top.
#define SGKeySingLevel @"spotifyglass.sing.level"
// The drums', the bass's and everything else's levels, 0 (gone) to 1 (as the song has them, until set), which only the
// Instruments model can tell apart: with another they are kept and do nothing.
#define SGKeySingDrums @"spotifyglass.sing.drums"
#define SGKeySingBass @"spotifyglass.sing.bass"
#define SGKeySingOther @"spotifyglass.sing.other"
// What the song's lyrics let Karaoke do (SingParts.h), all off until chosen, and only where the lyrics have times: the
// part the user sings, an SGSingPart, so the vocals go only for it and the other singer stays; the backing vocals kept
// where no lead is sung over them; and the model resting through long breaks, where singing the lyrics leave out is heard.
#define SGKeySingPart @"spotifyglass.sing.part"
#define SGKeySingKeepBacking @"spotifyglass.sing.keepBacking"
#define SGKeySingBreaks @"spotifyglass.sing.restInBreaks"
static inline BOOL SGSingFollowsLyrics(void) {
    return SGInt(SGKeySingPart, 0) != 0 || SGHidden(SGKeySingKeepBacking) || SGHidden(SGKeySingBreaks);
}
// Keeps the model running on a hot iPhone, which otherwise lets it go from the thermal state Serious up.
#define SGKeySingIgnoreHeat @"spotifyglass.sing.ignoreHeat"
// Keeps the model through iOS's memory warnings, which otherwise let it go and stop Karaoke until the next song.
// Off until switched on: with it on, iOS may close Spotify instead.
#define SGKeySingIgnoreMemory @"spotifyglass.sing.ignoreMemory"
// Where the models run: an index into SGSingComputeUnitNames(). Automatic (0) is the Neural Engine, with the CPU while it is
// prepared; CPU only (1); or the Neural Engine only (2), where the song plays as it is until it is prepared.
#define SGKeySingComputeUnits @"spotifyglass.sing.runsOn"
#define SGKeySingComputeUnitsBefore @"spotifyglass.sing.computeUnits"
// Compiles the Neural Engine copy in the background after an install or an iOS update, with the mic off; on unless
// switched off.
#define SGKeySingPrepareAhead @"spotifyglass.sing.prepareAhead"
// The stage: the parts of the song placed around the listener, in a venue (SGSingStage.h has the sound). Off until switched
// on, on its own or with Karaoke, and at once. It took over Spatial voice, the voice held in front as the head turns, whose
// switch and numbers keep their keys; what that had on by itself is stored at launch (Sing.x, takeOverSpatialVoice).
#define SGKeyStage @"spotifyglass.sing.spatial"
#define SGKeyStageVoiceDistance @"spotifyglass.sing.spatial.distance"
// How much of the venue is heard (percent, 50 until set), how long a head that stays turned takes to bring the stage back
// in front (seconds, 5 until set), and how wide all but the voice spreads (percent, 100 until set).
#define SGKeyStageRoom @"spotifyglass.sing.spatial.room"
#define SGKeyStageFront @"spotifyglass.sing.spatial.front"
#define SGKeyStageWidth @"spotifyglass.sing.spatial.width"
// An SGStageVenue, and whether the stage keeps its place as the head turns. A part's place is at
// spotifyglass.sing.stage.<part>.angle and .distance.
#define SGKeyStageVenue @"spotifyglass.sing.stage.venue"
#define SGKeyStageHead @"spotifyglass.sing.stage.head"

// Posted on the main thread whenever what Sing is doing, or its model's download, changes.
extern NSString *const SGSingChangedNotification;

typedef NS_ENUM(NSInteger, SGSingState) {
    SGSingStateUnavailable,   // the OS or the iPhone cannot run it (SGSingMissing says which)
    SGSingStateNoModel,       // the model is not downloaded
    SGSingStateDownloading,
    SGSingStateOff,
    SGSingStatePreparing,     // the model loading (only while Spotify is active), which Core ML specializes the first time
    SGSingStateWaiting,       // on, the model ready, Spotify not playing through the chain yet; or resting at As sung
                              // (SGSingStatusText says which)
    SGSingStateBuffering,     // on, the lead filling: what plays is dry
    SGSingStateSinging,       // on, the vocals down
    SGSingStateBehind,        // on, the model slower than the song: what plays is dry until it catches up
    SGSingStateHot,           // on, held for the heat, the model let go
    SGSingStateFailed,        // the model or Spotify's output failed (SGSingStatusDetail says how)
};
SGSingState SGSingCurrentState(void);
// What Sing is doing, a few words for the button's label and the page, and what it means where there is
// more to say (what is missing, why it failed), nil otherwise.
NSString *SGSingStatusText(void);
// The same with only On where Karaoke does its work, whatever it runs on.
NSString *SGSingShortStatusText(void);
NSString *SGSingStatusDetail(void);
// Whether Karaoke has failed in a way that switching it off and on can change.
BOOL SGSingCanRestart(void);
// Which of the OS, the voice model or the iPhone Sing was built for is missing; nil when none is.
NSString *SGSingMissing(void);
NSString *SGSingWhereText(void);
NSString *SGSingRunsOnName(void);
BOOL SGSingCanRetry(void);
// Why Karaoke cannot run on what plays, in a few words, whether it is on or off: something is missing, or what plays is not
// a song, not on this iPhone or over AirPlay. nil where it can, and then the player's ⋯ has Karaoke.
NSString *SGSingRefusedText(void);
BOOL SGSingMenuOffered(void);

BOOL SGSingOn(void);
void SGSetSingOn(BOOL on);
// Karaoke or the stage is on: the engine is between Spotify's mixer and its output.
BOOL SGSingRuns(void);
float SGSingLevel(void);
void SGSetSingLevel(float level);
// An instrument's level by its key, 1 unless the chosen model gives the instruments; and stored and heard at once.
float SGSingInstrument(NSString *key);
void SGSetSingInstrument(NSString *key, float level);
// The panel with the instruments' levels came on screen, or left it: Combined runs Instruments meanwhile, so a level moved
// is heard at once. Sing goes on resting where nothing needs the voice model. Each YES is followed by its NO.
void SGSingInstrumentsShown(BOOL shown);
// The loudness (RMS) of the vocals and of the rest of the song as heard, per tenth of a second, for the `count`
// tenths up to what plays now, oldest first; NO, and nothing written, unless Sing is turning the vocals down now.
// Reading them says a page shows them: with everything as sung and nothing on the stage, Sing separates only while
// they are read (at least once a second), and otherwise rests and plays the song as it is.
BOOL SGSingReadLevels(float *vocals, float *rest, int count);
// A level as the slider reads it out: Gone, a percentage, As sung, Backing and a percentage, Vocals only.
NSString *SGSingLevelText(double level);
void SGSetSingIgnoresHeat(BOOL ignores);
// One of the three above changed: heard at once.
void SGSingPartChanged(void);
// Seconds of Spotify's sound Sing holds ahead of what plays now, as the render thread left it; 0 when none.
double SGSingHeldLead(void);
// The seconds to take off `state`'s position for what is heard: the lead held when the clock's line `state` is on
// began (its first state seen), less what Sing dropped since (SGSingEngineLeadAt). Every correction for the lead reads
// this; 0 while Sing never ran.
double SGSingLeadOf(SPTPlayerState *state);
BOOL SGStageOn(void);
// Whether the song is not Spotify's own sound now, or may stop being it with no switch flipped: Karaoke is on, or the stage is
// and does not rest. For Lossless, which plays its file only over the song as it is.
BOOL SGSingChangesSound(void);
// The Stage page came on screen with Stage on, or left it: the engine separates meanwhile whatever is on the stage, so
// the first part dragged is heard at once. Each YES is followed by its NO.
void SGStageShown(BOOL shown);
// Whether the parts are told apart and heard now: a song plays, and the engine keeps up with it.
BOOL SGStageSounds(void);
// Whether iOS holds the song in place itself on this route (Spatialize Stereo), so the stage does not turn with the head.
BOOL SGStageSystemSpatial(void);
// The loudness (RMS) of each part at its level, in the tenth of a second that plays now, for the Stage page's lights; NO,
// and nothing written, unless the parts are being told apart. Of a voice-only model, the band is SGStageOther's.
BOOL SGStageReadLoudness(float loudness[SGStageParts]);
void SGSetStageOn(BOOL on);
// What the stage is doing, as SGSingCurrentState and the rest say it of Karaoke.
SGSingState SGStageCurrentState(void);
NSString *SGStageStatusText(void);
NSString *SGStageStatusDetail(void);
// Whether the chosen model tells the drums, the bass and the rest apart: else all but the voice is one part, SGStageBand.
BOOL SGStagePartsApart(void);
// Where a part is placed, its home until moved; and stored and heard at once.
SGStageSpot SGStageSpotOf(SGStagePlace place);
void SGSetStageSpot(SGStagePlace place, SGStageSpot spot);
void SGStageResetSpots(void);
SGStageVenue SGStageVenueNow(void);
// Echo, Recenter or Stereo width, by its key.
double SGStageNumber(NSString *key);
// One of the keys above changed: heard at once.
void SGStageChanged(void);
// Whether this iPhone reads headphone motion; whether the stage turns with it; and that stored, the motion's permission
// asked for when it goes on.
BOOL SGStageHeadAvailable(void);
BOOL SGStageHead(void);
void SGSetStageHead(BOOL on);

// The top of the Stage page: the stage from above, each part dragged to its place.
@interface SGStageView : UIView <UIGestureRecognizerDelegate>
// Reads the switches, the model and the motion's permission again.
- (void)refresh;
// The marks to the places stored.
- (void)placeMarksAnimated:(BOOL)animated;
@end
// Mod Settings > Sound > Stage; Karaoke's page opens it with no link back to itself.
UIViewController *SGStageSettingsPage(BOOL linksToKaraoke);
// Runs on changed: the Neural Engine copy loaded or dropped as it now says, the CPU's kept.
void SGSingComputeUnitsChanged(void);
// What the main page's Sing row reads out: On, Off, or how far the model has come.
NSString *SGSingSummary(void);
UIViewController *SGSingSettingsPage(void);

#pragma mark - the stem mode (SGSingMashup.m), a beta

// One song goes over into the queue's next on the beat, part by part, and while both are there the parts can be mixed by hand.
// Turning it on turns Karaoke on, and off puts it back as it was.
typedef NS_ENUM(NSInteger, SGSingMashupState) {
    SGSingMashupOff,
    SGSingMashupGathering,   // the song's beat is being heard (SGSingMashupProgress)
    SGSingMashupOn,
};
typedef NS_ENUM(NSInteger, SGSingStemPhase) {
    SGSingStemAlone,      // one song
    SGSingStemCrossing,   // its last bars go round while the next one comes in (SGSingMashupProgress)
    SGSingStemMixed,      // both
    SGSingStemOver,       // one song, with the music of another under its voice (SGSingMashupOver)
};
// Whether the player offers it at all: its button, the mic and the slider. On until switched off in the player's menu.
#define SGKeyStemMode @"spotifyglass.sing.stem"
// How a part changed by hand is taken up: at the next bar (0), at the next beat (1) or at once (2). How much of each song plays
// before the next one takes over: balanced, a minute (0); short, half of one (1); nearly all of it (2); or all, with no way over (3).
// And the other song's key: brought to the nearest that goes with this one's (0), to the same (1), left as it is (2), or let go with its
// speed, as a record's (3).
// Whether what is done by hand waits for the beat, on until switched off, and for which: the bar (0), the beat (1), half of one (3), a
// quarter (4); and whether the parts put away while a finger holds others are back without that wait, off until switched on.
#define SGKeyStemSnap @"spotifyglass.sing.stem.snap"
#define SGKeyStemRestore @"spotifyglass.sing.stem.restore"
// The parts a mashup by hand has from the other song, a bit each in SGSingMixPart's order; and how another song takes that one's place
// in it: over a bar (0), a beat (1), two bars (2), four (3), or at once (4).
#define SGKeyStemParts @"spotifyglass.sing.stem.parts"
#define SGKeyStemFade @"spotifyglass.sing.stem.fade"
// Where the next song is come into: where its beat and its chorus are (0), or at its beginning (1).
#define SGKeyStemStart @"spotifyglass.sing.stem.start"
#define SGKeyStemSwap @"spotifyglass.sing.stem.swap"
#define SGKeyStemCross @"spotifyglass.sing.stem.cross"
#define SGKeyStemKey @"spotifyglass.sing.stem.key"
// The song's stretch as the stem mode's player shows it, in seconds: where it is, where the next song comes in (-1 for nowhere) and
// where that one takes over.
typedef struct { BOOL known; double at, mark, to; } SGSingStemBar;
SGSingStemBar SGSingMashupBar(void);
// The beat of what plays: the seconds from one to the next, and to the next one from now; NO before it is heard, and between two songs.
BOOL SGSingMashupBeat(double *period, double *next);
void SGSingMashupSeek(double seconds);   // within it, with one song alone
SGSingMashupState SGSingMashupNow(void);
SGSingStemPhase SGSingMashupPhase(void);
double SGSingMashupProgress(void);
BOOL SGSingMashupFailed(void);   // it could not go on, and waits to be stopped
void SGSingMashupTurn(BOOL on);
// Goes over to `track`, one of the state's tracks to come, or to the next with nil: by itself at the mark, as a mix of the two the
// user asked for, or as a skip, sooner over. Before a beat is heard it is a skip like any other.
// SGSingLeaveNow goes to the next song at once, with nothing of this one left: a tap on next, here or anywhere.
typedef NS_ENUM(NSInteger, SGSingLeave) { SGSingLeaveSkip, SGSingLeaveMash, SGSingLeaveAuto, SGSingLeaveNow };
void SGSingMashupGo(id track, SGSingLeave how);
void SGSingMashupGoTo(NSString *uri, SGSingLeave how);   // the song to come with that URI, the next where it is not there
// The song the way over that is under way is to, nil with none.
NSString *SGSingMashupGoingTo(void);
// One of the settings above was changed: taken up at once. Main thread.
void SGSingMashupSettingsChanged(void);
// Not at the mark but from the next bar on, wherever that is: a finger that holds next. It begins once the next song's music is in
// hand (OverNear), which is before that is asked for as a rule; NO takes the wish back.
void SGSingMashupHurry(BOOL on);
// The music of `uri`, a song to come, under the voice of the one that plays, which goes on as it was to its end; nil for that one whole
// again. At this one's mark, or a while after, it goes over to that song. It is taken from the song's clip (SGSingClip.h), so it begins once that is ready: OverNear is how near it is, 0 to 1, and
// -1 where the song has none. Clips says which songs are likely to be asked for next, so theirs are ready before.
void SGSingMashupOver(NSString *uri);
double SGSingMashupOverNear(NSString *uri);
void SGSingMashupClips(NSArray<NSString *> *uris);
BOOL SGSingMashupCanCross(void);
double SGSingMashupNear(void);   // how near it is to that, 0 to 1
// What keeps it from going over, or from telling the four parts apart, in a few words: the models on their way, the heat. nil for nothing.
NSString *SGSingMashupNote(void);
// How it does, in numbers and where each model runs, for a screenshot to tell.
NSString *SGSingMashupReport(void);
// The song to go over to by itself, by its URI; nil for the queue's next.
void SGSingMashupPick(NSString *uri);
NSString *SGSingMashupPicked(void);
// The rest of the way at the next bar; and whether the mix was changed by hand, so it stays until then.
void SGSingMashupFinish(void);
BOOL SGSingMashupByHand(void);
// The URI of the song the loop is of, nil with one song alone.
NSString *SGSingMashupBaseTrack(void);
// Main thread, at every change of those.
extern NSNotificationName const SGSingMashupDidChangeNotification;

// What is known of a song that was heard in the stem mode once: its beats a minute, 0 for not known, and its key (SGSingBeat.h).
typedef struct { double bpm; int key; } SGSingSongFacts;
SGSingSongFacts SGSingFactsOf(NSString *uri);
NSString *SGSingKeyText(int key);   // as DJs write it, 8B for C major; nil for none
// Whether the two go together: a tempo within 8 in a hundred, half or double counting as the same, and keys that agree.
BOOL SGSingFactsAgree(SGSingSongFacts one, SGSingSongFacts other);

#pragma mark - the model (SGSingModel.m)

// Which voice model Karaoke downloads and runs, an SGSingModelKind: the full one until another is chosen. Read live, so
// a switch loads that model for what plays next, without a restart.
#define SGKeySingModel @"spotifyglass.sing.model"
typedef NS_ENUM(NSInteger, SGSingModelKind) {
    SGSingModelFull,    // separator-ane.mlmodelc, 210 MB: the cleanest separation
    SGSingModelLight,   // separator-light.mlmodelc, 31 MB: Mini-BS-RoFormer-18M's vocals, for chips before the A14
    SGSingModelStems,   // separator-stems.mlmodelc, 22 MB: SCNet's vocals, drums and bass
};
// The store under everything below (Shared/ModelDownload/SGModelStore.h).
SGModelStore *SGSingModels(void);
SGSingModelKind SGSingChosenModel(void);
// Stored, a running download stopped (it keeps what came in for when its model is chosen again), and announced.
void SGSetSingChosenModel(SGSingModelKind kind);
// The bytes the models not chosen take on the iPhone, downloaded or partly (the old model with the full one), and
// their removal.
long long SGSingOtherModelsBytes(void);
void SGSingDeleteOtherModels(void);
// Everything below is about the chosen model.

typedef NS_ENUM(NSInteger, SGSingModelState) {
    SGSingModelMissing,
    SGSingModelDownloading,   // with no model to run meanwhile (the old one runs on through its update's download)
    SGSingModelReady,         // on the phone, every file checked: this model, or the old one until its update is in
};
SGSingModelState SGSingModelCurrentState(void);
// 0 to 1 while downloading.
double SGSingModelProgress(void);
// Whether the download is held until the iPhone is online again, or on Wi-Fi unless cellular is allowed.
BOOL SGSingModelWaitingForNetwork(void);
// The download over cellular and Low Data Mode networks too, which it otherwise waits out; for this launch.
void SGSingDownloadModelOverCellular(void);
BOOL SGSingModelOverCellular(void);
// The weights' checksum being read, the download's last step.
BOOL SGSingModelChecking(void);
// Bytes a stopped download kept for the next one to carry on from; 0 when there are none.
long long SGSingModelPausedBytes(void);
// The last download's failure, nil when there was none (too little free space among them: the download does not
// start then).
NSString *SGSingModelError(void);
// The download's size, for the row that offers it.
NSString *SGSingModelSizeText(void);
void SGSingDownloadModel(void);
void SGSingCancelModelDownload(void);
void SGSingDeleteModel(void);
// The chosen model's compiled folder once it is downloaded and checked; for the full model, else the old model
// (separator.mlmodelc) where it is still on the iPhone; else nil. On a FLEX build a copy put in Application
// Support/Vitrine/Sing/dev/<separator-ane, separator-light or separator-stems>.mlmodelc by hand comes first, unchecked.
NSURL *SGSingModelURL(void);
// A model's folder, whichever is chosen, nil where it is not on the iPhone. Every file is looked at: not for a tick.
NSURL *SGSingModelURLOf(SGSingModelKind kind);
// Best quality's folder while Instruments is chosen and both are on the iPhone, else nil: it then finds the vocals, and
// Instruments the drums and the bass in what they leave (SGSingLoader.h).
NSURL *SGSingVoiceModelURL(void);
// The model is the old one: it runs on the CPU alone, and the download is its update.
BOOL SGSingModelUpdateAvailable(void);
// That update downloading (SGSingModelProgress and the rest say how far).
BOOL SGSingModelUpdateDownloading(void);
// The size of the model on the iPhone now, for the row that removes it.
NSString *SGSingModelInUseSizeText(void);
// Deletes what the old model's download left, and the old model (separator.mlmodelc) itself once separator-ane.mlmodelc
// is in, logging the space freed; from any thread, at launch and as the download ends. The other models are not touched.
void SGSingRemoveOldModel(void);
NSArray<NSString *> *SGSingComputeUnitNames(void);
// Whether this OS can load the model (iOS 18). Memory is checked as the model loads (SGSingLoader.m).
BOOL SGSingOSSupported(void);

// Spotify's position before Sing's lead correction, for discontinuity observation. Off render.
double SGSingSourcePosition(SPTPlayerState *state);
#if SG_DRIVER
// Whether the most recent stage call entered Sing's engine, rather than passing straight through.
BOOL SGSingAnchorStageActive(void);
#endif
