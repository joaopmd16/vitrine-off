// The mix card (PlayerMix.h): a Liquid Glass sheet about half the screen tall with Karaoke's switch, the presets in a
// strip, and a tall fader for each of the song's parts, over Shared/Sing/SGSingMix.h.
//
// Its look is the app's own. The sheet is presented and glassed as the mod's other sheets are (Lyrics/MeaningSheet.m,
// Lyrics/LyricsLookSettings.m). On it nothing is a second glass: the capsules are the white 10% the queue's have on their
// sheet (NowPlaying/QueueGlass.x), the presets have the sizes and the lit color of the Lyrics page's, the card about
// Instruments is the lyrics sheet's translucent card, the plain buttons are the meanings sheet's, and a fader is the
// column of the Karaoke page's card (Shared/Sing/SGSingCard.m) filled with the player's lit color, as the mic's quick
// slider is (PlayerMixButton.m).
//
// Moving a fader or picking a preset turns Karaoke on; its switch turns it off and keeps the mix, which stays editable,
// dimmed. As it comes there are two faders, the vocals and the melody with everything else in it, which move the same level
// as the mic's quick slider. Feature Beta, the switch at the foot, has all four parts, by the Instruments model
// (SGSingMixBeta). Until the model for the parts shown is here they are locked, and a card between the presets and the
// faders says why and has the button that gets it. Nothing is downloaded but at that button.
//
// A fader takes a touch as it lands (SGRMixFaderDrag), before the sheet's own pan or the scroll view's has moved far
// enough to begin, so a vertical drag on a fader never pulls the sheet down. The rest of the card still does.
//
// The landscape player has a window of its own (PlayerLandscape.x), which closes when something is presented in the one
// under it: the card goes up in its anchor's window. On its side the faders stand beside the rest, and there is a cross.
//
// A finger that rests on a fader hears that part alone until it lifts, and the mix is then as it was. A double tap does
// the same and stays.
//
// The card follows SGSingChangedNotification only while it is on screen, and leaves a fader under a finger alone.
// Threading: main thread only.
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Settings/SGPageStyle.h"
#import "Shared/ModelDownload/SGModelStore.h"
#import "Shared/Sing/Sing.h"
#import "Shared/Sing/SGSingMix.h"
#import "Player.h"
#import "PlayerMix.h"

static const CGFloat kTop = 28, kGap = 12, kPaneGap = 24;   // the meanings sheet's top and gap
static const CGFloat kWidest = 560;                         // the content on a wide screen held upright
static const CGFloat kTouch = 44, kChipHeight = 36, kChipGap = 8, kChipSide = 14;   // the Lyrics page's presets
static const CGFloat kTrackWidest = 64;                     // the Karaoke page's column
static const CGFloat kTrack = 190, kTrackLeast = 110, kTrackMost = 320;
static const CGFloat kSlop = 4;                             // a finger moved less than this is a tap
static const CFTimeInterval kTapLasts = 0.25, kTapsApart = 0.35;   // a finger still down after kTapLasts holds
static const float kVoiceOverStep = 0.05f;
static const CGFloat kOffAlpha = 0.55, kLockedAlpha = 0.35; // a disabled glyph button's
static const NSTimeInterval kListen = 0.5;
// A download that starts again reads as not there for about a second.
static const NSTimeInterval kRestarts = 1.5;
static char kGlassKey;

// A capsule on the sheet's glass, as the queue's.
static UIColor *capsuleFill(void) {
    return SGRReduceTransparency() ? SGRSolidGlassFill() : [UIColor colorWithWhite:1 alpha:0.10];
}

// A card on the sheet's glass, as the lyrics sheet's rows.
static UIColor *cardFill(void) {
    return SGRReduceTransparency() ? SGRSolidGlassFill() : [UIColor colorWithWhite:1 alpha:0.08];
}

static NSString *percent(double share) {
    return [NSString stringWithFormat:@"%.0f%%", share * 100];
}

#pragma mark - a fader

// Begins as the finger lands, and nothing that begins later takes the touch from it.
@interface SGRMixFaderDrag : UILongPressGestureRecognizer
@end

@implementation SGRMixFaderDrag
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}
@end

// One part: its percentage, the track with the part's symbol in it, and its name. A drag anywhere on it moves the level
// by as much as the finger moves, so a touch alone changes nothing, which leaves the double tap free.
@interface SGRMixFader : UIView <UIGestureRecognizerDelegate>
- (instancetype)initWithPart:(SGSingMixPart)part;
@property (nonatomic, readonly) SGSingMixPart part;
@property (nonatomic, readonly) float level;
@property (nonatomic, readonly) BOOL tracking;            // a finger is on it
@property (nonatomic) BOOL locked;
@property (nonatomic, copy) NSString *lockedHint;         // why, for VoiceOver
@property (nonatomic, strong) UIColor *color;             // the fill's
@property (nonatomic, copy) void (^moved)(float level);
@property (nonatomic, copy) void (^letGo)(void);
@property (nonatomic, copy) void (^doubleTapped)(void);
@property (nonatomic, readonly) BOOL held;                // the finger on it holds, and moves nothing until it lifts
@property (nonatomic, copy) void (^holds)(BOOL down);     // a hold began, and it ended, however it did
@property (nonatomic, copy) void (^refused)(void);        // tapped while locked
- (void)setLevel:(float)level animated:(BOOL)animated;
- (void)setFonts;
+ (CGFloat)labelsHeight;
@end

static UIFont *percentFont(void) {
    return SGRMonospacedDigitsFont(SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryAccessibilityMedium));
}

static UIFont *nameFont(void) {
    return SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
}

@implementation SGRMixFader {
    UILabel *_percent, *_name;
    UIView *_track, *_fill;
    UIImageView *_glyph;
    SGRMixFaderDrag *_drag;
    UITapGestureRecognizer *_refusal;
    UISelectionFeedbackGenerator *_feedback;
    CGFloat _startY, _lastY;
    float _raw;                      // the level under the finger, before it is rounded
    BOOL _dragged;
    NSTimer *_hold;                  // runs out into a hold
    CFTimeInterval _landed, _tapped; // when the finger landed, and when a single tap last ended
}

- (instancetype)initWithPart:(SGSingMixPart)part {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _part = part;
    _percent = [UILabel new];
    _name = [UILabel new];
    _name.text = SGSingMixPartName(part);
    for (UILabel *label in @[_percent, _name]) {
        label.textAlignment = NSTextAlignmentCenter;
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.6;
        [self addSubview:label];
    }
    _percent.textColor = SGRPrimary();
    _name.textColor = SGRSecondary();

    _track = [UIView new];
    _track.backgroundColor = capsuleFill();
    _track.clipsToBounds = YES;
    _track.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_track];
    _fill = [UIView new];
    [_track addSubview:_fill];
    _glyph = SGSymbolView(SGSingMixPartSymbol(part), 20, UIImageSymbolWeightSemibold, 28);
    [_track addSubview:_glyph];

    _drag = [[SGRMixFaderDrag alloc] initWithTarget:self action:@selector(dragged:)];
    _drag.minimumPressDuration = 0;
    _refusal = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(refusedTap)];
    for (UIGestureRecognizer *recognizer in @[_drag, _refusal]) {
        recognizer.delegate = self;
        [self addGestureRecognizer:recognizer];
    }
    _feedback = [UISelectionFeedbackGenerator new];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = _name.text;
    [self setFonts];
    _percent.text = percent(_level);
    return self;
}

+ (CGFloat)labelsHeight {
    return ceil(percentFont().lineHeight) + ceil(nameFont().lineHeight) + 2 * SGRGrid;
}

- (void)setFonts {
    _percent.font = percentFont();
    _name.font = nameFont();
    [self setNeedsLayout];
}

- (void)setColor:(UIColor *)color {
    if ([color isEqual:_color]) return;
    _color = color;
    _fill.backgroundColor = color;
    [self placeLevel];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    CGFloat over = ceil(_percent.font.lineHeight), under = ceil(_name.font.lineHeight), width = MIN(size.width, kTrackWidest);
    _percent.frame = CGRectMake(0, 0, size.width, over);
    _name.frame = CGRectMake(0, size.height - under, size.width, under);
    CGFloat height = MAX(0, size.height - over - under - 2 * SGRGrid);
    _track.frame = CGRectMake((size.width - width) / 2, over + SGRGrid, width, height);
    _track.layer.cornerRadius = MIN(width, height) / 2;
    _glyph.center = CGPointMake(width / 2, height - width / 2);
    [self placeLevel];
}

- (void)placeLevel {
    CGSize size = _track.bounds.size;
    CGFloat filled = size.height * _level;
    _fill.frame = CGRectMake(0, size.height - filled, size.width, filled);
    // What reads on the fill once it is under the symbol, white over the track.
    _glyph.tintColor = filled > size.width / 2 + 12 && _color ? SGRInkOnAccent(_color) : UIColor.whiteColor;
}

- (void)setLevel:(float)level animated:(BOOL)animated {
    level = fmaxf(0, fminf(level, 1));
    if (level == _level) return;
    _level = level;
    _percent.text = percent(level);
    if (animated && self.window) SGRAnimate(SGRMotionLayout, ^{ [self placeLevel]; }, nil);
    else [self placeLevel];
}

- (void)setLocked:(BOOL)locked {
    if (locked == _locked) return;
    _locked = locked;
    if (!locked || !_tracking) return;
    // The model went from under the finger: the drag ends.
    _drag.enabled = NO;
    _drag.enabled = YES;
}

#pragma mark touches

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    return _locked == (recognizer == _refusal);
}

// The sheet's pan and the scroll view's wait for the fader's drag, which has begun by then, and so they fail.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return recognizer == _drag && [other isKindOfClass:UIPanGestureRecognizer.class];
}

- (void)refusedTap {
    if (self.refused) self.refused();
}

- (void)dragged:(SGRMixFaderDrag *)drag {
    CGFloat y = [drag locationInView:self].y;
    switch (drag.state) {
        case UIGestureRecognizerStateBegan:
            _tracking = YES;
            _dragged = NO;
            _startY = y;
            _landed = CACurrentMediaTime();
            [_feedback prepare];
            [self waitForHold];
            break;
        case UIGestureRecognizerStateChanged:
            if (_held) return;
            if (!_dragged) {
                if (fabs(y - _startY) < kSlop) return;
                [_hold invalidate];
                _dragged = YES;
                _lastY = y;
                _raw = _level;
                return;
            }
            // Past an end the level stays there, and comes back as soon as the finger does.
            _raw = fmaxf(0, fminf(_raw + (float)((_lastY - y) / MAX(1, _track.bounds.size.height)), 1));
            _lastY = y;
            [self setAndSend:roundf(_raw * 100) / 100];
            break;
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            _tracking = NO;
            [_hold invalidate];
            if (_held) {
                _held = NO;
                _tapped = 0;
                if (self.holds) self.holds(NO);
                break;
            }
            CFTimeInterval now = CACurrentMediaTime();
            BOOL tap = drag.state == UIGestureRecognizerStateEnded && !_dragged && now - _landed < kTapLasts;
            BOOL second = tap && _landed - _tapped < kTapsApart;
            _tapped = tap && !second ? now : 0;
            if (second && self.doubleTapped) self.doubleTapped();
            else if (self.letGo) self.letGo();
            break;
        }
        default:
            break;
    }
}

- (void)waitForHold {
    [_hold invalidate];
    __weak typeof(self) weakSelf = self;
    _hold = [NSTimer timerWithTimeInterval:kTapLasts repeats:NO block:^(NSTimer *timer) { [weakSelf holdBegan]; }];
    [NSRunLoop.mainRunLoop addTimer:_hold forMode:NSRunLoopCommonModes];
}

- (void)holdBegan {
    if (!_tracking || _dragged || _locked || !self.holds) return;
    _held = YES;
    self.holds(YES);
}

- (void)setAndSend:(float)level {
    level = fmaxf(0, fminf(level, 1));
    if (level == _level) return;
    if (level == 0 || level == 1) [_feedback selectionChanged];   // the detents at the ends
    [self setLevel:level animated:NO];
    if (self.moved) self.moved(level);
}

#pragma mark VoiceOver

- (NSString *)accessibilityValue {
    return percent(_level);
}

- (NSString *)accessibilityHint {
    return _locked ? self.lockedHint : SGL(@"Double-tap to hear only this part, and again to bring the others back.");
}

- (UIAccessibilityTraits)accessibilityTraits {
    return _locked ? UIAccessibilityTraitNotEnabled : UIAccessibilityTraitAdjustable;
}

- (void)accessibilityIncrement {
    if (!_locked) [self setAndSend:_level + kVoiceOverStep];
}

- (void)accessibilityDecrement {
    if (!_locked) [self setAndSend:_level - kVoiceOverStep];
}

- (BOOL)accessibilityActivate {
    if (_locked) [self refusedTap];
    else if (self.doubleTapped) self.doubleTapped();
    return YES;
}

@end

#pragma mark - the card

// What the button of the card about Instruments does now.
typedef NS_ENUM(NSInteger, SGRMixAct) {
    SGRMixActNone,
    SGRMixActGet,        // downloads the chosen model or carries on with it
    SGRMixActCellular,
    SGRMixActPause,
};

@interface SGRPlayerMixSheet : UIViewController
@property (nonatomic, readonly) CGFloat neededHeight;   // the content's once laid out, 0 before
@end

@implementation SGRPlayerMixSheet {
    UIScrollView *_scroll, *_strip;
    UILabel *_heading, *_state;
    UISwitch *_toggle;
    UIButton *_reset;
    SGRGlyphButton *_close;          // on its side only, where little of the sheet is left to pull down
    NSArray<UIButton *> *_chips;
    NSArray<SGRMixFader *> *_faders;
    UIStackView *_need;
    UILabel *_needTitle, *_needNote;
    UIProgressView *_progress;
    UIButton *_needButton, *_instead;
    UIView *_betaCard;               // Feature Beta's row at the foot
    UILabel *_betaTitle, *_betaNote;
    UISwitch *_betaToggle;
    UIView *_runsLine;               // and under it, where the models run
    UILabel *_runsTitle, *_runsNote;
    UIButton *_runsPick;
    NSArray *_runsShown;
    BOOL _beta;                      // what is shown is laid out for four parts
    UISelectionFeedbackGenerator *_feedback;
    UINotificationFeedbackGenerator *_warning;
    NSTimer *_listen;
    UIColor *_lit;
    SGRMixAct _act;
    NSArray *_needShape;             // what of the card about Instruments sets its height
    NSArray *_chipsShown;            // what the presets were last drawn from
    BOOL _stripPlaced, _shown;
    CFTimeInterval _restartsUntil;
    // While a finger holds a fader: that part, and Sing's own levels, Karaoke's switch and the double tap's solo from before.
    BOOL _holding, _holdApart, _holdWasOn, _holdSoloed;
    float _holdVocals, _holdDrums, _holdBass, _holdOther;
    // Sing's own levels from before a part was soloed, for the double tap that undoes it.
    BOOL _soloed, _soloedApart, _soloing;   // _soloing: the levels are being written now
    SGSingMixPreset _solo;
    float _beforeVocals, _beforeDrums, _beforeBass, _beforeOther;
    // A model that is on the iPhone, to go back to while Instruments is not: looked up once per change of the store.
    NSInteger _modelBefore, _fallback;
    NSUInteger _fallbackKnown;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // From iOS 26 the system draws a sheet's glass itself; below, the sheet gets legacy glass.
    if (SGBelowiOS26()) SGRGlassPaneIn(self.view, &kGlassKey, SGRSheetCornerRadius());
    _modelBefore = SGSingChosenModel();
    _beta = SGSingMixBeta();
    _fallback = -1;
    _fallbackKnown = NSUIntegerMax;
    _lit = SGRPlayerLitColor();
    _feedback = [UISelectionFeedbackGenerator new];
    _warning = [UINotificationFeedbackGenerator new];
    __weak typeof(self) weakSelf = self;

    _scroll = [UIScrollView new];
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _scroll.showsVerticalScrollIndicator = NO;
    if (@available(iOS 26.0, *)) _scroll.topEdgeEffect.hidden = YES;   // it would blur the title, which scrolls with the rest
    [self.view addSubview:_scroll];

    _heading = [UILabel new];
    _heading.text = SGL(@"Mix");
    _heading.textColor = SGRPrimary();
    _heading.accessibilityTraits = UIAccessibilityTraitHeader;
    _state = [UILabel new];
    _state.textColor = SGRSecondary();
    for (UILabel *label in @[_heading, _state]) {
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.75;
        [_scroll addSubview:label];
    }
    _reset = [UIButton buttonWithType:UIButtonTypeSystem];
    [_reset addTarget:self action:@selector(resetTapped) forControlEvents:UIControlEventTouchUpInside];
    [_scroll addSubview:_reset];
    _toggle = [UISwitch new];
    _toggle.accessibilityLabel = SGL(@"Karaoke");
    [_toggle addTarget:self action:@selector(toggled) forControlEvents:UIControlEventValueChanged];
    [_scroll addSubview:_toggle];
    _close = [SGRGlyphButton buttonWithSymbol:@"xmark" pointSize:17 title:SGL(@"Close")];
    _close.glyph.tintColor = SGRPrimary();
    _close.onTap = ^{ [weakSelf dismissViewControllerAnimated:YES completion:nil]; };
    _close.hidden = YES;
    [_scroll addSubview:_close];

    _strip = [UIScrollView new];
    _strip.showsHorizontalScrollIndicator = NO;
    _strip.alwaysBounceHorizontal = YES;
    _strip.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    NSMutableArray<UIButton *> *chips = [NSMutableArray array];
    for (NSInteger preset = 0; preset < kSGSingMixPresets; preset++) {
        UIButton *chip = [UIButton buttonWithType:UIButtonTypeSystem];
        chip.tag = preset;
        [chip addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_strip addSubview:chip];
        [chips addObject:chip];
    }
    _chips = chips;
    [_scroll addSubview:_strip];

    [self makeNeed];

    NSMutableArray<SGRMixFader *> *faders = [NSMutableArray array];
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        SGRMixFader *fader = [[SGRMixFader alloc] initWithPart:part];
        fader.moved = ^(float level) { [weakSelf part:part movedTo:level]; };
        fader.letGo = ^{ [weakSelf refresh]; };
        fader.doubleTapped = ^{ [weakSelf solo:part]; };
        fader.holds = ^(BOOL down) { [weakSelf part:part held:down]; };
        fader.refused = ^{ [weakSelf pointAtNeed]; };
        [_scroll addSubview:fader];
        [faders addObject:fader];
    }
    _faders = faders;
    [self makeBeta];
    [self showParts];
    [self setColors];
    [self setFonts];
    [self refresh];
}

// The card about Instruments: what stands in the way, one line more, how far the download is, and its buttons.
- (void)makeNeed {
    _needTitle = [UILabel new];
    _needTitle.textColor = SGRPrimary();
    _needNote = [UILabel new];
    _needNote.textColor = SGRSecondary();
    for (UILabel *label in @[_needTitle, _needNote]) label.numberOfLines = 0;
    _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _progress.trackTintColor = SGRSolidGlassFill();
    _progress.accessibilityLabel = SGL(@"Instruments");
    _needButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_needButton addTarget:self action:@selector(needTapped) forControlEvents:UIControlEventTouchUpInside];
    _instead = [UIButton buttonWithType:UIButtonTypeSystem];
    [_instead addTarget:self action:@selector(insteadTapped) forControlEvents:UIControlEventTouchUpInside];
    _need = [[UIStackView alloc] initWithArrangedSubviews:@[_needTitle, _needNote, _progress, _needButton, _instead]];
    _need.frame = CGRectMake(0, 0, 320, 200);
    _need.axis = UILayoutConstraintAxisVertical;
    _need.spacing = SGRGrid;
    _need.layoutMarginsRelativeArrangement = YES;
    _need.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(kGap, SGRSideMargin, kGap, SGRSideMargin);
    _need.backgroundColor = cardFill();
    _need.layer.cornerRadius = SGRRadiusCard;
    _need.layer.cornerCurve = kCACornerCurveContinuous;
    for (UIButton *button in @[_needButton, _instead]) [button.heightAnchor constraintGreaterThanOrEqualToConstant:kTouch].active = YES;
    [_scroll addSubview:_need];
}

// Feature Beta: a row as the lyrics sheet's, its words and a switch.
- (void)makeBeta {
    _betaCard = [UIView new];
    _betaCard.backgroundColor = cardFill();
    _betaCard.layer.cornerRadius = SGRRadiusCard;
    _betaCard.layer.cornerCurve = kCACornerCurveContinuous;
    _betaTitle = [UILabel new];
    _betaTitle.text = SGL(@"Feature Beta");
    _betaTitle.textColor = SGRPrimary();
    _betaNote = [UILabel new];
    _betaNote.text = SGL(@"Drums, bass and melody on their own. Still rough.");
    _betaNote.textColor = SGRSecondary();
    for (UILabel *label in @[_betaTitle, _betaNote]) {
        label.numberOfLines = 0;
        label.isAccessibilityElement = NO;   // the switch says both
        [_betaCard addSubview:label];
    }
    _betaToggle = [UISwitch new];
    _betaToggle.accessibilityLabel = _betaTitle.text;
    _betaToggle.accessibilityHint = _betaNote.text;
    [_betaToggle addTarget:self action:@selector(betaToggled) forControlEvents:UIControlEventValueChanged];
    [_betaCard addSubview:_betaToggle];
    _runsLine = [UIView new];
    _runsLine.backgroundColor = capsuleFill();
    [_betaCard addSubview:_runsLine];
    _runsTitle = [UILabel new];
    _runsTitle.text = SGL(@"Runs on");
    _runsTitle.textColor = SGRPrimary();
    _runsNote = [UILabel new];
    _runsNote.textColor = SGRSecondary();
    for (UILabel *label in @[_runsTitle, _runsNote]) {
        label.numberOfLines = 0;
        [_betaCard addSubview:label];
    }
    _runsPick = [UIButton buttonWithType:UIButtonTypeSystem];
    _runsPick.showsMenuAsPrimaryAction = YES;
    [_betaCard addSubview:_runsPick];
    [_scroll addSubview:_betaCard];
}

// The faders and presets there are: with two parts, no drums, no bass, and no preset of an instrument alone.
- (void)showParts {
    for (SGRMixFader *fader in _faders) fader.hidden = !_beta && (fader.part == SGSingMixDrums || fader.part == SGSingMixBass);
    for (UIButton *chip in _chips) chip.hidden = !_beta && chip.tag > SGSingMixVocalsOnly;
    _chipsShown = nil;
    _needShape = nil;
    [self.view setNeedsLayout];
}

- (void)dealloc {
    [_listen invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_shown) return;   // a pull on the sheet let go of
    _shown = YES;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(refresh) name:SGSingChangedNotification object:nil];
    [center addObserver:self selector:@selector(refresh) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(stopListening) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [self refresh];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (_holding) [self part:SGSingMixVocals held:NO];   // the card went from under the finger
    _shown = NO;
    [self stopListening];
    // By name: UIKit's own observers of the controller stay.
    for (NSNotificationName name in @[SGSingChangedNotification, UIApplicationDidBecomeActiveNotification, UIApplicationDidEnterBackgroundNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:name object:nil];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (!_faders || [previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) return;
    [self setFonts];
    [self refresh];
}

- (BOOL)accessibilityPerformEscape {
    [self dismissViewControllerAnimated:YES completion:nil];
    return YES;
}

#pragma mark - reading along

// With everything as recorded Sing rests, and what is changed then is heard only once it has caught up. Reading the
// levels keeps it separating (Sing.h), so a fader is heard at once: twice a second, while the card is on screen in the
// front with Karaoke on.
- (void)listen:(BOOL)on {
    if (!on) {
        [self stopListening];
        return;
    }
    if (_listen) return;
    __weak typeof(self) weakSelf = self;
    // repeats: the parts' loudness is read off the sound, which tells nobody; ends with stopListening, as the card goes
    _listen = [NSTimer timerWithTimeInterval:kListen repeats:YES block:^(NSTimer *timer) { [weakSelf readLevels]; }];
    _listen.tolerance = kListen / 10;
    [NSRunLoop.mainRunLoop addTimer:_listen forMode:NSRunLoopCommonModes];
}

- (void)stopListening {
    [_listen invalidate];
    _listen = nil;
}

- (void)readLevels {
    float vocals = 0, rest = 0;
    SGSingReadLevels(&vocals, &rest, 1);
    // Follow the cover's color comes with the next song and announces nothing.
    if (![SGRPlayerLitColor() isEqual:_lit]) [self refresh];
}

#pragma mark - its look

static UIFont *buttonFont(void) {
    return SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraLarge);
}

// A capsule with this fill, or the bare words with none.
static UIButtonConfiguration *look(NSString *title, UIColor *fill, UIColor *ink, CGFloat side) {
    UIButtonConfiguration *config = fill ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration plainButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    if (fill) config.baseBackgroundColor = fill;
    config.baseForegroundColor = ink;
    config.contentInsets = NSDirectionalEdgeInsetsMake(0, side, 0, side);
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{NSFontAttributeName: buttonFont()}];
    return config;
}

- (void)setColors {
    _toggle.onTintColor = _betaToggle.onTintColor = _lit;
    _progress.progressTintColor = _lit;
    for (SGRMixFader *fader in _faders) fader.color = _lit;
    _reset.configuration = look(SGL(@"Reset"), nil, _lit, SGRGrid);
    _chipsShown = nil;
    _needShape = nil;
}

- (void)setFonts {
    _heading.font = SGRFont(UIFontTextStyleTitle3, UIFontWeightBold, UIContentSizeCategoryAccessibilityMedium);
    _state.font = SGRMonospacedDigitsFont(SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium));
    // The state's room is the same whatever it says, so the card does not move as it changes.
    _state.numberOfLines = SGAccessibilityTextSize() ? 2 : 1;
    _needTitle.font = SGRMonospacedDigitsFont(SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryAccessibilityMedium));
    _needNote.font = SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    _runsTitle.font = _betaTitle.font = SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryAccessibilityMedium);
    _runsNote.font = _betaNote.font = SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    _reset.configuration = look(SGL(@"Reset"), nil, _lit, SGRGrid);
    for (SGRMixFader *fader in _faders) [fader setFonts];
    _chipsShown = nil;
    _needShape = nil;
    [self.view setNeedsLayout];
}

// Feature Beta's row at `y`, or only its height with `place` NO.
- (CGFloat)arrangeBetaAt:(CGFloat)x y:(CGFloat)y width:(CGFloat)width place:(BOOL)place {
    CGSize toggle = _betaToggle.intrinsicContentSize;
    CGFloat words = MAX(1, width - 2 * SGRSideMargin - toggle.width - kGap);
    CGSize room = CGSizeMake(words, CGFLOAT_MAX);
    CGFloat title = ceil([_betaTitle sizeThatFits:room].height), note = ceil([_betaNote sizeThatFits:room].height);
    CGFloat height = MAX(title + 2 + note, toggle.height) + 2 * kGap;
    // Where the models run: the choice at the right, what comes of it under the title, across.
    CGFloat pick = MIN(ceil([_runsPick sizeThatFits:CGSizeMake(CGFLOAT_MAX, kTouch)].width), width * 0.6), wide = MAX(1, width - 2 * SGRSideMargin);
    CGFloat says = _runsNote.text.length ? ceil([_runsNote sizeThatFits:CGSizeMake(wide, CGFLOAT_MAX)].height) : 0;
    CGFloat runs = kTouch + (says ? says + kGap : 0);
    if (!place) return height + runs;
    _betaCard.frame = CGRectMake(x, y, width, height + runs);
    _runsLine.frame = CGRectMake(SGRSideMargin, height, wide, 1 / MAX(1, self.traitCollection.displayScale));
    _runsPick.frame = CGRectMake(width - pick - SGRSideMargin + SGRGrid, height, pick, kTouch);
    _runsTitle.frame = CGRectMake(SGRSideMargin, height, MAX(1, width - pick - 2 * SGRSideMargin), kTouch);
    _runsNote.frame = CGRectMake(SGRSideMargin, height + kTouch - 4, wide, says);
    _betaTitle.frame = CGRectMake(SGRSideMargin, (height - title - 2 - note) / 2, words, title);
    _betaNote.frame = CGRectMake(SGRSideMargin, CGRectGetMaxY(_betaTitle.frame) + 2, words, note);
    _betaToggle.frame = CGRectMake(width - SGRSideMargin - toggle.width, (height - toggle.height) / 2, toggle.width, toggle.height);
    return height + runs;
}

// Lays the card out in `room`, or only measures it with `place` NO; the height of all of it. With no height in `room` the
// faders are as tall as they are meant to be, else they take what is left, within limits. On a phone on its side
// (`compact`) the faders stand beside the rest, Reset and Feature Beta go under it and the cross comes in at the top.
- (CGFloat)arrangeIn:(CGSize)room compact:(BOOL)compact place:(BOOL)place {
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat side = SGRSideMargin + MAX(safe.left, safe.right);
    CGFloat inner = MAX(0, room.width - 2 * side);
    if (!compact) inner = MIN(inner, kWidest);
    CGFloat x = (room.width - inner) / 2, y = kTop;
    CGFloat lead = compact ? floor((inner - kPaneGap) * 0.48) : inner;

    CGFloat headingHeight = ceil(_heading.font.lineHeight), stateHeight = ceil(_state.font.lineHeight * _state.numberOfLines);
    CGFloat header = MAX(kTouch, headingHeight + 2 + stateHeight);
    CGFloat resetWidth = place ? MIN(ceil([_reset sizeThatFits:CGSizeMake(CGFLOAT_MAX, kTouch)].width), lead * 0.4) : 0;
    if (place) {
        CGSize toggle = _toggle.intrinsicContentSize;
        CGFloat left = x, right = x + lead - toggle.width;
        _close.hidden = !compact;
        if (compact) {
            _close.frame = CGRectMake(x - SGRGrid, y + (header - kTouch) / 2, kTouch, kTouch);
            left = CGRectGetMaxX(_close.frame);
        }
        _toggle.frame = CGRectMake(right, y + (header - toggle.height) / 2, toggle.width, toggle.height);
        if (!compact) {
            right -= SGRGrid + resetWidth;
            _reset.frame = CGRectMake(right, y + (header - kTouch) / 2, resetWidth, kTouch);
        }
        CGFloat words = MAX(0, right - SGRGrid - left), top = y + (header - headingHeight - 2 - stateHeight) / 2;
        _heading.frame = CGRectMake(left, top, words, headingHeight);
        _state.frame = CGRectMake(left, top + headingHeight + 2, words, stateHeight);
    }
    y += header + kGap;

    if (place) [self placeStripAt:CGRectMake(compact ? x : 0, y, compact ? lead : room.width, kTouch) inset:compact ? 0 : x];
    y += kTouch + kGap;

    if (!_need.hidden) {
        CGFloat height = ceil([_need systemLayoutSizeFittingSize:CGSizeMake(lead, UILayoutFittingCompressedSize.height)
                                   withHorizontalFittingPriority:UILayoutPriorityRequired
                                         verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height);
        if (place) _need.frame = CGRectMake(x, y, lead, height);
        y += height + kGap;
    }
    if (compact) {
        if (place) _reset.frame = CGRectMake(x - SGRGrid, y, resetWidth, kTouch);
        y += kTouch + kGap;
        y += [self arrangeBetaAt:x y:y width:lead place:place];
    }

    CGFloat left = compact ? x + lead + kPaneGap : x, top = compact ? kTop : y, width = x + inner - left;
    CGFloat labels = [SGRMixFader labelsHeight], under = 2 * SGRGrid, track = kTrack;
    // Upright, Feature Beta's row under the faders.
    CGFloat foot = compact ? 0 : kGap + [self arrangeBetaAt:left y:0 width:width place:NO];
    if (room.height > 0) track = MAX(kTrackLeast, MIN(room.height - top - labels - under - foot, kTrackMost));
    if (place) {
        NSInteger count = _beta ? kSGSingMixParts : 2, at = 0;
        CGFloat each = (width - (count - 1) * SGRActionSpacing) / count;
        for (SGRMixFader *fader in _faders) {
            if (fader.hidden) continue;
            fader.frame = CGRectMake(left + at++ * (each + SGRActionSpacing), top, each, labels + track);
        }
        if (!compact) [self arrangeBetaAt:left y:top + labels + track + kGap width:width place:YES];
    }
    CGFloat bottom = top + labels + track + foot;
    return ceil((compact ? MAX(bottom, y) : bottom) + under);
}

- (void)placeStripAt:(CGRect)frame inset:(CGFloat)inset {
    _strip.frame = frame;
    CGFloat x = 0;
    for (UIButton *chip in _chips) {
        if (chip.hidden) continue;
        CGFloat wide = ceil([chip sizeThatFits:CGSizeMake(CGFLOAT_MAX, kChipHeight)].width);
        chip.frame = CGRectMake(x, (frame.size.height - kChipHeight) / 2, wide, kChipHeight);
        x += wide + kChipGap;
    }
    _strip.contentSize = CGSizeMake(MAX(0, x - kChipGap), frame.size.height);
    if (_stripPlaced && _strip.contentInset.left == inset) return;
    _strip.contentInset = UIEdgeInsetsMake(0, inset, 0, inset);
    _strip.contentOffset = CGPointMake(-inset, 0);
    _stripPlaced = YES;
    [self showLitChip:NO];
}

- (void)showLitChip:(BOOL)animated {
    SGSingMixPreset lit = SGSingMixPresetNow();
    if (lit == SGSingMixCustom || !_stripPlaced) return;
    [_strip scrollRectToVisible:CGRectInset(_chips[(NSUInteger)lit].frame, -kChipGap, 0) animated:animated && !SGRReduceMotion()];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    if (CGRectIsEmpty(bounds)) return;
    BOOL compact = self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact;
    CGFloat under = self.view.safeAreaInsets.bottom;
    CGSize room = CGSizeMake(bounds.size.width, MAX(1, bounds.size.height - under));
    _scroll.frame = bounds;
    CGFloat height = [self arrangeIn:room compact:compact place:YES];
    _scroll.contentSize = CGSizeMake(room.width, height);
    _scroll.contentInset = UIEdgeInsetsMake(0, 0, under, 0);
    // Where everything fits, a drag outside the faders is the sheet's alone.
    _scroll.scrollEnabled = height > room.height + 0.5;

    CGFloat needed = [self arrangeIn:CGSizeMake(room.width, 0) compact:compact place:NO];
    if (fabs(needed - _neededHeight) < 0.5) return;
    _neededHeight = needed;
    if (!self.view.window) return;   // measured before it comes up (SGRPlayerMixPresent)
    UISheetPresentationController *sheet = self.sheetPresentationController;
    [sheet animateChanges:^{ [sheet invalidateDetents]; }];
}

#pragma mark - what it shows

// SGSingMixNeeds, but for the second a download takes to start again after a tap here, which still reads as downloading.
- (SGSingMixNeed)needNow {
    SGSingMixNeed need = SGSingMixNeeds();
    BOOL restarts = need == SGSingMixNeedsDownload && !SGSingModelError() && CACurrentMediaTime() < _restartsUntil;
    return restarts ? SGSingMixNeedsWaiting : need;
}

// Whether Karaoke has a voice model to run on, whichever it is: without one not even the vocals can be moved.
static BOOL hasModel(void) {
    SGSingState state = SGSingCurrentState();
    return state != SGSingStateUnavailable && state != SGSingStateNoModel && state != SGSingStateDownloading;
}

// Every level exactly as the song has it, where the model rests. The Original preset is lit within 0.02 of that.
static BOOL untouched(void) {
    return SGSingLevel() == 1 && SGSingInstrument(SGKeySingDrums) == 1 && SGSingInstrument(SGKeySingBass) == 1 && SGSingInstrument(SGKeySingOther) == 1;
}

- (void)restarting {
    _restartsUntil = CACurrentMediaTime() + kRestarts;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kRestarts + 0.1) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}

- (void)refresh {
    // In the background nobody sees it: it is read again as Spotify comes back.
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    UIColor *color = SGRPlayerLitColor();
    if (![color isEqual:_lit]) {
        _lit = color;
        [self setColors];
    }
    SGSingMixNeed need = [self needNow];
    BOOL on = SGSingOn(), can = need != SGSingMixNeedsOS, model = hasModel(), live = self.view.window != nil, beta = SGSingMixBeta();
    if (beta != _beta) {
        _beta = beta;
        [self showParts];
    }
    if (_betaToggle.on != beta) [_betaToggle setOn:beta animated:live];
    if (_betaToggle.enabled != can) _betaToggle.enabled = can;
    [self showRuns];
    [self forgetSolo];
    [self listen:_shown && on && model];
    NSString *state = SGL(SGSingStatusText());
    if (![_state.text isEqualToString:state]) _state.text = state;
    if (_toggle.on != on) [_toggle setOn:on animated:live];
    // With no model and none coming in there is nothing to turn on, but what was left on can be turned off.
    BOOL switches = can && (on || SGSingCurrentState() != SGSingStateNoModel);
    if (_toggle.enabled != switches) _toggle.enabled = switches;

    [self showNeed:need];
    for (SGRMixFader *fader in _faders) {
        BOOL locked = !model;
        fader.locked = locked;
        fader.lockedHint = _needTitle.text;
        if (!fader.tracking || fader.held) [fader setLevel:SGSingMixLevel(fader.part) animated:live];
        [self fade:fader to:locked ? kLockedAlpha : on ? 1 : kOffAlpha];
    }
    [self showChips:need];
    [self fade:_strip to:on ? 1 : kOffAlpha];
    BOOL changed = can && !untouched();
    if (_reset.enabled != changed) _reset.enabled = changed;
    SGRPlayerMixRefreshSliders();   // the player's, seen over the card
}

// Automatic, the CPU or the Neural Engine, and a line for each model with where it runs now.
- (void)showRuns {
    NSString *where = SGSingWhereText() ?: @"";
    NSArray *shown = @[SGSingRunsOnName(), where, @(SGSingCanRetry()), _lit, buttonFont()];
    if ([shown isEqualToArray:_runsShown]) return;
    _runsShown = shown;
    if (![_runsNote.text ?: @"" isEqualToString:where]) {
        _runsNote.text = where;
        [self.view setNeedsLayout];
    }
    UIButtonConfiguration *config = look(SGL(SGSingRunsOnName()), nil, _lit, SGRGrid);
    config.image = [UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold]];
    config.imagePlacement = NSDirectionalRectEdgeTrailing;
    config.imagePadding = 5;
    _runsPick.configuration = config;
    _runsPick.accessibilityLabel = _runsTitle.text;
    _runsPick.accessibilityValue = SGL(SGSingRunsOnName());
    NSArray<NSString *> *notes = @[SGL(@"Both: the CPU starts, and the Neural Engine takes over once it is ready"), SGL(@"Slower and warmer, and a little less memory"),
                                   SGL(@"Only the fastest: the song plays as it is until it is ready")];
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
    // The Neural Engine before the CPU, which few want.
    for (NSNumber *choice in @[@0, @2, @1]) {
        NSUInteger index = choice.unsignedIntegerValue;
        NSString *name = SGSingComputeUnitNames()[index];
        UIAction *action = [UIAction actionWithTitle:SGL(name) image:nil identifier:nil handler:^(UIAction *chosen) {
            if (SGInt(SGKeySingComputeUnits, 0) != (NSInteger)index) SGSetInt(SGKeySingComputeUnits, (NSInteger)index);
            SGSingComputeUnitsChanged();
        }];
        action.subtitle = notes[index];
        action.state = [name isEqualToString:SGSingRunsOnName()] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    if (SGSingCanRetry()) {
        [actions addObject:[UIAction actionWithTitle:SGL(@"Try again") image:[UIImage systemImageNamed:@"arrow.clockwise"] identifier:nil handler:^(UIAction *chosen) {
            SGSingComputeUnitsChanged();
        }]];
    }
    _runsPick.menu = [UIMenu menuWithChildren:actions];
    [self.view setNeedsLayout];
}

- (void)fade:(UIView *)view to:(CGFloat)alpha {
    if (fabs(view.alpha - alpha) < 0.01) return;
    if (view.window) SGRAnimate(SGRMotionRespond, ^{ view.alpha = alpha; }, nil);
    else view.alpha = alpha;
}

// Whether the presets shown can be picked: each needs the model.
static BOOL canPick(SGSingMixNeed need) {
    return need != SGSingMixNeedsOS && hasModel();
}

- (void)showChips:(SGSingMixNeed)need {
    SGSingMixPreset lit = need == SGSingMixNeedsOS ? SGSingMixCustom : SGSingMixPresetNow();
    NSArray *shown = @[@(lit), @(need), buttonFont(), @(hasModel())];
    if ([shown isEqualToArray:_chipsShown]) return;
    BOOL moved = _chipsShown && ![_chipsShown.firstObject isEqual:@(lit)];
    _chipsShown = shown;
    for (UIButton *chip in _chips) {
        SGSingMixPreset preset = (SGSingMixPreset)chip.tag;
        BOOL chosen = preset == lit, open = canPick(need);
        chip.configuration = look(SGSingMixPresetName(preset), chosen ? _lit : capsuleFill(), chosen ? SGRInkOnAccent(_lit) : SGRPrimary(), kChipSide);
        chip.alpha = open ? 1 : kLockedAlpha;
        chip.accessibilityTraits = UIAccessibilityTraitButton | (chosen ? UIAccessibilityTraitSelected : 0) | (open ? 0 : UIAccessibilityTraitNotEnabled);
        chip.accessibilityHint = open ? nil : _needTitle.text;
    }
    if (moved) [self showLitChip:YES];
}

// A model on the iPhone that Karaoke could run on while Instruments is chosen and not here, -1 for none.
- (NSInteger)fallback {
    SGModelStore *models = SGSingModels();
    if (_fallbackKnown == models.generation) return _fallback;
    _fallbackKnown = models.generation;
    _fallback = -1;
    const NSInteger tries[] = {_modelBefore, SGSingModelFull, SGSingModelLight};
    for (int i = 0; i < 3 && _fallback < 0; i++) {
        if (tries[i] != SGSingModelStems && [models isComplete:tries[i]]) _fallback = tries[i];
    }
    return _fallback;
}

- (void)showNeed:(SGSingMixNeed)need {
    NSString *title = nil, *note = nil, *button = nil;
    NSString *shape = nil;   // in place of a title whose digits move nothing
    BOOL chosen = _beta;
    _act = SGRMixActNone;
    switch (need) {
        case SGSingMixNeedsNothing:
            break;
        case SGSingMixNeedsOS:
            title = SGL(SGSingMissing()) ?: SGL(@"Unavailable");
            break;
        case SGSingMixNeedsDownload:
            _act = SGRMixActGet;
            if (SGSingModelError()) {
                title = SGL(@"The download failed");
                note = SGL(SGSingModelError());
                button = SGL(@"Try again");
                break;
            }
            if (SGSingModelPausedBytes() > 0) {
                title = [NSString stringWithFormat:SGL(@"Paused · %@ of %@"), SGModelBytes(SGSingModelPausedBytes()), SGSingModelSizeText()];
                note = chosen ? SGL(@"The song plays as it is until Instruments is in.") : nil;
                button = SGL(@"Resume");
                break;
            }
            title = SGL(@"Needs its voice model");
            if (chosen) note = SGL(@"Drums, bass and melody need the Instruments model.");
            button = [NSString stringWithFormat:chosen ? SGL(@"Download Instruments (%@)") : SGL(@"Download (%@)"), SGSingModelSizeText()];
            break;
        case SGSingMixNeedsWaiting: {
            BOOL held = SGSingModelWaitingForNetwork(), cellular = held && !SGSingModelOverCellular();
            if (SGSingModelChecking()) title = SGL(@"Checking…");
            else if (held) title = cellular ? SGL(@"Waiting for Wi-Fi") : SGL(@"Waiting for the network");
            else title = [NSString stringWithFormat:@"%@ · %@", SGL(@"Downloading"), percent(SGSingModelProgress())];
            shape = @"downloading";
            note = chosen ? SGL(@"The song plays as it is until Instruments is in.") : nil;
            button = cellular ? SGL(@"Use cellular") : SGL(@"Pause");
            _act = cellular ? SGRMixActCellular : SGRMixActPause;
            break;
        }
    }
    // Instruments chosen and not in is Karaoke with no model: the way back to one that is here.
    NSInteger back = chosen && (need == SGSingMixNeedsDownload || need == SGSingMixNeedsWaiting) ? [self fallback] : -1;
    if (title && ![_needTitle.text isEqualToString:title]) _needTitle.text = title;
    if (need == SGSingMixNeedsWaiting) {
        float progress = (float)SGSingModelProgress();
        if (_progress.progress != progress) [_progress setProgress:progress animated:!SGRReduceMotion() && progress > _progress.progress];
    }

    NSArray *now = @[@(need), shape ?: title ?: @"", note ?: @"", button ?: @"", @(back)];
    if ([now isEqualToArray:_needShape]) return;
    BOOL arrived = need == SGSingMixNeedsNothing && _needShape && !_need.hidden;
    _needShape = now;
    _need.hidden = !title;
    _needNote.text = note;
    _needNote.hidden = !note;
    _progress.hidden = need != SGSingMixNeedsWaiting;
    _needButton.hidden = !button;
    if (button) {
        BOOL quiet = _act == SGRMixActPause;
        _needButton.configuration = look(button, quiet ? capsuleFill() : _lit, quiet ? SGRPrimary() : SGRInkOnAccent(_lit), kChipSide);
    }
    _instead.hidden = back < 0;
    if (back >= 0) {
        NSString *name = back == SGSingModelLight ? SGL(@"Light") : SGL(@"Best quality");
        _instead.configuration = look([NSString stringWithFormat:SGL(@"Use %@ instead"), name], nil, _lit, kChipSide);
    }
    [self.view setNeedsLayout];
    if (arrived) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
}

#pragma mark - what it does

static void turnOn(void) {
    if (!SGSingOn()) SGSetSingOn(YES);
}

- (void)toggled {
    SGSetSingOn(_toggle.on);
    [self refresh];
}

- (void)resetTapped {
    _soloed = NO;
    SGSingMixApply(SGSingMixOriginal);
    [self refresh];
}

- (void)presetTapped:(UIButton *)chip {
    SGSingMixPreset preset = (SGSingMixPreset)chip.tag;
    if (!canPick([self needNow])) {
        [self pointAtNeed];
        return;
    }
    [_feedback selectionChanged];
    _soloed = NO;
    SGSingMixApply(preset);
    turnOn();
    [self refresh];
}

- (void)part:(SGSingMixPart)part movedTo:(float)level {
    _soloed = NO;
    SGSingMixSetLevel(part, level);
    turnOn();
    [self refresh];
}

// Levels changed elsewhere since the solo, or another model: what was there before it is no longer the one to go back to.
- (void)forgetSolo {
    if (_soloed && !_soloing && !_holding && (SGSingMixPresetNow() != _solo || SGStagePartsApart() != _soloedApart)) _soloed = NO;
}

static SGSingMixPreset aloneOf(SGSingMixPart part) {
    switch (part) {
        case SGSingMixVocals: return SGSingMixVocalsOnly;
        case SGSingMixDrums: return SGSingMixDrumsOnly;
        case SGSingMixBass: return SGSingMixBassOnly;
        case SGSingMixMelody: return SGSingMixBeta() ? SGSingMixMelodyOnly : SGSingMixNoVocals;
    }
    return SGSingMixOriginal;
}

// The part alone for as long as a finger holds its fader; then everything as it was, Karaoke's switch with it.
- (void)part:(SGSingMixPart)part held:(BOOL)down {
    if (down == _holding) return;
    if (down) {
        _holdApart = SGStagePartsApart();
        _holdWasOn = SGSingOn();
        _holdSoloed = _soloed;
        _holdVocals = SGSingLevel();
        _holdDrums = SGSingInstrument(SGKeySingDrums);
        _holdBass = SGSingInstrument(SGKeySingBass);
        _holdOther = SGSingInstrument(SGKeySingOther);
        _holding = YES;
        [_feedback selectionChanged];
        SGSingMixApply(aloneOf(part));
        turnOn();
        [self refresh];
        return;
    }
    SGSetSingLevel(_holdVocals);
    // Another model chosen meanwhile has levels of its own.
    if (_holdApart && SGStagePartsApart()) {
        SGSetSingInstrument(SGKeySingDrums, _holdDrums);
        SGSetSingInstrument(SGKeySingBass, _holdBass);
        SGSetSingInstrument(SGKeySingOther, _holdOther);
    }
    if (!_holdWasOn && SGSingOn()) SGSetSingOn(NO);
    _holding = NO;
    _soloed = _holdSoloed;
    [self refresh];
}

// The part alone, or, alone already, what was there before: Sing's own levels put back as they were stored. From one
// part's solo to another's, what was there before the first stays the one to come back to.
- (void)solo:(SGSingMixPart)part {
    SGSingMixPreset alone = aloneOf(part);
    [_feedback selectionChanged];
    BOOL apart = SGStagePartsApart();
    [self forgetSolo];
    if (SGSingMixPresetNow() != alone) {
        if (!_soloed) {
            _soloed = YES;
            _soloedApart = apart;
            _beforeVocals = SGSingLevel();
            _beforeDrums = SGSingInstrument(SGKeySingDrums);
            _beforeBass = SGSingInstrument(SGKeySingBass);
            _beforeOther = SGSingInstrument(SGKeySingOther);
        }
        _solo = alone;
        _soloing = YES;
        SGSingMixApply(alone);
        _soloing = NO;
    } else if (_soloed) {
        _soloed = NO;
        SGSetSingLevel(_beforeVocals);
        if (apart) {
            SGSetSingInstrument(SGKeySingDrums, _beforeDrums);
            SGSetSingInstrument(SGKeySingBass, _beforeBass);
            SGSetSingInstrument(SGKeySingOther, _beforeOther);
        }
    } else {
        _soloed = NO;
        SGSingMixApply(SGSingMixOriginal);
    }
    turnOn();
    [self refresh];
}

// A locked fader or preset was tapped: the card that says why, and has the way out, lights up.
- (void)pointAtNeed {
    if (_need.hidden) return;
    [_warning notificationOccurred:UINotificationFeedbackTypeWarning];
    if (_scroll.scrollEnabled) [_scroll scrollRectToVisible:_need.frame animated:!SGRReduceMotion()];
    UIStackView *card = _need;
    card.backgroundColor = [UIColor colorWithWhite:1 alpha:0.28];
    SGRAnimate(SGRMotionFade, ^{ card.backgroundColor = cardFill(); }, nil);
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, _needTitle.text);
}

- (void)ask:(NSString *)title message:(NSString *)message action:(NSString *)action then:(void (^)(void))then {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    alert.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:action style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { then(); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)needTapped {
    __weak typeof(self) weakSelf = self;
    switch (_act) {
        case SGRMixActNone:
            return;
        case SGRMixActGet:
            [self restarting];
            SGSingDownloadModel();
            [self refresh];
            return;
        case SGRMixActCellular: {   // braces: a block that captures weakly may not be jumped over
            [self ask:SGL(@"Download over cellular?")
              message:[NSString stringWithFormat:SGL(@"The download waits for Wi-Fi. Over cellular or a Low Data Mode network it uses up to %@ of your plan."), SGSingModelSizeText()]
               action:SGL(@"Use cellular") then:^{ [weakSelf useCellular]; }];
            return;
        }
        case SGRMixActPause:
            _restartsUntil = 0;
            SGSingCancelModelDownload();
            [self refresh];
            return;
    }
}

- (void)useCellular {
    // Came in, or stopped, or another model chosen while the question was up: there is nothing to let through.
    if ([self needNow] != SGSingMixNeedsWaiting) return;
    [self restarting];
    SGSingDownloadModelOverCellular();
    [self refresh];
}

- (void)betaToggled {
    BOOL on = _betaToggle.on;
    if (!SGSingModels().downloading) {
        [self setBeta:on];
        return;
    }
    // Choosing another model stops this one's download. Until it is answered, and on Cancel, the switch stays as it was.
    __weak typeof(self) weakSelf = self;
    [self refresh];
    [self ask:SGL(@"Stop the download?")
      message:SGL(@"The voice model coming in stops, and what has come in is kept for when you choose it again.")
       action:SGL(@"Switch") then:^{ [weakSelf setBeta:on]; }];
}

- (void)setBeta:(BOOL)on {
    if (on && !SGSingMixBeta()) {
        _modelBefore = SGSingChosenModel();
        _fallbackKnown = NSUIntegerMax;
    }
    _soloed = NO;
    _restartsUntil = 0;
    SGSingMixSetBeta(on);
    [self refresh];
}

- (void)insteadTapped {
    NSInteger back = [self fallback];
    if (back < 0) return;
    SGSetSingChosenModel((SGSingModelKind)back);
    [self refresh];
}

@end

#pragma mark - up

void SGRPlayerMixPresent(UIView *anchor) {
    static __weak SGRPlayerMixSheet *up;
    if (up.presentingViewController || !anchor.window) return;
    // The anchor's own window: the landscape player's closes when something comes up in the one under it.
    UIViewController *top = anchor.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || top.isBeingDismissed) return;
    SGRPlayerMixPutSliderAway();
    SGRPlayerMixSheet *page = [SGRPlayerMixSheet new];
    up = page;
    page.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(page);
    UISheetPresentationController *sheet = page.sheetPresentationController;
    // As tall as what is in it, about half the screen; half until that is measured. On its side it takes what there is.
    __weak SGRPlayerMixSheet *weakPage = page;
    sheet.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"mix" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        CGFloat most = context.maximumDetentValue, needed = weakPage.neededHeight;
        if (context.containerTraitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact) return most;
        return needed > 0 ? MIN(needed, most) : most * 0.5;
    }]];
    sheet.prefersGrabberVisible = YES;
    sheet.prefersScrollingExpandsWhenScrolledToEdge = NO;
    // On its side it stays a card on the bottom edge that can be pulled down, as a meaning's sheet does.
    sheet.prefersEdgeAttachedInCompactHeight = YES;
    if (SGBelowiOS26()) sheet.preferredCornerRadius = SGRSheetCornerRadius();
    // Measured first, so it rises at its own height rather than changing it on the way.
    page.view.frame = anchor.window.bounds;
    [page.view layoutIfNeeded];
    [top presentViewController:page animated:YES completion:nil];
}
