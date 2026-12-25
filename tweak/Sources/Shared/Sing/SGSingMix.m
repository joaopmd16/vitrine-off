// The mix (SGSingMix.h) over Sing's keys. The engine plays the vocals at min(level, 1) and everything else at 1 up to a
// level of 1, then at 2 - level, times each instrument's own level (gainsFor and SGSingEngineRender in SGSingEngine.m).
// So an instrument is heard at its stored level times that.
//
// Only Instruments, once chosen (downloaded or not yet), tells the drums, the bass and the melody apart. With another model:
// - they read as heard: 1, less what the vocals have over 1;
// - the melody stands for all three: setting it sets the vocals' level over 1, so it and the vocals are never both down;
// - setting the drums or the bass, or a preset of one alone, does nothing, and the stored levels are left for when
//   Instruments is back;
// - the vocals and the presets of the vocals set Sing's level alone, so taking the vocals down from above 1 brings the
//   rest back up: there is no level to keep it down with.
#import "Core/SGCore.h"
#import "Shared/ModelDownload/SGModelStore.h"
#import "Sing.h"
#import "SGSingMix.h"

// What each preset stores, in SGSingMixPart's order. Vocals only is Sing's own (2), which every model plays and the
// Karaoke page's slider shows as such.
static const float kPresets[kSGSingMixPresets][kSGSingMixParts] = {
    [SGSingMixOriginal] = {1, 1, 1, 1},
    [SGSingMixNoVocals] = {0, 1, 1, 1},
    [SGSingMixVocalsOnly] = {2, 1, 1, 1},
    [SGSingMixDrumsOnly] = {0, 1, 0, 0},
    [SGSingMixBassOnly] = {0, 0, 1, 0},
    [SGSingMixMelodyOnly] = {0, 0, 0, 1},
};
static const float kPresetWithin = 0.02f;

static NSString *keyOf(SGSingMixPart part) {
    switch (part) {
        case SGSingMixVocals: return SGKeySingLevel;
        case SGSingMixDrums: return SGKeySingDrums;
        case SGSingMixBass: return SGKeySingBass;
        case SGSingMixMelody: return SGKeySingOther;
    }
    return SGKeySingOther;
}

// A part as heard, of what is stored for it and for the vocals.
static float heard(SGSingMixPart part, float stored, float vocals) {
    if (part == SGSingMixVocals) return fminf(vocals, 1);
    return stored * (vocals > 1 ? 2 - vocals : 1);
}

// Stores the four, only what differs. Each is heard as it is written, so the order lets no part swell on the way: a level
// above 1 (which only lowers the rest) comes first, else the instruments that go down, the vocals, the instruments that go up.
static void store(const float levels[kSGSingMixParts]) {
    float vocals = levels[SGSingMixVocals];
    BOOL differs = SGSingLevel() != vocals;
    if (differs && vocals > 1) SGSetSingLevel(vocals);
    for (int up = 0; up < 2; up++) {
        for (SGSingMixPart part = SGSingMixDrums; part <= SGSingMixMelody; part++) {
            float now = SGSingInstrument(keyOf(part));
            if (up ? levels[part] > now : levels[part] < now) SGSetSingInstrument(keyOf(part), levels[part]);
        }
        if (!up && differs && vocals <= 1) SGSetSingLevel(vocals);
    }
}

#pragma mark - the model

// The model to go back to as Feature Beta goes off, an SGSingModelKind.
static NSString *const kBeforeBeta = @"spotifyglass.sing.beta.before";
static NSString *const kTwoParts = @"spotifyglass.sing.twoParts";

BOOL SGSingMixBeta(void) {
    return SGStagePartsApart();
}

void SGSingMixSetBeta(BOOL on) {
    if (on == SGSingMixBeta()) return;
    if (on) SGSetInt(kBeforeBeta, SGSingChosenModel());
    // Another model's download stops as one is chosen, and keeps what came in.
    SGSetSingChosenModel(on ? SGSingModelStems : SGInt(kBeforeBeta, SGSingModelFull) == SGSingModelLight ? SGSingModelLight : SGSingModelFull);
}

void SGSingMixMoveToTwoParts(void) {
    if (SGFlag(kTwoParts, NO)) return;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kTwoParts];
    SGPrefsChanged();
    // The stage places the drums and the bass: who uses it keeps the model that finds them.
    if (SGInt(SGKeySingModel, SGSingModelFull) != SGSingModelStems || SGStageOn()) return;
    SGSetInt(SGKeySingModel, SGSingModelFull);
    SGLog(@"sing: the mix has two parts now, by Best quality; Instruments is under Feature Beta");
}

SGSingMixNeed SGSingMixNeeds(void) {
    if (!SGSingOSSupported()) return SGSingMixNeedsOS;
    switch (SGSingModelCurrentState()) {
        case SGSingModelReady: return SGSingMixNeedsNothing;
        // One waiting for the network is still running (SGSingModelWaitingForNetwork).
        case SGSingModelDownloading: return SGSingMixNeedsWaiting;
        // Stopped or failed, it is there to be started again, from where it was.
        case SGSingModelMissing: return SGSingMixNeedsDownload;
    }
    return SGSingMixNeedsDownload;
}

#pragma mark - names

NSString *SGSingMixPartName(SGSingMixPart part) {
    switch (part) {
        case SGSingMixVocals: return SGL(@"Vocals");
        case SGSingMixDrums: return SGL(@"Drums");
        // Not "Bass", which the equalizer and Vibrations have for the low end: many languages have another word for that.
        case SGSingMixBass: return SGL(@"Bassline");
        case SGSingMixMelody: return SGL(@"Melody");
    }
    return @"";
}

// There is no drum among iOS 16's symbols: the metronome stands for the beat.
NSString *SGSingMixPartSymbol(SGSingMixPart part) {
    switch (part) {
        case SGSingMixVocals: return @"mic.fill";
        case SGSingMixDrums: return @"metronome.fill";
        case SGSingMixBass: return @"guitars.fill";
        case SGSingMixMelody: return @"pianokeys";
    }
    return @"music.note";
}

NSString *SGSingMixPresetName(SGSingMixPreset preset) {
    switch (preset) {
        case SGSingMixCustom: return @"";
        case SGSingMixOriginal: return SGL(@"Original");
        case SGSingMixNoVocals: return SGL(@"No vocals");
        case SGSingMixVocalsOnly: return SGL(@"Vocals only");
        case SGSingMixDrumsOnly: return SGL(@"Drums only");
        case SGSingMixBassOnly: return SGL(@"Bass only");
        case SGSingMixMelodyOnly: return SGL(@"Melody only");
    }
    return @"";
}

#pragma mark - the levels

float SGSingMixLevel(SGSingMixPart part) {
    float vocals = SGSingLevel();
    return heard(part, part == SGSingMixVocals ? vocals : SGSingInstrument(keyOf(part)), vocals);
}

void SGSingMixSetLevel(SGSingMixPart part, float level) {
    if (part < SGSingMixVocals || part > SGSingMixMelody || !isfinite(level)) return;
    // The ends exactly: Sing rests only with every instrument at 1.
    level = level <= 0.001f ? 0 : level >= 0.999f ? 1 : level;
    BOOL apart = SGStagePartsApart();
    if ((!apart && (part == SGSingMixDrums || part == SGSingMixBass)) || level == SGSingMixLevel(part)) return;
    if (!apart) {
        SGSetSingLevel(part == SGSingMixVocals ? level : 2 - level);
        return;
    }
    // The four as heard, so a vocals level above 1 is in the other three from here on, and this one as asked.
    float levels[kSGSingMixParts];
    for (SGSingMixPart p = SGSingMixVocals; p <= SGSingMixMelody; p++) levels[p] = SGSingMixLevel(p);
    levels[part] = level;
    store(levels);
}

SGSingMixPreset SGSingMixPresetNow(void) {
    for (SGSingMixPreset preset = SGSingMixOriginal; preset <= SGSingMixMelodyOnly; preset++) {
        const float *levels = kPresets[preset];
        BOOL same = YES;
        for (SGSingMixPart part = SGSingMixVocals; part <= SGSingMixMelody; part++) {
            same = same && fabsf(SGSingMixLevel(part) - heard(part, levels[part], levels[SGSingMixVocals])) <= kPresetWithin;
        }
        if (same) return preset;
    }
    return SGSingMixCustom;
}

void SGSingMixApply(SGSingMixPreset preset) {
    if (preset < SGSingMixOriginal || preset > SGSingMixMelodyOnly) return;
    if (SGStagePartsApart()) {
        store(kPresets[preset]);
        return;
    }
    if (preset > SGSingMixVocalsOnly) return;
    float vocals = kPresets[preset][SGSingMixVocals];
    if (SGSingLevel() != vocals) SGSetSingLevel(vocals);
}

#pragma mark - the modes

SGSingMixMode SGSingMixModeNow(void) {
    if (!SGSingOn()) return SGSingMixModeBoth;
    switch (SGSingMixPresetNow()) {
        case SGSingMixOriginal: return SGSingMixModeBoth;
        case SGSingMixVocalsOnly: return SGSingMixModeVocals;
        case SGSingMixNoVocals: return SGSingMixModeMelody;
        default: return SGSingMixModeOther;
    }
}

void SGSingMixSetMode(SGSingMixMode mode) {
    if (mode < SGSingMixModeBoth || mode > SGSingMixModeMelody) return;
    SGSingMixApply(mode == SGSingMixModeVocals ? SGSingMixVocalsOnly : mode == SGSingMixModeMelody ? SGSingMixNoVocals : SGSingMixOriginal);
    if (mode != SGSingMixModeBoth && !SGSingOn()) SGSetSingOn(YES);
    // A level alone announces nothing, and this one was not set at a slider: the ones on screen follow it.
    [NSNotificationCenter.defaultCenter postNotificationName:SGSingChangedNotification object:nil];
}
