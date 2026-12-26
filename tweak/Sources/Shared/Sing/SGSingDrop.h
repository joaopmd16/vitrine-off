// Where a song's beat drops, out of Spotify's analysis of it: the bar from which on it is a good deal louder than it was, and about as
// loud as it gets. Foundation alone, any thread.
#import <Foundation/Foundation.h>

// `analysis`, the JSON with its `bars`, `sections` and `segments`; `choruses`, where its lyrics have those, in seconds, which count for it.
// The seconds of that bar's first beat, from `soonest` to `latest`; -1 with none to tell. `bar`, how long it is there.
double SGSingDropIn(NSDictionary *analysis, NSArray<NSNumber *> *choruses, double soonest, double latest, double *bar);
