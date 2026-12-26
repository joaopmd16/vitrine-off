// The stem mode's options (PlayerStems.m), behind the sliders under its discs: how it goes over to the next song, the key the other song is
// in, what waits for the beat, and whose parts a mashup is made of (Shared/Sing/Sing.h's SGKeyStem…). A sheet of the mod's own rows on
// glass; what is set in it is taken up as it is set. At its foot are the song's tempo and key and how far ahead the sound is.
// Threading: main thread only, but for the settings' observer.
#import <os/lock.h>
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Sing/Sing.h"
#import "Shared/Sing/SGSingMix.h"
#import "PlayerMix.h"

@interface SGRStemOptions : SGModPage
@end

@implementation SGRStemOptions

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

// A choice whose names stand in another order than the numbers they are stored as.
static SGModRow *choice(NSString *title, NSString *subtitle, NSString *key, NSInteger fallback, NSArray<NSString *> *names, NSArray<NSNumber *> *values) {
    return SGSegmentRow(title, subtitle, names, ^NSInteger {
        NSUInteger at = [values indexOfObject:@(SGInt(key, fallback))];
        return at == NSNotFound ? (NSInteger)[values indexOfObject:@(fallback)] : (NSInteger)at;
    }, ^(NSInteger index) {
        if (index < 0 || index >= (NSInteger)values.count) return;
        NSInteger value = values[(NSUInteger)index].integerValue;
        if (SGInt(key, fallback) != value) SGSetInt(key, value);
    });
}

static const NSInteger kAllButVocals = 1 << SGSingMixDrums | 1 << SGSingMixBass | 1 << SGSingMixMelody;

static SGModRow *partRow(SGSingMixPart part) {
    SGModRow *row = SGSegmentRow(SGSingMixPartName(part), nil, @[@"This song", @"The other"], ^NSInteger {
        return SGInt(SGKeyStemParts, kAllButVocals) >> part & 1;
    }, ^(NSInteger index) {
        NSInteger parts = SGInt(SGKeyStemParts, kAllButVocals), to = index ? parts | 1 << part : parts & ~(1 << part);
        if (to != parts) SGSetInt(SGKeyStemParts, to);
    });
    return SGWithPartSymbol(row, SGSingMixPartSymbol(part));
}

static NSString *signature(void) {
    return [NSString stringWithFormat:@"%ld %ld %d %d %ld %ld", (long)SGInt(SGKeyStemKey, 0), (long)SGInt(SGKeyStemSwap, 1), SGEnabled(SGKeyStemSnap), SGHidden(SGKeyStemRestore), (long)SGInt(SGKeyStemParts, kAllButVocals),
                                      (long)SGInt(SGKeyStemCross, 0)];
}

static void observe(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
        static NSString *known;
        known = signature();
        SGObservePrefs(^{
            NSString *now = signature();
            os_unfair_lock_lock(&lock);
            BOOL same = [now isEqualToString:known];
            known = now;
            os_unfair_lock_unlock(&lock);
            if (!same) dispatch_async(dispatch_get_main_queue(), ^{ SGSingMashupSettingsChanged(); });
        });
    });
}

static NSString *factsText(void) {
    SGSingSongFacts facts = SGSingFactsOf(SGURIString(SGPlayerState().track.URI));
    if (facts.bpm <= 0) return @"–";
    NSString *key = SGSingKeyText(facts.key), *bpm = [NSString stringWithFormat:@"%.0f BPM", facts.bpm];
    return key ? [NSString stringWithFormat:@"%@ · %@", bpm, key] : bpm;
}

void SGRPlayerStemOptionsPresent(UIView *anchor) {
    UIViewController *top = anchor.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || top.isBeingDismissed) return;
    observe();
    SGModRow *grid = choice(@"Beat grid", nil, SGKeyStemSwap, 1, @[@"Bar", @"Beat", @"½ beat", @"¼ beat"], @[@0, @1, @3, @4]), *back = SGHideRow(@"Back at once", @"The other parts are back the moment you let go", SGKeyStemRestore);
    grid.dimsWithout = back.dimsWithout = SGKeyStemSnap;
    NSArray<SGModSection *> *sections = @[
        SGNotedSection(@"Transition", @[
            choice(@"Length", nil, SGKeyStemCross, 0, @[@"Short", @"Balanced", @"Full song", @"Off"], @[@1, @0, @2, @3]),
            choice(@"Next song starts", nil, SGKeyStemStart, 0, @[@"On its drop", @"At the beginning"], @[@0, @1]),
        ], @"The next song's instruments come in one by one until the bar ends, and its beat drops there. Short plays about half a minute of each song, Balanced about a minute."),
        SGNotedSection(@"Key", @[
            choice(@"Match the other song", nil, SGKeyStemKey, 0, @[@"Camelot", @"Same key", @"Original", @"With speed"], @[@0, @1, @2, @3]),
        ], @"Only the other song is shifted; the voice of this one stays as it is. Camelot takes the nearest key that fits. With speed lets the pitch follow the tempo, like a record."),
        SGNotedSection(@"On the beat", @[
            SGSwitchRow(@"Snap to the beat", @"Parts you hold, turn off or swap wait for the beat", SGKeyStemSnap),
            grid,
            back,
        ], nil),
        SGNotedSection(@"Mashup", @[
            partRow(SGSingMixVocals), partRow(SGSingMixMelody), partRow(SGSingMixBass), partRow(SGSingMixDrums),
            choice(@"Changing the other song", nil, SGKeyStemFade, 0, @[@"Cut", @"Quick", @"Medium", @"Smooth", @"Full"], @[@4, @1, @0, @2, @3]),
        ], @"Which song each part comes from, and how the song you swipe to takes over: at once, or over a beat, a bar, two bars or four."),
        SGNotedSection(@"Now", @[
            SGStatRow(@"Tempo and key", ^NSString * { return factsText(); }),
        ], nil),
    ];
    NSString *report = SGSingMashupReport();
    SGRStemOptions *page = [[SGRStemOptions alloc] initWithTitle:@"Mix options" intro:nil sections:sections footer:report];
    page.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:page action:@selector(close)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    SGPresentDark(nav);
    SGGlassSheet(nav);
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    // The discs stay in sight and in use over it, so what is set is seen and heard.
    sheet.largestUndimmedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
    sheet.prefersGrabberVisible = YES;
    [top presentViewController:nav animated:YES completion:nil];
}
