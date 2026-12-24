// The song's four parts as one mix, over Sing's own keys (Sing.h): what the player's mix card and its quick slider show
// and set. Nothing is stored here that Sing does not already keep, so the Karaoke page, the lyrics' mic and the card
// always agree, and a mix stays from song to song and launch to launch until it is changed.
//
// Sing's vocals run from 0 (gone) through 1 (as sung) to 2 (the vocals alone, everything else gone). The mix shows
// each part from 0 to 1 as it is heard: the vocals at most 1, and the others lowered by what the vocals have over 1.
// Threading: main thread.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, SGSingMixPart) {
    SGSingMixVocals,
    SGSingMixDrums,
    SGSingMixBass,
    SGSingMixMelody,   // everything else: Sing's "other"
};
enum { kSGSingMixParts = 4 };

typedef NS_ENUM(NSInteger, SGSingMixPreset) {
    SGSingMixCustom = -1,     // no preset: what the user set
    SGSingMixOriginal,        // every part as the song has it
    SGSingMixNoVocals,
    SGSingMixVocalsOnly,
    SGSingMixDrumsOnly,
    SGSingMixBassOnly,
    SGSingMixMelodyOnly,
};
enum { kSGSingMixPresets = 6 };

// What stands between the user and moving the four parts apart: only the Instruments model tells them apart.
typedef NS_ENUM(NSInteger, SGSingMixNeed) {
    SGSingMixNeedsNothing,
    SGSingMixNeedsOS,          // Sing cannot run here (SGSingMissing says why)
    SGSingMixNeedsChoosing,    // Instruments is on the iPhone, another model is chosen
    SGSingMixNeedsDownload,    // Instruments is not on the iPhone
    SGSingMixNeedsWaiting,     // Instruments is chosen and downloading (SGSingModelProgress)
};
SGSingMixNeed SGSingMixNeeds(void);
// Chooses Instruments, and downloads it when it is missing. Called only at the user's tap. SGSingChangedNotification
// follows it along.
void SGSingMixGetInstruments(void);
// The download's size in words ("22 MB"), whichever model is chosen now.
NSString *SGSingMixInstrumentsSize(void);

NSString *SGSingMixPartName(SGSingMixPart part);       // through SGL
NSString *SGSingMixPartSymbol(SGSingMixPart part);     // an SF Symbol of iOS 16
NSString *SGSingMixPresetName(SGSingMixPreset preset); // through SGL

// A part as heard, 0 to 1, and set: stored and heard at once, the other parts as heard kept where they are. Setting one
// does not turn Karaoke on or off.
float SGSingMixLevel(SGSingMixPart part);
void SGSingMixSetLevel(SGSingMixPart part, float level);
// The preset the four levels make, to within 0.02, else SGSingMixCustom; and one applied, which leaves Karaoke's switch alone.
SGSingMixPreset SGSingMixPresetNow(void);
void SGSingMixApply(SGSingMixPreset preset);
