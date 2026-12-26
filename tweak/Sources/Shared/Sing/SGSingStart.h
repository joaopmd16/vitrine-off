// Where a song is best come into from another one: its first chorus, where the beat and the voice are both there, rather than its
// first second. Told from its lyrics (Shared/LyricsSources/): the parts they name, or else the lines that come again.
#import <Foundation/Foundation.h>
@class SGKaraokeLine;

// Seconds into the song, a little before that place, so a bar's first beat follows; 0 for its beginning, where nothing says better.
double SGSingStartIn(NSArray<SGKaraokeLine *> *lines);
// The same for a track, once its lyrics are in, which are asked for. `done` on the main queue, once. Main thread.
void SGSingFindStart(NSString *trackURI, void (^done)(double seconds));
