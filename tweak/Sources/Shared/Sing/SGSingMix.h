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

// Two parts or four. As it comes the mix has two, the vocals and the melody (everything else, the drums and the bass with
// it), by the model chosen for the vocals. Feature Beta has all four, by the Instruments model: it is on exactly while that
// is the model chosen, so the Karaoke page's Voice model and the card's switch are one setting. Switching it downloads
// nothing, and off goes back to the model chosen before. The instruments' own levels are kept for when it is on again.
BOOL SGSingMixBeta(void);
void SGSingMixSetBeta(BOOL on);
// Once, at launch: a mix made while four parts were all there was goes to two.
void SGSingMixMoveToTwoParts(void);

// The parts while two songs are there (Sing.h's SGSingStemMixed): each from the old song, the base, or from the one that plays. A
// change is heard at the next bar, or as SGKeyStemSwap says, and until then the part has not settled. The drums and the bass are
// parts of their own only with the Instruments model. Solo: the parts heard alone, a bit each,
// at once, wherever they are from; 0 for all.
BOOL SGSingMashupHasPart(SGSingMixPart part);
BOOL SGSingMashupFromBase(SGSingMixPart part);
// Whether what is heard of a part is the other song's by now: the next one's on the way to that, each from its own bar on.
BOOL SGSingMashupIsNext(SGSingMixPart part);
void SGSingMashupSetFromBase(SGSingMixPart part, BOOL fromBase);
void SGSingMashupShuffle(void);   // another mix, with something of each
BOOL SGSingMashupSettled(SGSingMixPart part);
void SGSingMashupSolo(unsigned parts);
// One of the two songs whole while a finger is on it: 0 the old one, 1 the one that comes in, -1 the mix again.
void SGSingMashupHearSong(NSInteger which);
// How much of what is heard is the old song's, 1 to 0, as the parts go over.
double SGSingMashupShare(void);
// The parts of one song alone, on or off; all on again with the next.
BOOL SGSingMashupPartOn(SGSingMixPart part);
void SGSingMashupSetPartOn(SGSingMixPart part, BOOL on);

// What stands between the user and moving the parts there are.
typedef NS_ENUM(NSInteger, SGSingMixNeed) {
    SGSingMixNeedsNothing,
    SGSingMixNeedsOS,          // Sing cannot run here (SGSingMissing says why)
    SGSingMixNeedsDownload,    // the chosen model is not on the iPhone
    SGSingMixNeedsWaiting,     // it is downloading (SGSingModelProgress)
};
SGSingMixNeed SGSingMixNeeds(void);

// What the Live Activity, Control Center and Siri switch between. Both leaves Karaoke's switch alone, the others turn it on.
typedef NS_ENUM(NSInteger, SGSingMixMode) {
    SGSingMixModeOther = -1,    // a mix of the user's own
    SGSingMixModeBoth,          // the song as it is, or Karaoke off
    SGSingMixModeVocals,
    SGSingMixModeMelody,        // everything but the vocals
};
SGSingMixMode SGSingMixModeNow(void);
void SGSingMixSetMode(SGSingMixMode mode);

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
