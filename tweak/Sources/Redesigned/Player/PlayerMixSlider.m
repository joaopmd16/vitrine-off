// The mix's horizontal slider (PlayerMix.h), always there to be moved: the vocals alone at its left end, the song as it is
// in the middle, everything but the vocals at its right. It moves the level the mic's quick slider moves, the other way
// round, and turns Karaoke on as it leaves the middle. Beside the lyrics it stands on glass, as the buttons either side of it
// do; in the title row it is bare, as the glyphs there are.
//
// A tap goes to the place tapped and a sideways drag moves on from under the finger. A finger that moves up or down is the
// page's: closing the player or scrolling the lyrics from here changes nothing in the mix.
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Sing/Sing.h"
#import "Player.h"
#import "PlayerMix.h"

static const CGFloat kTrackHeight = 3, kMarkHeight = 8, kMarkWidth = 1.5, kPane = 32;
static const CGFloat kSideways = 5, kUpright = 8;      // how far a finger goes before it is one or the other
static const float kStep = 0.05f, kEndCatch = 0.08f;   // as the quick slider's, and it holds at the ends as at the middle
static const float kVoiceOverStep = 0.25f;
static char kGlassKey;
static NSHashTable<SGRMixSlider *> *sg_sliders;

// Recognizes a tap as it ends and a drag once it goes sideways, and fails for one that goes up or down.
@interface SGRMixSwipe : UIGestureRecognizer
@property (nonatomic, readonly) BOOL dragged;
@end

@implementation SGRMixSwipe {
    CGPoint _start;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (touches.count > 1 || [event touchesForGestureRecognizer:self].count > 1) {
        if (self.state == UIGestureRecognizerStatePossible) self.state = UIGestureRecognizerStateFailed;
        return;
    }
    _start = [touches.anyObject locationInView:self.view.window];
    _dragged = NO;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.state != UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateChanged;
        return;
    }
    CGPoint at = [touches.anyObject locationInView:self.view.window];
    CGFloat across = fabs(at.x - _start.x), up = fabs(at.y - _start.y);
    if (up > kUpright && up > across) {
        self.state = UIGestureRecognizerStateFailed;
    } else if (across > kSideways && across >= up) {
        _dragged = YES;
        self.state = UIGestureRecognizerStateBegan;
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.state = UIGestureRecognizerStateEnded;
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.state = self.state == UIGestureRecognizerStatePossible ? UIGestureRecognizerStateFailed : UIGestureRecognizerStateCancelled;
}

@end

@interface SGRMixSlider () <UIGestureRecognizerDelegate>
@end

@implementation SGRMixSlider {
    BOOL _glass, _sliding;
    UIView *_track, *_fill, *_mark, *_thumb;
    UIImageView *_voice, *_melody;
    UISelectionFeedbackGenerator *_feedback;
    float _place;     // 0 the vocals alone, 1 the song as it is, 2 everything but the vocals
    CGFloat _grip;    // from the finger to the thumb's middle
}

- (instancetype)initWithGlass:(BOOL)glass {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _glass = glass;
    _place = 1;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _track = [UIView new];
    _track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.18];
    _track.layer.cornerRadius = kTrackHeight / 2;
    _fill = [UIView new];
    _fill.layer.cornerRadius = kTrackHeight / 2;
    _mark = [UIView new];
    _mark.backgroundColor = [UIColor colorWithWhite:1 alpha:0.45];
    _mark.layer.cornerRadius = kMarkWidth / 2;
    _thumb = [UIView new];
    _thumb.backgroundColor = UIColor.whiteColor;
    CGSize thumb = self.thumbSize;
    _thumb.bounds = (CGRect){CGPointZero, thumb};
    _thumb.layer.cornerRadius = thumb.height / 2;
    _thumb.layer.shadowColor = UIColor.blackColor.CGColor;
    _thumb.layer.shadowOpacity = 0.25;
    _thumb.layer.shadowRadius = 2;
    _thumb.layer.shadowOffset = CGSizeMake(0, 1);
    _thumb.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:_thumb.bounds cornerRadius:thumb.height / 2].CGPath;
    _voice = SGSymbolView(@"mic.fill", glass ? 11 : 10, UIImageSymbolWeightMedium, glass ? 15 : 13);
    _melody = SGSymbolView(@"pianokeys", glass ? 11 : 10, UIImageSymbolWeightMedium, glass ? 15 : 13);
    for (UIView *view in @[_track, _fill, _mark, _thumb, _voice, _melody]) {
        view.userInteractionEnabled = NO;
        [self addSubview:view];
    }
    SGRMixSwipe *swipe = [[SGRMixSwipe alloc] initWithTarget:self action:@selector(swiped:)];
    swipe.delegate = self;
    [self addGestureRecognizer:swipe];
    _feedback = [UISelectionFeedbackGenerator new];

    self.isAccessibilityElement = YES;
    self.accessibilityLabel = SGL(@"Mix");
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:SGSingChangedNotification object:nil];
    if (!sg_sliders) sg_sliders = [NSHashTable weakObjectsHashTable];
    [sg_sliders addObject:self];
    [self refresh];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (CGSize)thumbSize {
    return _glass ? CGSizeMake(20, 14) : CGSizeMake(18, 12);
}

#pragma mark - its look

// Karaoke off, the song plays as it is whatever level is stored.
- (void)refresh {
    if (_sliding) return;
    UIColor *lit = SGRPlayerLitColor();
    if (![lit isEqual:_fill.backgroundColor]) _fill.backgroundColor = lit;
    float place = SGSingOn() ? 2 - SGSingLevel() : 1;
    if (place != _place) {
        _place = place;
        if (self.window) SGRAnimate(SGRMotionLayout, ^{ [self placeThumb]; }, nil);
        else [self placeThumb];
    }
    [self tintEnds];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self refresh];
}

- (void)setTucked:(BOOL)tucked {
    _tucked = tucked;
    self.userInteractionEnabled = !tucked;
    if (_glass) SGRShowGlass(SGRGlassCapsuleInside(self, &kGlassKey, CGSizeMake(self.bounds.size.width, kPane), NO), !tucked);
    for (UIView *view in @[_track, _fill, _mark, _thumb, _voice, _melody]) view.alpha = tucked ? 0 : 1;
}

- (void)tintEnds {
    UIColor *lit = SGRPlayerLitColor(), *plain = [UIColor colorWithWhite:1 alpha:0.45];
    UIColor *voice = _place <= 0.001f ? lit : plain, *melody = _place >= 1.999f ? lit : plain;
    if (![_voice.tintColor isEqual:voice]) _voice.tintColor = voice;
    if (![_melody.tintColor isEqual:melody]) _melody.tintColor = melody;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (_glass) SGRShowGlass(SGRGlassCapsuleInside(self, &kGlassKey, CGSizeMake(size.width, kPane), NO), !_tucked);
    CGFloat side = _glass ? 11 : 0, middle = size.height / 2, glyph = _voice.bounds.size.width;
    _voice.center = CGPointMake(side + glyph / 2, middle);
    _melody.center = CGPointMake(size.width - side - glyph / 2, middle);
    CGFloat gap = _glass ? 7 : 5;
    _track.frame = CGRectMake(side + glyph + gap, middle - kTrackHeight / 2, MAX(0, size.width - 2 * (side + glyph + gap)), kTrackHeight);
    _mark.frame = CGRectMake(CGRectGetMidX(_track.frame) - kMarkWidth / 2, middle - kMarkHeight / 2, kMarkWidth, kMarkHeight);
    [self placeThumb];
}

// The middle of the thumb at a place: its ends stay within the track's.
- (CGFloat)xAt:(float)place {
    CGRect track = _track.frame;
    CGFloat half = self.thumbSize.width / 2;
    return CGRectGetMinX(track) + half + MAX(0, track.size.width - 2 * half) * place / 2;
}

- (float)placeAt:(CGFloat)x {
    CGFloat from = [self xAt:0], to = [self xAt:2];
    return to - from < 1 ? 1 : (float)MAX(0, MIN((x - from) / (to - from) * 2, 2));
}

- (void)placeThumb {
    CGFloat x = [self xAt:_place], middle = CGRectGetMidX(_track.frame);
    _thumb.center = CGPointMake(x, self.bounds.size.height / 2);
    _fill.frame = CGRectMake(MIN(x, middle), CGRectGetMinY(_track.frame), fabs(x - middle), kTrackHeight);
}

#pragma mark - touches

// The page's own pans wait to hear whether this one goes sideways.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UIPanGestureRecognizer.class];
}

- (void)swiped:(SGRMixSwipe *)swipe {
    CGFloat x = [swipe locationInView:self].x;
    switch (swipe.state) {
        case UIGestureRecognizerStateBegan:
            if (!SGRPlayerMixReady()) {
                swipe.enabled = NO;
                swipe.enabled = YES;
                return;
            }
            _sliding = YES;
            [_feedback prepare];
            _grip = [self xAt:_place] - x;
            // Taken hold of away from the thumb, the thumb comes to the finger.
            if (fabs(_grip) > self.thumbSize.width) _grip = 0;
            [self moveTo:[self placeAt:x + _grip] animated:_grip == 0];
            break;
        case UIGestureRecognizerStateChanged:
            if (_sliding) [self moveTo:[self placeAt:x + _grip] animated:NO];
            break;
        case UIGestureRecognizerStateEnded:
            if (!_sliding && !swipe.dragged && SGRPlayerMixReady()) [self moveTo:[self placeAt:x] animated:YES];
            _sliding = NO;
            break;
        default:
            _sliding = NO;
            break;
    }
}

- (void)moveTo:(float)place animated:(BOOL)animated {
    float held = place;
    for (int stop = 0; stop <= 2; stop++) if (fabsf(place - stop) <= kEndCatch) held = stop;
    if (held == place) held = roundf(place / kStep) * kStep;
    if (held == _place) return;
    if (held == 0 || held == 1 || held == 2) [_feedback selectionChanged];
    _place = held;
    if (animated) SGRAnimate(SGRMotionLayout, ^{ [self placeThumb]; }, nil);
    else [self placeThumb];
    [self tintEnds];
    SGSetSingLevel(2 - held);
    if (held != 1 && !SGSingOn()) SGSetSingOn(YES);
    SGRPlayerMixLevelChanged();
}

#pragma mark - VoiceOver

- (NSString *)accessibilityValue {
    if (_place <= 0.001f) return SGL(@"Vocals only");
    if (_place >= 1.999f) return SGL(@"Melody only");
    if (_place == 1) return SGL(@"Original");
    return SGL(SGSingLevelText(2 - _place));
}

- (void)accessibilityIncrement {
    if (SGRPlayerMixReady()) [self moveTo:fminf(2, _place + kVoiceOverStep) animated:YES];
}

- (void)accessibilityDecrement {
    if (SGRPlayerMixReady()) [self moveTo:fmaxf(0, _place - kVoiceOverStep) animated:YES];
}

@end

void SGRPlayerMixRefreshSliders(void) {
    for (SGRMixSlider *slider in sg_sliders.allObjects) {
        if (slider.window) [slider refresh];
    }
}
