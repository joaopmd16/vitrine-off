#import "SGSingDrop.h"

static double number(id from, NSString *key) {
    id value = [from isKindOfClass:NSDictionary.class] ? from[key] : nil;
    return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : NAN;
}

static NSArray *listOf(NSDictionary *analysis, NSString *key) {
    id list = [analysis isKindOfClass:NSDictionary.class] ? analysis[key] : nil;
    return [list isKindOfClass:NSArray.class] ? list : nil;
}

double SGSingDropIn(NSDictionary *analysis, NSArray<NSNumber *> *choruses, double soonest, double latest, double *bar) {
    NSArray *bars = listOf(analysis, @"bars"), *segments = listOf(analysis, @"segments");
    enum { kMost = 1200 };   // half seconds: ten minutes
    float powers[kMost] = {0}, times[kMost] = {0}, *power = powers, *lasts = times;
    int count = 0;
    for (id segment in segments) {
        double start = number(segment, @"start"), length = number(segment, @"duration"), loud = number(segment, @"loudness_max"), begins = number(segment, @"loudness_start");
        if (isnan(start) || isnan(length) || isnan(loud) || start < 0 || length <= 0) continue;
        // Nearer to what is heard of it than its loudest moment alone.
        double level = pow(10, (isnan(begins) ? loud : 0.7 * loud + 0.3 * begins) / 10), to = fmin(start + length, kMost / 2);
        for (double at = start; at < to;) {
            int slot = (int)(at * 2);
            double part = fmin(to, (slot + 1) / 2.0) - at;
            if (part <= 0) break;
            power[slot] += (float)(level * part), lasts[slot] += (float)part;
            at += part;
            count = MAX(count, slot + 1);
        }
    }
    if (count < 60 || bars.count < 16) return -1;
    double (^loudness)(double, double) = ^double(double from, double to) {
        double sum = 0, all = 0;
        for (int i = MAX(0, (int)(from * 2)); i < MIN(count, (int)(to * 2)); i++) sum += power[i], all += lasts[i];
        return all > 0 ? 10 * log10(sum / all + 1e-9) : -90;
    };
    // As loud as its loudest eight seconds, near enough.
    double top = -90;
    for (double at = 0; at + 8 < count / 2.0; at += 2) top = fmax(top, loudness(at, at + 8));
    double best = -1, most = 2.2, lastsFor = 0;   // less than that is no drop
    for (id one in bars) {
        double at = number(one, @"start"), length = number(one, @"duration");
        if (isnan(at) || isnan(length) || at < soonest || at > latest) continue;
        double after = loudness(at, at + 8), rise = after - loudness(at - 4, at), like = fmin(rise, 9) - 1.2 * fmax(0, top - after - 1);
        // Where a part of the song begins it is likelier, and where its chorus is sung, a line of which may begin before the bar.
        for (id section in listOf(analysis, @"sections")) if (fabs(number(section, @"start") - at) < 0.7 * length) like += 1.5;
        for (NSNumber *chorus in choruses) if (at - chorus.doubleValue > -0.6 * length && at - chorus.doubleValue < 0.8 * length) like += 4;
        if (like > most) most = like, best = at, lastsFor = length;
    }
    if (bar) *bar = lastsFor;
    return best;
}
