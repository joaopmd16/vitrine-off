// The player's mix: a mic in the footer's row, its quick slider, and the card with the song's parts, two or, under Feature Beta, four
// (Shared/Sing/SGSingMix.h). A tap turns Karaoke on when it is off and brings up the quick slider, the vocals from gone
// to alone, over the glyph; a tap while the slider is up puts it away. A hold brings up the card, a Liquid Glass sheet
// with presets, a fader for each part and the switch that turns it all off. Turning off keeps the mix for the next time.
//     PlayerMixButton.m   the glyph and the quick slider
//     PlayerMixSheet.m    the card
//     PlayerMixSlider.m   the horizontal slider in the title row and beside the lyrics
// Threading: main thread only.
#import <UIKit/UIKit.h>
#import "Shared/Sing/Sing.h"

@class SGRGlyphButton;

// Whether the player's rows show the mic: on until switched off on the Player page, never where Sing cannot run.
#define SGRKeyPlayerMix @"spotifyglass.redesign.player.mix"
BOOL SGRPlayerMixShown(void);
// Posted on the main thread after that switch changed: the rows lay out again.
extern NSNotificationName const SGRPlayerMixShownDidChangeNotification;

// A mic for one of the player's rows, the size and color of the glyphs beside it at `pointSize`, lit in the accent
// while Karaoke is on, with its taps, hold, slider and VoiceOver its own. The row only places it. Each row makes one and keeps it.
SGRGlyphButton *SGRPlayerMakeMixButton(CGFloat pointSize);
// Puts any quick slider away: the row is about to go, or something is about to cover it.
void SGRPlayerMixPutSliderAway(void);
// Whether one is up: its touches are not on the player, whose lyrics would fade the controls under the finger.
BOOL SGRPlayerMixSliderUp(void);
// SGRPlayerLitColor has another answer: the lit mics take it.
void SGRPlayerMixLitColorChanged(void);

// The horizontal slider: the vocals alone at the left, the song as it is in the middle, the rest alone at the right. Whoever
// has it places it, 44 pt tall. `glass` puts it on a capsule of glass; without it, it is bare.
@interface SGRMixSlider : UIView
- (instancetype)initWithGlass:(BOOL)glass;
@property (nonatomic) BOOL tucked;   // gone, its glass by its effect, in the caller's animation
- (void)refresh;
@end
// The level was moved at one of the sliders or in the card, which announces nothing: the others on screen follow.
void SGRPlayerMixLevelChanged(void);
void SGRPlayerMixRefreshSliders(void);   // the horizontal ones alone
// The stem mode's button for the header (PlayerMashup.m), its taps its own.
SGRGlyphButton *SGRPlayerMakeMashupButton(void);
UIImage *SGRMashupSign(void);                  // the two circles that cross, a template
// The stem mode's bar (PlayerStemBar.m): the song's stretch, with the next song's cover where that one comes in. Told where the
// sound is ten times a second.
@interface SGRStemBar : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIImage *nextCover;
@property (nonatomic, copy) NSString *nextName;   // nil with no next song: no mark
@property (nonatomic, strong) UIColor *nextColor;
- (void)showBar:(SGSingStemBar)bar paused:(BOOL)paused;
@end
// The stem mode in the cover's place (PlayerStems.m): on or off; laid out with the player's view, nil for the one laid out last, and
// put away while the lyrics are open; and looked at again.
void SGRPlayerStemsTurn(BOOL on);
void SGRPlayerStemsLayout(UIView *host);
void SGRPlayerStemsRefresh(void);
// The disc of the song that plays, for the cover's stand-in as the player opens and closes (PlayerMorph.x), CGRectNull with none;
// and out of sight while that flies.
CGRect SGRPlayerStemsDiscIn(UIView *view);
void SGRPlayerStemsSetDiscHidden(BOOL hidden);
void SGRPlayerStemsToggleParts(void);
// Its options (PlayerStemOptions.m): transition, key, beat, and the parts of a mashup.
void SGRPlayerStemOptionsPresent(UIView *anchor);
// Spotify's controls and title faded under the stem mode's own, on every layout pass, or back; answers the header's row, which
// stays, in the player's coordinates, CGRectNull with none (PlayerLyrics.x).
CGRect SGRPlayerStemsFade(BOOL faded);
// The stem mode offered at all or not, from the player's menu: off, its button, the mic and the sliders are gone and Karaoke
// with them, until it is on again.
BOOL SGRPlayerStemMode(void);
void SGRPlayerSetStemMode(BOOL on);
// Whether Karaoke can be on; if not, it says what stands in the way, with the way past it.
BOOL SGRPlayerMixReady(void);

// The card over `anchor`'s window. Does nothing when it is up already.
void SGRPlayerMixPresent(UIView *anchor);
