// Picking lines of the playing song's lyrics and sharing them as a card: from a hold on a line
// (SGRKaraokeView.m) and from the redesigned player's ⋯ (Redesigned/Player/PlayerMenu.m). Main thread.
#import <UIKit/UIKit.h>

@class SGKaraokeLine;

// Whether the playing song's lines have come.
BOOL SGRShareLyricsAvailable(void);
// The sheet over anchor's window, with `lines` (nil for the playing song's) and `held` already ticked and scrolled
// to; nil for none.
void SGRShareLyricsPresent(UIView *anchor, NSArray<SGKaraokeLine *> *lines, SGKaraokeLine *held);
