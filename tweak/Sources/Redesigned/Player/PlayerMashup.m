// The stem mode's button in the player's header (PlayerHeader.x places it): two circles that cross, the two songs. A tap turns the
// cover into the discs (PlayerStems.m), and another brings it back; it is lit while the mode is on (Sing.h).
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Sing/Sing.h"
#import "Shared/Sing/SGSingMix.h"
#import "Player.h"
#import "PlayerMix.h"

static NSString *const kTold = @"spotifyglass.redesign.player.stems.told";

UIImage *SGRMashupSign(void) {
    CGSize size = CGSizeMake(24, 16);
    UIImage *drawn = [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect left = CGRectMake(1, 1, 14, 14), right = CGRectMake(9, 1, 14, 14);
        [UIColor.blackColor setStroke];
        for (NSValue *circle in @[[NSValue valueWithCGRect:left], [NSValue valueWithCGRect:right]]) {
            UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:circle.CGRectValue];
            path.lineWidth = 1.8;
            [path stroke];
        }
        // Where they cross, both songs at once.
        [[UIBezierPath bezierPathWithOvalInRect:left] addClip];
        [[UIBezierPath bezierPathWithOvalInRect:right] addClip];
        [UIColor.blackColor setFill];
        [context fillRect:CGRectMake(0, 0, size.width, size.height)];
    }];
    return [drawn imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static void tell(NSString *message, NSString *action, void (^then)(void)) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Stem mode") message:message preferredStyle:UIAlertControllerStyleAlert];
    if (action) [alert addAction:[UIAlertAction actionWithTitle:action style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { then(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:action ? SGL(@"Cancel") : SGL(@"OK") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

@interface SGRMashupButton : SGRGlyphButton
- (void)setUp;
@end

@implementation SGRMashupButton

- (void)setUp {
    self.glyph.image = SGRMashupSign();
    [self.glyph sizeToFit];
    __weak SGRMashupButton *weakSelf = self;
    self.onTap = ^{ [weakSelf tappedMashup]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:SGSingMashupDidChangeNotification object:nil];
    [self refresh];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self refresh];
}

- (void)refresh {
    if (SGSingMashupFailed()) {
        // Each player has a button of its own: the one on screen says it, and stopping it clears it for all.
        if (!self.window) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!SGSingMashupFailed()) return;
            // Another output (Bluetooth, the speaker) at another rate: it begins again by itself. Failing right after that, it says so.
            static CFAbsoluteTime again;
            if (CFAbsoluteTimeGetCurrent() - again > 5) {
                again = CFAbsoluteTimeGetCurrent();
                SGSingMashupTurn(NO);
                SGSingMashupTurn(YES);
                return;
            }
            SGRPlayerStemsTurn(NO);
            tell(SGL(@"Could not get enough of this song. Let it play and try again."), nil, nil);
        });
        return;
    }
    BOOL on = SGSingMashupNow() != SGSingMashupOff;
    UIColor *tint = on ? SGRPlayerLitColor() : UIColor.whiteColor;
    if (![self.glyph.tintColor isEqual:tint]) self.glyph.tintColor = tint;
    self.accessibilityValue = on ? SGL(@"On") : SGL(@"Off");
}

- (void)tappedMashup {
    if (SGSingMashupNow() != SGSingMashupOff) {
        SGRPlayerStemsTurn(NO);
        return;
    }
    // The stem mode is the four parts: Feature Beta comes on with it and goes with it (SGRPlayerStemsTurn). Without its model here, the
    // card that follows has the download.
    SGSingMixSetBeta(YES);
    if (!SGRPlayerMixReady()) return;
    if (SGRPlayerLyricsOpen()) SGRPlayerToggleLyrics();
    if (SGFlag(kTold, NO)) {
        SGRPlayerStemsTurn(YES);
        return;
    }
    tell(SGL(@"The song becomes a disc, and its bar shows where the next one comes in. There the two are mixed on the beat until the new one is alone. The button on the disc mixes them now, and a finger resting on a disc plays only that song."),
         SGL(@"Start"), ^{
        SGSetEnabled(kTold, YES);
        SGRPlayerStemsTurn(YES);
    });
}

@end

SGRGlyphButton *SGRPlayerMakeMashupButton(void) {
    SGRMashupButton *button = [SGRMashupButton buttonWithSymbol:@"circle" pointSize:17 title:SGL(@"Stem mode")];
    [button setUp];
    return button;
}
