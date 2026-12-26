#import "SGSingStart.h"
#import "Core/SGCore.h"
#import "SGSingDrop.h"
#import "SGSingMashup.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/SpotifyMetadata/SpotifyMetadata.h"

static const double kSoonest = 12, kLatest = 0.6, kLeft = 75;   // seconds in at the soonest; at the latest so much of the song, and so many seconds before its last line
static const double kBefore = 1.1;                              // half a bar and a little
static const double kLongIntro = 14;                            // before the first line, longer than which it is passed over

static NSString *plain(SGKaraokeLine *line) {
    NSMutableString *all = [NSMutableString string];
    for (SGKaraokeWord *word in line.words) [all appendString:word.text ?: @""];
    NSArray<NSString *> *pieces = [all.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet];
    return [pieces componentsJoinedByString:@""];
}

double SGSingChorusIn(NSArray<SGKaraokeLine *> *lines, NSArray<NSNumber *> **named) {
    NSMutableArray<SGKaraokeLine *> *sung = [NSMutableArray array];
    for (SGKaraokeLine *line in SGKaraokeInTimeOrder(lines)) if (line.timing != SGKaraokeTimingNone && plain(line).length) [sung addObject:line];
    if (sung.count < 6) return NAN;
    const double ends = sung.lastObject.start / 1000.0, latest = fmin(kLatest * ends, ends - kLeft);
    BOOL (^fits)(double) = ^BOOL(double at) { return at >= kSoonest && at <= latest; };
    NSMutableArray<NSNumber *> *choruses = [NSMutableArray array];
    for (NSValue *chorus in SGLyricsChoruses(sung)) [choruses addObject:@(chorus.rangeValue.location / 1000.0)];
    if (named) *named = choruses;
    for (NSNumber *at in choruses) if (fits(at.doubleValue)) return at.doubleValue;
    // No part is named: the longest run of lines that is sung again later, where it is sung first.
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (SGKaraokeLine *line in sung) [words addObject:plain(line)];
    double best = NAN;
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
    if (!isnan(best)) return best;
    double first = sung.firstObject.start / 1000.0;
    return first > kLongIntro && fits(first) ? first : NAN;
}

static double startOf(NSDictionary *analysis, NSArray<SGKaraokeLine *> *lines) {
    NSArray<NSNumber *> *named = nil;
    const double chorus = lines.count ? SGSingChorusIn(lines, &named) : NAN;
    NSDictionary *track = [analysis isKindOfClass:NSDictionary.class] ? analysis[@"track"] : nil;
    NSNumber *lasts = [track isKindOfClass:NSDictionary.class] ? track[@"duration"] : nil;
    const double duration = [lasts isKindOfClass:NSNumber.class] ? lasts.doubleValue : 0;
    NSArray<NSNumber *> *choruses = named.count ? named : isnan(chorus) ? @[] : @[@(chorus)];
    double bar = 0, drop = duration > 0 ? SGSingDropIn(analysis, choruses, kSoonest, fmin(kLatest * duration, duration - kLeft), &bar) : -1;
    if (drop > 0) {
        SGLog(@"stems: the next song is come into at %.1f s, where Spotify's analysis has its beat drop%@", drop, isnan(chorus) ? @"" : [NSString stringWithFormat:@" (its chorus is sung from %.1f s on)", chorus]);
        return fmax(0, drop - fmax(0.45 * bar, 0.6));
    }
    if (!isnan(chorus)) {
        SGLog(@"stems: the next song is come into at %.1f s, by its lyrics%@", chorus, duration > 0 ? @"" : @" (Spotify has no analysis of it)");
        return fmax(0, chorus - kBefore);
    }
    SGLog(@"stems: the next song is come into at its beginning: neither its analysis (%@) nor its lyrics (%lu lines) say better", duration > 0 ? @"there" : @"none", (unsigned long)lines.count);
    return 0;
}

void SGSingFindStart(NSString *trackURI, void (^done)(double seconds)) {
    NSString *trackID = [trackURI hasPrefix:@"spotify:track:"] ? [trackURI componentsSeparatedByString:@":"].lastObject : nil;
    if (!trackID.length) {
        done(0);
        return;
    }
    SGSpotifyJSON([NSString stringWithFormat:@"audio-attributes/v1/audio-analysis/%@?format=json", trackID], ^(id json, NSInteger status) {
        NSDictionary *analysis = [json isKindOfClass:NSDictionary.class] ? json : nil;
        if (!analysis) SGLog(@"stems: no analysis of the next song from Spotify (status %ld)", (long)status);
        if (!SGLyricsEnabled()) {
            done(startOf(analysis, nil));
            return;
        }
        // By the analysis alone until the lyrics are in, which can take their sources a while.
        if (analysis) done(startOf(analysis, nil));
        SGSingNameTrack(trackURI);
        SGLyricsFetch(trackID, ^(SGLyricsResult *result) { done(startOf(analysis, result.synced ? result.karaokeLines : nil)); });
    });
}
