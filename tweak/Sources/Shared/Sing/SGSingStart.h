// Where a song is best come into from another one: where its beat drops, as a rule on its first chorus, rather than at its first second.
// Told from Spotify's own analysis of it (SGSingDrop.h) and from its lyrics (Shared/LyricsSources/): the parts they name, or else the lines
// that come again.
#import <Foundation/Foundation.h>
@class SGKaraokeLine;

// Seconds into the song at which its first chorus is sung, NAN where nothing says; and its choruses where they are named, in seconds.
double SGSingChorusIn(NSArray<SGKaraokeLine *> *lines, NSArray<NSNumber *> **named);
// Seconds into the track, half a bar before that place, so the bar it begins on follows; 0 for its beginning, where nothing says better.
// `done` on the main queue, again where it is told better a while later. Main thread.
void SGSingFindStart(NSString *trackURI, void (^done)(double seconds));
