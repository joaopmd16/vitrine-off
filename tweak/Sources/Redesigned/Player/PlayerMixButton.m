// The mic in the player's rows and its quick slider (PlayerMix.h). It does what the lyrics' mic does
// (Redesigned/Lyrics/SGRSingButton.m) without glass of its own, as the glyphs beside it have none, and with the hands
// swapped: a tap brings the slider up, a hold the card.
//
// The slider stands over the volume row and the controls, outside the footer's bounds, where UIKit would look for no
// touch, and inside the list whose pan closes the player. So it goes on the button's window instead, on a clear view of
// the window's size that takes touches only on the capsule. No recognizer of the player's is above it there, and no pass
// of the player's (the lyrics' overlay keeps itself on top) can cover it. A sheet's own container goes over it. On the
// landscape screen the window is that screen's own.
//
// It goes 2.5 s after the last touch, at a touch anywhere else (which still reaches what it was meant for), as the
// player opens or closes, as the window changes size, as the app leaves the front, and with its button.
#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Core/SGLanguage.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Sing/Sing.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Player.h"
#import "PlayerMix.h"

NSNotificationName const SGRPlayerMixShownDidChangeNotification = @"SGRPlayerMixShownDidChange";

static const CGFloat kTouch = 44, kRingSide = 38, kRingWidth = 2;
// The lyrics' capsule, mark and label (SGRSingButton.m) on the same measures, but nearer its glyph: with no glass on the
// glyph there are no two shapes to keep apart.
static const CGFloat kPanelWidth = 44, kPanelHeight = 168, kPanelLeast = 110, kPanelGap = 8, kEdge = 8;
static const CGFloat kPanelEnterScale = 0.95, kMarkWidth = 14;
// The level's own capsule over the slider's: it stands over the song's title, where bare words could not be read.
static const CGFloat kLevelGap = 8, kLevelHeight = 24, kLevelSide = 10;
static const NSTimeInterval kPanelStays = 2.5;
static const float kLevelStep = 0.05f;
// As sung (1) holds the thumb this close either side, as on the lyrics' slider.
static const float kAsSungCatch = 0.08f;
static char kPanelGlassKey, kLevelGlassKey;

BOOL SGRPlayerMixShown(void) {
    return SGEnabled(SGRKeyPlayerMix) && SGSingOSSupported() && SGEnabled(SGKeyStemMode);
}

BOOL SGRPlayerStemMode(void) {
    return SGEnabled(SGKeyStemMode);
}

void SGRPlayerSetStemMode(BOOL on) {
    if (on == SGEnabled(SGKeyStemMode)) return;
    if (!on) {
        SGRPlayerStemsTurn(NO);
        SGSetSingOn(NO);
        SGRPlayerMixPutSliderAway();
    }
    SGSetEnabled(SGKeyStemMode, on);
    [NSNotificationCenter.defaultCenter postNotificationName:SGRPlayerMixShownDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter postNotificationName:SGSingButtonDidChangeNotification object:nil];
}

#pragma mark - where the slider stands

// Sees where each touch in the window lands and takes none: it fails at once, before anything waits for it.
@interface SGRMixTouches : UIGestureRecognizer <UIGestureRecognizerDelegate>
@property (nonatomic, copy) void (^touched)(UIView *view);
@end

@implementation SGRMixTouches
- (instancetype)init {
    if (!(self = [super initWithTarget:nil action:nil])) return nil;
    self.delegate = self;
    self.cancelsTouchesInView = NO;
    self.delaysTouchesBegan = NO;
    self.delaysTouchesEnded = NO;
    return self;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        if (self.touched) self.touched(touch.view);
    }
    self.state = UIGestureRecognizerStateFailed;
}
@end

// The capsule. Were Spotify to put a pan on the window itself, the slider's drag is still not for it.
@interface SGRMixPanel : UIView
@end

@implementation SGRMixPanel
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if ([recognizer isKindOfClass:UIPanGestureRecognizer.class] && ![recognizer.view isDescendantOfView:self]) return NO;
    return [super gestureRecognizerShouldBegin:recognizer];
}
@end

// As large as the window, and there for touches only where the capsule is.
@interface SGRMixHost : UIView
@property (nonatomic, copy) void (^touched)(UIView *view);
@property (nonatomic, copy) void (^resized)(void);
@end

@implementation SGRMixHost {
    SGRMixTouches *_touches;
    CGSize _size;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}

- (void)willMoveToWindow:(UIWindow *)window {
    [super willMoveToWindow:window];
    [_touches.view removeGestureRecognizer:_touches];
    _size = CGSizeZero;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) return;
    if (!_touches) {
        _touches = [SGRMixTouches new];
        __weak SGRMixHost *weakSelf = self;
        _touches.touched = ^(UIView *view) {
            SGRMixHost *host = weakSelf;
            if (host.touched) host.touched(view);
        };
    }
    [self.window addGestureRecognizer:_touches];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    BOOL turned = _size.width > 0 && !CGSizeEqualToSize(size, _size);
    _size = size;
    if (!turned) return;
    // Out of the layout pass, since it takes this view out of the window.
    __weak SGRMixHost *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SGRMixHost *host = weakSelf;
        if (host.resized) host.resized();
    });
}

@end

#pragma mark - words

// SGSingLevelText's words in the app language.
static NSString *levelText(float level) {
    if (level > 1.001f && level < 1.999f) return [NSString stringWithFormat:SGL(@"Backing %.0f%%"), (2 - level) * 100];
    return SGL(SGSingLevelText(level));
}

static void tell(NSString *message, NSString *action, void (^then)(void)) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Karaoke") message:message preferredStyle:UIAlertControllerStyleAlert];
    if (action) [alert addAction:[UIAlertAction actionWithTitle:action style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { then(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:action ? SGL(@"Cancel") : SGL(@"OK") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

// Whether Karaoke can be on; what stands in the way is said, with the way past it, as the lyrics' mic says it.
BOOL SGRPlayerMixReady(void) {
    switch (SGSingCurrentState()) {
        case SGSingStateUnavailable:
            tell(SGSingMissing(), nil, nil);
            return NO;
        case SGSingStateNoModel: {
            NSString *offer = [NSString stringWithFormat:SGL(@"Karaoke turns the vocals down with a voice model that runs on this iPhone. Download it now (%@)? It is best over Wi-Fi."),
                               SGSingModelSizeText()];
            NSString *error = SGSingModelError();
            if (error) offer = [[NSString stringWithFormat:SGL(@"The last try failed: %@\n\n"), error] stringByAppendingString:offer];
            tell(offer, SGL(@"Download"), ^{
                SGSingDownloadModel();
                // Downloaded for the mic, so the mic is on once it is in.
                SGSetSingOn(YES);
            });
            return NO;
        }
        case SGSingStateDownloading:
            tell(SGSingStatusDetail(), SGL(@"Stop the download"), ^{ SGSingCancelModelDownload(); });
            return NO;
        case SGSingStateFailed:
            tell(SGSingStatusDetail(), SGL(@"Turn off"), ^{ SGSetSingOn(NO); });
            return NO;
        default:
            return YES;
    }
}

#pragma mark - the button

@interface SGRMixButton : SGRGlyphButton
- (void)setUp;
- (void)putAwayAnimated:(BOOL)animated;
- (void)putAwayWhenFree;
- (void)singChanged;
@end

// The button whose slider is up: one at a time, whichever rows have a mic.
static __weak SGRMixButton *sg_up;
static NSHashTable<SGRMixButton *> *sg_buttons;   // every mic there is, held weakly

@implementation SGRMixButton {
    CAShapeLayer *_ring;
    BOOL _ringShown, _turns;
    SGRMixHost *_host;
    SGRMixPanel *_panel;
    UIView *_base;       // under Reduce Transparency: the capsule stands over controls, so its solid shape is opaque
    UISlider *_slider;
    UIView *_mark;       // across the track at As sung
    UIView *_levelBox;   // the level's capsule, _level in it
    UILabel *_level;
    UISelectionFeedbackGenerator *_feedback;
    BOOL _caught;        // the thumb is held at As sung
    NSTimer *_hide;
    BOOL _shown, _leaves;   // _leaves: it goes as the finger on it lifts
}

// After the Kit's own maker, which gives the button its glyph.
- (void)setUp {
    __weak SGRMixButton *weakSelf = self;
    self.onTap = ^{ [weakSelf tappedMic]; };
    // At accessibility text sizes the large content viewer would take the hold, which is the card's.
    self.showsLargeContentViewer = NO;
    // VoiceOver has the mic as one adjustable button: the slider goes on a timer, which a swipe never holds open.
    self.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitAdjustable;
    [self addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)]];

    _ring = [CAShapeLayer layer];
    _ring.fillColor = UIColor.clearColor.CGColor;
    _ring.lineWidth = kRingWidth;
    _ring.lineCap = kCALineCapRound;
    _ring.opacity = 0;
    _ring.bounds = CGRectMake(0, 0, kRingSide, kRingSide);
    _ring.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(kRingSide / 2, kRingSide / 2) radius:(kRingSide - kRingWidth) / 2
                                            startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES].CGPath;
    [self.layer addSublayer:_ring];

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(singChanged) name:SGSingChangedNotification object:nil];
    [center addObserver:self selector:@selector(singChanged) name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(willResignActive) name:UIApplicationWillResignActiveNotification object:nil];
    SGRObservePlayerTransition(self, ^(id owner) { [(SGRMixButton *)owner putAwayAnimated:YES]; }, nil);
    if (!sg_buttons) sg_buttons = [NSHashTable weakObjectsHashTable];
    [sg_buttons addObject:self];
    [self refresh];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_hide invalidate];
    [_host removeFromSuperview];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGPoint middle = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    if (CGPointEqualToPoint(_ring.position, middle)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ring.position = middle;
    [CATransaction commit];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (_shown && self.window != _host.window) [self putAwayAnimated:NO];
    if (self.window) [self refresh];
}

- (void)willResignActive {
    [self putAwayAnimated:NO];
}

#pragma mark what Sing is doing

// Off screen it is not kept up to date: it asks as it comes back into a window.
- (void)singChanged {
    if (self.window) [self refresh];
}

- (void)refresh {
    // The slider may have been moved elsewhere (the card, the lyrics' mic), or Karaoke switched off there.
    if (_shown && !SGSingOn()) [self putAwayAnimated:YES];
    if (_shown && !_slider.tracking && fabsf(_slider.value - SGSingLevel()) > 0.001f) {
        _slider.value = SGSingLevel();
        [self showLevel];
    }

    NSString *symbol = @"mic.fill";
    UIColor *tint = SGRPlayerLitColor();
    double progress = -1;   // a ring at a fraction; 2 for a turning one, -1 for none
    switch (SGSingCurrentState()) {
        case SGSingStateUnavailable: symbol = @"mic.slash"; tint = SGRTertiary(); break;
        case SGSingStateNoModel:
        case SGSingStateOff: symbol = @"mic"; tint = SGRSecondary(); break;
        case SGSingStateDownloading:
            // Offline, the ring stays where the download stopped and the glyph says why.
            symbol = SGSingModelWaitingForNetwork() ? @"wifi.slash" : @"arrow.down";
            tint = SGRSecondary();
            progress = SGSingModelProgress();
            break;
        case SGSingStatePreparing:
        case SGSingStateBuffering: progress = 2; break;
        case SGSingStateWaiting:
        case SGSingStateSinging: break;
        case SGSingStateBehind: symbol = @"tortoise.fill"; break;
        case SGSingStateHot: symbol = @"thermometer.high"; tint = UIColor.systemOrangeColor; break;
        case SGSingStateFailed: symbol = @"exclamationmark.triangle.fill"; tint = UIColor.systemYellowColor; break;
    }
    // While the player opens or closes the row comes and goes as one, so nothing in it animates.
    BOOL animated = self.window && !SGRPlayerIsTransitioning();
    SGRGlyphView *glyph = self.glyph;
    if (![glyph.symbol isEqualToString:symbol]) {
        [glyph setSymbol:symbol animated:animated];
        // Another symbol has another size, which the button's layout gives the glyph around the same middle.
        [self setNeedsLayout];
    }
    if (![glyph.tintColor isEqual:tint]) {
        if (animated) SGRAnimate(SGRMotionFade, ^{ glyph.tintColor = tint; }, nil);
        else glyph.tintColor = tint;
    }

    // A turning ring under Reduce Motion is a quarter of one standing still.
    _ringShown = progress >= 0;
    _turns = progress > 1 && !SGRReduceMotion();
    [CATransaction begin];
    [CATransaction setDisableActions:progress > 1 || !animated];
    if (_ringShown) {
        _ring.strokeColor = tint.CGColor;
        _ring.strokeEnd = progress > 1 ? 0.25 : progress;
    }
    [CATransaction commit];
    [self showRing];
}

// The ring fades rather than popping, and a turning one turns until it is gone.
- (void)showRing {
    if (_ringShown && _turns) {
        if (![_ring animationForKey:@"turn"]) {
            CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
            turn.fromValue = @0;
            turn.toValue = @(2 * M_PI);
            turn.duration = 1;
            turn.repeatCount = HUGE_VALF;
            turn.removedOnCompletion = NO;
            turn.preferredFrameRateRange = CAFrameRateRangeMake(30, 120, 60);
            [_ring addAnimation:turn forKey:@"turn"];
        }
    } else if (_ringShown || _ring.opacity == 0) {
        [_ring removeAnimationForKey:@"turn"];
    }
    float opacity = _ringShown ? 1 : 0;
    if (_ring.opacity == opacity) return;
    CAShapeLayer *ring = _ring;
    [CATransaction begin];
    [CATransaction setAnimationDuration:SGRCrossfade];
    [CATransaction setCompletionBlock:^{
        if (ring.opacity == 0) [ring removeAnimationForKey:@"turn"];
    }];
    ring.opacity = opacity;
    [CATransaction commit];
}

#pragma mark VoiceOver

- (NSString *)accessibilityValue {
    return [NSString stringWithFormat:@"%@. %@: %@", SGL(SGSingStatusText()), SGL(@"Vocals"), levelText(SGSingLevel())];
}

// Two of the slider's steps at a time, so the whole range is twenty swipes.
- (void)accessibilityIncrement {
    [self stepLevel:1];
}

- (void)accessibilityDecrement {
    [self stepLevel:-1];
}

- (void)stepLevel:(int)direction {
    SGSetSingLevel(roundf((SGSingLevel() + direction * 2 * kLevelStep) / kLevelStep) * kLevelStep);
    if (!_shown) return;
    _slider.value = SGSingLevel();
    [self showLevel];
    [self letGo];
}

- (NSArray<UIAccessibilityCustomAction *> *)accessibilityCustomActions {
    __weak SGRMixButton *weakSelf = self;
    UIAccessibilityCustomAction *mix = [[UIAccessibilityCustomAction alloc] initWithName:SGL(@"Mix") actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
        [weakSelf openCard];
        return YES;
    }];
    UIAccessibilityCustomAction *power = [[UIAccessibilityCustomAction alloc] initWithName:SGSingOn() ? SGL(@"Turn off") : SGL(@"Turn on")
                                                                             actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
        if (SGSingOn()) SGSetSingOn(NO);
        else if (SGRPlayerMixReady()) SGSetSingOn(YES);
        return YES;
    }];
    return @[mix, power];
}

#pragma mark the tap and the hold

- (void)tappedMic {
    if (_shown) {
        [self putAwayAnimated:YES];
        return;
    }
    if (!SGRPlayerMixReady()) return;
    if (!SGSingOn()) SGSetSingOn(YES);
    [self showSlider];
}

- (void)held:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    [self openCard];
}

- (void)openCard {
    [self putAwayAnimated:YES];
    SGRPlayerMixPresent(self);
}

#pragma mark the slider

- (void)makeSlider {
    __weak SGRMixButton *weakSelf = self;
    _host = [SGRMixHost new];
    _host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _host.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _host.accessibilityElementsHidden = YES;   // the mic itself is the adjustable
    _host.touched = ^(UIView *view) { [weakSelf touchLanded:view]; };
    _host.resized = ^{ [weakSelf putAwayAnimated:NO]; };

    _panel = [SGRMixPanel new];
    _panel.layer.anchorPoint = CGPointMake(0.5, 1);   // its bottom edge, over the mic
    [_host addSubview:_panel];
    _base = [UIView new];
    _base.userInteractionEnabled = NO;
    _base.backgroundColor = SGRElevated(SGRNeutralField());
    _base.layer.cornerCurve = kCACornerCurveContinuous;
    [_panel addSubview:_base];
    _mark = [UIView new];
    _mark.userInteractionEnabled = NO;
    _mark.backgroundColor = [UIColor colorWithWhite:1 alpha:0.35];
    [_panel addSubview:_mark];
    _slider = [UISlider new];
    _slider.minimumValue = 0;
    _slider.maximumValue = 2;
    // Turned on its side, a right to left language's slider would have its least at the top.
    _slider.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    _slider.transform = CGAffineTransformMakeRotation(-M_PI_2);
    [_slider addTarget:self action:@selector(slid) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(grabbed) forControlEvents:UIControlEventTouchDown];
    [_slider addTarget:self action:@selector(letGo) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [_panel addSubview:_slider];

    _levelBox = [UIView new];
    _levelBox.userInteractionEnabled = NO;
    _levelBox.backgroundColor = UIColor.clearColor;
    _levelBox.layer.cornerRadius = kLevelHeight / 2;
    _levelBox.layer.cornerCurve = kCACornerCurveContinuous;
    [_host addSubview:_levelBox];
    _level = [UILabel new];
    _level.font = SGRMonospacedDigitsFont([UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]);
    _level.textColor = SGRPrimary();
    _level.textAlignment = NSTextAlignmentCenter;
    [_levelBox addSubview:_level];
    _feedback = [UISelectionFeedbackGenerator new];

    _base.alpha = _mark.alpha = _slider.alpha = _level.alpha = 0;
}

- (void)showSlider {
    UIWindow *window = self.window;
    if (!window) return;
    SGRPlayerMixPutSliderAway();   // another row's
    if (!_host) [self makeSlider];
    BOOL fresh = _host.superview != window;
    if (fresh) {
        _host.frame = window.bounds;
        [window addSubview:_host];
    } else {
        [window bringSubviewToFront:_host];
    }
    _host.userInteractionEnabled = YES;
    _base.hidden = !SGRReduceTransparency();
    _slider.minimumTrackTintColor = SGRPlayerLitColor();
    _slider.value = SGSingLevel();
    UIView *glass = [self placePanel];
    [self showLevel];
    UIView *levelGlass = [self placeLevel];
    // Opaque under Reduce Transparency, as _base is.
    UIColor *levelBase = SGRReduceTransparency() ? SGRElevated(SGRNeutralField()) : UIColor.clearColor;
    if (fresh) {
        [UIView performWithoutAnimation:^{
            SGRShowGlass(glass, NO);
            SGRShowGlass(levelGlass, NO);
            if (!SGRReduceMotion()) self->_panel.transform = CGAffineTransformMakeScale(kPanelEnterScale, kPanelEnterScale);
        }];
    }
    _shown = YES;
    _leaves = NO;
    sg_up = self;
    // The fade answers the tap at once; the growth is motion, which Reduce Motion leaves out.
    SGRAnimate(SGRMotionRespond, ^{
        SGRShowGlass(glass, YES);
        SGRShowGlass(levelGlass, YES);
        self->_levelBox.backgroundColor = levelBase;
        self->_base.alpha = self->_mark.alpha = self->_slider.alpha = self->_level.alpha = 1;
    }, nil);
    SGRAnimate(SGRMotionLayout, ^{ self->_panel.transform = CGAffineTransformIdentity; }, nil);
    [self letGo];
}

- (CGRect)area {
    return CGRectInset(UIEdgeInsetsInsetRect(_host.bounds, _host.window.safeAreaInsets), kEdge, 0);
}

// Over the glyph and within the safe area, shorter where the screen has no room for all of it. Bounds and a center
// rather than a frame, since the capsule can be under its entering scale.
- (UIView *)placePanel {
    CGRect button = [self convertRect:self.bounds toView:_host];
    CGRect area = [self area];
    CGFloat bottom = CGRectGetMidY(button) - kTouch / 2 - kPanelGap;
    CGFloat room = bottom - CGRectGetMinY(area) - kLevelHeight - kLevelGap;
    CGFloat height = MAX(kPanelLeast, MIN(kPanelHeight, room));
    CGFloat x = MAX(CGRectGetMinX(area) + kPanelWidth / 2, MIN(CGRectGetMidX(button), CGRectGetMaxX(area) - kPanelWidth / 2));
    _panel.bounds = CGRectMake(0, 0, kPanelWidth, height);
    _panel.center = CGPointMake(round(x), round(bottom));
    UIView *glass = SGRGlassCapsuleInside(_panel, &kPanelGlassKey, _panel.bounds.size, NO);
    _base.frame = _panel.bounds;
    _base.layer.cornerRadius = kPanelWidth / 2;
    _slider.bounds = CGRectMake(0, 0, height - 24, 31);
    _slider.center = CGPointMake(kPanelWidth / 2, height / 2);
    // The slider is centered, so As sung, the middle of its range, is the capsule's middle.
    _mark.frame = CGRectMake((kPanelWidth - kMarkWidth) / 2, height / 2 - 0.5, kMarkWidth, 1);
    return glass;
}

// As wide as its words, centered over the slider's capsule, and like it within the safe area.
- (UIView *)placeLevel {
    CGFloat half = MAX(kPanelWidth / 2, ceil(_level.intrinsicContentSize.width / 2) + kLevelSide);
    CGRect area = [self area];
    CGFloat x = MAX(CGRectGetMinX(area) + half, MIN(_panel.center.x, CGRectGetMaxX(area) - half));
    _levelBox.bounds = CGRectMake(0, 0, 2 * half, kLevelHeight);
    _levelBox.center = CGPointMake(round(x), _panel.center.y - _panel.bounds.size.height - kLevelGap - kLevelHeight / 2);
    _level.frame = _levelBox.bounds;
    return SGRGlassCapsuleInside(_levelBox, &kLevelGlassKey, _levelBox.bounds.size, NO);
}

- (void)showLevel {
    NSString *text = levelText(_slider.value);
    if ([_level.text isEqualToString:text]) return;
    _level.text = text;
    [self placeLevel];
}

// Near As sung the thumb holds there, with a tick as it catches; the finger drags it on out of the band.
- (void)slid {
    if (!_shown) return;
    BOOL caught = fabsf(_slider.value - 1) <= kAsSungCatch;
    if (caught) _slider.value = 1;
    if (caught && !_caught) [_feedback selectionChanged];
    _caught = caught;
    float level = roundf(_slider.value / kLevelStep) * kLevelStep;
    if (fabsf(level - SGSingLevel()) > 0.001f) {
        SGSetSingLevel(level);
        SGRPlayerMixRefreshSliders();
    }
    [self showLevel];
}

- (void)grabbed {
    [_hide invalidate];
    _hide = nil;
    _caught = fabsf(_slider.value - 1) <= kAsSungCatch;
    [_feedback prepare];
}

- (void)letGo {
    [_hide invalidate];
    _hide = nil;
    if (!_shown) return;
    if (_leaves) {
        [self putAwayAnimated:YES];
        return;
    }
    __weak SGRMixButton *weakSelf = self;
    _hide = [NSTimer scheduledTimerWithTimeInterval:kPanelStays repeats:NO block:^(NSTimer *timer) { [weakSelf putAwayAnimated:YES]; }];
    _hide.tolerance = kPanelStays / 10;
}

// A touch on the mic is its tap's or its hold's to answer.
- (void)touchLanded:(UIView *)view {
    if (!_shown || [view isDescendantOfView:_panel] || [view isDescendantOfView:self]) return;
    [self putAwayAnimated:YES];
}

// The rows are going. A finger on the slider keeps it until it lifts: the player does not see that touch, and the lyrics
// would fade the controls, and the slider with them, in the middle of a drag.
- (void)putAwayWhenFree {
    if (_slider.tracking && self.window) _leaves = YES;
    else [self putAwayAnimated:YES];
}

// Without shrinking: nothing is watched on its way out. Its touches go to what is under it from the start.
- (void)putAwayAnimated:(BOOL)animated {
    if (!_shown) return;
    _shown = NO;
    if (sg_up == self) sg_up = nil;
    [_hide invalidate];
    _hide = nil;
    SGRMixHost *host = _host;
    host.userInteractionEnabled = NO;
    UIView *glass = SGRGlassCapsuleInside(_panel, &kPanelGlassKey, _panel.bounds.size, NO);
    UIView *levelGlass = SGRGlassCapsuleInside(_levelBox, &kLevelGlassKey, _levelBox.bounds.size, NO);
    void (^gone)(void) = ^{
        SGRShowGlass(glass, NO);
        SGRShowGlass(levelGlass, NO);
        self->_levelBox.backgroundColor = UIColor.clearColor;
        self->_base.alpha = self->_mark.alpha = self->_slider.alpha = self->_level.alpha = 0;
    };
    if (!animated || !host.window) {
        [UIView performWithoutAnimation:gone];
        [host removeFromSuperview];
        return;
    }
    // Brought up again on its way out, it stays.
    SGRAnimate(SGRMotionRespond, gone, ^(BOOL finished) {
        if (!self->_shown) [host removeFromSuperview];
    });
}

@end

#pragma mark -

SGRGlyphButton *SGRPlayerMakeMixButton(CGFloat pointSize) {
    SGRMixButton *button = [SGRMixButton buttonWithSymbol:@"mic" pointSize:pointSize title:SGL(@"Karaoke")];
    [button setUp];
    return button;
}

void SGRPlayerMixPutSliderAway(void) {
    [sg_up putAwayWhenFree];
}

BOOL SGRPlayerMixSliderUp(void) {
    return sg_up != nil;
}

void SGRPlayerMixLitColorChanged(void) {
    SGRPlayerMixLevelChanged();
}

void SGRPlayerMixLevelChanged(void) {
    for (SGRMixButton *button in sg_buttons.allObjects) [button singChanged];
    SGRPlayerMixRefreshSliders();
}
