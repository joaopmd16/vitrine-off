// The mashup's button in the player's header (PlayerHeader.x places it): two circles that cross, the two songs. A tap
// starts it, with a ring for the bars coming in, and brings up its sheet (PlayerMashupSheet.m), as every tap after does; it is
// lit while songs are mashed (Sing.h).
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Sing/Sing.h"
#import "Player.h"
#import "PlayerMix.h"

static NSString *const kTold = @"spotifyglass.redesign.player.mashup.told";
static const CGFloat kRingSide = 40, kRingWidth = 2;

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
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Mashup (beta)") message:message preferredStyle:UIAlertControllerStyleAlert];
    if (action) [alert addAction:[UIAlertAction actionWithTitle:action style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { then(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:action ? SGL(@"Cancel") : SGL(@"OK") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

@interface SGRMashupButton : SGRGlyphButton
- (void)setUp;
@end

@implementation SGRMashupButton {
    CAShapeLayer *_ring;
    SGSingMashupState _shown;
}

- (void)setUp {
    self.glyph.image = SGRMashupSign();
    [self.glyph sizeToFit];
    _ring = [CAShapeLayer layer];
    _ring.fillColor = UIColor.clearColor.CGColor;
    _ring.lineWidth = kRingWidth;
    _ring.lineCap = kCALineCapRound;
    _ring.bounds = CGRectMake(0, 0, kRingSide, kRingSide);
    _ring.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(kRingSide / 2, kRingSide / 2) radius:(kRingSide - kRingWidth) / 2
                                            startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES].CGPath;
    _ring.strokeEnd = 0;
    _ring.opacity = 0;
    __weak SGRMashupButton *weakSelf = self;
    self.onTap = ^{ [weakSelf tappedMashup]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:SGSingMashupDidChangeNotification object:nil];
    [self refresh];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_ring.superlayer != self.layer) [self.layer addSublayer:_ring];   // over the glass the header puts in
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ring.position = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    [CATransaction commit];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self refresh];
}

- (void)refresh {
    SGSingMashupState state = SGSingMashupNow();
    if (SGSingMashupFailed()) {
        // Each player has a button of its own: the one on screen says it, and stopping it clears it for all.
        if (!self.window) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!SGSingMashupFailed()) return;
            SGSingMashupTurn(NO);
            tell(SGL(@"Could not get enough of this song. Let it play and try again."), nil, nil);
        });
        return;
    }
    UIColor *lit = SGRPlayerLitColor(), *tint = state == SGSingMashupOn ? lit : UIColor.whiteColor;
    if (![self.glyph.tintColor isEqual:tint]) self.glyph.tintColor = tint;
    _ring.strokeColor = lit.CGColor;
    _ring.strokeEnd = state == SGSingMashupGathering ? SGSingMashupProgress() : 1;
    _ring.opacity = state == SGSingMashupGathering ? 1 : 0;
    if (state == SGSingMashupOn && _shown == SGSingMashupGathering && self.window) {
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    }
    _shown = state;
    self.accessibilityValue = state == SGSingMashupOff ? SGL(@"Off") : state == SGSingMashupOn ? SGL(@"On")
        : [NSString stringWithFormat:@"%.0f%%", SGSingMashupProgress() * 100];
}

- (void)tappedMashup {
    if (SGSingMashupNow() != SGSingMashupOff) {
        SGRPlayerMashupPresent(self);
        return;
    }
    if (!SGRPlayerMixReady()) return;
    if (SGFlag(kTold, NO)) {
        [self begin];
        return;
    }
    __weak SGRMashupButton *weakSelf = self;
    tell(SGL(@"Takes eight bars of this song without the vocals, then goes on to the next one in your queue and plays its vocals over them, on the same beat. The discs then choose each part."),
         SGL(@"Start"), ^{
        SGSetEnabled(kTold, YES);
        [weakSelf begin];
    });
}

- (void)begin {
    SGRPlayerMashupBegin();
    // After the alert, if it was asked there, has gone.
    __weak SGRMashupButton *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
        SGRMashupButton *button = weakSelf;
        if (button) SGRPlayerMashupPresent(button);
    });
}

@end

SGRGlyphButton *SGRPlayerMakeMashupButton(void) {
    SGRMashupButton *button = [SGRMashupButton buttonWithSymbol:@"circle" pointSize:17 title:SGL(@"Mashup")];
    [button setUp];
    return button;
}
