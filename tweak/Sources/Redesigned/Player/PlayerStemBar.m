// The stem mode's bar (PlayerMix.h): not the song but the stretch of it that is heard before the next takes over (SGSingStemBar).
// The next song's cover stands on it where that one comes in, and from there on what has played is drawn in that cover's color.
// In the last seconds before the mark a capsule of glass under the bar says what comes, and the cover on the bar is a dot meanwhile.
// Threading: main thread only.
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Core/SGLanguage.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Sing/Sing.h"
#import "Player.h"
#import "PlayerMix.h"

static const CGFloat kLine = 7, kLineY = 22, kMark = 22, kDot = 12, kTimesTop = 38, kPillTop = 40, kPillHeight = 48, kPillCover = 32;
static const double kTold = 6;   // seconds before the mark
static char kPillKey;

static NSString *clockText(double seconds) {
    long whole = lround(floor(fmax(0, seconds)));
    return [NSString stringWithFormat:@"%ld:%02ld", whole / 60, whole % 60];
}

@implementation SGRStemBar {
    CALayer *_track, *_played, *_after;
    UIImageView *_mark, *_cover;
    UILabel *_at, *_to, *_says, *_name, *_left;
    UIView *_pill;
    CAShapeLayer *_arrow;
    UIPanGestureRecognizer *_pan;
    SGSingStemBar _bar;
    double _drag;          // where a finger has it, -1 for none
    double _farthest;      // it does not go back by less than a seek does: a better guess of where the song is would show as a twitch
    BOOL _tells;
}

static UIImageView *roundCover(void) {
    UIImageView *view = [UIImageView new];
    view.contentMode = UIViewContentModeScaleAspectFill;
    view.clipsToBounds = YES;
    view.backgroundColor = [UIColor colorWithWhite:0.8 alpha:1];
    return view;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _drag = -1;
    _track = [CALayer layer], _played = [CALayer layer], _after = [CALayer layer];
    _track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.28].CGColor;
    _played.backgroundColor = UIColor.whiteColor.CGColor;
    _track.cornerRadius = kLine / 2;
    _track.masksToBounds = YES;
    [self.layer addSublayer:_track];
    [_track addSublayer:_after];
    [_track addSublayer:_played];
    _mark = roundCover();
    _mark.layer.borderWidth = 1.5;
    _mark.layer.borderColor = UIColor.whiteColor.CGColor;
    [self addSubview:_mark];
    UIFont *digits = SGRMonospacedDigitsFont(SGRFont(UIFontTextStyleCaption1, UIFontWeightMedium, UIContentSizeCategoryExtraExtraLarge));
    _at = [UILabel new], _to = [UILabel new];
    for (UILabel *label in @[_at, _to]) {
        label.font = digits;
        label.textColor = SGRSecondary();
        [self addSubview:label];
    }
    _to.textAlignment = NSTextAlignmentRight;

    _pill = [UIView new];
    _pill.userInteractionEnabled = NO;
    _pill.alpha = 0;
    _pill.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self addSubview:_pill];
    _arrow = [CAShapeLayer layer];
    _arrow.fillColor = [UIColor colorWithWhite:1 alpha:0.35].CGColor;
    [_pill.layer addSublayer:_arrow];
    _cover = roundCover();
    _cover.layer.cornerRadius = kPillCover / 2;
    _says = [UILabel new], _name = [UILabel new], _left = [UILabel new];
    _says.text = SGL(@"Coming in");
    _says.font = SGRFont(UIFontTextStyleCaption2, UIFontWeightMedium, UIContentSizeCategoryLarge);
    _says.textColor = SGRSecondary();
    _name.font = SGRFont(UIFontTextStyleFootnote, UIFontWeightSemibold, UIContentSizeCategoryLarge);
    _name.textColor = SGRPrimary();
    _left.font = SGRMonospacedDigitsFont(SGRFont(UIFontTextStyleFootnote, UIFontWeightSemibold, UIContentSizeCategoryLarge));
    _left.textColor = SGRPrimary();
    _left.textAlignment = NSTextAlignmentRight;
    for (UIView *view in @[_cover, _says, _name, _left]) [_pill addSubview:view];

    _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
    _pan.delegate = self;
    [self addGestureRecognizer:_pan];
    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)]];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    self.accessibilityLabel = SGL(@"Song position");
    return self;
}

- (void)setNextCover:(UIImage *)cover {
    if (cover == _nextCover) return;
    _nextCover = cover;
    _mark.image = _tells ? nil : cover;
    _cover.image = cover;
}

- (void)setNextName:(NSString *)name {
    if (name == _nextName || [name isEqualToString:_nextName]) return;
    _nextName = [name copy];
    _name.text = name;
    [self setNeedsLayout];
}

- (void)setNextColor:(UIColor *)color {
    _nextColor = color;
    _after.backgroundColor = (color ?: SGRPlayerLitColor()).CGColor;
}

- (BOOL)seeks {
    return _bar.known && SGSingMashupPhase() == SGSingStemAlone && _bar.to > 1;
}

- (CGFloat)xAt:(double)seconds {
    return _bar.to > 0 ? self.bounds.size.width * fmax(0, fmin(seconds / _bar.to, 1)) : 0;
}

// Asked ten times a second: only what changed is written.
- (void)showBar:(SGSingStemBar)bar paused:(BOOL)paused {
    if (!bar.known) bar = (SGSingStemBar){.mark = -1};
    if (!_nextName) bar.mark = -1;
    if (bar.known && _drag < 0 && fabs(bar.to - _bar.to) < 0.5 && bar.at < _farthest && _farthest - bar.at < 4) bar.at = _farthest;
    else _farthest = bar.at;
    _bar = bar;
    double at = _drag >= 0 ? _drag : fmin(bar.at, bar.to);
    CGFloat width = self.bounds.size.width, x = [self xAt:at], mark = bar.mark >= 0 ? [self xAt:bar.mark] : width;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGRect track = CGRectMake(0, kLineY - kLine / 2, width, kLine), played = CGRectMake(0, 0, MIN(x, mark), kLine), after = CGRectMake(0, 0, x, kLine);
    if (!CGRectEqualToRect(_track.frame, track)) _track.frame = track;
    if (fabs(_played.frame.size.width - played.size.width) > 0.2) _played.frame = played;
    if (fabs(_after.frame.size.width - after.size.width) > 0.2) _after.frame = after;
    [CATransaction commit];
    BOOL marked = bar.mark >= 0;
    if (_mark.hidden == marked) _mark.hidden = !marked;
    CGPoint middle = CGPointMake(MAX(kMark / 2, MIN(mark, width - kMark / 2)), kLineY);
    if (marked && fabs(_mark.center.x - middle.x) > 0.3) _mark.center = middle;
    NSString *now = bar.known ? clockText(at) : @"", *end = bar.known ? clockText(bar.to) : @"";
    if (![_at.text isEqualToString:now]) _at.text = now;
    if (![_to.text isEqualToString:end]) _to.text = end;

    double left = bar.mark - bar.at;
    BOOL tells = marked && !paused && _drag < 0 && left > 0 && left <= kTold;
    if (tells) {
        NSString *seconds = [NSString stringWithFormat:@"%.0fs", ceil(left)];
        if (![_left.text isEqualToString:seconds]) _left.text = seconds;
    }
    if (tells != _tells) [self tell:tells];
    if (tells) [self placeArrow:middle.x];
}

- (void)tell:(BOOL)tells {
    _tells = tells;
    if (tells) [self layoutPill];
    _mark.image = tells ? nil : _nextCover;
    if (tells && !SGRReduceMotion()) _pill.transform = CGAffineTransformMakeScale(0.9, 0.9);
    SGRAnimateLayout(self, ^{
        CGFloat side = tells ? kDot : kMark;
        self->_mark.bounds = CGRectMake(0, 0, side, side);
        self->_mark.layer.cornerRadius = side / 2;
        self->_pill.transform = CGAffineTransformIdentity;
    }, nil);
    SGRAnimate(SGRMotionFade, ^{ self->_pill.alpha = tells ? 1 : 0; }, nil);
}

- (void)placeArrow:(CGFloat)x {
    CGFloat at = MAX(kPillHeight / 2, MIN(x - _pill.frame.origin.x, _pill.bounds.size.width - kPillHeight / 2));
    if (fabs(_arrow.position.x - at) < 0.3) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _arrow.position = CGPointMake(at, 0);
    [CATransaction commit];
}

- (void)layoutPill {
    // Between the two times, under the mark as far as there is room.
    CGFloat side = 46, most = self.bounds.size.width - 2 * side, words = MAX([_name sizeThatFits:CGSizeMake(400, 30)].width, [_says sizeThatFits:CGSizeMake(400, 30)].width);
    CGFloat width = MIN(most, MAX(150, ceil(words) + kPillCover + 60)), mark = [self xAt:_bar.mark];
    CGFloat x = MAX(side, MIN(mark - width / 2, self.bounds.size.width - side - width));
    _pill.bounds = CGRectMake(0, 0, width, kPillHeight);
    _pill.center = CGPointMake(x + width / 2, kPillTop + kPillHeight / 2);
    SGRGlassCapsuleInside(_pill, &kPillKey, CGSizeMake(width, kPillHeight), NO);
    CGFloat text = 8 + kPillCover + 9, right = 38;
    BOOL mirrored = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    void (^put)(UIView *, CGFloat, CGFloat, CGFloat, CGFloat) = ^(UIView *view, CGFloat from, CGFloat top, CGFloat wide, CGFloat high) {
        view.frame = CGRectMake(mirrored ? width - from - wide : from, top, wide, high);
    };
    put(_cover, 8, (kPillHeight - kPillCover) / 2, kPillCover, kPillCover);
    put(_says, text, 7, width - text - right, 15);
    put(_name, text, 22, width - text - right, 19);
    put(_left, width - right - 4, 0, right - 10, kPillHeight);
    _left.textAlignment = mirrored ? NSTextAlignmentLeft : NSTextAlignmentRight;
    for (UIView *view in @[_cover, _says, _name, _left]) [_pill bringSubviewToFront:view];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, height = ceil(_at.font.lineHeight);
    _at.frame = CGRectMake(0, kTimesTop, 60, height);
    _to.frame = CGRectMake(width - 60, kTimesTop, 60, height);
    CGFloat side = _tells ? kDot : kMark;
    _mark.bounds = CGRectMake(0, 0, side, side);
    _mark.layer.cornerRadius = side / 2;
    if (!_arrow.path) {
        UIBezierPath *arrow = [UIBezierPath bezierPath];
        [arrow moveToPoint:CGPointMake(-7, 0)];
        [arrow addLineToPoint:CGPointMake(0, -7)];
        [arrow addLineToPoint:CGPointMake(7, 0)];
        [arrow closePath];
        _arrow.path = arrow.CGPath;
    }
    if (_tells) [self layoutPill];
}

#pragma mark - a finger on it

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return point.y >= -8 && point.y <= kLineY + 24 && CGRectContainsPoint(CGRectInset(self.bounds, -8, -8), point);
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (recognizer != _pan) return YES;
    CGPoint by = [_pan translationInView:self];
    return [self seeks] && fabs(by.x) > fabs(by.y);
}

// The player's own pans wait to hear whether a finger here goes across.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return recognizer == _pan && [other isKindOfClass:UIPanGestureRecognizer.class];
}

- (void)dragged:(UIPanGestureRecognizer *)pan {
    CGFloat width = MAX(1, self.bounds.size.width);
    if (pan.state == UIGestureRecognizerStateBegan) _drag = _bar.at;
    if (pan.state == UIGestureRecognizerStateChanged || pan.state == UIGestureRecognizerStateBegan) {
        _drag = fmax(0, fmin(_drag + [pan translationInView:self].x / width * _bar.to, _bar.to - 1));
        [pan setTranslation:CGPointZero inView:self];
        [self showBar:_bar paused:NO];
        return;
    }
    if (pan.state == UIGestureRecognizerStateEnded && _drag >= 0 && [self seeks]) SGSingMashupSeek(_drag);
    [self letGo];
}

// Held where it was let go until the sound is there.
- (void)letGo {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRStemBar *bar = weakSelf;
        if (bar && bar->_pan.state != UIGestureRecognizerStateChanged && bar->_pan.state != UIGestureRecognizerStateBegan) bar->_drag = -1;
    });
}

- (void)tapped:(UITapGestureRecognizer *)tap {
    if (![self seeks]) return;
    _drag = fmin([tap locationInView:self].x / MAX(1, self.bounds.size.width) * _bar.to, _bar.to - 1);
    SGSingMashupSeek(_drag);
    [self showBar:_bar paused:NO];
    [self letGo];
}

- (NSString *)accessibilityValue {
    return [NSString stringWithFormat:@"%@ / %@", _at.text ?: @"", _to.text ?: @""];
}

- (void)accessibilityIncrement {
    if ([self seeks]) SGSingMashupSeek(fmin(_bar.at + 5, _bar.to - 1));
}

- (void)accessibilityDecrement {
    if ([self seeks]) SGSingMashupSeek(fmax(_bar.at - 5, 0));
}

@end
