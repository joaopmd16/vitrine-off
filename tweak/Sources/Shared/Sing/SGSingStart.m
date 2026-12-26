#import "SGSingStart.h"
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"

static const double kSoonest = 12, kLatest = 0.6, kLeft = 75;   // seconds in at the soonest; at the latest so much of the song, and so many seconds before its last line
static const double kBefore = 1.1;                              // half a bar and a little
static const double kLongIntro = 14;                            // before the first line, longer than which it is passed over

static NSString *plain(SGKaraokeLine *line) {
    NSMutableString *all = [NSMutableString string];
    for (SGKaraokeWord *word in line.words) [all appendString:word.text ?: @""];
    NSArray<NSString *> *pieces = [all.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet];
    return [pieces componentsJoinedByString:@""];
}

double SGSingStartIn(NSArray<SGKaraokeLine *> *lines) {
    NSMutableArray<SGKaraokeLine *> *sung = [NSMutableArray array];
    for (SGKaraokeLine *line in SGKaraokeInTimeOrder(lines)) if (line.timing != SGKaraokeTimingNone && plain(line).length) [sung addObject:line];
    if (sung.count < 6) return 0;
    const double ends = sung.lastObject.start / 1000.0, latest = fmin(kLatest * ends, ends - kLeft);
    BOOL (^fits)(double) = ^BOOL(double at) { return at >= kSoonest && at <= latest; };
    for (NSValue *chorus in SGLyricsChoruses(sung)) {
        double at = chorus.rangeValue.location / 1000.0;
        if (fits(at)) return at - kBefore;
    }
    // No part is named: the longest run of lines that is sung again later, where it is sung first.
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (SGKaraokeLine *line in sung) [words addObject:plain(line)];
    double best = 0;
    NSUInteger most = 0;
    for (NSUInteger i = 0; i < words.count; i++) {
        double at = sung[i].start / 1000.0;
        if (!fits(at)) continue;
        for (NSUInteger j = i + 1; j < words.count; j++) {
            NSUInteger k = 0, letters = 0;
            while (i + k < j && j + k < words.count && [words[i + k] isEqualToString:words[j + k]]) letters += words[i + k].length, k++;
            if (k >= 2 && letters >= 30 && letters > most) most = letters, best = at;
        }
    }
    if (best > 0) return best - kBefore;
    double first = sung.firstObject.start / 1000.0;
    return first > kLongIntro && fits(first) ? first - kBefore : 0;
}

void SGSingFindStart(NSString *trackURI, void (^done)(double seconds)) {
    NSString *trackID = [trackURI hasPrefix:@"spotify:track:"] ? [trackURI componentsSeparatedByString:@":"].lastObject : nil;
    if (!trackID.length || !SGLyricsEnabled()) {
        done(0);
        return;
    }
    SGLyricsFetch(trackID, ^(SGLyricsResult *result) {
        double at = result.synced ? SGSingStartIn(result.karaokeLines) : 0;
        if (at > 0) SGLog(@"stems: the next song is come into at %.1f s, by its lyrics", at);
        else SGLog(@"stems: the next song is come into at its beginning, as %@", result.karaokeLines.count ? @"its lyrics say no better" : @"it has no lyrics to go by");
        done(at);
    });
}
